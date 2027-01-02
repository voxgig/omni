// The pattern subset: the gate that says which sources a /pattern/ want may
// hold, and the translator that writes one for java.util.regex. The gate is
// that of the canonical (typescript/src/Pattern.ts), sentence for sentence.
// A source and a text are read by UTF-16 unit, as a RegExp with no flag does.

package com.voxgig.omni;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.regex.Pattern;
import java.util.regex.PatternSyntaxException;

final class Subset {

  private static final int MAXCOUNT = 1000;
  private static final int MAXDEPTH = 50;

  // The upper bound of a count that has none.
  private static final int NOMAX = -1;

  private static final int[][] DIGIT = {{0x30, 0x39}};
  private static final int[][] WORD = {{0x30, 0x39}, {0x41, 0x5a}, {0x5f, 0x5f}, {0x61, 0x7a}};
  private static final int[][] SPACE = {
    {0x09, 0x0d}, {0x20, 0x20}, {0xa0, 0xa0}, {0x1680, 0x1680}, {0x2000, 0x200a},
    {0x2028, 0x2029}, {0x202f, 0x202f}, {0x205f, 0x205f}, {0x3000, 0x3000}, {0xfeff, 0xfeff}
  };
  private static final int[][] LINEEND = {{0x0a, 0x0a}, {0x0d, 0x0d}, {0x2028, 0x2029}};

  private static final String CONTROL = "tnvfr";
  private static final int[] CONTROLUNITS = {0x09, 0x0a, 0x0b, 0x0c, 0x0d};
  private static final String SETS = "dDwWsS";
  private static final String SYNTAX = "^$\\.*+?()[]{}|/";

  private static final String NOCOUNT = "a { that opens no count (write \\{)";

  // A half is handed to the host as one character of plane 15, this far up.
  private static final int HALF = 0xf0000 - 0xd800;

  private static final String WORDSET = "[0-9A-Za-z_]";
  private static final String BOUNDARY =
      "(?:(?<=" + WORDSET + ")(?!" + WORDSET + ")|(?<!" + WORDSET + ")(?=" + WORDSET + "))";
  private static final String NOBOUNDARY =
      "(?:(?<=" + WORDSET + ")(?=" + WORDSET + ")|(?<!" + WORDSET + ")(?!" + WORDSET + "))";

  private Subset() {}

  enum Kind {
    CHAR,
    CLASS,
    START,
    END,
    BOUNDARY,
    GROUP,
    SEQ,
    ALT,
    REPEAT
  }

  /** A node of the tree a source is read into. */
  static final class Node {
    final Kind kind;
    int unit;
    int[][] ranges;
    boolean negated;
    Node inner;
    List<Node> nodes;
    int min;
    int max;

    Node(Kind kind) {
      this.kind = kind;
    }
  }

  /** Why a source is outside the subset, and at which unit. */
  private static final class Refusal extends RuntimeException {
    private static final long serialVersionUID = 1L;

    final String what;
    final int at;

    Refusal(String what, int at) {
      super(what, null, false, false);
      this.what = what;
      this.at = at;
    }
  }

  /** Null when the source is in the subset, otherwise one sentence that says why not. */
  static String checkpattern(String source) {
    try {
      parse(source);
    } catch (Refusal refusal) {
      return sentence(refusal, source);
    }
    return null;
  }

  /**
   * Whether the source's pattern is found anywhere in the text, or one
   * sentence where the gate or the engine refuses it.
   */
  static Object find(String source, String text) {
    Node root;
    try {
      root = parse(source);
    } catch (Refusal refusal) {
      return sentence(refusal, source);
    }
    String written = emit(root);
    String mapped = maptext(text);
    try {
      return Pattern.compile(written).matcher(mapped).find();
    } catch (PatternSyntaxException | StackOverflowError err) {
      return "pattern the engine refuses: /" + source + "/";
    }
  }

  private static String sentence(Refusal refusal, String source) {
    return "pattern outside the subset: "
        + refusal.what + " at " + refusal.at + ": /" + source + "/";
  }

  private static boolean ishigh(int unit) {
    return 0xd800 <= unit && unit <= 0xdbff;
  }

