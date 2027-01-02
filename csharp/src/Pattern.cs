// The pattern subset (C# port): the gate of typescript/src/Pattern.ts, and
// the pattern it writes for Regex. DOCS.md gives the grammar; a source is
// read by code unit, as a RegExp with no flag reads it.

using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace Voxgig.Omni
{
    internal static class Pattern
    {
        private const int MaxCount = 1000;
        private const int MaxDepth = 50;

        // The max of a repeat that has none.
        private const int Unbounded = -1;

        private const string Control = "tnvfr";
        private const string ControlUnits = "\t\n\v\f\r";
        private const string Sets = "dDwWsS";
        private const string Syntax = @"^$\.*+?()[]{}|/";

        private const string NoCount = @"a { that opens no count (write \{)";
        private const string Half = "half of a character past the BMP";

        private static readonly string PastCount = "a count past " + Text(MaxCount);

        private static readonly (int Lo, int Hi)[] DigitSet = { (0x30, 0x39) };

        private static readonly (int Lo, int Hi)[] WordSet =
        {
            (0x30, 0x39), (0x41, 0x5a), (0x5f, 0x5f), (0x61, 0x7a),
        };

        private static readonly (int Lo, int Hi)[] SpaceSet =
        {
            (0x09, 0x0d), (0x20, 0x20), (0xa0, 0xa0), (0x1680, 0x1680), (0x2000, 0x200a),
            (0x2028, 0x2029), (0x202f, 0x202f), (0x205f, 0x205f), (0x3000, 0x3000), (0xfeff, 0xfeff),
        };

        private static readonly (int Lo, int Hi)[] LineEnds = { (0x0a, 0x0a), (0x0d, 0x0d), (0x2028, 0x2029) };

        private const string WordClass = "[0-9A-Za-z_]";

        // Regex takes \b and \w from Unicode, so a boundary is spelled out.
        private const string BoundaryHere =
            "(?:(?<=" + WordClass + ")(?!" + WordClass + ")|(?<!" + WordClass + ")(?=" + WordClass + "))";

        private const string BoundaryNotHere =
            "(?:(?<=" + WordClass + ")(?=" + WordClass + ")|(?<!" + WordClass + ")(?!" + WordClass + "))";

        private enum Kind
        {
            Char, Class, Start, End, Boundary, Group, Seq, Alt, Repeat,
        }

        // Inner is for a group and a repeat, Kids for a sequence and an alternation.
        private sealed class Node
        {
            public Kind Kind;
            public int Unit;
            public IList<(int Lo, int Hi)> Ranges;
            public bool Negated;
            public Node Inner;
            public List<Node> Kids;
            public int Min;
            public int Max;
        }

        private sealed class Refusal : Exception
        {
            public string What { get; }
            public int At { get; }

            public Refusal(string what, int at) : base(what)
            {
                What = what;
                At = at;
            }
        }

        /// <summary>The sentence that refuses a source, or null for one inside the subset.</summary>
        internal static string Check(string source)
        {
            return Read(source, out _);
        }

        /// <summary>Whether a source's pattern is found in a text, with one sentence where the gate or the engine refuses it.</summary>
        internal static bool Find(string source, string text, out string refused)
        {
            refused = Read(source, out Node root);
            if (null != refused)
            {
                return false;
            }
            string written = Emit(root);
            try
            {
                return new Regex(written, RegexOptions.CultureInvariant).IsMatch(text);
            }
            catch (Exception err) when (err is RegexMatchTimeoutException or ArgumentException)
            {
                refused = "pattern the engine refuses: /" + source + "/";
                return false;
            }
        }

        private static string Read(string source, out Node root)
        {
            try
            {
                root = new Reader(source).Parse();
                return null;
            }
            catch (Refusal refusal)
            {
                root = null;
                return "pattern outside the subset: " + refusal.What + " at " + Text(refusal.At) +
                    ": /" + source + "/";
            }
        }

        private static string Text(int number) => number.ToString(CultureInfo.InvariantCulture);

        private static (int Lo, int Hi)[] SetOf(char name) => char.ToLowerInvariant(name) switch
        {
            'd' => DigitSet,
            'w' => WordSet,
            _ => SpaceSet,
        };

        private static List<(int Lo, int Hi)> Complement((int Lo, int Hi)[] ranges)
        {
            var out_ = new List<(int Lo, int Hi)>();
            int from = 0;
            foreach (var (lo, hi) in ranges)
            {
                if (from < lo)
                {
                    out_.Add((from, lo - 1));
                }
                from = hi + 1;
            }
            if (from <= 0xffff)
            {
                out_.Add((from, 0xffff));
            }
            return out_;
        }

        private sealed class Reader
        {
            private readonly string src;
            private int pos;
            private int depth;

            public Reader(string source)
            {
                src = source;
            }

            private bool Is(char ch, int offset = 0) => pos + offset < src.Length && ch == src[pos + offset];

            private bool IsQuantifier() => Is('*') || Is('+') || Is('?');

            // The character at a position as a sentence names it: both halves of one past the BMP.
            private string Named(int at) => src.Substring(at, char.IsHighSurrogate(src[at]) ? 2 : 1);

            // The value of `count` hex digits at `at`, or -1.
            private int HexVal(int at, int count)
            {
                int val = 0;
                for (int step = 0; step < count; step++)
                {
                    int unit = at + step < src.Length ? src[at + step] : -1;
                    int digit = '0' <= unit && unit <= '9' ? unit - '0'
                        : 'A' <= unit && unit <= 'F' ? unit - 'A' + 10
                        : 'a' <= unit && unit <= 'f' ? unit - 'a' + 10
                        : -1;
                    if (digit < 0)
                    {
                        return -1;
                    }
                    val = val * 16 + digit;
                }
                return val;
            }

            // The unit an escape stands for, or -1 for a set or a boundary, left unread.
            private int Escaped(bool inclass)
            {
                int at = pos - 1;
                if (src.Length <= pos)
                {
                    throw new Refusal("a backslash at the end", at);
                }
                char ch = src[pos];

                int control = Control.IndexOf(ch);
                if (0 <= control)
                {
                    pos++;
                    return ControlUnits[control];
                }
                if ('x' == ch || 'u' == ch)
                {
                    int count = 'x' == ch ? 2 : 4;
                    int val = HexVal(pos + 1, count);
                    if (val < 0)
                    {
                        throw new Refusal('x' == ch ? @"\x without two hex digits" : @"\u without four hex digits", at);
                    }
                    if (char.IsSurrogate((char)val))
                    {
                        throw new Refusal(Half, at);
                    }
                    pos += 1 + count;
                    return val;
                }
                if (0 <= Syntax.IndexOf(ch) || (inclass && '-' == ch))
                {
                    pos++;
                    return ch;
                }
                if (0 <= Sets.IndexOf(ch) || (!inclass && ('b' == ch || 'B' == ch)))
                {
                    return -1;
                }
                if (inclass && 'b' == ch)
                {
                    pos++;
                    return 0x08;
                }
                throw new Refusal(@"the escape \" + Named(pos), at);
            }

            // One member of a class: its unit, or -1 and the ranges of a set.
            private int Member(int open, out IList<(int Lo, int Hi)> set)
            {
                set = null;
                int at = pos;
                if (src.Length <= pos)
                {
                    throw new Refusal("a class that does not end", open);
                }
                char ch = src[pos];
                if ('[' == ch)
                {
                    throw new Refusal(@"a [ in a class (write \[)", at);
                }
                if (char.IsHighSurrogate(ch))
                {
                    throw new Refusal("a character past the BMP in a class", at);
                }
                pos++;
                if ('\\' != ch)
                {
                    return ch;
                }

                int unit = Escaped(true);
                if (0 <= unit)
                {
                    return unit;
                }
                char name = src[pos++];
                set = char.IsUpper(name) ? Complement(SetOf(name)) : SetOf(name);
                return -1;
            }

            private Node ParseClass()
            {
                int open = pos++;
                bool negated = Is('^');
                if (negated)
                {
                    pos++;
                }
                if (Is(']'))
                {
                    throw new Refusal("a class with no member, or with ] as its first", open);
                }

                var ranges = new List<(int Lo, int Hi)>();
                bool first = true;
                while (!Is(']'))
                {
                    if (src.Length <= pos)
                    {
                        throw new Refusal("a class that does not end", open);
                    }
                    if (Is('-'))
                    {
                        // A hyphen stands for itself only as the first member or the last.
                        if (!first && !Is(']', 1))
                        {
                            throw new Refusal(
                                "a hyphen in a class that is neither first, last nor between two characters", pos);
                        }
                        pos++;
                        ranges.Add(('-', '-'));
                        first = false;
                        continue;
                    }
                    first = false;

                    int at = pos;
                    int from = Member(open, out var fromset);
                    if (!Is('-') || Is(']', 1))
                    {
                        if (null == fromset)
                        {
                            ranges.Add((from, from));
                        }
                        else
                        {
                            ranges.AddRange(fromset);
                        }
                        continue;
                    }
                    if (null != fromset)
                    {
                        throw new Refusal("a range from a class escape", at);
                    }
                    pos++;
                    if (src.Length <= pos)
                    {
                        throw new Refusal("a class that does not end", open);
                    }
                    if (Is('-'))
                    {
                        throw new Refusal("a range to an unescaped hyphen", pos);
                    }
                    int toat = pos;
                    int to = Member(open, out var toset);
                    if (null != toset)
                    {
                        throw new Refusal("a range to a class escape", toat);
                    }
                    if (to < from)
                    {
                        throw new Refusal("a range out of order", at);
                    }
                    ranges.Add((from, to));
                    // The character after a range starts a new member.
                    if (Is('-') && !Is(']', 1))
                    {
                        throw new Refusal("a hyphen after a range", pos);
                    }
                }
                pos++;
                return new Node { Kind = Kind.Class, Ranges = ranges, Negated = negated };
            }

            // One number of a count, read digit by digit: it is refused past
            // the digits a count may have before anything is added up.
            private int Number(ref int scan, int at)
            {
                int val = 0;
                int digits = 0;
                while (scan < src.Length && '0' <= src[scan] && src[scan] <= '9')
                {
                    if (4 < ++digits)
                    {
                        throw new Refusal(PastCount, at);
                    }
                    val = val * 10 + (src[scan] - '0');
                    scan++;
                }
                if (0 == digits)
                {
                    throw new Refusal(NoCount, at);
                }
                return val;
            }

            // The count at pos: {m}, {m,} or {m,n}.
            private (int Min, int Max) ParseCount()
            {
                int at = pos;
                int scan = pos + 1;
                int min = Number(ref scan, at);
                int max = min;
                if (scan < src.Length && ',' == src[scan])
                {
                    scan++;
                    max = scan < src.Length && '}' == src[scan] ? Unbounded : Number(ref scan, at);
                }
                if (src.Length <= scan || '}' != src[scan])
                {
                    throw new Refusal(NoCount, at);
                }
                if (Unbounded != max && max < min)
                {
                    throw new Refusal("a count out of order", at);
                }
                if (MaxCount < min || MaxCount < max)
                {
                    throw new Refusal(PastCount, at);
                }
                pos = scan + 1;
                return (min, max);
            }

            private Node ParseAtom()
            {
                int at = pos;
                if (Is('('))
                {
                    pos++;
                    if (Is('?'))
                    {
                        if (!Is(':', 1))
                        {
                            throw new Refusal("a group that opens with (? and is not (?:", at);
                        }
                        pos += 2;
                    }
                    if (MaxDepth < ++depth)
                    {
                        throw new Refusal("groups nested past " + Text(MaxDepth), at);
                    }
                    Node inner = ParseAlt();
                    depth--;
                    if (!Is(')'))
                    {
                        throw new Refusal("a group that does not close", at);
                    }
                    pos++;
                    return new Node { Kind = Kind.Group, Inner = inner };
                }
                if (Is('['))
                {
                    return ParseClass();
                }
                if (Is('.'))
                {
                    pos++;
                    return new Node { Kind = Kind.Class, Ranges = LineEnds, Negated = true };
                }
                if (Is('^'))
                {
                    pos++;
                    return new Node { Kind = Kind.Start };
                }
                if (Is('$'))
                {
                    pos++;
                    return new Node { Kind = Kind.End };
                }
                if (Is('\\'))
                {
                    pos++;
                    int unit = Escaped(false);
                    if (0 <= unit)
                    {
                        return new Node { Kind = Kind.Char, Unit = unit };
                    }
                    char name = src[pos++];
                    if ('b' == name || 'B' == name)
                    {
                        return new Node { Kind = Kind.Boundary, Negated = 'B' == name };
                    }
                    return new Node { Kind = Kind.Class, Ranges = SetOf(name), Negated = char.IsUpper(name) };
                }
                if (IsQuantifier())
                {
                    throw new Refusal("a quantifier with nothing to repeat", at);
                }
                if (Is('{'))
                {
                    throw new Refusal(@"a { with nothing to repeat (write \{)", at);
                }
                if (Is('}') || Is(']'))
                {
                    throw new Refusal("a " + src[at] + " that closes nothing (write it with a backslash)", at);
                }

                var first = new Node { Kind = Kind.Char, Unit = src[at] };
                pos++;
                if (!char.IsHighSurrogate(src[at]))
                {
                    return first;
                }
                // A quantifier here would repeat the second half alone.
                var second = new Node { Kind = Kind.Char, Unit = src[pos++] };
                if (IsQuantifier() || Is('{'))
                {
                    throw new Refusal("a quantifier on a character past the BMP (group it)", pos);
                }
                return new Node { Kind = Kind.Seq, Kids = new List<Node> { first, second } };
            }

            private Node ParseTerm()
            {
                Node atom = ParseAtom();

                int at = pos;
                (int Min, int Max) bounds;
                if (Is('*'))
                {
                    pos++;
                    bounds = (0, Unbounded);
                }
                else if (Is('+'))
                {
                    pos++;
                    bounds = (1, Unbounded);
                }
                else if (Is('?'))
                {
                    pos++;
                    bounds = (0, 1);
                }
                else if (Is('{'))
                {
                    bounds = ParseCount();
                }
                else
                {
                    return atom;
                }

                if (Kind.Start == atom.Kind || Kind.End == atom.Kind || Kind.Boundary == atom.Kind)
                {
                    throw new Refusal("a quantifier on an assertion", at);
                }
                if (Is('?'))
                {
                    throw new Refusal("a lazy quantifier (the greedy one matches the same texts)", pos);
                }
                if (Is('*') || Is('+') || Is('{'))
                {
                    throw new Refusal("a quantifier on a quantifier", pos);
                }
                return new Node { Kind = Kind.Repeat, Inner = atom, Min = bounds.Min, Max = bounds.Max };
            }

            private Node ParseSeq()
            {
                var kids = new List<Node>();
                while (pos < src.Length && !Is('|') && !Is(')'))
                {
                    kids.Add(ParseTerm());
                }
                return new Node { Kind = Kind.Seq, Kids = kids };
            }

            private Node ParseAlt()
            {
                Node first = ParseSeq();
                if (!Is('|'))
                {
                    return first;
                }
                var branches = new List<Node> { first };
                while (Is('|'))
                {
                    pos++;
                    branches.Add(ParseSeq());
                }
                return new Node { Kind = Kind.Alt, Kids = branches };
            }

            public Node Parse()
            {
                for (int at = 0; at < src.Length; at++)
                {
                    if (char.IsHighSurrogate(src[at]) && at + 1 < src.Length && char.IsLowSurrogate(src[at + 1]))
                    {
                        at++;
                    }
                    else if (char.IsSurrogate(src[at]))
                    {
                        throw new Refusal(Half, at);
                    }
                }
                if (0 == src.Length)
                {
                    throw new Refusal("an empty pattern", 0);
                }
                Node root = ParseAlt();
                if (pos < src.Length)
                {
                    throw new Refusal("a ) that closes nothing", pos);
                }
                // Weighed last, so that any other refusal of the source comes first.
                if (Heavy(root, MaxCount))
                {
                    throw new Refusal("counts that multiply past " + Text(MaxCount), 0);
                }
                return root;
            }
        }

        // Nested counts whose product passes the room: a zero count weighs
        // as one, and a count with no max as its min.
        private static bool Heavy(Node node, int room)
        {
            switch (node.Kind)
            {
                case Kind.Repeat:
                    int most = Unbounded == node.Max ? node.Min : node.Max;
                    if (room < most)
                    {
                        return true;
                    }
                    return Heavy(node.Inner, 0 < most ? room / most : room);
                case Kind.Group:
                    return Heavy(node.Inner, room);
                case Kind.Seq:
                case Kind.Alt:
                    foreach (Node kid in node.Kids)
                    {
                        if (Heavy(kid, room))
                        {
                            return true;
                        }
                    }
                    return false;
                default:
                    return false;
            }
        }

        // A tree written as a new pattern for Regex: each character by its
        // number and each set as its ranges, so that Regex's own reading of
        // an escape, a class or a brace never reaches the answer.
        private static string Emit(Node root)
        {
            var out_ = new StringBuilder("(?:");
            Write(out_, root);
            return out_.Append(')').ToString();
        }

        private static bool IsAlnum(int unit) =>
            ('0' <= unit && unit <= '9') || ('A' <= unit && unit <= 'Z') || ('a' <= unit && unit <= 'z');

        private static void WriteUnit(StringBuilder out_, int unit)
        {
            if (IsAlnum(unit))
            {
                out_.Append((char)unit);
            }
            else
            {
                out_.Append(@"\u").Append(unit.ToString("X4", CultureInfo.InvariantCulture));
            }
        }

        private static void Write(StringBuilder out_, Node node)
        {
            switch (node.Kind)
            {
                case Kind.Char:
                    WriteUnit(out_, node.Unit);
                    break;
                case Kind.Class:
                    out_.Append(node.Negated ? "[^" : "[");
                    foreach (var (lo, hi) in node.Ranges)
                    {
                        WriteUnit(out_, lo);
                        if (lo < hi)
                        {
                            out_.Append('-');
                            WriteUnit(out_, hi);
                        }
                    }
                    out_.Append(']');
                    break;
                case Kind.Start:
                    out_.Append(@"\A");
                    break;
                case Kind.End:
                    out_.Append(@"\z");
                    break;
                case Kind.Boundary:
                    out_.Append(node.Negated ? BoundaryNotHere : BoundaryHere);
                    break;
                case Kind.Group:
                    out_.Append("(?:");
                    Write(out_, node.Inner);
                    out_.Append(')');
                    break;
                case Kind.Seq:
                    foreach (Node kid in node.Kids)
                    {
                        Write(out_, kid);
                    }
                    break;
                case Kind.Alt:
                    for (int at = 0; at < node.Kids.Count; at++)
                    {
                        if (0 < at)
                        {
                            out_.Append('|');
                        }
                        Write(out_, node.Kids[at]);
                    }
                    break;
                case Kind.Repeat:
                    Kind inner = node.Inner.Kind;
                    bool bare = Kind.Char == inner || Kind.Class == inner || Kind.Group == inner;
                    out_.Append(bare ? "" : "(?:");
                    Write(out_, node.Inner);
                    out_.Append(bare ? "" : ")");
                    WriteCount(out_, node.Min, node.Max);
                    break;
            }
        }

        private static void WriteCount(StringBuilder out_, int min, int max)
        {
            if (0 == min && Unbounded == max)
            {
                out_.Append('*');
            }
            else if (1 == min && Unbounded == max)
            {
                out_.Append('+');
            }
            else if (0 == min && 1 == max)
            {
                out_.Append('?');
            }
            else
            {
                out_.Append('{').Append(Text(min));
                if (min != max)
                {
                    out_.Append(',').Append(Unbounded == max ? "" : Text(max));
                }
                out_.Append('}');
            }
        }
    }
}
