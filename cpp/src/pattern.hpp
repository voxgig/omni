// The pattern subset: its gate, and the engine that matches a pattern
// inside it.
//
// A source and a text are read by UTF-16 unit, as a RegExp with no flag reads
// them. DOCS.md gives the grammar.

#ifndef VOXGIG_OMNI_PATTERN_HPP
#define VOXGIG_OMNI_PATTERN_HPP

#include <cstddef>
#include <cstring>
#include <iterator>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace omni {

namespace subset {

inline constexpr size_t MAXCOUNT = 1000;
inline constexpr size_t MAXDEPTH = 50;
inline constexpr size_t NONE = static_cast<size_t>(-1);

struct Range {
  char16_t lo;
  char16_t hi;
};

// A run of ranges in a reader's list: where it starts, and how many.
struct Span {
  size_t from;
  size_t count;
};

// Every reader's list of ranges starts with these, at these places.
inline constexpr Range SETS[] = {
    {0x30, 0x39},
    {0x30, 0x39},     {0x41, 0x5a},     {0x5f, 0x5f},     {0x61, 0x7a},
    {0x09, 0x0d},     {0x20, 0x20},     {0xa0, 0xa0},     {0x1680, 0x1680}, {0x2000, 0x200a},
    {0x2028, 0x2029}, {0x202f, 0x202f}, {0x205f, 0x205f}, {0x3000, 0x3000}, {0xfeff, 0xfeff},
    {0x0a, 0x0a},     {0x0d, 0x0d},     {0x2028, 0x2029},
};
inline constexpr Span DIGIT = {0, 1};
inline constexpr Span WORD = {1, 4};
inline constexpr Span SPACE = {5, 10};
inline constexpr Span LINEEND = {15, 3};

inline bool ishigh(unsigned long unit) { return 0xd800 <= unit && unit <= 0xdbff; }
inline bool islow(unsigned long unit) { return 0xdc00 <= unit && unit <= 0xdfff; }

inline bool inranges(const Range* ranges, size_t count, char16_t unit) {
  for (size_t index = 0; index < count; index++) {
    if (ranges[index].lo <= unit && unit <= ranges[index].hi) {
      return true;
    }
  }
  return false;
}

// A text held as bytes, read by UTF-16 unit under the WHATWG decoder's rule:
// an ill-formed run is one U+FFFD, and the byte that ended it is read again.
inline std::u16string units(const std::string& text) {
  std::u16string out;
  out.reserve(text.size());
  size_t at = 0;

  while (at < text.size()) {
    const unsigned int lead = static_cast<unsigned char>(text[at++]);
    unsigned int low = 0x80;
    unsigned int high = 0xbf;
    unsigned long point = 0;
    int more = 0;

    if (lead < 0x80) {
      out.push_back(static_cast<char16_t>(lead));
      continue;
    }
    if (0xc2 <= lead && lead <= 0xdf) {
      more = 1;
      point = lead & 0x1f;
    } else if (0xe0 <= lead && lead <= 0xef) {
      more = 2;
      point = lead & 0x0f;
      low = 0xe0 == lead ? 0xa0 : low;
      high = 0xed == lead ? 0x9f : high;
    } else if (0xf0 <= lead && lead <= 0xf4) {
      more = 3;
      point = lead & 0x07;
      low = 0xf0 == lead ? 0x90 : low;
      high = 0xf4 == lead ? 0x8f : high;
    } else {
      out.push_back(0xfffd);
      continue;
    }

    for (; 0 < more && at < text.size(); more--) {
      const unsigned int next = static_cast<unsigned char>(text[at]);
      if (next < low || high < next) {
        break;
      }
      point = (point << 6) | (next & 0x3f);
      low = 0x80;
      high = 0xbf;
      at++;
    }

    if (0 < more) {
      out.push_back(0xfffd);
    } else if (point < 0x10000) {
      out.push_back(static_cast<char16_t>(point));
    } else {
      out.push_back(static_cast<char16_t>(0xd800 + ((point - 0x10000) >> 10)));
      out.push_back(static_cast<char16_t>(0xdc00 + ((point - 0x10000) & 0x3ff)));
    }
  }

  return out;
}

inline std::string utf8(unsigned long point) {
  std::string out;
  if (point < 0x80) {
    out.push_back(static_cast<char>(point));
  } else if (point < 0x800) {
    out.push_back(static_cast<char>(0xc0 | (point >> 6)));
    out.push_back(static_cast<char>(0x80 | (point & 0x3f)));
  } else if (point < 0x10000) {
    out.push_back(static_cast<char>(0xe0 | (point >> 12)));
    out.push_back(static_cast<char>(0x80 | ((point >> 6) & 0x3f)));
    out.push_back(static_cast<char>(0x80 | (point & 0x3f)));
  } else {
    out.push_back(static_cast<char>(0xf0 | (point >> 18)));
    out.push_back(static_cast<char>(0x80 | ((point >> 12) & 0x3f)));
    out.push_back(static_cast<char>(0x80 | ((point >> 6) & 0x3f)));
    out.push_back(static_cast<char>(0x80 | (point & 0x3f)));
  }
  return out;
}

// Why a source is outside the subset, and the unit it is outside at.
struct Outside {
  std::string what;
  size_t at;
};

enum class Kind { Char, Class, Start, End, Boundary, Group, Seq, Alt, Repeat };

struct Node {
  Kind kind = Kind::Seq;
  char16_t unit = 0;
  bool negated = false;
  Span ranges = {0, 0};
  size_t min = 0;
  size_t max = 0;  // NONE where a repeat has no upper end
  std::vector<Node> kids;
};

// The gate. It reads a source into its tree, and throws Outside for one that
// is not in the subset.
class Reader {
 public:
  std::vector<Range> ranges;