  private static boolean islow(int unit) {
    return 0xdc00 <= unit && unit <= 0xdfff;
  }

  private static int[][] complement(int[][] ranges) {
    List<int[]> out = new ArrayList<>();
    int from = 0;
    for (int[] range : ranges) {
      if (from < range[0]) {
        out.add(new int[] {from, range[0] - 1});
      }
      from = range[1] + 1;
    }
    if (from <= 0xffff) {
      out.add(new int[] {from, 0xffff});
    }
    return out.toArray(new int[0][]);
  }

  // The value of `count` hex digits at `at`, or -1.
  private static int hexval(String src, int at, int count) {
    if (src.length() < at + count) {
      return -1;
    }
    int val = 0;
    for (int step = 0; step < count; step++) {
      char unit = src.charAt(at + step);
      int digit = -1;
      if ('0' <= unit && unit <= '9') {
        digit = unit - '0';
      } else if ('A' <= unit && unit <= 'F') {
        digit = unit - 'A' + 10;
      } else if ('a' <= unit && unit <= 'f') {
        digit = unit - 'a' + 10;
      }
      if (digit < 0) {
        return -1;
      }
      val = val * 16 + digit;
    }
    return val;
  }

  /** The tree of a source in the subset. */
  static Node parse(String source) {
    int size = source.length();
    for (int at = 0; at < size; at++) {
      char unit = source.charAt(at);
      if (ishigh(unit) && at + 1 < size && islow(source.charAt(at + 1))) {
        at++;
      } else if (ishigh(unit) || islow(unit)) {
        throw new Refusal("half of a character past the BMP", at);
      }
    }
    if (0 == size) {
      throw new Refusal("an empty pattern", 0);
    }

    Reader reader = new Reader(source);
    Node root = reader.readalt();
    if (reader.pos < size) {
      throw new Refusal("a ) that closes nothing", reader.pos);
    }
    // Reported last, so that any other refusal of the source comes first.
    weigh(root, MAXCOUNT);
    return root;
  }

  // Counts multiply through nesting, and the product has a ceiling of its own.
  private static void weigh(Node node, int room) {
    switch (node.kind) {
      case REPEAT: {
        int most = NOMAX == node.max ? node.min : node.max;
        if (room < most) {
          throw new Refusal("counts that multiply past " + MAXCOUNT, 0);
        }
        weigh(node.inner, 0 < most ? room / most : room);
        break;
      }
      case GROUP:
        weigh(node.inner, room);
        break;
      case SEQ:
      case ALT:
        for (Node kid : node.nodes) {
          weigh(kid, room);
        }
        break;
      default:
        break;
    }
  }

  private static final class Reader {
    private final String src;
    private int pos = 0;
    private int depth = 0;

    // The set a class escape names, when member answers -1.
    private int[][] set = null;

    // Where a count is read to, before pos moves past the whole of it.
    private int scan = 0;

    Reader(String src) {
      this.src = src;
    }

    private boolean is(char ch) {
      return is(ch, 0);
    }

    private boolean is(char ch, int offset) {
      return pos + offset < src.length() && ch == src.charAt(pos + offset);
    }

    private static boolean isnegated(char name) {
      return 'D' == name || 'W' == name || 'S' == name;
    }

    // The character at `at` as a sentence names it: both halves of one past the BMP.
    private String named(int at) {
      return src.substring(at, ishigh(src.charAt(at)) ? at + 2 : at + 1);
    }

    // The unit an escape stands for, or -1 for a set or a boundary, left unread.
    private int escaped(boolean inclass) {
      int at = pos - 1;
      if (src.length() <= pos) {
        throw new Refusal("a backslash at the end", at);
      }
      char ch = src.charAt(pos);

      int control = CONTROL.indexOf(ch);
      if (0 <= control) {
        pos++;
        return CONTROLUNITS[control];
      }
      if ('x' == ch || 'u' == ch) {
        int count = 'x' == ch ? 2 : 4;
        int val = hexval(src, pos + 1, count);
        if (val < 0) {
          throw new Refusal(
              'x' == ch ? "\\x without two hex digits" : "\\u without four hex digits", at);
        }
        if (ishigh(val) || islow(val)) {
          throw new Refusal("half of a character past the BMP", at);
        }
        pos += 1 + count;
        return val;
      }
      if (0 <= SYNTAX.indexOf(ch) || (inclass && '-' == ch)) {
        pos++;
        return ch;
      }
      if (0 <= SETS.indexOf(ch) || (!inclass && ('b' == ch || 'B' == ch))) {
        return -1;
      }
      if (inclass && 'b' == ch) {
        pos++;
        return 0x08;
      }
      throw new Refusal("the escape \\" + named(pos), at);
    }

