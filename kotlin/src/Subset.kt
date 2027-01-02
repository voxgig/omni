// The pattern subset: the gate that says which sources a /pattern/ want may
// hold, and the translator that writes one for java.util.regex. The gate is
// that of the canonical (typescript/src/Pattern.ts), sentence for sentence.
// A source and a text are read by UTF-16 unit, as a RegExp with no flag does.

package voxgig.omni

import java.util.regex.Pattern
import java.util.regex.PatternSyntaxException

internal object Subset {
    private const val MAXCOUNT = 1000
    private const val MAXDEPTH = 50

    private val DIGIT = listOf(0x30..0x39)
    private val WORD = listOf(0x30..0x39, 0x41..0x5a, 0x5f..0x5f, 0x61..0x7a)
    private val SPACE = listOf(
        0x09..0x0d, 0x20..0x20, 0xa0..0xa0, 0x1680..0x1680, 0x2000..0x200a,
        0x2028..0x2029, 0x202f..0x202f, 0x205f..0x205f, 0x3000..0x3000, 0xfeff..0xfeff,
    )
    private val LINEEND = listOf(0x0a..0x0a, 0x0d..0x0d, 0x2028..0x2029)

    private const val CONTROL = "tnvfr"
    private val CONTROLUNITS = listOf(0x09, 0x0a, 0x0b, 0x0c, 0x0d)
    private const val SETS = "dDwWsS"
    private const val SYNTAX = "^\$\\.*+?()[]{}|/"

    private const val NOCOUNT = "a { that opens no count (write \\{)"

    // A half is handed to the host as one character of plane 15, this far up.
    private const val HALF = 0xf0000 - 0xd800

    private const val WORDSET = "[0-9A-Za-z_]"
    private const val BOUNDARY = "(?:(?<=$WORDSET)(?!$WORDSET)|(?<!$WORDSET)(?=$WORDSET))"
    private const val NOBOUNDARY = "(?:(?<=$WORDSET)(?=$WORDSET)|(?<!$WORDSET)(?!$WORDSET))"

    /** A node of the tree a source is read into. */
    sealed class Node

    class CharNode(val unit: Int) : Node()

    class ClassNode(val ranges: List<IntRange>, val negated: Boolean) : Node()

    object StartNode : Node()

    object EndNode : Node()

    class BoundaryNode(val negated: Boolean) : Node()

    class GroupNode(val inner: Node) : Node()

    class SeqNode(val nodes: List<Node>) : Node()

    class AltNode(val nodes: List<Node>) : Node()

    // A count with no upper bound has a null max.
    class RepeatNode(val inner: Node, val min: Int, val max: Int?) : Node()

    // Why a source is outside the subset, and at which unit.
    private class Refusal(val what: String, val at: Int) : RuntimeException(what, null, false, false)

    /** Null when the source is in the subset, otherwise one sentence that says why not. */
    fun checkpattern(source: String): String? =
        try {
            parse(source)
            null
        } catch (refusal: Refusal) {
            sentence(refusal, source)
        }

    /**
     * Whether the source's pattern is found anywhere in the text, a Boolean,
     * or one sentence where the gate or the engine refuses it.
     */
    fun find(source: String, text: String): Any {
        val root = try {
            parse(source)
        } catch (refusal: Refusal) {
            return sentence(refusal, source)
        }
        val written = emit(root)
        val mapped = maptext(text)
        return try {
            Pattern.compile(written).matcher(mapped).find()
        } catch (err: PatternSyntaxException) {
            enginerefuses(source)
        } catch (err: StackOverflowError) {
            enginerefuses(source)
        }
    }

    private fun enginerefuses(source: String): String = "pattern the engine refuses: /$source/"

    private fun sentence(refusal: Refusal, source: String): String =
        "pattern outside the subset: ${refusal.what} at ${refusal.at}: /$source/"

    private fun ishigh(unit: Int): Boolean = unit in 0xd800..0xdbff

    private fun islow(unit: Int): Boolean = unit in 0xdc00..0xdfff

    private fun ishalf(unit: Int): Boolean = unit in 0xd800..0xdfff

    private fun isnegated(name: Char): Boolean = 'D' == name || 'W' == name || 'S' == name

    private fun complement(ranges: List<IntRange>): List<IntRange> {
        val out = mutableListOf<IntRange>()
        var from = 0
        for (range in ranges) {
            if (from < range.first) {
                out.add(from..(range.first - 1))
            }
            from = range.last + 1
        }
        if (from <= 0xffff) {
            out.add(from..0xffff)
        }
        return out
    }

