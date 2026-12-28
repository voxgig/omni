// Omni internal JSON utilities.
//
// Self-contained by design: the omni runner must be able to test *any*
// library, including libraries that provide these same operations.

package voxgig.omni

import scala.collection.immutable.ListMap

val NULLMARK = "__NULL__"    // Value is JSON null.
val UNDEFMARK = "__UNDEF__"  // Value is not present.
val EXISTSMARK = "__EXISTS__" // Value exists (not undefined).

object Util:

  /** Deep copy a JSON value (the value model is immutable). */
  def clone(value: Json): Json = value

  /** Read a value by path. Returns Absent when any step is missing. */
  def getpath(value: Json, path: List[String]): Json = path match
    case Nil => value
    case part :: rest =>
      val next = value match
        case Json.JList(entries) =>
          part.toIntOption.filter(index => 0 <= index && index < entries.length) match
            case Some(index) => entries(index)
            case None        => Json.Absent
        case Json.JMap(entries) => entries.getOrElse(part, Json.Absent)
        case _                  => Json.Absent

      if next.isabsent then Json.Absent else getpath(next, rest)

  /** Depth-first walk: children first, then the containing node. */
  def walk(value: Json, apply: (Json, List[String]) => Json, path: List[String] = List()): Json =
    val next = value match
      case Json.JList(entries) =>
        Json.JList(entries.zipWithIndex.map { (entry, index) =>
          walk(entry, apply, path :+ index.toString)
        })
      case Json.JMap(entries) =>
        Json.JMap(ListMap.from(entries.map { (key, entry) => (key, walk(entry, apply, path :+ key)) }))
      case other => other

    apply(next, path)

  /** Deep structural equality: numbers by value, bools never numbers. */
  def deepequal(a: Json, b: Json): Boolean = (a, b) match
    case (Json.Absent, Json.Absent)     => true
    case (Json.Null, Json.Null)         => true
    case (Json.Bool(x), Json.Bool(y))   => x == y
    case (Json.Num(x), Json.Num(y))     => x == y || (x.isNaN && y.isNaN)
    case (Json.Str(x), Json.Str(y))     => x == y
    case (Json.JList(x), Json.JList(y)) =>
      x.length == y.length && x.zip(y).forall((xe, ye) => deepequal(xe, ye))
    case (Json.JMap(x), Json.JMap(y)) =>
      x.size == y.size && x.forall((key, entry) => y.get(key).exists(deepequal(entry, _)))
    case _ => false

  /** Render a number the same way in every port: 5.0 prints as 5. */
  def numstr(value: Double): String =
    if value.isNaN || value.isInfinite then "null"
    else if value == value.toLong.toDouble && math.abs(value) < 9007199254740992.0 then
      value.toLong.toString
    else jsnum(value)

  // The fewest digits that read back, laid out as JavaScript's String(val)
  // lays them out. Double.toString has a layout of its own, and writes the
  // smallest double as 4.9E-324.
  private def jsnum(value: Double): String =
    val mag = math.abs(value)
    val exact = java.math.BigDecimal(mag)

    def search(places: Int): java.math.BigDecimal =
      val near = exact.round(java.math.MathContext(places, java.math.RoundingMode.HALF_EVEN))
      // The doubles below a power of two lie closer than those above it, so
      // the text one step the other way may read back where the nearest does not.
      val other = if near.compareTo(exact) < 0 then near.add(near.ulp) else near.subtract(near.ulp)
      if mag == near.doubleValue || 17 <= places then near
      else if mag == other.doubleValue then other
      else search(places + 1)

    val near = search(1).stripTrailingZeros
    val digits = near.unscaledValue.toString
    val count = digits.length
    val point = count - near.scale
    val sign = if value < 0 then "-" else ""

    if count <= point && point <= 21 then sign + digits + "0" * (point - count)
    else if 0 < point && point <= 21 then sign + digits.take(point) + "." + digits.drop(point)
    else if -6 < point && point <= 0 then sign + "0." + "0" * -point + digits
    else
      val head = digits.take(1) + (if 1 < count then "." + digits.drop(1) else "")
      sign + head + (if point < 1 then "e-" else "e+") + math.abs(point - 1)

  /** Render a string as a JSON string literal. */
  def quote(value: String): String =
    val out = StringBuilder("\"")

    for ch <- value do
      ch match
        case '"'  => out.append("\\\"")
        case '\\' => out.append("\\\\")
        case '\n' => out.append("\\n")
        case '\r' => out.append("\\r")
        case '\t' => out.append("\\t")
        case _ =>
          if ch < 0x20 then out.append("\\u%04x".format(ch.toInt))
          else out.append(ch)

    out.append('"').toString

  /** Compact JSON text with map keys sorted, identical in every port. */
  def jsonstr(value: Json): String = value match
    case Json.Absent         => "undefined"
    case Json.Null           => "null"
    case Json.Bool(flag)     => if flag then "true" else "false"
    case Json.Num(entry)     => numstr(entry)
    case Json.Str(text)      => quote(text)
    case Json.JList(entries) => "[" + entries.map(jsonstr).mkString(",") + "]"
    case Json.JMap(entries) =>
      "{" + entries.keys.toList.sorted.map(key => quote(key) + ":" + jsonstr(entries(key)))
        .mkString(",") + "}"

  /** Strings verbatim, everything else as compact JSON. */
  def stringify(value: Json): String = value match
    case Json.Str(text) => text
    case other          => jsonstr(other)

  /** Render a path as a dotted string. */
  def pathify(path: List[String]): String = path.mkString(".")
