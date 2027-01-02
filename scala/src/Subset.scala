// The pattern subset: the gate that says which sources a /pattern/ want may
// hold, and the translator that writes one for java.util.regex. The gate is
// that of the canonical (typescript/src/Pattern.ts), sentence for sentence.
// A source and a text are read by UTF-16 unit, as a RegExp with no flag does.

package voxgig.omni

import java.util.regex.{Pattern, PatternSyntaxException}
import scala.collection.mutable.ListBuffer

private[omni] object Subset:

  type Ranges = List[(Int, Int)]

  private val MAXCOUNT = 1000
  private val MAXDEPTH = 50

  private val DIGIT: Ranges = List((0x30, 0x39))
  private val WORD: Ranges = List((0x30, 0x39), (0x41, 0x5a), (0x5f, 0x5f), (0x61, 0x7a))
  private val SPACE: Ranges = List(
    (0x09, 0x0d), (0x20, 0x20), (0xa0, 0xa0), (0x1680, 0x1680), (0x2000, 0x200a),
    (0x2028, 0x2029), (0x202f, 0x202f), (0x205f, 0x205f), (0x3000, 0x3000), (0xfeff, 0xfeff),
  )
  private val LINEEND: Ranges = List((0x0a, 0x0a), (0x0d, 0x0d), (0x2028, 0x2029))

  private val CONTROL = "tnvfr"
  private val CONTROLUNITS = List(0x09, 0x0a, 0x0b, 0x0c, 0x0d)
  private val SETS = "dDwWsS"
  private val SYNTAX = "^$\\.*+?()[]{}|/"

  private val NOCOUNT = "a { that opens no count (write \\{)"

  // A half is handed to the host as one character of plane 15, this far up.
  private val HALF = 0xf0000 - 0xd800

  private val WORDSET = "[0-9A-Za-z_]"
  private val BOUNDARY = s"(?:(?<=$WORDSET)(?!$WORDSET)|(?<!$WORDSET)(?=$WORDSET))"
  private val NOBOUNDARY = s"(?:(?<=$WORDSET)(?=$WORDSET)|(?<!$WORDSET)(?!$WORDSET))"

  /** A node of the tree a source is read into. */
  enum Node:
    case CharNode(unit: Int)
    case ClassNode(ranges: Ranges, negated: Boolean)
    case StartNode
    case EndNode
    case BoundaryNode(negated: Boolean)
    case GroupNode(inner: Node)
    case SeqNode(nodes: List[Node])
    case AltNode(nodes: List[Node])
    // A count with no upper bound has no max.
    case RepeatNode(inner: Node, min: Int, max: Option[Int])

  import Node.*

  // Why a source is outside the subset, and at which unit.
  private final class Refusal(val what: String, val at: Int)
      extends RuntimeException(what, null, false, false)

  /** Nothing when the source is in the subset, otherwise one sentence that says why not. */
  def checkpattern(source: String): Option[String] =
    try
      parse(source)
      None
    catch case refusal: Refusal => Some(sentence(refusal, source))

  /** Whether the source's pattern is found anywhere in the text, or one
    * sentence where the gate or the engine refuses it.
    */
  def find(source: String, text: String): Either[String, Boolean] =
    val read =
      try Right(emit(parse(source)))
      catch case refusal: Refusal => Left(sentence(refusal, source))

    read.flatMap { written =>
      val mapped = maptext(text)
      try Right(Pattern.compile(written).matcher(mapped).find())
      catch
        case _: PatternSyntaxException | _: StackOverflowError =>
          Left(s"pattern the engine refuses: /$source/")
    }

  private def sentence(refusal: Refusal, source: String): String =
    s"pattern outside the subset: ${refusal.what} at ${refusal.at}: /$source/"

  private def ishigh(unit: Int): Boolean = 0xd800 <= unit && unit <= 0xdbff

  private def islow(unit: Int): Boolean = 0xdc00 <= unit && unit <= 0xdfff

  private def ishalf(unit: Int): Boolean = 0xd800 <= unit && unit <= 0xdfff

  private def isnegated(name: Char): Boolean = 'D' == name || 'W' == name || 'S' == name

  private def complement(ranges: Ranges): Ranges =
    val out = ListBuffer.empty[(Int, Int)]
    var from = 0
    for (lo, hi) <- ranges do
      if from < lo then out += ((from, lo - 1))
      from = hi + 1
    if from <= 0xffff then out += ((from, 0xffff))
    out.toList

  // The value of `count` hex digits at `start`, or nothing.
  private def hexval(src: String, start: Int, count: Int): Option[Int] =
    if src.length < start + count then return None
    var value = 0
    var step = 0
    while step < count do
      val unit = src.charAt(start + step)
      val digit =
        if '0' <= unit && unit <= '9' then unit - '0'
        else if 'A' <= unit && unit <= 'F' then unit - 'A' + 10
        else if 'a' <= unit && unit <= 'f' then unit - 'a' + 10
        else -1
      if digit < 0 then return None
      value = value * 16 + digit
      step += 1
    Some(value)

  /** The tree of a source in the subset. */
  def parse(source: String): Node =
    var index = 0
    while index < source.length do
      val unit = source.charAt(index).toInt
      if ishigh(unit) && index + 1 < source.length && islow(source.charAt(index + 1).toInt) then
        index += 1
      else if ishalf(unit) then throw Refusal("half of a character past the BMP", index)
      index += 1
    if source.isEmpty then throw Refusal("an empty pattern", 0)

    val reader = Reader(source)
    val root = reader.readalt()
    if reader.pos < source.length then throw Refusal("a ) that closes nothing", reader.pos)
    // Reported last, so that any other refusal of the source comes first.
    weigh(root, MAXCOUNT)
    root

  // Counts multiply through nesting, and the product has a ceiling of its own.
  private def weigh(node: Node, room: Int): Unit = node match
    case RepeatNode(inner, min, max) =>
      val most = max.getOrElse(min)
      if room < most then throw Refusal(s"counts that multiply past $MAXCOUNT", 0)
      weigh(inner, if 0 < most then room / most else room)
    case GroupNode(inner) => weigh(inner, room)
    case SeqNode(nodes)   => nodes.foreach(weigh(_, room))
    case AltNode(nodes)   => nodes.foreach(weigh(_, room))
    case _                => ()

  // One member of a class: its unit, or the ranges of the set it names.
  private final case class Member(unit: Int, set: Option[Ranges])

  private final class Reader(src: String):
    var pos = 0
    private var depth = 0

    // Where a count is read to, before pos moves past the whole of it.
    private var scan = 0

    private def at(ch: Char, offset: Int = 0): Boolean =
      pos + offset < src.length && ch == src.charAt(pos + offset)

    // The character at `index` as a sentence names it: both halves of one past the BMP.
    private def named(index: Int): String =
      src.substring(index, if ishigh(src.charAt(index).toInt) then index + 2 else index + 1)

    // The unit an escape stands for, or nothing for a set or a boundary, left unread.
    private def escaped(inclass: Boolean): Option[Int] =
      val start = pos - 1
      if src.length <= pos then throw Refusal("a backslash at the end", start)
      val ch = src.charAt(pos)

      val control = CONTROL.indexOf(ch)
      if 0 <= control then
        pos += 1
        Some(CONTROLUNITS(control))
      else if 'x' == ch || 'u' == ch then
        val count = if 'x' == ch then 2 else 4
        val value = hexval(src, pos + 1, count).getOrElse {
          throw Refusal(
            if 'x' == ch then "\\x without two hex digits" else "\\u without four hex digits",
            start,
          )
        }
        if ishalf(value) then throw Refusal("half of a character past the BMP", start)
        pos += 1 + count
        Some(value)
      else if 0 <= SYNTAX.indexOf(ch) || (inclass && '-' == ch) then
        pos += 1
        Some(ch.toInt)
      else if 0 <= SETS.indexOf(ch) || (!inclass && ('b' == ch || 'B' == ch)) then None
      else if inclass && 'b' == ch then
        pos += 1
        Some(0x08)
      else throw Refusal("the escape \\" + named(pos), start)

    // The ranges a set escape names, which stands at pos.
    private def readset(inclass: Boolean): Ranges =
      val name = src.charAt(pos)
      pos += 1
      val ranges = name match
        case 'd' | 'D' => DIGIT
        case 'w' | 'W' => WORD
        case _         => SPACE
      if inclass && isnegated(name) then complement(ranges) else ranges

    private def member(open: Int): Member =
      val start = pos
      if src.length <= pos then throw Refusal("a class that does not end", open)
      val unit = src.charAt(pos)
      if '[' == unit then throw Refusal("a [ in a class (write \\[)", start)
      if ishigh(unit.toInt) then throw Refusal("a character past the BMP in a class", start)
      pos += 1
      if '\\' != unit then Member(unit.toInt, None)
      else
        escaped(true) match
          case Some(got) => Member(got, None)
          case None      => Member(0, Some(readset(true)))

    private def readclass(): Node =
      val open = pos
      pos += 1
      val negated = at('^')
      if negated then pos += 1
      if at(']') then throw Refusal("a class with no member, or with ] as its first", open)

      val ranges = ListBuffer.empty[(Int, Int)]
      var first = true
      while !at(']') do
        if src.length <= pos then throw Refusal("a class that does not end", open)
        if at('-') then
          if !first && !at(']', 1) then
            throw Refusal(
              "a hyphen in a class that is neither first, last nor between two characters",
              pos,
            )
          pos += 1
          ranges += ((0x2d, 0x2d))
          first = false
        else
          first = false
          val start = pos
          val from = member(open)
          if !at('-') || at(']', 1) then ranges ++= from.set.getOrElse(List((from.unit, from.unit)))
          else
            if from.set.nonEmpty then throw Refusal("a range from a class escape", start)
            pos += 1
            if src.length <= pos then throw Refusal("a class that does not end", open)
            if at('-') then throw Refusal("a range to an unescaped hyphen", pos)
            val tostart = pos
            val to = member(open)
            if to.set.nonEmpty then throw Refusal("a range to a class escape", tostart)
            if to.unit < from.unit then throw Refusal("a range out of order", start)
            ranges += ((from.unit, to.unit))
            // What follows a range starts a new member: a hyphen there would be a third end.
            if at('-') && !at(']', 1) then throw Refusal("a hyphen after a range", pos)
      pos += 1
      ClassNode(ranges.toList, negated)

    // The digits at `scan` as a number, or nothing when there is none.
    private def number(start: Int): Option[Int] =
      var value = 0
      var digits = 0
      while scan < src.length && '0' <= src.charAt(scan) && src.charAt(scan) <= '9' do
        digits += 1
        if 4 < digits then throw Refusal(s"a count past $MAXCOUNT", start)
        value = value * 10 + (src.charAt(scan) - '0')
        scan += 1
      if 0 == digits then None else Some(value)

    private def scanned(ch: Char): Boolean = scan < src.length && ch == src.charAt(scan)

    // A count is {m}, {m,} or {m,n}, digits only: its least and its most.
    private def readcount(): (Int, Option[Int]) =
      val start = pos
      scan = pos + 1

      val min = number(start).getOrElse(throw Refusal(NOCOUNT, start))
      var max: Option[Int] = Some(min)
      if scanned(',') then
        scan += 1
        max =
          if scanned('}') then None
          else Some(number(start).getOrElse(throw Refusal(NOCOUNT, start)))
      if !scanned('}') then throw Refusal(NOCOUNT, start)
      if max.exists(_ < min) then throw Refusal("a count out of order", start)
      if MAXCOUNT < min || max.exists(MAXCOUNT < _) then
        throw Refusal(s"a count past $MAXCOUNT", start)
      pos = scan + 1
      (min, max)

    private def readatom(): Node =
      val start = pos
      if at('(') then
        pos += 1
        if at('?') then
          if !at(':', 1) then throw Refusal("a group that opens with (? and is not (?:", start)
          pos += 2
        depth += 1
        if MAXDEPTH < depth then throw Refusal(s"groups nested past $MAXDEPTH", start)
        val inner = readalt()
        depth -= 1
        if !at(')') then throw Refusal("a group that does not close", start)
        pos += 1
        GroupNode(inner)
      else if at('[') then readclass()
      else if at('.') then
        pos += 1
        ClassNode(LINEEND, true)
      else if at('^') then
        pos += 1
        StartNode
      else if at('$') then
        pos += 1
        EndNode
      else if at('\\') then
        pos += 1
        escaped(false) match
          case Some(unit) => CharNode(unit)
          case None =>
            val name = src.charAt(pos)
            if 'b' == name || 'B' == name then
              pos += 1
              BoundaryNode('B' == name)
            else ClassNode(readset(false), isnegated(name))
      else if at('*') || at('+') || at('?') then
        throw Refusal("a quantifier with nothing to repeat", start)
      else if at('{') then throw Refusal("a { with nothing to repeat (write \\{)", start)
      else if at('}') || at(']') then
        throw Refusal(s"a ${src.charAt(start)} that closes nothing (write it with a backslash)", start)
      else
        pos += 1
        if ishigh(src.charAt(start).toInt) then
          // Both of its units, in order. A quantifier here would repeat the second alone.
          pos += 1
          if at('*') || at('+') || at('?') || at('{') then
            throw Refusal("a quantifier on a character past the BMP (group it)", pos)
          SeqNode(List(CharNode(src.charAt(start).toInt), CharNode(src.charAt(start + 1).toInt)))
        else CharNode(src.charAt(start).toInt)

    private def readterm(): Node =
      val atom = readatom()
      val start = pos
      val bounds: Option[(Int, Option[Int])] =
        if at('*') then
          pos += 1
          Some((0, None))
        else if at('+') then
          pos += 1
          Some((1, None))
        else if at('?') then
          pos += 1
          Some((0, Some(1)))
        else if at('{') then Some(readcount())
        else None

      bounds match
        case None => atom
        case Some((min, max)) =>
          atom match
            case StartNode | EndNode | BoundaryNode(_) =>
              throw Refusal("a quantifier on an assertion", start)
            case _ => ()
          if at('?') then
            throw Refusal("a lazy quantifier (the greedy one matches the same texts)", pos)
          if at('*') || at('+') || at('{') then throw Refusal("a quantifier on a quantifier", pos)
          RepeatNode(atom, min, max)

    private def readseq(): Node =
      val nodes = ListBuffer.empty[Node]
      while pos < src.length && !at('|') && !at(')') do nodes += readterm()
      SeqNode(nodes.toList)

    def readalt(): Node =
      val first = readseq()
      if !at('|') then first
      else
        val branches = ListBuffer(first)
        while at('|') do
          pos += 1
          branches += readseq()
        AltNode(branches.toList)

  /** The tree as a pattern for java.util.regex, which reads no escape the author wrote. */
  def emit(root: Node): String =
    val out = StringBuilder("(?:")
    write(root, out)
    out.append(')').toString

  private def one(value: Int, out: StringBuilder): Unit =
    val digit = 0x30 <= value && value <= 0x39
    val letter = (0x41 <= value && value <= 0x5a) || (0x61 <= value && value <= 0x7a)
    if digit || letter then out.append(value.toChar)
    else out.append("\\x{").append(value.toHexString.toUpperCase(java.util.Locale.ROOT)).append('}')

  private def span(lo: Int, hi: Int, out: StringBuilder): Unit =
    one(lo, out)
    if lo != hi then
      out.append('-')
      one(hi, out)

  private def write(node: Node, out: StringBuilder): Unit = node match
    case CharNode(unit) => one(if ishalf(unit) then unit + HALF else unit, out)
    case ClassNode(ranges, negated) =>
      out.append(if negated then "[^" else "[")
      // A range is cut at the halves, and its part among them moved as the text's are.
      for (lo, hi) <- ranges do
        if lo <= 0xd7ff then span(lo, math.min(hi, 0xd7ff), out)
        if 0xd800 <= hi && lo <= 0xdfff then
          span(math.max(lo, 0xd800) + HALF, math.min(hi, 0xdfff) + HALF, out)
        if 0xe000 <= hi then span(math.max(lo, 0xe000), hi, out)
      out.append(']')
    case StartNode             => out.append("\\A")
    case EndNode               => out.append("\\z")
    case BoundaryNode(negated) => out.append(if negated then NOBOUNDARY else BOUNDARY)
    case GroupNode(inner) =>
      out.append("(?:")
      write(inner, out)
      out.append(')')
    case SeqNode(nodes) => nodes.foreach(write(_, out))
    case AltNode(nodes) =>
      for (branch, index) <- nodes.zipWithIndex do
        if 0 < index then out.append('|')
        write(branch, out)
    case RepeatNode(inner, min, max) =>
      val whole = inner match
        case CharNode(_) | ClassNode(_, _) | GroupNode(_) => true
        case _                                            => false
      out.append(if whole then "" else "(?:")
      write(inner, out)
      out.append(if whole then "" else ")")
      val count = (min, max) match
        case (0, None)                    => "*"
        case (1, None)                    => "+"
        case (0, Some(1))                 => "?"
        case (_, Some(top)) if top == min => s"{$min}"
        case (_, None)                    => s"{$min,}"
        case (_, Some(top))               => s"{$min,$top}"
      out.append(count)

  /** The text the host is handed: each half is one character, as the pattern names it. */
  def maptext(text: String): String =
    val out = java.lang.StringBuilder(text.length)
    for unit <- text do
      if ishalf(unit.toInt) then out.appendCodePoint(unit.toInt + HALF) else out.append(unit)
    out.toString