    // The value of `count` hex digits at `start`, or null.
    private fun hexval(src: String, start: Int, count: Int): Int? {
        if (src.length < start + count) {
            return null
        }
        var value = 0
        for (step in 0 until count) {
            val digit = when (val unit = src[start + step]) {
                in '0'..'9' -> unit - '0'
                in 'A'..'F' -> unit - 'A' + 10
                in 'a'..'f' -> unit - 'a' + 10
                else -> return null
            }
            value = value * 16 + digit
        }
        return value
    }

    /** The tree of a source in the subset. */
    fun parse(source: String): Node {
        var index = 0
        while (index < source.length) {
            val unit = source[index].code
            if (ishigh(unit) && index + 1 < source.length && islow(source[index + 1].code)) {
                index++
            } else if (ishalf(unit)) {
                throw Refusal("half of a character past the BMP", index)
            }
            index++
        }
        if (source.isEmpty()) {
            throw Refusal("an empty pattern", 0)
        }

        val reader = Reader(source)
        val root = reader.readalt()
        if (reader.pos < source.length) {
            throw Refusal("a ) that closes nothing", reader.pos)
        }
        // Reported last, so that any other refusal of the source comes first.
        weigh(root, MAXCOUNT)
        return root
    }

    // Counts multiply through nesting, and the product has a ceiling of its own.
    private fun weigh(node: Node, room: Int) {
        when (node) {
            is RepeatNode -> {
                val most = node.max ?: node.min
                if (room < most) {
                    throw Refusal("counts that multiply past $MAXCOUNT", 0)
                }
                weigh(node.inner, if (0 < most) room / most else room)
            }
            is GroupNode -> weigh(node.inner, room)
            is SeqNode -> node.nodes.forEach { weigh(it, room) }
            is AltNode -> node.nodes.forEach { weigh(it, room) }
            else -> Unit
        }
    }

    // One member of a class: its unit, or the ranges of the set it names.
    private class Member(val unit: Int, val set: List<IntRange>?)

    private class Reader(private val src: String) {
        var pos = 0
        private var depth = 0

        // Where a count is read to, before pos moves past the whole of it.
        private var scan = 0

        private fun at(ch: Char, offset: Int = 0): Boolean =
            pos + offset < src.length && ch == src[pos + offset]

        // The character at `index` as a sentence names it: both halves of one past the BMP.
        private fun named(index: Int): String =
            src.substring(index, if (ishigh(src[index].code)) index + 2 else index + 1)

        // The unit an escape stands for, or null for a set or a boundary, left unread.
        private fun escaped(inclass: Boolean): Int? {
            val start = pos - 1
            if (src.length <= pos) {
                throw Refusal("a backslash at the end", start)
            }
            val ch = src[pos]

            val control = CONTROL.indexOf(ch)
            if (0 <= control) {
                pos++
                return CONTROLUNITS[control]
            }
            if ('x' == ch || 'u' == ch) {
                val count = if ('x' == ch) 2 else 4
                val value = hexval(src, pos + 1, count)
                    ?: throw Refusal(
                        if ('x' == ch) "\\x without two hex digits" else "\\u without four hex digits",
                        start,
                    )
                if (ishalf(value)) {
                    throw Refusal("half of a character past the BMP", start)
                }
                pos += 1 + count
                return value
            }
            if (ch in SYNTAX || (inclass && '-' == ch)) {
                pos++
                return ch.code
            }
            if (ch in SETS || (!inclass && ('b' == ch || 'B' == ch))) {
                return null
            }
            if (inclass && 'b' == ch) {
                pos++
                return 0x08
            }
            throw Refusal("the escape \\" + named(pos), start)
        }

        // The ranges a set escape names, which stands at pos.
        private fun readset(inclass: Boolean): List<IntRange> {
            val name = src[pos]
            pos++
            val ranges = when (name) {
                'd', 'D' -> DIGIT
                'w', 'W' -> WORD
                else -> SPACE
            }
            return if (inclass && isnegated(name)) complement(ranges) else ranges
        }

        private fun member(open: Int): Member {
            val start = pos
            if (src.length <= pos) {
                throw Refusal("a class that does not end", open)
            }
            val unit = src[pos]
            if ('[' == unit) {
                throw Refusal("a [ in a class (write \\[)", start)
            }
            if (ishigh(unit.code)) {
                throw Refusal("a character past the BMP in a class", start)
            }
            pos++
            if ('\\' != unit) {
                return Member(unit.code, null)
            }
            val got = escaped(true)
            return if (null != got) Member(got, null) else Member(0, readset(true))
        }