    // The ranges a set escape names, which stands at pos.
    private int[][] readset(boolean inclass) {
      char name = src.charAt(pos);
      pos++;
      int[][] ranges = SPACE;
      if ('d' == name || 'D' == name) {
        ranges = DIGIT;
      } else if ('w' == name || 'W' == name) {
        ranges = WORD;
      }
      return inclass && isnegated(name) ? complement(ranges) : ranges;
    }

    // One member of a class: its unit, or -1 for a set, whose ranges `set` then holds.
    private int member(int open) {
      int at = pos;
      if (src.length() <= pos) {
        throw new Refusal("a class that does not end", open);
      }
      char unit = src.charAt(pos);
      if ('[' == unit) {
        throw new Refusal("a [ in a class (write \\[)", at);
      }
      if (ishigh(unit)) {
        throw new Refusal("a character past the BMP in a class", at);
      }
      pos++;
      if ('\\' != unit) {
        return unit;
      }
      int got = escaped(true);
      if (got < 0) {
        set = readset(true);
      }
      return got;
    }

    private Node readclass() {
      int open = pos;
      pos++;
      Node node = new Node(Kind.CLASS);
      node.negated = is('^');
      if (node.negated) {
        pos++;
      }
      if (is(']')) {
        throw new Refusal("a class with no member, or with ] as its first", open);
      }

      List<int[]> ranges = new ArrayList<>();
      boolean first = true;
      while (!is(']')) {
        if (src.length() <= pos) {
          throw new Refusal("a class that does not end", open);
        }
        if (is('-')) {
          if (!first && !is(']', 1)) {
            throw new Refusal(
                "a hyphen in a class that is neither first, last nor between two characters", pos);
          }
          pos++;
          ranges.add(new int[] {0x2d, 0x2d});
          first = false;
          continue;
        }
        first = false;

        int at = pos;
        int from = member(open);
        if (!is('-') || is(']', 1)) {
          if (from < 0) {
            ranges.addAll(Arrays.asList(set));
          } else {
            ranges.add(new int[] {from, from});
          }
          continue;
        }
        if (from < 0) {
          throw new Refusal("a range from a class escape", at);
        }
        pos++;
        if (src.length() <= pos) {
          throw new Refusal("a class that does not end", open);
        }
        if (is('-')) {
          throw new Refusal("a range to an unescaped hyphen", pos);
        }
        int toat = pos;
        int to = member(open);
        if (to < 0) {
          throw new Refusal("a range to a class escape", toat);
        }
        if (to < from) {
          throw new Refusal("a range out of order", at);
        }
        ranges.add(new int[] {from, to});
        // What follows a range starts a new member: a hyphen there would be a third end.
        if (is('-') && !is(']', 1)) {
          throw new Refusal("a hyphen after a range", pos);
        }
      }
      pos++;
      node.ranges = ranges.toArray(new int[0][]);
      return node;
    }

    // The digits at `scan` as a number, or -1 when there is none.
    private int number(int at) {
      int val = 0;
      int digits = 0;
      while (scan < src.length() && '0' <= src.charAt(scan) && src.charAt(scan) <= '9') {
        if (4 < ++digits) {
          throw new Refusal("a count past " + MAXCOUNT, at);
        }
        val = val * 10 + (src.charAt(scan) - '0');
        scan++;
      }
      return 0 == digits ? -1 : val;
    }

    private boolean scanned(char ch) {
      return scan < src.length() && ch == src.charAt(scan);
    }