  explicit Reader(const std::string& source)
      : ranges(std::begin(SETS), std::end(SETS)), src_(units(source)) {}

  Node parse() {
    if (src_.empty()) {
      out("an empty pattern", 0);
    }
    Node root = parsealt();
    if (pos_ < src_.size()) {
      out("a ) that closes nothing", pos_);
    }
    weigh(root, MAXCOUNT);
    return root;
  }

 private:
  static constexpr long SET = -1;

  std::u16string src_;
  size_t pos_ = 0;
  size_t depth_ = 0;

  [[noreturn]] static void out(const std::string& what, size_t at) { throw Outside{what, at}; }

  bool is(char want, size_t offset = 0) const {
    return pos_ + offset < src_.size() && static_cast<char16_t>(want) == src_[pos_ + offset];
  }

  bool isany(const char* wants) const {
    for (; '\0' != *wants; wants++) {
      if (is(*wants)) {
        return true;
      }
    }
    return false;
  }

  static bool among(char16_t unit, const char* letters) {
    return 0 < unit && unit < 0x80 && nullptr != std::strchr(letters, static_cast<int>(unit));
  }

  // The value of `count` hex digits at `at`, read digit by digit, or -1.
  long hexval(size_t at, size_t count) const {
    long val = 0;
    for (size_t step = 0; step < count; step++) {
      const char16_t ch = at + step < src_.size() ? src_[at + step] : u'\0';
      if (u'0' <= ch && ch <= u'9') {
        val = val * 16 + (ch - u'0');
      } else if (u'A' <= ch && ch <= u'F') {
        val = val * 16 + (ch - u'A' + 10);
      } else if (u'a' <= ch && ch <= u'f') {
        val = val * 16 + (ch - u'a' + 10);
      } else {
        return -1;
      }
    }
    return val;
  }