        private fun readclass(): Node {
            val open = pos
            pos++
            val negated = at('^')
            if (negated) {
                pos++
            }
            if (at(']')) {
                throw Refusal("a class with no member, or with ] as its first", open)
            }

            val ranges = mutableListOf<IntRange>()
            var first = true
            while (!at(']')) {
                if (src.length <= pos) {
                    throw Refusal("a class that does not end", open)
                }
                if (at('-')) {
                    if (!first && !at(']', 1)) {
                        throw Refusal(
                            "a hyphen in a class that is neither first, last nor between two characters",
                            pos,
                        )
                    }
                    pos++
                    ranges.add(0x2d..0x2d)
                    first = false
                    continue
                }
                first = false

                val start = pos
                val from = member(open)
                if (!at('-') || at(']', 1)) {
                    ranges.addAll(from.set ?: listOf(from.unit..from.unit))
                    continue
                }
                if (null != from.set) {
                    throw Refusal("a range from a class escape", start)
                }
                pos++
                if (src.length <= pos) {
                    throw Refusal("a class that does not end", open)
                }
                if (at('-')) {
                    throw Refusal("a range to an unescaped hyphen", pos)
                }
                val tostart = pos
                val to = member(open)
                if (null != to.set) {
                    throw Refusal("a range to a class escape", tostart)
                }
                if (to.unit < from.unit) {
                    throw Refusal("a range out of order", start)
                }
                ranges.add(from.unit..to.unit)
                // What follows a range starts a new member: a hyphen there would be a third end.
                if (at('-') && !at(']', 1)) {
                    throw Refusal("a hyphen after a range", pos)
                }
            }
            pos++
            return ClassNode(ranges, negated)
        }

        // The digits at `scan` as a number, or null when there is none.
        private fun number(start: Int): Int? {
            var value = 0
            var digits = 0
            while (scan < src.length && src[scan] in '0'..'9') {
                if (4 < ++digits) {
                    throw Refusal("a count past $MAXCOUNT", start)
                }
                value = value * 10 + (src[scan] - '0')
                scan++
            }
            return if (0 == digits) null else value
        }

        private fun scanned(ch: Char): Boolean = scan < src.length && ch == src[scan]

        // A count is {m}, {m,} or {m,n}, digits only: its least and its most.
        private fun readcount(): Pair<Int, Int?> {
            val start = pos
            scan = pos + 1

            val min = number(start) ?: throw Refusal(NOCOUNT, start)
            var max: Int? = min
            if (scanned(',')) {
                scan++
                max = if (scanned('}')) null else number(start) ?: throw Refusal(NOCOUNT, start)
            }
            if (!scanned('}')) {
                throw Refusal(NOCOUNT, start)
            }
            if (null != max && max < min) {
                throw Refusal("a count out of order", start)
            }
            if (MAXCOUNT < min || (null != max && MAXCOUNT < max)) {
                throw Refusal("a count past $MAXCOUNT", start)
            }
            pos = scan + 1
            return Pair(min, max)
        }

        private fun readatom(): Node {
            val start = pos
            if (at('(')) {
                pos++
                if (at('?')) {
                    if (!at(':', 1)) {
                        throw Refusal("a group that opens with (? and is not (?:", start)
                    }
                    pos += 2
                }
                if (MAXDEPTH < ++depth) {
                    throw Refusal("groups nested past $MAXDEPTH", start)
                }
                val inner = readalt()
                depth--
                if (!at(')')) {
                    throw Refusal("a group that does not close", start)
                }
                pos++
                return GroupNode(inner)
            }
            if (at('[')) {
                return readclass()
            }
            if (at('.')) {
                pos++
                return ClassNode(LINEEND, true)
            }
            if (at('^')) {
                pos++
                return StartNode
            }
            if (at('$')) {
                pos++
                return EndNode
            }
            if (at('\\')) {
                pos++
                val unit = escaped(false)
                if (null != unit) {
                    return CharNode(unit)
                }
                val name = src[pos]
                if ('b' == name || 'B' == name) {
                    pos++
                    return BoundaryNode('B' == name)
                }
                return ClassNode(readset(false), isnegated(name))
            }
            if (at('*') || at('+') || at('?')) {
                throw Refusal("a quantifier with nothing to repeat", start)
            }
            if (at('{')) {
                throw Refusal("a { with nothing to repeat (write \\{)", start)
            }
            if (at('}') || at(']')) {
                throw Refusal("a ${src[start]} that closes nothing (write it with a backslash)", start)
            }
            pos++
            if (ishigh(src[start].code)) {
                // Both of its units, in order. A quantifier here would repeat the second alone.
                pos++
                if (at('*') || at('+') || at('?') || at('{')) {
                    throw Refusal("a quantifier on a character past the BMP (group it)", pos)
                }
                return SeqNode(listOf(CharNode(src[start].code), CharNode(src[start + 1].code)))
            }
            return CharNode(src[start].code)
        }