    // A count is {m}, {m,} or {m,n}, digits only: its least and its most.
    private int[] readcount() {
      int at = pos;
      scan = pos + 1;

      int min = number(at);
      if (min < 0) {
        throw new Refusal(NOCOUNT, at);
      }
      int max = min;
      if (scanned(',')) {
        scan++;
        if (scanned('}')) {
          max = NOMAX;
        } else {
          max = number(at);
          if (max < 0) {
            throw new Refusal(NOCOUNT, at);
          }
        }
      }
      if (!scanned('}')) {
        throw new Refusal(NOCOUNT, at);
      }
      if (NOMAX != max && max < min) {
        throw new Refusal("a count out of order", at);
      }
      if (MAXCOUNT < min || MAXCOUNT < max) {
        throw new Refusal("a count past " + MAXCOUNT, at);
      }
      pos = scan + 1;
      return new int[] {min, max};
    }

    private Node readatom() {
      int at = pos;
      if (is('(')) {
        pos++;
        if (is('?')) {
          if (!is(':', 1)) {
            throw new Refusal("a group that opens with (? and is not (?:", at);
          }
          pos += 2;
        }
        if (MAXDEPTH < ++depth) {
          throw new Refusal("groups nested past " + MAXDEPTH, at);
        }
        Node node = new Node(Kind.GROUP);
        node.inner = readalt();
        depth--;
        if (!is(')')) {
          throw new Refusal("a group that does not close", at);
        }
        pos++;
        return node;
      }
      if (is('[')) {
        return readclass();
      }
      if (is('.')) {
        pos++;
        Node node = new Node(Kind.CLASS);
        node.ranges = LINEEND;
        node.negated = true;
        return node;
      }
      if (is('^')) {
        pos++;
        return new Node(Kind.START);
      }
      if (is('$')) {
        pos++;
        return new Node(Kind.END);
      }
      if (is('\\')) {
        pos++;
        int unit = escaped(false);
        if (0 <= unit) {
          return charnode(unit);
        }
        char name = src.charAt(pos);
        if ('b' == name || 'B' == name) {
          pos++;
          Node node = new Node(Kind.BOUNDARY);
          node.negated = 'B' == name;
          return node;
        }
        Node node = new Node(Kind.CLASS);
        node.ranges = readset(false);
        node.negated = isnegated(name);
        return node;
      }
      if (is('*') || is('+') || is('?')) {
        throw new Refusal("a quantifier with nothing to repeat", at);
      }
      if (is('{')) {
        throw new Refusal("a { with nothing to repeat (write \\{)", at);
      }
      if (is('}') || is(']')) {
        throw new Refusal(
            "a " + src.charAt(at) + " that closes nothing (write it with a backslash)", at);
      }
      pos++;
      if (ishigh(src.charAt(at))) {
        // Both of its units, in order. A quantifier here would repeat the second alone.
        pos++;
        if (is('*') || is('+') || is('?') || is('{')) {
          throw new Refusal("a quantifier on a character past the BMP (group it)", pos);
        }
        Node node = new Node(Kind.SEQ);
        node.nodes = Arrays.asList(charnode(src.charAt(at)), charnode(src.charAt(at + 1)));
        return node;
      }
      return charnode(src.charAt(at));
    }

    private Node charnode(int unit) {
      Node node = new Node(Kind.CHAR);
      node.unit = unit;
      return node;
    }

    private Node readterm() {
      Node atom = readatom();
      int at = pos;
      int[] bounds = null;
      if (is('*')) {
        pos++;
        bounds = new int[] {0, NOMAX};
      } else if (is('+')) {
        pos++;
        bounds = new int[] {1, NOMAX};
      } else if (is('?')) {
        pos++;
        bounds = new int[] {0, 1};
      } else if (is('{')) {
        bounds = readcount();
      }
      if (null == bounds) {
        return atom;
      }
      if (Kind.START == atom.kind || Kind.END == atom.kind || Kind.BOUNDARY == atom.kind) {
        throw new Refusal("a quantifier on an assertion", at);
      }
      if (is('?')) {
        throw new Refusal("a lazy quantifier (the greedy one matches the same texts)", pos);
      }
      if (is('*') || is('+') || is('{')) {
        throw new Refusal("a quantifier on a quantifier", pos);
      }
      Node node = new Node(Kind.REPEAT);
      node.inner = atom;
      node.min = bounds[0];
      node.max = bounds[1];
      return node;
    }