  // The unit an escape stands for, or SET for a set or a boundary, which is
  // left unread.
  long escapedchar(bool inclass) {
    const size_t at = pos_ - 1;
    if (src_.size() <= pos_) {
      out("a backslash at the end", at);
    }
    const char16_t ch = src_[pos_];

    if (among(ch, "tnvfr")) {
      pos_++;
      return u't' == ch ? 0x09 : u'n' == ch ? 0x0a : u'v' == ch ? 0x0b : u'f' == ch ? 0x0c : 0x0d;
    }
    if (u'x' == ch) {
      const long val = hexval(pos_ + 1, 2);
      if (0 > val) {
        out("\\x without two hex digits", at);
      }
      pos_ += 3;
      return val;
    }
    if (u'u' == ch) {
      const long val = hexval(pos_ + 1, 4);
      if (0 > val) {
        out("\\u without four hex digits", at);
      }
      if (0xd800 <= val && val <= 0xdfff) {
        out("half of a character past the BMP", at);
      }
      pos_ += 5;
      return val;
    }
    if (among(ch, "^$\\.*+?()[]{}|/") || (inclass && u'-' == ch)) {
      pos_++;
      return ch;
    }
    if (among(ch, "dDwWsS") || (!inclass && among(ch, "bB"))) {
      return SET;
    }
    if (inclass && u'b' == ch) {
      pos_++;
      return 0x08;
    }

    // A character past the BMP is named whole.
    unsigned long point = ch;
    if (ishigh(ch) && pos_ + 1 < src_.size() && islow(src_[pos_ + 1])) {
      point = 0x10000 + ((point - 0xd800) << 10) + (src_[pos_ + 1] - 0xdc00);
    }
    out("the escape \\" + utf8(point), at);
  }

  static Span setof(char16_t name) {
    if (u'd' == name || u'D' == name) {
      return DIGIT;
    }
    if (u'w' == name || u'W' == name) {
      return WORD;
    }
    return SPACE;
  }

  // One member of a class: its unit, or SET after adding the ranges of the
  // set it names.
  long member(size_t open) {
    const size_t at = pos_;
    if (src_.size() <= pos_) {
      out("a class that does not end", open);
    }
    const char16_t ch = src_[pos_];
    if (u'[' == ch) {
      out("a [ in a class (write \\[)", at);
    }
    if (ishigh(ch)) {
      out("a character past the BMP in a class", at);
    }
    pos_++;
    if (u'\\' != ch) {
      return ch;
    }

    const long unit = escapedchar(true);
    if (SET != unit) {
      return unit;
    }

    const char16_t name = src_[pos_];
    pos_++;
    const Span set = setof(name);
    const bool whole = u'd' == name || u'w' == name || u's' == name;
    unsigned long gap = 0;
    for (size_t index = 0; index < set.count; index++) {
      const Range range = SETS[set.from + index];
      if (whole) {
        ranges.push_back(range);
        continue;
      }
      // The other letter of the pair names what the set leaves out.
      if (gap < range.lo) {
        ranges.push_back({static_cast<char16_t>(gap), static_cast<char16_t>(range.lo - 1)});
      }
      gap = static_cast<unsigned long>(range.hi) + 1;
    }
    if (!whole && gap <= 0xffff) {
      ranges.push_back({static_cast<char16_t>(gap), 0xffff});
    }
    return SET;
  }

  Node parseclass() {
    const size_t open = pos_;
    Node node;
    node.kind = Kind::Class;
    node.ranges.from = ranges.size();

    pos_++;
    if (is('^')) {
      node.negated = true;
      pos_++;
    }
    if (is(']')) {
      out("a class with no member, or with ] as its first", open);
    }

    bool first = true;
    while (!is(']')) {
      if (src_.size() <= pos_) {
        out("a class that does not end", open);
      }
      if (is('-')) {
        // A hyphen stands for itself only as the first member or the last.
        if (!first && !is(']', 1)) {
          out("a hyphen in a class that is neither first, last nor between two characters", pos_);
        }
        pos_++;
        ranges.push_back({u'-', u'-'});
        first = false;
        continue;
      }
      first = false;

      const size_t at = pos_;
      const long from = member(open);
      if (!is('-') || is(']', 1)) {
        if (SET != from) {
          ranges.push_back({static_cast<char16_t>(from), static_cast<char16_t>(from)});
        }
        continue;
      }

      if (SET == from) {
        out("a range from a class escape", at);
      }
      pos_++;
      if (src_.size() <= pos_) {
        out("a class that does not end", open);
      }
      if (is('-')) {
        out("a range to an unescaped hyphen", pos_);
      }
      const size_t toat = pos_;
      const long to = member(open);
      if (SET == to) {
        out("a range to a class escape", toat);
      }
      if (to < from) {
        out("a range out of order", at);
      }
      ranges.push_back({static_cast<char16_t>(from), static_cast<char16_t>(to)});
      // What follows a range starts a new member, so a hyphen there would be
      // a third end.
      if (is('-') && !is(']', 1)) {
        out("a hyphen after a range", pos_);
      }
    }
    pos_++;

    node.ranges.count = ranges.size() - node.ranges.from;
    return node;
  }

