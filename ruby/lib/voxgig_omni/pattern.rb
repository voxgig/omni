# The pattern subset: its gate, and the pattern Regexp is handed.
#
# DOCS.md gives the grammar. A source and a text are read by UTF-16 unit, as
# a RegExp reads them: a character past the BMP is two.

require_relative 'util'

module VoxgigOmni
  module Pattern
    module_function

    U = VoxgigOmni::Util

    MAXCOUNT = 1000
    MAXDEPTH = 50

    DIGIT = [[0x30, 0x39]].freeze
    WORD = [[0x30, 0x39], [0x41, 0x5a], [0x5f, 0x5f], [0x61, 0x7a]].freeze
    SPACE = [[0x09, 0x0d], [0x20, 0x20], [0xa0, 0xa0], [0x1680, 0x1680], [0x2000, 0x200a],
             [0x2028, 0x2029], [0x202f, 0x202f], [0x205f, 0x205f], [0x3000, 0x3000],
             [0xfeff, 0xfeff]].freeze
    LINEEND = [[0x0a, 0x0a], [0x0d, 0x0d], [0x2028, 0x2029]].freeze

    # The set an escape names, by its small letter. The capital negates it.
    SETS = { 'd'.ord => DIGIT, 'w'.ord => WORD, 's'.ord => SPACE }.freeze
    CONTROL = { 't'.ord => 0x09, 'n'.ord => 0x0a, 'v'.ord => 0x0b, 'f'.ord => 0x0c, 'r'.ord => 0x0d }.freeze

    # What a backslash may stand before to mean the character itself. In a
    # class the hyphen joins them.
    SYNTAX = '^$\\.*+?()[]{}|/'.bytes.freeze

    # The bounds of a quantifier of one character. No upper bound is nil.
    BOUNDS = { '*'.ord => [0, nil], '+'.ord => [1, nil], '?'.ord => [0, 1] }.freeze

    NOCOUNT = 'a { that opens no count (write \\{)'.freeze

    WORDSET = '[0-9A-Za-z_]'.freeze

    # A boundary is spelled out: the one Regexp has follows every letter
    # Unicode has.
    AROUND = {
      false => "(?:(?<=#{WORDSET})(?!#{WORDSET})|(?<!#{WORDSET})(?=#{WORDSET}))",
      true => "(?:(?<=#{WORDSET})(?=#{WORDSET})|(?<!#{WORDSET})(?!#{WORDSET}))"
    }.freeze

    # Added to half of a character past the BMP, it gives where the half
    # stands in plane 15, so that a character of Regexp is one unit.
    HALF = 0xf0000 - 0xd800

    # Why a source is outside the subset, and at which unit.
    class Outside < StandardError
      attr_reader :what, :at

      def initialize(what, at)
        super("#{what} at #{at}")
        @what = what
        @at = at
      end
    end

    def ishigh(unit)
      unit.between?(0xd800, 0xdbff)
    end

    def ishalf(unit)
      unit.between?(0xd800, 0xdfff)
    end

    def complement(ranges)
      out = []
      from = 0
      ranges.each do |lo, hi|
        out << [from, lo - 1] if from < lo
        from = hi + 1
      end
      out << [from, 0xffff] if from <= 0xffff
      out
    end

    # The value of `count` hex digits at `at`, or -1.
    def hexval(src, at, count)
      val = 0
      count.times do |step|
        unit = src[at + step] || -1
        digit =
          if unit.between?(0x30, 0x39) then unit - 0x30
          elsif unit.between?(0x41, 0x46) then unit - 0x37
          elsif unit.between?(0x61, 0x66) then unit - 0x57
          else return -1
          end
        val = val * 16 + digit
      end
      val
    end

    # One source, read into a tree. A refusal is raised as Outside.
    class Reader
      attr_reader :pos

      def initialize(src)
        @src = src
        @pos = 0
        @depth = 0
      end

      def sees(char, offset = 0)
        @src[@pos + offset] == char.ord
      end

      def ended
        @src.length <= @pos
      end

      # One escaped character: its unit, or -1 when the escape names a set or
      # an assertion, which is left unread.
      def escapedchar(inclass)
        at = @pos - 1
        raise Outside.new('a backslash at the end', at) if ended

        unit = @src[@pos]
        if CONTROL.key?(unit)
          @pos += 1
          return CONTROL[unit]
        end
        if sees('x')
          val = Pattern.hexval(@src, @pos + 1, 2)
          raise Outside.new('\\x without two hex digits', at) if val.negative?

          @pos += 3
          return val
        end
        if sees('u')
          val = Pattern.hexval(@src, @pos + 1, 4)
          raise Outside.new('\\u without four hex digits', at) if val.negative?
          raise Outside.new('half of a character past the BMP', at) if Pattern.ishalf(val)

          @pos += 5
          return val
        end
        if SYNTAX.include?(unit) || (inclass && sees('-'))
          @pos += 1
          return unit
        end
        return -1 if SETS.key?(unit | 0x20)
        return -1 if !inclass && (sees('b') || sees('B'))

        if inclass && sees('b')
          @pos += 1
          return 0x08
        end

        # A character past the BMP is named whole: both of its units.
        named = Pattern.ishigh(unit) ? 0x10000 + ((unit - 0xd800) << 10) + (@src[@pos + 1] - 0xdc00) : unit
        raise Outside.new('the escape \\' + [named].pack('U'), at)
      end

      # One member of a class: a unit, or the ranges of a set.
      def member(opened)
        at = @pos
        raise Outside.new('a class that does not end', opened) if ended

        unit = @src[@pos]
        raise Outside.new('a [ in a class (write \\[)', at) if sees('[')
        raise Outside.new('a character past the BMP in a class', at) if Pattern.ishigh(unit)

        @pos += 1
        return unit unless unit == 0x5c

        got = escapedchar(true)
        return got unless got.negative?

        name = @src[@pos]
        @pos += 1
        ranges = SETS[name | 0x20]
        name == (name | 0x20) ? ranges : Pattern.complement(ranges)
      end

      def parseclass
        opened = @pos
        @pos += 1
        negated = false
        if sees('^')
          negated = true
          @pos += 1
        end
        ranges = []
        raise Outside.new('a class with no member, or with ] as its first', opened) if sees(']')

        first = true
        until sees(']')
          raise Outside.new('a class that does not end', opened) if ended

          if sees('-')
            # A hyphen stands for itself only as the first member or the last.
            if !first && !sees(']', 1)
              raise Outside.new('a hyphen in a class that is neither first, last nor between two characters', @pos)
            end

            @pos += 1
            ranges << [0x2d, 0x2d]
            first = false
            next
          end
          first = false

          at = @pos
          low = member(opened)
          if sees('-') && !sees(']', 1)
            raise Outside.new('a range from a class escape', at) unless low.is_a?(Integer)

            @pos += 1
            raise Outside.new('a class that does not end', opened) if ended
            raise Outside.new('a range to an unescaped hyphen', @pos) if sees('-')

            toat = @pos
            high = member(opened)
            raise Outside.new('a range to a class escape', toat) unless high.is_a?(Integer)
            raise Outside.new('a range out of order', at) if high < low

            ranges << [low, high]
            # What follows a range starts a new member, so a hyphen there would be a third end.
            raise Outside.new('a hyphen after a range', @pos) if sees('-') && !sees(']', 1)
          elsif low.is_a?(Integer)
            ranges << [low, low]
          else
            ranges.concat(low)
          end
        end
        @pos += 1
        [:class, ranges, negated]
      end

      # The digits at `scan`, read one by one: their value, or -1 for none,
      # and where they end. A fifth digit is refused unread.
      def number(scan, at)
        val = 0
        digits = 0
        while scan < @src.length && @src[scan].between?(0x30, 0x39)
          digits += 1
          raise Outside.new("a count past #{MAXCOUNT}", at) if digits > 4

          val = val * 10 + (@src[scan] - 0x30)
          scan += 1
        end
        [digits.positive? ? val : -1, scan]
      end

      # A count at `{`: {m}, {m,} or {m,n}, digits only. No upper bound is nil.
      def parsecount
        at = @pos
        low, scan = number(@pos + 1, at)
        raise Outside.new(NOCOUNT, at) if low.negative?

        high = low
        if @src[scan] == 0x2c
          scan += 1
          if @src[scan] == 0x7d
            high = nil
          else
            high, scan = number(scan, at)
            raise Outside.new(NOCOUNT, at) if high.negative?
          end
        end
        raise Outside.new(NOCOUNT, at) unless @src[scan] == 0x7d
        raise Outside.new('a count out of order', at) if !high.nil? && high < low
        raise Outside.new("a count past #{MAXCOUNT}", at) if MAXCOUNT < low || (!high.nil? && MAXCOUNT < high)

        @pos = scan + 1
        [low, high]
      end

      def parsegroup
        at = @pos
        @pos += 1
        if sees('?')
          raise Outside.new('a group that opens with (? and is not (?:', at) unless sees(':', 1)

          @pos += 2
        end
        @depth += 1
        raise Outside.new("groups nested past #{MAXDEPTH}", at) if MAXDEPTH < @depth

        inner = parsealt
        @depth -= 1
        raise Outside.new('a group that does not close', at) unless sees(')')

        @pos += 1
        [:group, inner]
      end

      def parseescape
        @pos += 1
        unit = escapedchar(false)
        return [:char, unit] unless unit.negative?

        name = @src[@pos]
        @pos += 1
        return [:boundary, false] if name == 'b'.ord
        return [:boundary, true] if name == 'B'.ord

        [:class, SETS[name | 0x20], name != (name | 0x20)]
      end

      def parseatom
        at = @pos
        return parsegroup if sees('(')
        return parseclass if sees('[')
        return parseescape if sees('\\')

        if sees('.') || sees('^') || sees('$')
          @pos += 1
          return [:class, LINEEND, true] if @src[at] == '.'.ord

          return @src[at] == '^'.ord ? [:start] : [:end]
        end
        raise Outside.new('a quantifier with nothing to repeat', at) if sees('*') || sees('+') || sees('?')
        raise Outside.new('a { with nothing to repeat (write \\{)', at) if sees('{')
        if sees('}') || sees(']')
          raise Outside.new("a #{@src[at].chr} that closes nothing (write it with a backslash)", at)
        end

        @pos += 1
        return [:char, @src[at]] unless Pattern.ishigh(@src[at])

        # Its two units, in order. A quantifier here would repeat the second alone.
        @pos += 1
        if sees('*') || sees('+') || sees('?') || sees('{')
          raise Outside.new('a quantifier on a character past the BMP (group it)', @pos)
        end

        [:seq, [[:char, @src[at]], [:char, @src[at + 1]]]]
      end

      def parseterm
        atom = parseatom
        at = @pos
        bounds = BOUNDS[@src[at]]
        if bounds
          @pos += 1
        elsif sees('{')
          bounds = parsecount
        else
          return atom
        end
        raise Outside.new('a quantifier on an assertion', at) if %i[start end boundary].include?(atom[0])
        if sees('?')
          raise Outside.new('a lazy quantifier (the greedy one matches the same texts)', @pos)
        end
        raise Outside.new('a quantifier on a quantifier', @pos) if sees('*') || sees('+') || sees('{')

        [:repeat, atom, bounds[0], bounds[1]]
      end

      def parseseq
        nodes = []
        nodes << parseterm until ended || sees('|') || sees(')')
        [:seq, nodes]
      end

      def parsealt
        branches = [parseseq]
        while sees('|')
          @pos += 1
          branches << parseseq
        end
        branches.length == 1 ? branches[0] : [:alt, branches]
      end
    end

    # Counts multiply through nesting, and the product has a ceiling of its own.
    def weigh(node, room)
      case node[0]
      when :repeat
        most = node[3].nil? ? node[2] : node[3]
        raise Outside.new("counts that multiply past #{MAXCOUNT}", 0) if room < most

        weigh(node[1], most.positive? ? room / most : room)
      when :group then weigh(node[1], room)
      when :seq, :alt then node[1].each { |kid| weigh(kid, room) }
      end
    end

    # The tree of a source in the subset. Any other source raises Outside.
    def parse(source)
      src = U.units(source)
      raise Outside.new('an empty pattern', 0) if src.empty?

      reader = Reader.new(src)
      root = reader.parsealt
      raise Outside.new('a ) that closes nothing', reader.pos) unless reader.ended

      weigh(root, MAXCOUNT)
      root
    end

    def one(value)
      alnum = value.between?(0x30, 0x39) || value.between?(0x41, 0x5a) || value.between?(0x61, 0x7a)
      alnum ? value.chr : format('\\u{%X}', value)
    end

    def span(low, high)
      low == high ? one(low) : one(low) + '-' + one(high)
    end

    # The ranges of a class in order, those that meet made one: Ruby warns of
    # a class that names a character twice.
    def merged(ranges)
      out = []
      ranges.sort.each do |lo, hi|
        if out.empty? || out[-1][1] + 1 < lo
          out << [lo, hi]
        elsif out[-1][1] < hi
          out[-1] = [out[-1][0], hi]
        end
      end
      out
    end

    # The ranges of a class, with the halves among them moved as a text's are.
    def spans(ranges)
      merged(ranges).map do |lo, hi|
        out = +''
        out << span(lo, [hi, 0xd7ff].min) if lo <= 0xd7ff
        out << span([lo, 0xd800].max + HALF, [hi, 0xdfff].min + HALF) if 0xd800 <= hi && lo <= 0xdfff
        out << span([lo, 0xe000].max, hi) if 0xe000 <= hi
        out
      end.join
    end

    def count(low, high)
      return '*' if low.zero? && high.nil?
      return '+' if low == 1 && high.nil?
      return '?' if low.zero? && high == 1
      return "{#{low}}" if low == high

      high.nil? ? "{#{low},}" : "{#{low},#{high}}"
    end

    # Whether a node is one repeat and nothing more, through its groups.
    def lone(node)
      case node[0]
      when :repeat then true
      when :group then lone(node[1])
      when :seq then node[1].length == 1 && lone(node[1][0])
      else false
      end
    end

    def write(node)
      case node[0]
      when :char then one(ishalf(node[1]) ? node[1] + HALF : node[1])
      when :class then '[' + (node[2] ? '^' : '') + spans(node[1]) + ']'
      when :start then '\\A'
      when :end then '\\z'
      when :boundary then AROUND[node[1]]
      when :group then '(?:' + write(node[1]) + ')'
      when :seq then node[1].map { |kid| write(kid) }.join
      when :alt then node[1].map { |kid| write(kid) }.join('|')
      else
        _, inner, low, high = node
        body = %i[char class group].include?(inner[0]) ? write(inner) : '(?:' + write(inner) + ')'
        # Ruby rewrites a repeat that holds nothing but a repeat, and warns
        # of it. An empty group keeps the two apart.
        body = '(?:' + body + '(?:))' if lone(inner)
        body + count(low, high)
      end
    end

    # The tree written out for Regexp, so that none of its own readings of an
    # escape, a class or a brace reaches the answer.
    def emit(root)
      # One group, so that an alternation at the top stays whole.
      '(?:' + write(root) + ')'
    end

    # The text as Regexp is handed it: one character a unit, with half of a
    # character past the BMP where the written pattern looks for it.
    def maptext(text)
      U.units(text).map { |unit| ishalf(unit) ? unit + HALF : unit }.pack('U*')
    end

    # The sentence holds the source as it was handed in, byte for byte.
    def refused(reason, source)
      (reason.b << ': /' << source.b << '/').force_encoding(Encoding::UTF_8)
    end

    def sentence(refusal, source)
      refused("pattern outside the subset: #{refusal.what} at #{refusal.at}", source)
    end

    # Nothing when the source is in the subset, otherwise one sentence that
    # says why not. It never raises.
    def checkpattern(source)
      parse(source)
      nil
    rescue Outside => e
      sentence(e, source)
    end

    # Whether the pattern is found anywhere in the text, or one sentence where
    # the gate or the engine refuses it.
    def search(source, text)
      written = emit(parse(source))
      mapped = maptext(text)
      begin
        Regexp.new(written).match?(mapped)
      rescue RegexpError
        refused('pattern the engine refuses', source)
      end
    rescue Outside => e
      sentence(e, source)
    end

    private_constant :Outside, :Reader
  end
end