        private fun readterm(): Node {
            val atom = readatom()
            val start = pos
            val bounds: Pair<Int, Int?> = when {
                at('*') -> { pos++; Pair(0, null) }
                at('+') -> { pos++; Pair(1, null) }
                at('?') -> { pos++; Pair(0, 1) }
                at('{') -> readcount()
                else -> return atom
            }
            if (atom is StartNode || atom is EndNode || atom is BoundaryNode) {
                throw Refusal("a quantifier on an assertion", start)
            }
            if (at('?')) {
                throw Refusal("a lazy quantifier (the greedy one matches the same texts)", pos)
            }
            if (at('*') || at('+') || at('{')) {
                throw Refusal("a quantifier on a quantifier", pos)
            }
            return RepeatNode(atom, bounds.first, bounds.second)
        }

        private fun readseq(): Node {
            val nodes = mutableListOf<Node>()
            while (pos < src.length && !at('|') && !at(')')) {
                nodes.add(readterm())
            }
            return SeqNode(nodes)
        }

        fun readalt(): Node {
            val first = readseq()
            if (!at('|')) {
                return first
            }
            val branches = mutableListOf(first)
            while (at('|')) {
                pos++
                branches.add(readseq())
            }
            return AltNode(branches)
        }
    }

    /** The tree as a pattern for java.util.regex, which reads no escape the author wrote. */
    fun emit(root: Node): String {
        val out = StringBuilder("(?:")
        write(root, out)
        return out.append(')').toString()
    }

    private fun one(value: Int, out: StringBuilder) {
        val digit = value in 0x30..0x39
        val letter = value in 0x41..0x5a || value in 0x61..0x7a
        if (digit || letter) {
            out.append(value.toChar())
            return
        }
        out.append("\\x{").append(value.toString(16).uppercase()).append('}')
    }

    private fun span(lo: Int, hi: Int, out: StringBuilder) {
        one(lo, out)
        if (lo != hi) {
            out.append('-')
            one(hi, out)
        }
    }

    private fun write(node: Node, out: StringBuilder) {
        when (node) {
            is CharNode -> one(if (ishalf(node.unit)) node.unit + HALF else node.unit, out)
            is ClassNode -> {
                out.append(if (node.negated) "[^" else "[")
                // A range is cut at the halves, and its part among them moved as the text's are.
                for (range in node.ranges) {
                    val lo = range.first
                    val hi = range.last
                    if (lo <= 0xd7ff) {
                        span(lo, minOf(hi, 0xd7ff), out)
                    }
                    if (0xd800 <= hi && lo <= 0xdfff) {
                        span(maxOf(lo, 0xd800) + HALF, minOf(hi, 0xdfff) + HALF, out)
                    }
                    if (0xe000 <= hi) {
                        span(maxOf(lo, 0xe000), hi, out)
                    }
                }
                out.append(']')
            }
            is StartNode -> out.append("\\A")
            is EndNode -> out.append("\\z")
            is BoundaryNode -> out.append(if (node.negated) NOBOUNDARY else BOUNDARY)
            is GroupNode -> {
                out.append("(?:")
                write(node.inner, out)
                out.append(')')
            }
            is SeqNode -> node.nodes.forEach { write(it, out) }
            is AltNode -> node.nodes.forEachIndexed { index, branch ->
                if (0 < index) {
                    out.append('|')
                }
                write(branch, out)
            }
            is RepeatNode -> {
                val inner = node.inner
                val whole = inner is CharNode || inner is ClassNode || inner is GroupNode
                out.append(if (whole) "" else "(?:")
                write(inner, out)
                out.append(if (whole) "" else ")")
                val min = node.min
                val max = node.max
                out.append(
                    when {
                        0 == min && null == max -> "*"
                        1 == min && null == max -> "+"
                        0 == min && 1 == max -> "?"
                        min == max -> "{$min}"
                        null == max -> "{$min,}"
                        else -> "{$min,$max}"
                    },
                )
            }
        }
    }

    /** The text the host is handed: each half is one character, as the pattern names it. */
    fun maptext(text: String): String {
        val out = StringBuilder(text.length)
        for (unit in text) {
            if (ishalf(unit.code)) {
                out.appendCodePoint(unit.code + HALF)
            } else {
                out.append(unit)
            }
        }
        return out.toString()
    }
}