  // The number at `scan`, read digit by digit and refused past its fourth
  // digit. -1 where no digit stands.
  long number(size_t& scan, size_t at) const {
    long val = 0;
    int digits = 0;
    while (scan < src_.size() && u'0' <= src_[scan] && src_[scan] <= u'9') {
      digits++;
      if (4 < digits) {
        out("a count past " + std::to_string(MAXCOUNT), at);
      }
      val = val * 10 + (src_[scan] - u'0');
      scan++;
    }
    return 0 == digits ? -1 : val;
  }

  // A count at a `{`: its least and its most, NONE where it has no upper end.
  std::pair<size_t, size_t> parsecount() {
    static const char* const nocount = "a { that opens no count (write \\{)";
    const long ceiling = static_cast<long>(MAXCOUNT);
    const size_t at = pos_;
    size_t scan = pos_ + 1;

    const long min = number(scan, at);
    if (0 > min) {
      out(nocount, at);
    }
    long max = min;
    bool open = false;
    if (scan < src_.size() && u',' == src_[scan]) {
      scan++;
      if (scan < src_.size() && u'}' == src_[scan]) {
        open = true;
      } else {
        max = number(scan, at);
        if (0 > max) {
          out(nocount, at);
        }
      }
    }
    if (src_.size() <= scan || u'}' != src_[scan]) {
      out(nocount, at);
    }
    if (!open && max < min) {
      out("a count out of order", at);
    }
    if (ceiling < min || (!open && ceiling < max)) {
      out("a count past " + std::to_string(MAXCOUNT), at);
    }
    pos_ = scan + 1;

    return {static_cast<size_t>(min), open ? NONE : static_cast<size_t>(max)};
  }

  Node parseatom() {
    const size_t at = pos_;
    Node node;

    if (is('(')) {
      pos_++;
      if (is('?')) {
        if (!is(':', 1)) {
          out("a group that opens with (? and is not (?:", at);
        }
        pos_ += 2;
      }
      depth_++;
      if (MAXDEPTH < depth_) {
        out("groups nested past " + std::to_string(MAXDEPTH), at);
      }
      Node inner = parsealt();
      depth_--;
      if (!is(')')) {
        out("a group that does not close", at);
      }
      pos_++;
      node.kind = Kind::Group;
      node.kids.push_back(std::move(inner));
      return node;
    }

    if (is('[')) {
      return parseclass();
    }
    if (is('.')) {
      pos_++;
      node.kind = Kind::Class;
      node.negated = true;
      node.ranges = LINEEND;
      return node;
    }
    if (is('^') || is('$')) {
      node.kind = is('^') ? Kind::Start : Kind::End;
      pos_++;
      return node;
    }

    if (is('\\')) {
      pos_++;
      const long unit = escapedchar(false);
      if (SET != unit) {
        node.kind = Kind::Char;
        node.unit = static_cast<char16_t>(unit);
        return node;
      }
      const char16_t name = src_[pos_];
      pos_++;
      if (u'b' == name || u'B' == name) {
        node.kind = Kind::Boundary;
        node.negated = u'B' == name;
        return node;
      }
      node.kind = Kind::Class;
      node.negated = u'D' == name || u'W' == name || u'S' == name;
      node.ranges = setof(name);
      return node;
    }

    if (isany("*+?")) {
      out("a quantifier with nothing to repeat", at);
    }
    if (is('{')) {
      out("a { with nothing to repeat (write \\{)", at);
    }
    if (is('}')) {
      out("a } that closes nothing (write it with a backslash)", at);
    }
    if (is(']')) {
      out("a ] that closes nothing (write it with a backslash)", at);
    }
    if (src_.size() <= at) {
      return node;
    }

    pos_++;
    node.kind = Kind::Char;
    node.unit = src_[at];
    if (!ishigh(node.unit) || src_.size() <= pos_) {
      return node;
    }

    // Both units of a character past the BMP, in order. A quantifier here
    // would repeat the second alone.
    Node low;
    low.kind = Kind::Char;
    low.unit = src_[pos_];
    pos_++;
    if (isany("*+?{")) {
      out("a quantifier on a character past the BMP (group it)", pos_);
    }
    Node pair;
    pair.kids.push_back(std::move(node));
    pair.kids.push_back(std::move(low));
    return pair;
  }