    private Node readseq() {
      Node node = new Node(Kind.SEQ);
      node.nodes = new ArrayList<>();
      while (pos < src.length() && !is('|') && !is(')')) {
        node.nodes.add(readterm());
      }
      return node;
    }

    Node readalt() {
      Node first = readseq();
      if (!is('|')) {
        return first;
      }
      Node node = new Node(Kind.ALT);
      node.nodes = new ArrayList<>();
      node.nodes.add(first);
      while (is('|')) {
        pos++;
        node.nodes.add(readseq());
      }
      return node;
    }
  }

  /** The tree as a pattern for java.util.regex, which reads no escape the author wrote. */
  static String emit(Node root) {
    StringBuilder out = new StringBuilder("(?:");
    write(root, out);
    return out.append(')').toString();
  }

  private static void one(int value, StringBuilder out) {
    boolean digit = '0' <= value && value <= '9';
    boolean letter = ('A' <= value && value <= 'Z') || ('a' <= value && value <= 'z');
    if (digit || letter) {
      out.append((char) value);
      return;
    }
    out.append("\\x{").append(Integer.toHexString(value).toUpperCase(Locale.ROOT)).append('}');
  }

  private static void span(int lo, int hi, StringBuilder out) {
    one(lo, out);
    if (lo != hi) {
      out.append('-');
      one(hi, out);
    }
  }

  private static void write(Node node, StringBuilder out) {
    switch (node.kind) {
      case CHAR:
        one(ishigh(node.unit) || islow(node.unit) ? node.unit + HALF : node.unit, out);
        break;
      case CLASS:
        out.append(node.negated ? "[^" : "[");
        // A range is cut at the halves, and its part among them moved as the text's are.
        for (int[] range : node.ranges) {
          int lo = range[0];
          int hi = range[1];
          if (lo <= 0xd7ff) {
            span(lo, Math.min(hi, 0xd7ff), out);
          }
          if (0xd800 <= hi && lo <= 0xdfff) {
            span(Math.max(lo, 0xd800) + HALF, Math.min(hi, 0xdfff) + HALF, out);
          }
          if (0xe000 <= hi) {
            span(Math.max(lo, 0xe000), hi, out);
          }
        }
        out.append(']');
        break;
      case START:
        out.append("\\A");
        break;
      case END:
        out.append("\\z");
        break;
      case BOUNDARY:
        out.append(node.negated ? NOBOUNDARY : BOUNDARY);
        break;
      case GROUP:
        out.append("(?:");
        write(node.inner, out);
        out.append(')');
        break;
      case SEQ:
        for (Node kid : node.nodes) {
          write(kid, out);
        }
        break;
      case ALT:
        for (int index = 0; index < node.nodes.size(); index++) {
          if (0 < index) {
            out.append('|');
          }
          write(node.nodes.get(index), out);
        }
        break;
      case REPEAT: {
        Kind inner = node.inner.kind;
        boolean whole = Kind.CHAR == inner || Kind.CLASS == inner || Kind.GROUP == inner;
        out.append(whole ? "" : "(?:");
        write(node.inner, out);
        out.append(whole ? "" : ")");
        if (0 == node.min && NOMAX == node.max) {
          out.append('*');
        } else if (1 == node.min && NOMAX == node.max) {
          out.append('+');
        } else if (0 == node.min && 1 == node.max) {
          out.append('?');
        } else if (node.min == node.max) {
          out.append('{').append(node.min).append('}');
        } else if (NOMAX == node.max) {
          out.append('{').append(node.min).append(",}");
        } else {
          out.append('{').append(node.min).append(',').append(node.max).append('}');
        }
        break;
      }
      default:
        break;
    }
  }

  /** The text the host is handed: each half is one character, as the pattern names it. */
  static String maptext(String text) {
    StringBuilder out = new StringBuilder(text.length());
    for (int at = 0; at < text.length(); at++) {
      char unit = text.charAt(at);
      if (ishigh(unit) || islow(unit)) {
        out.appendCodePoint(unit + HALF);
      } else {
        out.append(unit);
      }
    }
    return out.toString();
  }
}
