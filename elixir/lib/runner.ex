# Omni: the shared multi-language test runner (Elixir port).
#
# Port of the canonical TypeScript implementation
# (typescript/src/Runner.ts). Behaviour must match, case for case.

defmodule Voxgig.Omni.OmniError do
  @moduledoc """
  A test failure (or a malformed spec). Distinct from an exception raised
  by the subject under test, which is a candidate for an `err` expectation.
  """
  defexception [:message, :entry]
end

defmodule Voxgig.Omni.Pattern do
  @moduledoc """
  The pattern subset: its gate, and the pattern that `:re` is handed.

  DOCS.md gives the grammar. A source and a text are read by UTF-16 unit, as
  a RegExp reads them: a character past the BMP is two.
  """

  alias Voxgig.Omni.Util, as: U

  @maxcount 1000
  @maxdepth 50

  @digit [{0x30, 0x39}]
  @word [{0x30, 0x39}, {0x41, 0x5A}, {0x5F, 0x5F}, {0x61, 0x7A}]
  @space [
    {0x09, 0x0D},
    {0x20, 0x20},
    {0xA0, 0xA0},
    {0x1680, 0x1680},
    {0x2000, 0x200A},
    {0x2028, 0x2029},
    {0x202F, 0x202F},
    {0x205F, 0x205F},
    {0x3000, 0x3000},
    {0xFEFF, 0xFEFF}
  ]
  @lineend [{0x0A, 0x0A}, {0x0D, 0x0D}, {0x2028, 0x2029}]

  @control %{?t => 0x09, ?n => 0x0A, ?v => 0x0B, ?f => 0x0C, ?r => 0x0D}

  # What a backslash may stand before to mean the character itself. In a
  # class the hyphen joins them.
  @syntax [?^, ?$, ?\\, ?., ?*, ?+, ??, ?(, ?), ?[, ?], ?{, ?}, ?|, ?/]

  @quantifier [?*, ?+, ??, ?{]
  @nocount "a { that opens no count (write \\{)"

  # A boundary is spelled out: under `:unicode` the one the engine has takes
  # the letters of Latin-1.
  @wordset "[0-9A-Za-z_]"
  @boundary "(?:(?<=#{@wordset})(?!#{@wordset})|(?<!#{@wordset})(?=#{@wordset}))"
  @notboundary "(?:(?<=#{@wordset})(?=#{@wordset})|(?<!#{@wordset})(?!#{@wordset}))"

  defguardp ishigh(unit) when unit in 0xD800..0xDBFF
  defguardp ishalf(unit) when unit in 0xD800..0xDFFF

  # A refusal leaves the gate at once, from whatever depth.
  defp refuse(what, at), do: throw({:outside, what, at})

  # What a set leaves of the units.
  defp complement(ranges) do
    from = [0 | Enum.map(ranges, fn {_low, high} -> high + 1 end)]
    to = Enum.map(ranges, fn {low, _high} -> low - 1 end) ++ [0xFFFF]
    Enum.zip(from, to)
  end

  # The value of so many hex digits and what follows them, or nil.
  defp hexval(src, 0, val), do: {val, src}

  defp hexval([c | rest], left, val) when c in ?0..?9,
    do: hexval(rest, left - 1, val * 16 + c - ?0)

  defp hexval([c | rest], left, val) when c in ?A..?F,
    do: hexval(rest, left - 1, val * 16 + c - ?A + 10)

  defp hexval([c | rest], left, val) when c in ?a..?f,
    do: hexval(rest, left - 1, val * 16 + c - ?a + 10)

  defp hexval(_src, _left, _val), do: nil

  # Each reader below takes the units left and the index of the first, and
  # answers with what it read, the units left and the index again.

  # What an escape names. `at` is its backslash, which has been read.
  defp escape([], at, _inclass), do: refuse("a backslash at the end", at)

  defp escape([name | rest], at, _inclass) when name in [?t, ?n, ?v, ?f, ?r],
    do: {{:char, @control[name]}, rest, at + 2}

  defp escape([?x | rest], at, _inclass) do
    case hexval(rest, 2, 0) do
      nil -> refuse("\\x without two hex digits", at)
      {val, rest} -> {{:char, val}, rest, at + 4}
    end
  end

  defp escape([?u | rest], at, _inclass) do
    case hexval(rest, 4, 0) do
      nil -> refuse("\\u without four hex digits", at)
      {val, _rest} when ishalf(val) -> refuse("half of a character past the BMP", at)
      {val, rest} -> {{:char, val}, rest, at + 6}
    end
  end

  defp escape([mark | rest], at, _inclass) when mark in @syntax,
    do: {{:char, mark}, rest, at + 2}

  defp escape([?- | rest], at, true), do: {{:char, ?-}, rest, at + 2}
  defp escape([?d | rest], at, _inclass), do: {{:class, @digit, false}, rest, at + 2}
  defp escape([?D | rest], at, _inclass), do: {{:class, @digit, true}, rest, at + 2}
  defp escape([?w | rest], at, _inclass), do: {{:class, @word, false}, rest, at + 2}
  defp escape([?W | rest], at, _inclass), do: {{:class, @word, true}, rest, at + 2}
  defp escape([?s | rest], at, _inclass), do: {{:class, @space, false}, rest, at + 2}
  defp escape([?S | rest], at, _inclass), do: {{:class, @space, true}, rest, at + 2}
  defp escape([?b | rest], at, false), do: {{:boundary, false}, rest, at + 2}
  defp escape([?B | rest], at, false), do: {{:boundary, true}, rest, at + 2}
  defp escape([?b | rest], at, true), do: {{:char, 0x08}, rest, at + 2}

  # A character past the BMP is named whole: both of its units.
  defp escape([high, low | _], at, _inclass) when ishigh(high) do
    char = 0x10000 + (high - 0xD800) * 0x400 + low - 0xDC00
    refuse("the escape \\" <> <<char::utf8>>, at)
  end

  defp escape([unit | _], at, _inclass), do: refuse("the escape \\" <> <<unit::utf8>>, at)

  # One member of a class: a unit, or the ranges of a set.
  defp member([], _at, opened), do: refuse("a class that does not end", opened)
  defp member([?[ | _], at, _opened), do: refuse("a [ in a class (write \\[)", at)

  defp member([high | _], at, _opened) when ishigh(high),
    do: refuse("a character past the BMP in a class", at)

  defp member([?\\ | rest], at, _opened) do
    case escape(rest, at, true) do
      {{:char, unit}, rest, at} -> {unit, rest, at}
      {{:class, ranges, false}, rest, at} -> {ranges, rest, at}
      {{:class, ranges, true}, rest, at} -> {complement(ranges), rest, at}
    end
  end

  defp member([unit | rest], at, _opened), do: {unit, rest, at + 1}

  # The second end of a range.
  defp rangeend([?- | _], at, _opened), do: refuse("a range to an unescaped hyphen", at)

  defp rangeend(src, at, opened) do
    case member(src, at, opened) do
      {ranges, _rest, _at} when is_list(ranges) -> refuse("a range to a class escape", at)
      read -> read
    end
  end

  # Whether a hyphen stands here that is not the last member of its class.
  defp joins([?-, ?] | _]), do: false
  defp joins([?- | _]), do: true
  defp joins(_src), do: false

  # The members of a class up to its bracket, as ranges. `read` holds those
  # read so far, last first.
  defp members([?] | rest], at, _opened, read), do: {Enum.reverse(read), rest, at + 1}

  # A hyphen stands for itself only as the first member or the last.
  defp members([?- | rest] = src, at, opened, read) do
    if [] != read and joins(src) do
      refuse(
        "a hyphen in a class that is neither first, last nor between two characters",
        at
      )
    end

    members(rest, at + 1, opened, [{?-, ?-} | read])
  end

  defp members(src, at, opened, read) do
    {low, rest, next} = member(src, at, opened)

    cond do
      joins(rest) and is_list(low) ->
        refuse("a range from a class escape", at)

      joins(rest) ->
        {high, rest, past} = rangeend(tl(rest), next + 1, opened)
        if high < low, do: refuse("a range out of order", at)
        # What follows a range starts a new member, so a hyphen there would
        # be a third end.
        if joins(rest), do: refuse("a hyphen after a range", past)
        members(rest, past, opened, [{low, high} | read])

      is_list(low) ->
        members(rest, next, opened, Enum.reverse(low, read))

      true ->
        members(rest, next, opened, [{low, low} | read])
    end
  end

  defp parseclass([?^ | rest], at, opened, false), do: parseclass(rest, at + 1, opened, true)

  defp parseclass([?] | _], _at, opened, _negated),
    do: refuse("a class with no member, or with ] as its first", opened)

  defp parseclass(src, at, opened, negated) do
    {ranges, rest, at} = members(src, at, opened, [])
    {{:class, ranges, negated}, rest, at}
  end

  # The digits of a bound, read one by one. A fifth is refused unread.
  defp number(src, at, opened, digits \\ 0, val \\ 0)

  defp number([digit | _], _at, opened, 4, _val) when digit in ?0..?9,
    do: refuse("a count past #{@maxcount}", opened)

  defp number([digit | rest], at, opened, digits, val) when digit in ?0..?9,
    do: number(rest, at + 1, opened, digits + 1, val * 10 + digit - ?0)

  defp number(_src, _at, opened, 0, _val), do: refuse(@nocount, opened)
  defp number(src, at, _opened, _digits, val), do: {val, src, at}

  # A count: {m}, {m,} or {m,n}, digits only. No upper bound is nil.
  defp parsecount(src, opened) do
    {low, rest, at} = number(src, opened + 1, opened)

    {high, rest, at} =
      case rest do
        [?,, ?} | _] -> {nil, tl(rest), at + 1}
        [?, | rest] -> number(rest, at + 1, opened)
        _ -> {low, rest, at}
      end

    most = high || low

    cond do
      [] == rest or ?} != hd(rest) -> refuse(@nocount, opened)
      most < low -> refuse("a count out of order", opened)
      @maxcount < most -> refuse("a count past #{@maxcount}", opened)
      true -> {{low, high}, tl(rest), at + 1}
    end
  end

  # The bounds of a quantifier, or nil where none stands.
  defp bounds([?* | rest], at), do: {{0, nil}, rest, at + 1}
  defp bounds([?+ | rest], at), do: {{1, nil}, rest, at + 1}
  defp bounds([?? | rest], at), do: {{0, 1}, rest, at + 1}
  defp bounds([?{ | rest], at), do: parsecount(rest, at)
  defp bounds(_src, _at), do: nil

  defp parsegroup(_src, _at, opened, @maxdepth),
    do: refuse("groups nested past #{@maxdepth}", opened)

  defp parsegroup(src, at, opened, depth) do
    case parsealt(src, at, depth + 1, []) do
      {inner, [?) | rest], at} -> {{:group, inner}, rest, at + 1}
      _ -> refuse("a group that does not close", opened)
    end
  end

  defp parseatom([?(, ??, ?: | rest], at, depth), do: parsegroup(rest, at + 3, at, depth)

  defp parseatom([?(, ?? | _], at, _depth),
    do: refuse("a group that opens with (? and is not (?:", at)

  defp parseatom([?( | rest], at, depth), do: parsegroup(rest, at + 1, at, depth)
  defp parseatom([?[ | rest], at, _depth), do: parseclass(rest, at + 1, at, false)
  defp parseatom([?\\ | rest], at, _depth), do: escape(rest, at, false)

  defp parseatom([?{ | _], at, _depth), do: refuse("a { with nothing to repeat (write \\{)", at)

  defp parseatom([mark | _], at, _depth) when mark in @quantifier,
    do: refuse("a quantifier with nothing to repeat", at)

  defp parseatom([mark | _], at, _depth) when mark in [?}, ?]],
    do: refuse("a #{<<mark>>} that closes nothing (write it with a backslash)", at)

  defp parseatom([?. | rest], at, _depth), do: {{:class, @lineend, true}, rest, at + 1}
  defp parseatom([?^ | rest], at, _depth), do: {:start, rest, at + 1}
  defp parseatom([?$ | rest], at, _depth), do: {:end, rest, at + 1}

  # The two units of a character past the BMP, in order. A quantifier here
  # would repeat the second alone.
  defp parseatom([high, _low, mark | _], at, _depth) when ishigh(high) and mark in @quantifier,
    do: refuse("a quantifier on a character past the BMP (group it)", at + 2)

  defp parseatom([high, low | rest], at, _depth) when ishigh(high),
    do: {{:seq, [{:char, high}, {:char, low}]}, rest, at + 2}

  defp parseatom([unit | rest], at, _depth), do: {{:char, unit}, rest, at + 1}

  defp parseterm(src, at, depth) do
    {atom, rest, next} = parseatom(src, at, depth)

    case bounds(rest, next) do
      nil ->
        {atom, rest, next}

      {{low, high}, rest, past} ->
        if atom in [:start, :end, {:boundary, false}, {:boundary, true}] do
          refuse("a quantifier on an assertion", next)
        end

        case rest do
          [?? | _] ->
            refuse("a lazy quantifier (the greedy one matches the same texts)", past)

          [mark | _] when mark in @quantifier ->
            refuse("a quantifier on a quantifier", past)

          _ ->
            {{:repeat, atom, low, high}, rest, past}
        end
    end
  end

  defp parseseq([next | _] = src, at, depth, read) when next not in [?|, ?)] do
    {node, rest, at} = parseterm(src, at, depth)
    parseseq(rest, at, depth, [node | read])
  end

  defp parseseq(src, at, _depth, read), do: {{:seq, Enum.reverse(read)}, src, at}

  defp parsealt(src, at, depth, read) do
    case parseseq(src, at, depth, []) do
      {branch, [?| | rest], at} -> parsealt(rest, at + 1, depth, [branch | read])
      {branch, rest, at} -> {{:alt, Enum.reverse([branch | read])}, rest, at}
    end
  end

  # Counts multiply through nesting, and the product has a ceiling of its own.
  defp weigh({:repeat, inner, low, high}, room) do
    most = high || low
    if room < most, do: refuse("counts that multiply past #{@maxcount}", 0)
    weigh(inner, if(0 < most, do: div(room, most), else: room))
  end

  defp weigh({:group, inner}, room), do: weigh(inner, room)

  defp weigh({kind, nodes}, room) when kind in [:seq, :alt],
    do: Enum.each(nodes, &weigh(&1, room))

  defp weigh(_node, _room), do: :ok

  # The tree of a source in the subset. Any other source is thrown out.
  defp parse(source) do
    src = U.units(source)
    if [] == src, do: refuse("an empty pattern", 0)
    {root, rest, at} = parsealt(src, 0, 0, [])
    if [] != rest, do: refuse("a ) that closes nothing", at)
    weigh(root, @maxcount)
    root
  end

  # Half of a character past the BMP stands in plane 15, in the pattern and
  # the text alike, so that a character of the engine is one unit.
  defp moved(unit) when ishalf(unit), do: unit - 0xD800 + 0xF0000
  defp moved(unit), do: unit

  defp one(unit) when unit in ?0..?9 or unit in ?A..?Z or unit in ?a..?z, do: <<unit>>
  defp one(unit), do: "\\x{" <> Integer.to_string(moved(unit), 16) <> "}"

  # A range is cut where the halves begin and end.
  defp span({low, high}) do
    for {from, to} <- [{0, 0xD7FF}, {0xD800, 0xDFFF}, {0xE000, 0xFFFF}],
        low <= to and from <= high do
      first = max(low, from)
      last = min(high, to)
      if first == last, do: one(first), else: [one(first), "-", one(last)]
    end
  end

  defp count(0, nil), do: "*"
  defp count(1, nil), do: "+"
  defp count(0, 1), do: "?"
  defp count(low, low), do: "{#{low}}"
  defp count(low, high), do: "{#{low},#{high}}"

  # A tree written out for the engine, so that none of its own readings of an
  # escape, a class or a brace reaches the answer.
  defp write({:char, unit}), do: one(unit)
  defp write({:class, ranges, false}), do: ["[", Enum.map(ranges, &span/1), "]"]
  defp write({:class, ranges, true}), do: ["[^", Enum.map(ranges, &span/1), "]"]
  defp write(:start), do: "\\A"
  defp write(:end), do: "\\z"
  defp write({:boundary, false}), do: @boundary
  defp write({:boundary, true}), do: @notboundary
  defp write({:group, inner}), do: ["(?:", write(inner), ")"]
  defp write({:seq, nodes}), do: Enum.map(nodes, &write/1)
  defp write({:alt, branches}), do: branches |> Enum.map(&write/1) |> Enum.intersperse("|")
  defp write({:repeat, inner, low, high}), do: [write(inner), count(low, high)]

  # One group, so that an alternation at the top stays whole.
  defp emit(root), do: ["(?:", write(root), ")"]

  # The text as the engine is handed it: one character a unit.
  defp maptext(text), do: for(unit <- U.units(text), into: <<>>, do: <<moved(unit)::utf8>>)

  defp sentence(what, at, source),
    do: "pattern outside the subset: #{what} at #{at}: /#{source}/"

  @doc """
  Nothing when the source is in the subset, otherwise one sentence that says
  why not. It never raises.
  """
  def checkpattern(source) do
    parse(source)
    nil
  catch
    {:outside, what, at} -> sentence(what, at, source)
  end

  @doc """
  Whether the pattern is found anywhere in the text, or a sentence: the
  gate's for a source outside the subset, or that the engine gives no answer.
  """
  def search(source, text) do
    pattern = emit(parse(source))

    case :re.run(maptext(text), pattern, [:unicode, :report_errors, capture: :none]) do
      :match -> true
      :nomatch -> false
      # It compiles a pattern up to a size of its own, and gives up on a
      # match that backtracks too often.
      {:error, _} -> "pattern the engine refuses: /#{source}/"
    end
  catch
    {:outside, what, at} -> sentence(what, at, source)
  end
end

defmodule Voxgig.Omni.Runner do
  @moduledoc "The omni test runner."

  alias Voxgig.Omni.OmniError
  alias Voxgig.Omni.Json
  alias Voxgig.Omni.Pattern
  alias Voxgig.Omni.Util, as: U

  @doc """
  The newest spec format version this runner understands. A spec with no
  OMNI block is version 0: the original, lenient format, frozen forever.
  Version 1 turns on strict entry validation (see checkentry/3).
  """
  def specversion, do: 1

  @doc """
  Capability strings this runner supports beyond the version baseline. A
  spec's OMNI.requires list is checked against this: an unknown capability
  refuses the spec loudly at load time, instead of a lagging port silently
  mis-running it. A spec turns each on only by requiring it.
  """
  def capabilities, do: ["ctxargs", "fn", "wait"]

  # The complete set of fields an entry may carry. Under version 1 anything
  # else is an error: an unrecognised key is almost always a typo'd
  # assertion, and a typo'd assertion is a test that silently stopped
  # testing.
  @entryfields ~w(in args ctx out err match client id doc)

  # Entry fields a capability adds, permitted only in a spec that requires it.
  @capfields %{"fn" => "fn", "wait" => "wait"}

  @doc "Load a spec: a path to a JSON file."
  def loadspec(path) do
    case File.read(path) do
      {:ok, text} -> Json.parse(text)
      {:error, _} -> raise OmniError, message: "omni: cannot read spec: #{path}"
    end
  end

  # Read the spec's format version from its optional top-level OMNI block,
  # and refuse a spec this runner cannot faithfully run: a version newer
  # than specversion/0, or a required capability not in capabilities/0.
  defp resolveversion(alltests) do
    hasomni = U.ismap(alltests) and Map.has_key?(alltests, "OMNI")

    if not hasomni do
      0
    else
      meta = Map.get(alltests, "OMNI")
      version = U.get(meta, "version")
      numversion = if U.isnum(version), do: version / 1, else: nil

      if not U.ismap(meta) or is_nil(numversion) or Float.round(numversion) != numversion do
        raise OmniError, message: "omni: malformed OMNI version block"
      end

      if version < 0 or specversion() < version do
        raise OmniError, message: "omni: unsupported spec version: #{U.stringify(version)}"
      end

      if U.has(meta, "requires") do
        requires = U.get(meta, "requires")

        if not U.islist(requires) do
          raise OmniError, message: "omni: malformed OMNI requires list"
        end

        Enum.each(requires, fn cap ->
          if not (U.isstr(cap) and cap in capabilities()) do
            raise OmniError,
              message: "omni: spec requires unsupported capability: #{U.stringify(cap)}"
          end
        end)
      end

      version
    end
  end

  # The capabilities a spec requires, which resolveversion has already
  # checked against capabilities/0.
  defp resolverequires(alltests) do
    requires = U.get(U.get(alltests, "OMNI"), "requires")
    if U.islist(requires), do: requires, else: []
  end

  # Strict entry validation, applied when the spec declares version 1 or
  # later. The lenient format converts each of these mistakes into a
  # silent pass or a dead field; here they fail with the entry named.
  defp checkentry(label, index, entry, requires) do
    if not U.ismap(entry) do
      raise fail(label, index, entry, "entry is not a map", nil, nil)
    end

    Enum.each(Map.keys(entry), fn key ->
      capfield = Map.has_key?(@capfields, key) and Map.get(@capfields, key) in requires

      if key not in @entryfields and not capfield do
        raise fail(label, index, entry, "unknown entry field: #{key}", nil, nil)
      end
    end)

    if "ctxargs" in requires do
      if Map.has_key?(entry, "in") and
           (Map.has_key?(entry, "args") or Map.has_key?(entry, "ctx")) do
        raise fail(label, index, entry, "entry has in beside args or ctx", nil, nil)
      end
    else
      argsources = Enum.count(["in", "args", "ctx"], &Map.has_key?(entry, &1))

      if argsources > 1 do
        raise fail(label, index, entry, "entry has more than one of in, args, ctx", nil, nil)
      end
    end

    fnname = U.get(entry, "fn")

    if Map.has_key?(entry, "fn") and not (U.isstr(fnname) and "" != fnname) do
      raise fail(label, index, entry, "entry fn is not a name", nil, nil)
    end

    if Map.has_key?(entry, "wait") and not iswait(U.get(entry, "wait")) do
      raise fail(label, index, entry, "entry wait has no cause", nil, nil)
    end

    entryerr = U.get(entry, "err")

    if not U.isnone(entryerr) and Map.has_key?(entry, "out") do
      raise fail(label, index, entry, "entry has both err and out", nil, nil)
    end

    if Map.has_key?(entry, "id") and not U.isstr(U.get(entry, "id")) do
      raise fail(label, index, entry, "entry id is not a string", nil, nil)
    end
  end

  # Validate a version-1 group up front, against the AUTHORED entries -
  # null-normalisation would otherwise rewrite an authored null (e.g.
  # id: null) into a sentinel string and hide it from validation. A
  # malformed spec is a spec error, not a test result, so it fails
  # before any subject runs.
  defp checkset(label, testspec, normalset, requires) do
    origset =
      if U.ismap(testspec) and U.islist(U.get(testspec, "set")) do
        U.get(testspec, "set")
      else
        normalset
      end

    emptyflag = if U.ismap(testspec), do: U.get(testspec, "empty"), else: U.absent()

    if [] == origset and true != emptyflag do
      raise OmniError, message: "omni: empty test set: #{label}"
    end

    origset
    |> Enum.with_index()
    |> Enum.each(fn {entry, index} -> checkentry(label, index, entry, requires) end)
  end

  @doc "Find `primary.<name>`, then `<name>`, then the whole spec."
  def resolvespec(name, alltests) do
    primary = U.get(U.get(alltests, "primary"), name)
    section = U.get(alltests, name)

    cond do
      is_nil(name) or "" == name -> alltests
      not U.isabsent(primary) -> primary
      not U.isabsent(section) -> section
      true -> alltests
    end
  end

  @doc "Nulls (and absent values) become NULLMARK. Always a fresh copy."
  def fixjson(val, donull) do
    cond do
      # Canonical returns the value UNCHANGED when donull is false
      # (typescript/src/Runner.ts): absent stays absent and nil stays nil.
      # Answering nil for both collapsed two states the corpus distinguishes,
      # so a subject that correctly returned nothing was compared against null
      # and marked wrong. Same defect the other ports carried (#17, #23, #25,
      # #26); this one was missed because no consumer had exercised it.
      U.isnone(val) -> if donull, do: U.nullmark(), else: val
      U.islist(val) -> Enum.map(val, &fixjson(&1, donull))
      U.ismap(val) -> Map.new(val, fn {key, entry} -> {key, fixjson(entry, donull)} end)
      true -> val
    end
  end

  @doc "The JSON form of an error: always at least {name,message}."
  def errify(err) when is_map(err) and not is_struct(err), do: Map.merge(%{"name" => "Error"}, err)

  def errify(err) do
    %{"name" => err.__struct__ |> Module.split() |> List.last(), "message" => errmessage(err)}
  end

  @doc """
  The error base a `match.err` sees: the provider's own, when it has one.

  A library whose errors carry a code reaches `match: {err: {code}}`
  through the provider's `:errify`, which REPLACES `errify/1` rather than
  adding to it.
  """
  def errbase(err, provider) do
    case is_map(provider) and Map.get(provider, :errify) do
      hook when is_function(hook, 1) -> hook.(err)
      _ -> errify(err)
    end
  end

  @doc "The message an `err` expectation matches."
  def errmessage(%{message: message}) when is_binary(message), do: message
  def errmessage(%{"message" => message}) when is_binary(message), do: message
  def errmessage(err) when is_exception(err), do: Exception.message(err)
  def errmessage(err), do: to_string(err)

  @doc """
  Nothing when the source is in the pattern subset, otherwise one sentence
  that says why not. It never raises.
  """
  def checkpattern(source), do: Pattern.checkpattern(source)

  @doc """
  Match one leaf: for a string, a /pattern/, or a substring that ignores the
  case of A to Z.
  """
  def matchval(check, base) do
    case matchleaf(check, base) do
      verdict when is_binary(verdict) -> raise OmniError, message: "omni: " <> verdict
      verdict -> verdict
    end
  end

  # The runner's own use of a want: a pattern that is refused fails the entry.
  defp found(label, index, entry, check, base) do
    case matchleaf(check, base) do
      verdict when is_binary(verdict) -> raise fail(label, index, entry, verdict, nil, nil)
      verdict -> verdict
    end
  end

  # The source of a want that is a pattern: it stands in slashes, with at
  # least one unit between them and no line end among them.
  defp sourceof(want) do
    if 2 < byte_size(want) and String.starts_with?(want, "/") and
         String.ends_with?(want, "/") and
         not String.contains?(want, ["\n", "\r", "\u2028", "\u2029"]) do
      binary_part(want, 1, byte_size(want) - 2)
    end
  end

  # Whether the want is found in the value, or one sentence for a pattern
  # that is refused.
  defp matchleaf(check, base) do
    want =
      if check == U.undefmark() or check == U.nullmark() do
        nil
      else
        check
      end

    cond do
      U.deepequal(check, base) ->
        true

      is_nil(want) ->
        U.isnone(base) or U.nullmark() == base

      # An empty want is not a wildcard: the empty string is a substring of
      # everything, so `match:{out:""}` (or `err:""`) would accept any value.
      U.isstr(want) and "" == want ->
        "" == base

      U.isstr(want) ->
        basestr = U.stringify(base)

        case sourceof(want) do
          nil -> String.contains?(String.downcase(basestr, :ascii), String.downcase(want, :ascii))
          source -> Pattern.search(source, basestr)
        end

      true ->
        U.deepequal(want, base)
    end
  end

  @doc "Convert NULLMARK sentinels back into real nulls."
  def nullmodifier(val) do
    cond do
      U.nullmark() == val -> nil
      U.isstr(val) -> String.replace(val, U.nullmark(), "null")
      true -> val
    end
  end

  @doc """
  Make a runner for a spec file path (or spec value) and a provider.

  Returns a function of `(name, store)` producing a run pack: a map with
  `:spec`, `:set`, `:runset`, `:runsetflags`, `:subject` and `:client`.
  """
  def make_runner(specref, provider \\ %{}) do
    alltests = if is_binary(specref), do: loadspec(specref), else: specref
    specversion = resolveversion(alltests)
    requires = resolverequires(alltests)

    fn name, store ->
      spec = resolvespec(name, alltests)
      clients = resolveclients(provider, spec, store)

      subject =
        case Map.get(provider, :subject) do
          nil -> nil
          resolve -> resolve.(name)
        end

      runpack = %{
        spec: spec,
        subject: subject,
        provider: provider,
        clients: clients,
        name: name,
        specversion: specversion,
        requires: requires,
        ctxargs: "ctxargs" in requires,
        fnon: "fn" in requires,
        waiton: "wait" in requires
      }

      runsetflags = fn testspec, flags, testsubject ->
        run_set_flags(runpack, testspec, flags, testsubject, false)
      end

      runsetflags_args = fn testspec, flags, testsubject ->
        run_set_flags(runpack, testspec, flags, testsubject, true)
      end

      %{
        spec: spec,
        subject: subject,
        client: provider,
        set: fn setname -> U.get(spec, setname) end,
        runsetflags: runsetflags,
        runsetflags_args: runsetflags_args,
        runset: fn testspec, testsubject -> runsetflags.(testspec, %{}, testsubject) end
      }
    end
  end

  # A spec may define clients that a given test run never references.
  defp resolveclients(provider, spec, store) do
    defclient = U.get(U.get(spec, "DEF"), "client")
    clientmaker = Map.get(provider, :client)

    if U.ismap(defclient) and not is_nil(clientmaker) do
      Map.new(defclient, fn {clientname, cdef} ->
        copts = U.get(U.get(cdef, "test"), "options")
        copts = if U.isabsent(copts), do: %{}, else: copts

        copts =
          case Map.get(provider, :inject) do
            nil -> copts
            inject -> if U.ismap(store), do: inject.(copts, store), else: copts
          end

        {clientname, clientmaker.(copts)}
      end)
    else
      %{}
    end
  end

  # `argsmode` selects the subject contract: a plain subject returns the
  # result, while an ARGS subject returns `{args, result}`.
  #
  # `match.args` asserts an IN-PLACE rewrite - `minor/setpath` in eight of its
  # nine entries, `merge/integrity` in all six - and nothing on the BEAM is
  # mutable, so a consumer holding a converted copy cannot write through the
  # argument list. Returning it is the only channel there is. omni-rust,
  # omni-cpp and omni-ocaml carry the same second entry point, for the same
  # reason; the dynamic ports need none, because the value is shared.
  defp run_set_flags(runpack, testspec, flags, testsubject, argsmode) do
    donull = Map.get(flags, :null, true)
    label = Map.get(flags, :name) || if("" == runpack.name, do: "set", else: runpack.name)

    usesubject = testsubject || runpack.subject

    if is_nil(usesubject) and not runpack.fnon do
      raise OmniError, message: "omni: no test subject for: #{label}"
    end

    testspecmap = fixjson(testspec, donull)
    testset = U.get(testspecmap, "set")

    if not U.islist(testset) do
      raise OmniError, message: "omni: test spec has no set: #{label}"
    end

    if 1 <= runpack.specversion do
      checkset(label, testspec, testset, runpack.requires)
    end

    origset =
      if U.ismap(testspec) and U.islist(U.get(testspec, "set")) do
        U.get(testspec, "set")
      else
        testset
      end

    waits = resolvewaits(label, flags, origset)
    all = true == Map.get(flags, :all)

    failures =
      testset
      |> Enum.with_index()
      |> Enum.reduce([], fn {rawentry, index}, failures ->
        if not U.ismap(rawentry) do
          raise OmniError, message: "omni: #{label}[#{index}]: entry is not a map"
        end

        entry = resolveentry(rawentry, donull)

        try do
          # A hook's raw error before the subject starts is still the entry's.
          run =
            case attempt(fn -> resolvetestpack(runpack, entry, usesubject) end) do
              {:ok, %{subject: nil}} ->
                raise OmniError, message: "omni: no test subject for: #{label}"

              {:ok, testpack} ->
                fn -> runentry(label, index, entry, testpack, runpack, donull, argsmode) end

              {:error, prestart} ->
                fn -> handleerror(label, index, entry, prestart, runpack.provider) end
            end

          id = U.get(entry, "id")

          wait =
            cond do
              runpack.waiton and U.has(entry, "wait") -> U.get(entry, "wait")
              U.isnone(id) -> nil
              true -> Map.get(waits, id)
            end

          if is_nil(wait) do
            run.()
          else
            held =
              try do
                run.()
                false
              rescue
                _err in OmniError -> true
              end

            if not held do
              cause = U.stringify(U.get(wait, "cause"))
              raise fail(label, index, entry, "stale wait: #{cause}", nil, nil)
            end
          end

          failures
        rescue
          err in OmniError ->
            if all, do: [err.message | failures], else: reraise(err, __STACKTRACE__)
        end
      end)

    if [] != failures do
      raise OmniError,
        message:
          "omni: #{label}: #{length(failures)} of #{length(testset)} entries failed\n" <>
            Enum.join(Enum.reverse(failures), "\n")
    end
  end

  # An entry with no `out` expects a null (or absent) result.
  defp resolveentry(entry, donull) do
    if donull and U.isnone(U.get(entry, "out")) do
      Map.put(entry, "out", U.nullmark())
    else
      entry
    end
  end

  defp iswait(wait) do
    cause = U.get(wait, "cause")
    U.ismap(wait) and U.isstr(cause) and "" != cause
  end

  # The runner-side waits: entry id to its declaration. Each must name an
  # entry of the set, so a declaration cannot outlive the entry it held.
  defp resolvewaits(label, flags, origset) do
    waits = Map.get(flags, :wait)

    cond do
      is_nil(waits) ->
        %{}

      not U.ismap(waits) ->
        raise OmniError, message: "omni: #{label}: wait flag is not a map"

      true ->
        ids = Enum.map(origset, &U.get(&1, "id"))

        Enum.each(waits, fn {id, wait} ->
          if id not in ids do
            raise OmniError, message: "omni: #{label}: wait names no entry: #{U.stringify(id)}"
          end

          if not iswait(wait) do
            raise OmniError,
              message: "omni: #{label}: wait for #{U.stringify(id)} has no cause"
          end
        end)

        waits
    end
  end

  # A raw error from resolving the arguments, or from the subject, is the
  # entry's: handleerror sees the entry as far as it resolved.
  defp runentry(label, index, entry, testpack, runpack, donull, argsmode) do
    case attempt(fn -> resolveargs(runpack, entry, testpack) end) do
      {:error, err} ->
        handleerror(label, index, entry, err, runpack.provider)

      {:ok, {args, entry}} ->
        case attempt(fn -> callsubject(testpack.subject, args, argsmode) end) do
          {:ok, {callargs, rawres}} ->
            res = fixjson(rawres, donull)
            checkresult(label, index, Map.put(entry, "res", res), callargs, res)

          {:error, err} ->
            handleerror(label, index, entry, err, runpack.provider)
        end
    end
  end

  defp callsubject(subject, args, true), do: subject.(args)
  defp callsubject(subject, args, false), do: {args, subject.(args)}

  # Run one step, returning a raw error rather than raising it. The
  # runner's own failure is never a candidate for `err`, so it propagates.
  defp attempt(step) do
    {:ok, step.()}
  rescue
    omnierr in OmniError -> reraise(omnierr, __STACKTRACE__)
    err -> {:error, err}
  end

  # Resolve the client and subject for one entry: the entry's own `client`
  # override when present (looked up in the spec's DEF.client clients),
  # else the root provider. Under `fn`, the entry's `fn` names the subject.
  defp resolvetestpack(runpack, entry, usesubject) do
    testpack =
      case U.get(entry, "client") do
        clientname when is_binary(clientname) ->
          client =
            Map.get(runpack.clients, clientname) ||
              raise(OmniError, message: "omni: unknown client: #{clientname}", entry: entry)

          subject =
            case Map.get(client, :subject) do
              nil -> usesubject
              resolve -> resolve.(runpack.name) || usesubject
            end

          %{client: client, subject: subject}

        _ ->
          %{client: runpack.provider, subject: usesubject}
      end

    fnname = U.get(entry, "fn")

    if runpack.fnon and not U.isnone(fnname) do
      fnsubject =
        resolvesubject(fnname, testpack.client) ||
          raise(OmniError, message: "omni: unknown fn: #{U.stringify(fnname)}", entry: entry)

      %{testpack | subject: fnsubject}
    else
      testpack
    end
  end

  defp resolvesubject(name, provider) do
    resolve = if is_map(provider), do: Map.get(provider, :subject), else: nil
    if is_nil(name) or is_nil(resolve), do: nil, else: resolve.(name)
  end

  # Build the argument list: `ctx`, `args`, or `in`. Under `ctxargs` an
  # entry with both passes the context first, then each argument. A map
  # `ctx`/`args[0]` is passed through the provider's contextify hook, then
  # stamped with the resolved client, so a context-aware subject can see
  # what served it.
  defp resolveargs(runpack, entry, testpack) do
    hasctx = U.has(entry, "ctx")
    hasargs = U.has(entry, "args")
    raw = U.get(entry, "args")
    argslist = if U.islist(raw), do: raw, else: [raw]

    args =
      cond do
        runpack.ctxargs and hasctx and hasargs ->
          [U.get(entry, "ctx") | argslist]

        hasctx ->
          [U.get(entry, "ctx")]

        hasargs ->
          argslist

        true ->
          [U.clone(U.get(entry, "in"))]
      end

    if (hasctx or hasargs) and [] != args and U.ismap(hd(args)) do
      first =
        case Map.get(runpack.provider, :contextify) do
          nil -> hd(args)
          contextify -> contextify.(hd(args))
        end

      first = Map.put(first, "client", testpack.client)

      {[first | tl(args)], Map.put(entry, "ctx", first)}
    else
      {args, entry}
    end
  end

  defp checkresult(label, index, entry, args, res) do
    entryerr = U.get(entry, "err")
    check = U.get(entry, "match")

    if not U.isnone(entryerr) do
      raise fail(label, index, entry, "expected error did not occur",
              U.stringify(entryerr), U.stringify(res))
    end

    matched =
      if not U.isnone(check) do
        base = %{
          "in" => U.get(entry, "in"),
          "args" => args,
          "out" => U.get(entry, "res"),
          "ctx" => U.get(entry, "ctx")
        }

        match(label, index, entry, check, base)
        true
      else
        false
      end

    out = U.get(entry, "out")

    cond do
      U.deepequal(res, out) ->
        :ok

      # NOTE: a match with no explicit out is a complete check on its own.
      matched and (U.isnone(out) or U.nullmark() == out) ->
        :ok

      true ->
        raise fail(label, index, entry, "result mismatch", U.stringify(out), U.stringify(res))
    end
  end

  defp handleerror(label, index, entry, err, provider) do
    entryerr = U.get(entry, "err")
    message = errmessage(err)

    if U.isnone(entryerr) do
      raise fail(label, index, entry, "unexpected error", nil, message)
    end

    if true == entryerr or found(label, index, entry, entryerr, message) do
      check = U.get(entry, "match")

      if not U.isnone(check) do
        base = %{
          "in" => U.get(entry, "in"),
          "out" => U.get(entry, "res"),
          "ctx" => U.get(entry, "ctx"),
          "err" => errbase(err, provider)
        }

        match(label, index, entry, check, base)
      end

      :ok
    else
      raise fail(label, index, entry, "error mismatch", U.stringify(entryerr), message)
    end
  end

  @doc "Check that every leaf of `check` is present, and matches, in `base`."
  def match(label, index, entry, check, base, path \\ []) do
    where = if [] == path, do: "<root>", else: U.pathify(path)

    cond do
      U.islist(check) ->
        check
        |> Enum.with_index()
        |> Enum.each(fn {subcheck, at} ->
          match(label, index, entry, subcheck, base, path ++ [to_string(at)])
        end)

      U.ismap(check) ->
        Enum.each(check, fn {key, subcheck} ->
          match(label, index, entry, subcheck, base, path ++ [key])
        end)

      true ->
        baseval = U.getpath(base, path)

        # The sentinels are tested BEFORE the identity check below.
        # Otherwise a subject returning the literal string "__UNDEF__"
        # satisfies an assertion that the key is absent - two mutually
        # exclusive states passing one check. A sentinel that accepts its
        # own literal is not a sentinel. (NULLMARK still accepts NULLMARK:
        # under the default null flag a real null has already been
        # normalised to it, so the two are genuinely indistinguishable
        # here - that one needs a raw-value escape, not an ordering
        # change.)
        cond do
          # Explicitly absent: satisfied only by a genuinely missing key,
          # never by a present null (the distinction the sentinels keep).
          U.undefmark() == check ->
            if U.isabsent(baseval) do
              :ok
            else
              raise fail(label, index, entry, "expected absent at #{where}",
                      "absent", U.stringify(baseval))
            end

          # Explicitly null: satisfied only by a present null.
          U.nullmark() == check ->
            if is_nil(baseval) or U.nullmark() == baseval do
              :ok
            else
              raise fail(label, index, entry, "expected null at #{where}",
                      "null", U.stringify(baseval))
            end

          # Explicitly present: any present value, including null.
          U.existsmark() == check ->
            if not U.isabsent(baseval) do
              :ok
            else
              raise fail(label, index, entry, "expected present at #{where}",
                      "present", "absent")
            end

          # Identical values match. This sits below the sentinel branches
          # on purpose - see the note above.
          U.deepequal(check, baseval) ->
            :ok

          # A concrete expectation never matches a missing key - a match
          # leaf against an absent value must fail, not substring-match.
          U.isabsent(baseval) ->
            raise fail(label, index, entry, "match failed at #{where}",
                    U.stringify(check), "absent")

          found(label, index, entry, check, baseval) ->
            :ok

          true ->
            raise fail(label, index, entry, "match failed at #{where}",
                    U.stringify(check), U.stringify(baseval))
        end
    end
  end

  # The spec-defined part of an entry (drop runner bookkeeping). A
  # checkentry failure can hand this a non-map entry (e.g. "entry is not
  # a map" itself) - pass those through unchanged rather than crash.
  defp entrysummary(entry) do
    if U.ismap(entry), do: Map.drop(entry, ["res", "thrown", "ctx"]), else: entry
  end

  # The label of one entry, for failure messages.
  defp entryref(label, index, entry) do
    id = U.get(entry, "id")
    idpart = if U.isabsent(id), do: "", else: " (#{U.stringify(id)})"
    "#{label}[#{index}]#{idpart}"
  end

  defp fail(label, index, entry, reason, expected, actual) do
    message = "omni: #{entryref(label, index, entry)}: #{reason}"
    message = if expected, do: message <> "\n  expected: #{expected}", else: message
    message = if actual, do: message <> "\n  actual:   #{actual}", else: message
    message = message <> "\n  entry:    #{U.stringify(entrysummary(entry))}"

    %OmniError{message: message, entry: entry}
  end
end