  Node parseterm() {
    Node atom = parseatom();
    const size_t at = pos_;
    size_t min = 0;
    size_t max = NONE;

    if (is('*')) {
      pos_++;
    } else if (is('+')) {
      pos_++;
      min = 1;
    } else if (is('?')) {
      pos_++;
      max = 1;
    } else if (is('{')) {
      const std::pair<size_t, size_t> count = parsecount();
      min = count.first;
      max = count.second;
    } else {
      return atom;
    }

    if (Kind::Start == atom.kind || Kind::End == atom.kind || Kind::Boundary == atom.kind) {
      out("a quantifier on an assertion", at);
    }
    if (is('?')) {
      out("a lazy quantifier (the greedy one matches the same texts)", pos_);
    }
    if (isany("*+{")) {
      out("a quantifier on a quantifier", pos_);
    }

    Node node;
    node.kind = Kind::Repeat;
    node.min = min;
    node.max = max;
    node.kids.push_back(std::move(atom));
    return node;
  }

  Node parseseq() {
    Node seq;
    while (pos_ < src_.size() && !isany("|)")) {
      seq.kids.push_back(parseterm());
    }
    return seq;
  }

  Node parsealt() {
    Node first = parseseq();
    if (!is('|')) {
      return first;
    }

    Node alt;
    alt.kind = Kind::Alt;
    alt.kids.push_back(std::move(first));
    while (is('|')) {
      pos_++;
      alt.kids.push_back(parseseq());
    }
    return alt;
  }

  // Counts multiply through nesting, and the product has a ceiling of its own.
  static void weigh(const Node& node, size_t room) {
    if (Kind::Repeat == node.kind) {
      const size_t most = NONE == node.max ? node.min : node.max;
      if (room < most) {
        out("counts that multiply past " + std::to_string(MAXCOUNT), 0);
      }
      room = 0 < most ? room / most : room;
    }
    for (const Node& kid : node.kids) {
      weigh(kid, room);
    }
  }
};

enum class Op : unsigned char { Char, Class, Split, Jump, Start, End, Boundary, Match };

// One step of a compiled pattern. A class holds its ranges in x and y, as
// where they start and how many; a split holds both ways on, a jump one.
struct Step {
  Op op;
  bool negated;
  char16_t unit;
  size_t x;
  size_t y;
};

// A pattern as a list of steps. A text is read once from left to right,
// holding the steps that are alive, so nothing is tried twice.
class Program {
 public:
  // Throws Outside for a source that is not in the subset.
  explicit Program(const std::string& source) {
    Reader reader(source);
    const Node root = reader.parse();
    ranges_ = std::move(reader.ranges);
    build(root);
    emit(Op::Match);
  }

