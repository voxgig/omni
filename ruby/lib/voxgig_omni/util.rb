# Omni internal JSON utilities.
#
# This module is deliberately self-contained: the omni runner must be able
# to test *any* library, including libraries that provide these same
# operations, so it can never borrow them from the system under test.
# Zero third-party dependencies, by design.

module VoxgigOmni
  NULLMARK = '__NULL__'     # Value is JSON null.
  UNDEFMARK = '__UNDEF__'   # Value is not present (thus, undefined).
  EXISTSMARK = '__EXISTS__' # Value exists (not undefined).

  # Ruby has no `undefined`, so absence needs its own marker.
  class AbsentClass
    def to_s
      'ABSENT'
    end

    def inspect
      'ABSENT'
    end
  end

  ABSENT = AbsentClass.new

  module Util
    module_function

    # A map (JSON object)?
    def ismap(val)
      val.is_a?(Hash)
    end

    # A list (JSON array)?
    def islist(val)
      val.is_a?(Array)
    end

    # A container (map or list)?
    def isnode(val)
      ismap(val) || islist(val)
    end

    # A JSON number? Booleans are not numbers.
    def isnum(val)
      val.is_a?(Numeric) && !val.is_a?(TrueClass) && !val.is_a?(FalseClass)
    end

    # Deep copy a JSON value. Other values pass through by reference.
    def clone(val)
      return val.map { |entry| clone(entry) } if islist(val)

      if ismap(val)
        out = {}
        val.each { |key, subval| out[key] = clone(subval) }
        return out
      end

      val
    end

    # Read a value by path. Returns ABSENT when any step is missing.
    def getpath(val, path)
      current = val

      path.each do |part|
        if islist(current)
          index = part.is_a?(Integer) ? part : Integer(part.to_s, exception: false)
          return ABSENT if index.nil? || index.negative? || index >= current.length

          current = current[index]
        elsif ismap(current)
          key = part.to_s
          return ABSENT unless current.key?(key)

          current = current[key]
        else
          return ABSENT
        end
      end

      current
    end

    # Depth-first walk: children first, then the containing node.
    def walk(val, apply, key = nil, parent = nil, path = nil)
      curpath = path || []

      if isnode(val)
        if islist(val)
          val.each_index do |index|
            val[index] = walk(val[index], apply, index, val, curpath + [index])
          end
        else
          val.keys.each do |childkey|
            val[childkey] = walk(val[childkey], apply, childkey, val, curpath + [childkey])
          end
        end
      end

      apply.call(key, val, parent, curpath)
    end

    # Deep structural equality: numbers by value, bools never numbers.
    def deepequal(a, b)
      return true if a.equal?(b)

      abool = a.is_a?(TrueClass) || a.is_a?(FalseClass)
      bbool = b.is_a?(TrueClass) || b.is_a?(FalseClass)
      return a == b if abool || bbool

      # NaN equals NaN: deepequal is structural, not IEEE (as canonical).
      if isnum(a) && isnum(b)
        return true if a.is_a?(Float) && a.nan? && b.is_a?(Float) && b.nan?

        return a == b
      end

      return a.equal?(b) if a.nil? || b.nil? || a.equal?(ABSENT) || b.equal?(ABSENT)

      if islist(a) && islist(b)
        return false if a.length != b.length

        return a.each_index.all? { |i| deepequal(a[i], b[i]) }
      end

      if ismap(a) && ismap(b)
        return false if a.length != b.length

        return a.all? { |key, val| b.key?(key) && deepequal(val, b[key]) }
      end

      return false if islist(a) != islist(b) || ismap(a) != ismap(b)

      a == b
    end

    # Render a number the same way in every port: 5.0 prints as 5.
    def numstr(val)
      if val.is_a?(Float)
        return 'null' if val.nan? || val.infinite?
        return val.to_i.to_s if val == val.to_i && val.abs < 2**53

        return jsnum(val)
      end

      val.to_s
    end

    # Lay a float out as JavaScript's String(val) does: to_s writes 1.0e-07.
    def jsnum(val)
      mantissa, exp = val.abs.to_s.split('e')
      whole, frac = mantissa.split('.')
      all = whole + frac.to_s
      digits = all.sub(/\A0+/, '')
      point = whole.length + exp.to_i - (all.length - digits.length)
      digits = digits.sub(/0+\z/, '')
      count = digits.length
      sign = val.negative? ? '-' : ''

      return sign + digits + '0' * (point - count) if count <= point && point <= 21
      return sign + digits[0, point] + '.' + digits[point..] if point.positive? && point <= 21
      return sign + '0.' + '0' * -point + digits if point > -6 && point <= 0

      mantissa = digits[0] + (count > 1 ? '.' + digits[1..] : '')
      sign + mantissa + (point < 1 ? 'e-' : 'e+') + (point - 1).abs.to_s
    end

    # A text as it is read: its bytes as UTF-8, whatever encoding it names,
    # and a run of them that is no UTF-8 as one U+FFFD.
    def astext(text)
      text = text.b.force_encoding(Encoding::UTF_8) unless text.encoding == Encoding::UTF_8
      text.valid_encoding? ? text : text.scrub("\uFFFD")
    end

    # The UTF-16 code units of a text: a character past the BMP is two.
    def units(text)
      out = []
      astext(text).each_codepoint do |code|
        if code < 0x10000
          out << code
        else
          out << 0xd800 + ((code - 0x10000) >> 10) << 0xdc00 + (code & 0x3ff)
        end
      end
      out
    end

    def quote(val)
      out = +'"'
      astext(val.to_s).each_char do |char|
        out << case char
               when '"' then '\\"'
               when '\\' then '\\\\'
               when "\n" then '\\n'
               when "\r" then '\\r'
               when "\t" then '\\t'
               else
                 char.ord < 0x20 ? format('\\u%04x', char.ord) : char
               end
      end
      out << '"'
      out
    end

    # Compact JSON text with map keys sorted, identical in every port.
    # `seen` holds the ancestors of `val` only, so a cycle renders as
    # "[Circular]" while a value shared by two siblings renders in full.
    def jsonstr(val, seen = nil)
      return 'undefined' if val.equal?(ABSENT)
      return 'null' if val.nil?
      return val ? 'true' : 'false' if val.is_a?(TrueClass) || val.is_a?(FalseClass)
      return quote(val) if val.is_a?(String)
      return numstr(val) if isnum(val)

      if islist(val) || ismap(val)
        seen ||= {}.compare_by_identity
        return quote('[Circular]') if seen.key?(val)

        seen[val] = true
        out =
          if islist(val)
            '[' + val.map { |entry| jsonstr(entry, seen) }.join(',') + ']'
          else
            # By UTF-16 unit, as the canonical sorts: a key past the BMP
            # comes before one from U+E000 up.
            keys = val.keys.map(&:to_s).sort_by { |key| units(key) }
            '{' + keys.map { |key| quote(key) + ':' + jsonstr(val[key], seen) }.join(',') + '}'
          end
        seen.delete(val)
        return out
      end

      return '[Function]' if val.is_a?(Proc) || val.is_a?(Method)

      quote(val.to_s)
    end

    # Strings verbatim, everything else as compact JSON.
    def stringify(val)
      val.is_a?(String) ? val : jsonstr(val)
    end

    # Render a path as a dotted string.
    def pathify(path)
      (path || []).map(&:to_s).join('.')
    end
  end
end