  // Is the pattern found anywhere in the text?
  bool find(const std::u16string& text) const {
    const size_t nsteps = steps_.size();
    std::vector<size_t> mark(nsteps, NONE);
    std::vector<size_t> stack;
    std::vector<size_t> live;
    std::vector<size_t> next;
    stack.reserve(2 * nsteps + 2);
    live.reserve(nsteps);
    next.reserve(nsteps);

    auto isword = [&text](size_t at) {
      return at < text.size() && inranges(SETS + WORD.from, WORD.count, text[at]);
    };

    // Add a step at a position, following the steps that take no unit.
    // True when the pattern is found.
    auto add = [&](std::vector<size_t>& list, size_t first, size_t pos) {
      bool found = false;
      stack.push_back(first);
      while (!stack.empty()) {
        const size_t pc = stack.back();
        stack.pop_back();
        if (pos == mark[pc]) {
          continue;
        }
        mark[pc] = pos;

        const Step& step = steps_[pc];
        switch (step.op) {
          case Op::Jump:
            stack.push_back(step.x);
            break;
          case Op::Split:
            stack.push_back(step.y);
            stack.push_back(step.x);
            break;
          case Op::Start:
            if (0 == pos) {
              stack.push_back(pc + 1);
            }
            break;
          case Op::End:
            if (text.size() == pos) {
              stack.push_back(pc + 1);
            }
            break;
          case Op::Boundary:
            if (((0 < pos && isword(pos - 1)) != isword(pos)) != step.negated) {
              stack.push_back(pc + 1);
            }
            break;
          case Op::Match:
            found = true;
            break;
          default:
            list.push_back(pc);
        }
      }
      return found;
    };

    for (size_t pos = 0; pos <= text.size(); pos++) {
      if (add(live, 0, pos)) {
        return true;
      }
      if (pos == text.size()) {
        break;
      }

      // A step added for the next position is marked with it, so one mark
      // serves both lists.
      const char16_t unit = text[pos];
      next.clear();
      for (const size_t pc : live) {
        const Step& step = steps_[pc];
        const bool takes = Op::Char == step.op
                               ? unit == step.unit
                               : inranges(ranges_.data() + step.x, step.y, unit) != step.negated;
        if (takes && add(next, pc + 1, pos + 1)) {
          return true;
        }
      }
      live.swap(next);
    }

    return false;
  }

 private:
  std::vector<Range> ranges_;
  std::vector<Step> steps_;

  size_t emit(Op op, size_t x = 0, size_t y = 0) {
    steps_.push_back(Step{op, false, 0, x, y});
    return steps_.size() - 1;
  }

  // The tree as steps. A count is written out: its least turns in a row, then
  // each further turn behind a split, or one loop where it has no upper end.
  void build(const Node& node) {
    switch (node.kind) {
      case Kind::Char:
        steps_[emit(Op::Char)].unit = node.unit;
        return;
      case Kind::Class:
        steps_[emit(Op::Class, node.ranges.from, node.ranges.count)].negated = node.negated;
        return;
      case Kind::Start:
        emit(Op::Start);
        return;
      case Kind::End:
        emit(Op::End);
        return;
      case Kind::Boundary:
        steps_[emit(Op::Boundary)].negated = node.negated;
        return;
      case Kind::Group:
      case Kind::Seq:
        for (const Node& kid : node.kids) {
          build(kid);
        }
        return;
      case Kind::Alt: {
        // Each branch but the last is behind a split, and ends in a jump past
        // the rest.
        std::vector<size_t> jumps;
        for (size_t index = 0; index < node.kids.size(); index++) {
          if (index + 1 == node.kids.size()) {
            build(node.kids[index]);
            break;
          }
          const size_t split = emit(Op::Split, steps_.size() + 1);
          build(node.kids[index]);
          jumps.push_back(emit(Op::Jump));
          steps_[split].y = steps_.size();
        }
        for (const size_t jump : jumps) {
          steps_[jump].x = steps_.size();
        }
        return;
      }
      case Kind::Repeat: {
        const Node& inner = node.kids.front();
        for (size_t turn = 0; turn < node.min; turn++) {
          build(inner);
        }
        if (NONE == node.max) {
          const size_t split = emit(Op::Split, steps_.size() + 1);
          build(inner);
          emit(Op::Jump, split);
          steps_[split].y = steps_.size();
          return;
        }
        std::vector<size_t> splits;
        for (size_t turn = node.min; turn < node.max; turn++) {
          splits.push_back(emit(Op::Split, steps_.size() + 1));
          build(inner);
        }
        for (const size_t split : splits) {
          steps_[split].y = steps_.size();
        }
        return;
      }
    }
  }
};

}  // namespace subset

// std::nullopt when `source` is in the pattern subset, otherwise one sentence
// that says why not.
inline std::optional<std::string> checkpattern(const std::string& source) {
  try {
    subset::Reader(source).parse();
  } catch (const subset::Outside& outside) {
    return "pattern outside the subset: " + outside.what + " at " + std::to_string(outside.at) +
           ": /" + source + "/";
  }
  return std::nullopt;
}

}  // namespace omni

#endif  // VOXGIG_OMNI_PATTERN_HPP
