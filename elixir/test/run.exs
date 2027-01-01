# RUN: make test
# RUN-SOME: elixir -pa build test/run.exs basic
#
# The Fibonacci conformance suite: every omni port runs this same set of
# groups, from the same spec/fib.json, against the same fib library.
#
# No third-party test framework: a failing omni check raises
# Voxgig.Omni.OmniError, so ExUnit reports it as a failure. This harness keeps
# `make test` dependency-free.

alias Voxgig.Omni.OmniError
alias Voxgig.Omni.Fib
alias Voxgig.Omni.Runner
alias Voxgig.Omni.Util, as: U

defmodule OmniTest do
  @moduledoc "The omni conformance harness for the Elixir port."

  alias Voxgig.Omni.OmniError
  alias Voxgig.Omni.Fib
  alias Voxgig.Omni.Runner
  alias Voxgig.Omni.Util, as: U

  # Find the shared spec directory by walking up from the working dir.
  def specfile(name) do
    Enum.reduce_while(0..7, File.cwd!(), fn _step, dir ->
      cand = Path.join([dir, "spec", name])

      if File.exists?(cand) do
        {:halt, cand}
      else
        {:cont, Path.dirname(dir)}
      end
    end)
    |> case do
      path when is_binary(path) ->
        if String.ends_with?(path, name), do: path, else: raise("omni: spec not found: #{name}")
    end
  end

  # The provider hosts the system under test. `shift` offsets the Fibonacci
  # index, so that a client-specific subject is observably different.
  # `contextify` marks the map, so the context group can prove the hook ran.
  def fibprovider(shift) do
    %{
      subject: fn
        "fib" ->
          fn args ->
            val = hd(args)
            if U.isnum(val), do: Fib.fib(val + shift), else: Fib.fib(val)
          end

        "fibseq" ->
          fn args -> Fib.fibseq(hd(args)) end

        "fibrange" ->
          fn args -> Fib.fibrange(hd(args), Enum.at(args, 1)) end

        "fibinfo" ->
          fn args -> Fib.fibinfo(hd(args)) end

        _ ->
          nil
      end,
      client: fn options ->
        shiftval = U.get(options, "shift")
        fibprovider(if U.isnum(shiftval), do: shiftval, else: 0)
      end,
      contextify: fn val -> Map.put(val, "mark", "CTX") end
    }
  end

  # Derive fib's error code from its message.
  def fiberrcode(message) do
    cond do
      String.contains?(message, "negative index") -> "fib_negative"
      String.contains?(message, "non-integer") -> "fib_noninteger"
      String.contains?(message, "not a number") -> "fib_notanumber"
      true -> "fib_unknown"
    end
  end

  # The same provider, plus the `errify` hook: fib's errors gain a CODE.
  #
  # A SECOND runner rather than a hook on `fibprovider`, so that the
  # `error` group keeps exercising the DEFAULT errify.
  def fibcodedprovider do
    Map.put(fibprovider(0), :errify, fn err ->
      message = Runner.errmessage(err)
      %{"name" => "Error", "message" => message, "code" => fiberrcode(message)}
    end)
  end

  def testcase(name, body, state) do
    {only, pass, fail} = state

    if nil != only and name != only do
      state
    else
      try do
        body.()
        IO.puts("ok   - #{name}")
        {only, pass + 1, fail}
      rescue
        err ->
          IO.puts("FAIL - #{name}")
          IO.puts(Exception.message(err))
          {only, pass, fail + 1}
      end
    end
  end

  # The runner must fail when the subject is wrong - otherwise a green
  # suite means nothing.
  def badspec do
    %{
      "fib" => %{
        "wrongout" => %{"set" => [%{"in" => 5.0, "out" => 5.0}, %{"in" => 6.0, "out" => 999.0}]},
        "wrongerr" => %{"set" => [%{"in" => 1.0, "err" => "never happens"}]},
        "wrongmatch" => %{"set" => [%{"in" => 6.0, "match" => %{"out" => 999.0}}]},
        "missing" => %{
          "set" => [%{"in" => 6.0, "match" => %{"out" => %{"nope" => "__EXISTS__"}}}]
        },
        # A concrete match leaf against a missing key must fail, not
        # substring-match the text "undefined".
        "matchabsent" => %{
          "set" => [%{"in" => 6.0, "match" => %{"out" => %{"nope" => "fine"}}}]
        },
        # __UNDEF__ (absent) must not be satisfied by a present null.
        "undefonnull" => %{
          "set" => [%{"in" => 0.0, "match" => %{"out" => %{"prev" => "__UNDEF__"}}}]
        },
        # __NULL__ (present null) must not be satisfied by an absent key.
        "nullonabsent" => %{
          "set" => [%{"in" => 6.0, "match" => %{"out" => %{"nope" => "__NULL__"}}}]
        },
        # An empty-string match leaf is not a wildcard.
        "emptystr" => %{
          "set" => [%{"in" => 6.0, "match" => %{"out" => %{"label" => ""}}}]
        },
        # __UNDEF__ (absent) must not be satisfied by the literal string
        # "__UNDEF__" returned as ordinary data - a sentinel that accepts
        # its own literal is not a sentinel.
        "wrongundef" => %{
          "set" => [%{"in" => 6.0, "match" => %{"out" => %{"a" => "__UNDEF__"}}}]
        }
      }
    }
  end

  def expectfail(setname, subject) do
    bad = Runner.make_runner(badspec()).("fib", nil)

    try do
      bad.runset.(bad.set.(setname), subject)
      raise "omni: expected a failure for set: #{setname}"
    rescue
      _err in OmniError -> :ok
    end
  end

  # Run `build`, which must raise an OmniError whose message contains
  # `wantsubstring`. Any other outcome - no raise, or a message missing
  # the substring - fails the test.
  def expectraises(build, wantsubstring) do
    try do
      build.()
      raise "omni: expected a failure containing [#{wantsubstring}]"
    rescue
      err in OmniError ->
        if not String.contains?(err.message, wantsubstring) do
          raise "omni: message missing [#{wantsubstring}]: #{err.message}"
        end
    end
  end

  def rejects_unsupported_version do
    expectraises(
      fn ->
        Runner.make_runner(%{"OMNI" => %{"version" => 99.0}, "fib" => %{"g" => %{"set" => []}}})
      end,
      "unsupported spec version"
    )
  end

  def rejects_unknown_capability do
    expectraises(
      fn ->
        Runner.make_runner(%{
          "OMNI" => %{"version" => 1.0, "requires" => ["nosuchfeature"]},
          "fib" => %{"g" => %{"set" => []}}
        })
      end,
      "unsupported capability"
    )
  end

  def rejects_malformed_version_block do
    expectraises(
      fn ->
        Runner.make_runner(%{"OMNI" => %{"version" => "one"}, "fib" => %{"g" => %{"set" => []}}})
      end,
      "malformed OMNI"
    )
  end

  # A present-but-null OMNI block is malformed; only a genuinely absent
  # OMNI key is legacy. resolveversion must test presence, not
  # definedness, or this pair collapses into one case.
  def rejects_null_omni_block do
    expectraises(
      fn ->
        Runner.make_runner(%{
          "OMNI" => nil,
          "fib" => %{"g" => %{"set" => [%{"in" => 1.0, "out" => 1.0}]}}
        })
      end,
      "malformed OMNI"
    )

    expectraises(
      fn ->
        Runner.make_runner(%{
          "OMNI" => %{"version" => 1.0, "requires" => nil},
          "fib" => %{"g" => %{"set" => [%{"in" => 1.0, "out" => 1.0}]}}
        })
      end,
      "malformed OMNI requires list"
    )

    Runner.make_runner(%{"fib" => %{"g" => %{"set" => [%{"in" => 1.0, "out" => 1.0}]}}})
  end

  def strict_unknown_entry_field do
    strict =
      Runner.make_runner(%{
        "OMNI" => %{"version" => 1.0},
        "fib" => %{"g" => %{"set" => [%{"in" => 6.0, "matches" => %{"out" => 999.0}}]}}
      }).("fib", nil)

    expectraises(
      fn -> strict.runset.(strict.set.("g"), fn args -> Fib.fibinfo(hd(args)) end) end,
      "unknown entry field: matches"
    )
  end

  def strict_more_than_one_source do
    strict =
      Runner.make_runner(%{
        "OMNI" => %{"version" => 1.0},
        "fib" => %{"g" => %{"set" => [%{"in" => 5.0, "args" => [5.0], "out" => 5.0}]}}
      }).("fib", nil)

    expectraises(
      fn -> strict.runset.(strict.set.("g"), fn args -> Fib.fib(hd(args)) end) end,
      "more than one of in, args, ctx"
    )
  end

  def strict_err_with_out do
    strict =
      Runner.make_runner(%{
        "OMNI" => %{"version" => 1.0},
        "fib" => %{"g" => %{"set" => [%{"in" => -1.0, "err" => true, "out" => 5.0}]}}
      }).("fib", nil)

    expectraises(
      fn -> strict.runset.(strict.set.("g"), fn args -> Fib.fib(hd(args)) end) end,
      "both err and out"
    )
  end

  def strict_null_id do
    strict =
      Runner.make_runner(%{
        "OMNI" => %{"version" => 1.0},
        "fib" => %{"g" => %{"set" => [%{"in" => 1.0, "out" => 1.0, "id" => nil}]}}
      }).("fib", nil)

    expectraises(
      fn -> strict.runset.(strict.set.("g"), fn args -> Fib.fib(hd(args)) end) end,
      "entry id is not a string"
    )
  end

  def strict_empty_set do
    strict =
      Runner.make_runner(%{
        "OMNI" => %{"version" => 1.0},
        "fib" => %{
          "g" => %{"set" => []},
          "h" => %{"set" => [], "empty" => true}
        }
      }).("fib", nil)

    expectraises(
      fn -> strict.runset.(strict.set.("g"), fn args -> Fib.fib(hd(args)) end) end,
      "empty test set"
    )

    strict.runset.(strict.set.("h"), fn args -> Fib.fib(hd(args)) end)
  end

  def legacy_stays_lenient do
    legacy =
      Runner.make_runner(%{
        "fib" => %{
          "g" => %{"set" => [%{"in" => 6.0, "matches" => %{"out" => 999.0}, "out" => 8.0}]}
        }
      }).("fib", nil)

    legacy.runset.(legacy.set.("g"), fn args -> Fib.fib(hd(args)) end)
  end

  def checkmessage do
    spec = %{
      "fib" => %{
        "g" => %{
          "set" => [
            %{"in" => 1.0, "out" => 1.0},
            %{"id" => "x#2", "in" => 2.0, "out" => 42.0}
          ]
        }
      }
    }

    bad = Runner.make_runner(spec).("fib", nil)

    try do
      bad.runset.(bad.set.("g"), fn args -> Fib.fib(hd(args)) end)
      raise "omni: expected a failure"
    rescue
      err in OmniError ->
        Enum.each(["fib[1] (x#2)", "expected: 42", "actual:   1"], fn want ->
          if not String.contains?(err.message, want) do
            raise "omni: message missing [#{want}]: #{err.message}"
          end
        end)
    end
  end

  # deepequal is structural, not IEEE: NaN equals NaN, as canonical. Nothing
  # in spec/fib.json can reach that rule - JSON has no NaN literal - so each
  # port pins it in its own suite.
  #
  # Erlang floats CANNOT represent NaN. There is no NaN value to hand to
  # deepequal and no expression that yields one, so this port cannot carry
  # the two-distinct-NaNs assertions the other ports carry. What it pins
  # instead is the reason: every route to a NaN raises or refuses. If a
  # future runtime ever admits NaN, this test goes red rather than quietly
  # skipping the contract, and whoever sees it must add the real cases here -
  # deepequal(n1, n2), deepequal([n1], [n2]), deepequal(%{"x" => n1},
  # %{"x" => n2}) all true, and deepequal(n1, 1.0) false, with n1 and n2 built
  # by two DIFFERENT expressions. The number regressions below run either way.
  def checkdeepequal(label, got, want) do
    if want != got do
      raise "omni: deepequal #{label}: expected #{inspect(want)}, got #{inspect(got)}"
    end
  end

  # `build` must raise ArithmeticError. It is called through an anonymous
  # function so the compiler cannot fold the arithmetic away at build time -
  # a folded expression would fail at compile time, not here.
  def expectnonan(label, build) do
    try do
      got = build.()
      raise "omni: #{label} produced #{inspect(got)} - this runtime now has NaN"
    rescue
      _err in ArithmeticError -> :ok
    end
  end

  def nan_is_unrepresentable do
    divide = fn a, b -> a / b end
    log = fn val -> :math.log(val) end

    expectnonan("0.0 / 0.0", fn -> divide.(0.0, 0.0) end)
    # And no infinity to subtract from itself, either.
    expectnonan("1.0 / 0.0", fn -> divide.(1.0, 0.0) end)
    expectnonan(":math.log(-1.0)", fn -> log.(-1.0) end)

    if :error != Float.parse("nan") do
      raise ~s|omni: Float.parse("nan") no longer refuses NaN|
    end

    # Bit syntax refuses to decode the IEEE-754 quiet-NaN pattern as a float.
    try do
      <<_::float-64>> = <<0x7F, 0xF8, 0, 0, 0, 0, 0, 0>>
      raise "omni: bit syntax now decodes NaN as a float"
    rescue
      _err in MatchError -> :ok
    end
  end

  # A number's text is JavaScript's String(val), which the canonical writes.
  def numstr_javascript do
    cases = [
      {0.1, "0.1"},
      {1.5, "1.5"},
      {-2.25, "-2.25"},
      {0.1 + 0.2, "0.30000000000000004"},
      {123_456.789, "123456.789"},
      {12_345_678.9, "12345678.9"},
      {0.05, "0.05"},
      {0.000001, "0.000001"},
      {1.0e-7, "1e-7"},
      {-1.5e-10, "-1.5e-10"},
      {1.0e21, "1e+21"},
      {1.0e23, "1e+23"},
      {-1.0e30, "-1e+30"},
      {123_456_789_012_345_680_000.0, "123456789012345680000"},
      {999_999_999_999_999_900_000.0, "999999999999999900000"},
      {9_007_199_254_740_992.0, "9007199254740992"},
      {9_007_199_254_740_994.0, "9007199254740994"},
      {5.0e-324, "5e-324"},
      {1.0e-323, "1e-323"},
      {1.7976931348623157e308, "1.7976931348623157e+308"},
      {7.120236347223045e-307, "7.120236347223045e-307"},
      # A tie between the nearest texts: the even one.
      {2.9802322387695312e-8, "2.9802322387695312e-8"},
      {1_000_000_000_000_000.25, "1000000000000000.2"},
      {5.0, "5"},
      {-0.0, "0"},
      {7, "7"}
    ]

    for {val, want} <- cases do
      got = U.numstr(val)

      if want != got do
        raise "omni: expected #{want} but got #{got}"
      end
    end

    got = U.jsonstr([0.1, 1.0e-7, 1.0e21, -1.5e300])

    if "[0.1,1e-7,1e+21,-1.5e+300]" != got do
      raise "omni: a list of numbers was written as #{got}"
    end
  end

  # Erlang has no infinite float: a number past the double range is read as a
  # whole number that every float is below, and written as null.
  def number_past_range do
    big = "1" <> String.duplicate("0", 399)
    got = U.jsonstr(Voxgig.Omni.Json.parse("[1e999,-1e999,1e-999,#{big},-#{big},2.5]"))

    if "[null,null,0,null,null,2.5]" != got do
      raise "omni: written as #{got}"
    end

    [up, down, same] = Voxgig.Omni.Json.parse("[1e999,-1e999,#{big}]")

    unless U.isnum(up) and U.deepequal(up, same) and not U.deepequal(up, down) and
             1.7976931348623157e308 < up and down < -1.7976931348623157e308 do
      raise "omni: a number past the range must be a number, equal to itself, past every float"
    end

    if "null" != U.numstr(Integer.pow(10, 400)) or "null" != U.numstr(-Integer.pow(10, 400)) do
      raise "omni: a whole number past the range must be written as null"
    end
  end

  def unicode_pair do
    spec = Runner.loadspec("test/unicode.json")
    literal = spec["literal"]

    if "\u{1F600}" != literal do
      raise "omni: the literal must be the 4-byte UTF-8 of U+1F600"
    end

    if not (U.deepequal(spec["escaped"], literal) and U.deepequal(spec["upper"], literal)) do
      raise "omni: an escaped pair must deep-equal the literal"
    end

    if "A\u{E9}\u{20AC}" != Voxgig.Omni.Json.parse(~S|"\u0041\u00e9\u20ac"|) do
      raise "omni: a BMP escape must still decode as itself"
    end

    if "a\0b" != Voxgig.Omni.Json.parse(~S|"a\u0000b"|) do
      raise "omni: a \\u0000 escape must be kept"
    end
  end

  def unicode_lone do
    for text <- [
          ~S|"\ud800"|,
          ~S|"\ude00"|,
          ~S|"\ude00\ud83d"|,
          ~S|"\ud83dx"|,
          ~S|"\ud83d\u0041"|,
          ~S|"\ud83d\ud83d"|
        ] do
      try do
        Voxgig.Omni.Json.parse(text)
        raise OmniError, message: "omni: expected a parse error for #{text}"
      rescue
        err in RuntimeError ->
          if not String.contains?(Exception.message(err), "lone surrogate") do
            raise "omni: expected a lone surrogate error for #{text}, got #{Exception.message(err)}"
          end
      end
    end
  end

  # JSON spells a number one way: an optional '-', a whole part with no
  # leading zero, an optional fraction, an optional exponent. Float.parse
  # reads more than that, so the texts it would take are named here.
  def number_grammar do
    taken =
      Enum.filter(
        ~w(+1 01 -01 1. .5 -.5 +.5 1.e5 00 -00 0. 1e 1e+ - + . --1 0x10 1_0 1-2 1.2.3 1e1.5 1.5.
           Infinity -Infinity NaN \u0663 1\u0663),
        fn text ->
          try do
            Voxgig.Omni.Json.parse("[#{text}]")
            true
          rescue
            _ -> false
          end
        end
      )

    if [] != taken do
      raise "omni: read as a number: #{Enum.join(taken, " ")}"
    end

    for {text, want} <- [
          {"0", 0.0},
          {"-0", -0.0},
          {"10", 10.0},
          {"1.5", 1.5},
          {"-2.25", -2.25},
          {"0.5", 0.5},
          {"1e5", 100_000.0},
          {"1E+5", 100_000.0},
          {"1e05", 100_000.0},
          {"-1.25e-3", -0.00125},
          {"0e0", 0.0},
          {"0.0e-0", 0.0},
          {"1.0", 1.0},
          {"123456.789", 123_456.789},
          {"1." <> String.duplicate("0", 70), 1.0},
          {"0." <> String.duplicate("0", 69) <> "1", 1.0e-70}
        ] do
      got = Voxgig.Omni.Json.parse("[#{text}]")

      if [want] !== got do
        raise "omni: [#{text}] was read as #{inspect(got)}"
      end
    end
  end

  # A pattern, a text it matches and a text it does not. The texts are
  # binaries, spelled with Elixir's escapes: a character past ASCII is its
  # UTF-8 bytes here, as it is however a spec file spells it, and the engine
  # matches by the byte.
  def pattern_classes do
    for {pattern, matched, unmatched} <- [
          {"\\w", "e", "\u00e9"},
          {"^\\W+$", "\u00e9", "e"},
          {"[\\w]", "e", "\u00e9"},
          {"^[^\\w]+$", "\u00e9", "e"},
          {"^[\\W]+$", "\u00e9", "e"},
          {"[^\\W]", "e", "\u00e9"},
          {"^[\\w.-]+$", "a.b-c", "\u00e9"},
          {"e\\w", "ee", "e\u0301"},
          {"t\\b", "\u00e9t\u00e9", "ta"},
          {"\\bt", "\u00e9t\u00e9", "at"},
          {"\\Bt", "at", "\u00e9t\u00e9"},
          {"t\\B", "ta", "\u00e9t\u00e9"},
          # In a class \b is a backspace, and \B has no place inside a character.
          {"^[\\b]$", "\b", "b"},
          {"\\W\\B", "\u00e9\u00e9", "\u00e9a"}
        ] do
      if not Runner.matchval("/#{pattern}/", matched) do
        raise "omni: /#{pattern}/ did not match its text"
      end

      if Runner.matchval("/#{pattern}/", unmatched) do
        raise "omni: /#{pattern}/ matched the other text"
      end
    end
  end

  def deepequal_structural do
    nan_is_unrepresentable()

    # Numbers compare by value across int/float, and bools are never numbers.
    checkdeepequal("1, 1.0", U.deepequal(1, 1.0), true)
    checkdeepequal("[1], [1.0]", U.deepequal([1], [1.0]), true)
    checkdeepequal(~s|{"x" => 1}, {"x" => 1.0}|, U.deepequal(%{"x" => 1}, %{"x" => 1.0}), true)
    checkdeepequal("true, 1", U.deepequal(true, 1), false)
    checkdeepequal("1, 2", U.deepequal(1, 2), false)
  end
end

only = List.first(System.argv())

fib = fn args -> Fib.fib(hd(args)) end
fibseq = fn args -> Fib.fibseq(hd(args)) end
fibrange = fn args -> Fib.fibrange(hd(args), Enum.at(args, 1)) end
fibinfo = fn args -> Fib.fibinfo(hd(args)) end

# A subject that returns the literal sentinel string as ordinary data.
fibundef = fn _args -> %{"a" => "__UNDEF__"} end

# The context-group subject: reports what the runner delivered - the
# contextify mark and the attached client - as plain data, so the spec can
# pin both with an ordinary `out` comparison in every port.
fibctx = fn args ->
  ctx = hd(args)

  %{
    "n" => U.get(ctx, "n"),
    "val" => Fib.fib(U.get(ctx, "n")),
    "mark" => U.get(ctx, "mark"),
    "hasclient" => not U.isnone(U.get(ctx, "client"))
  }
end

pack = Runner.make_runner(OmniTest.specfile("fib.json"), OmniTest.fibprovider(0)).("fib", nil)

codedpack =
  Runner.make_runner(OmniTest.specfile("fib.json"), OmniTest.fibcodedprovider()).("fib", nil)

state = {only, 0, 0}

state = OmniTest.testcase("basic", fn -> pack.runset.(pack.set.("basic"), fib) end, state)
state = OmniTest.testcase("seq", fn -> pack.runset.(pack.set.("seq"), fibseq) end, state)
state = OmniTest.testcase("range", fn -> pack.runset.(pack.set.("range"), fibrange) end, state)
state = OmniTest.testcase("info", fn -> pack.runset.(pack.set.("info"), fibinfo) end, state)

state =
  OmniTest.testcase(
    "nulls",
    fn -> pack.runsetflags.(pack.set.("nulls"), %{null: false}, fibinfo) end,
    state
  )

state = OmniTest.testcase("error", fn -> pack.runset.(pack.set.("error"), fib) end, state)

state =
  OmniTest.testcase(
    "errcode",
    fn -> codedpack.runset.(codedpack.set.("errcode"), fib) end,
    state
  )
state = OmniTest.testcase("match", fn -> pack.runset.(pack.set.("match"), fib) end, state)

state =
  OmniTest.testcase("matchinfo", fn -> pack.runset.(pack.set.("matchinfo"), fibinfo) end, state)

state = OmniTest.testcase("client", fn -> pack.runset.(pack.set.("client"), fib) end, state)

state =
  OmniTest.testcase("context", fn -> pack.runset.(pack.set.("context"), fibctx) end, state)

state =
  OmniTest.testcase("detects wrong result", fn -> OmniTest.expectfail("wrongout", fib) end, state)

state =
  OmniTest.testcase("detects missing error", fn -> OmniTest.expectfail("wrongerr", fib) end, state)

state =
  OmniTest.testcase("detects failed match", fn -> OmniTest.expectfail("wrongmatch", fib) end, state)

state =
  OmniTest.testcase("detects absent key", fn -> OmniTest.expectfail("missing", fibinfo) end, state)

state =
  OmniTest.testcase(
    "a concrete match leaf does not match a missing key",
    fn -> OmniTest.expectfail("matchabsent", fibinfo) end,
    state
  )

state =
  OmniTest.testcase(
    "__UNDEF__ does not match a present null",
    fn -> OmniTest.expectfail("undefonnull", fibinfo) end,
    state
  )

state =
  OmniTest.testcase(
    "__NULL__ does not match an absent key",
    fn -> OmniTest.expectfail("nullonabsent", fibinfo) end,
    state
  )

state =
  OmniTest.testcase(
    "an empty-string match leaf is not a wildcard",
    fn -> OmniTest.expectfail("emptystr", fibinfo) end,
    state
  )

state =
  OmniTest.testcase(
    "__UNDEF__ does not match the literal string \"__UNDEF__\"",
    fn -> OmniTest.expectfail("wrongundef", fibundef) end,
    state
  )

state = OmniTest.testcase("reports entry index and id", &OmniTest.checkmessage/0, state)

state =
  OmniTest.testcase(
    "rejects an unsupported spec version",
    &OmniTest.rejects_unsupported_version/0,
    state
  )

state =
  OmniTest.testcase(
    "rejects an unknown required capability",
    &OmniTest.rejects_unknown_capability/0,
    state
  )

state =
  OmniTest.testcase(
    "rejects a malformed version block",
    &OmniTest.rejects_malformed_version_block/0,
    state
  )

state =
  OmniTest.testcase(
    "rejects a null OMNI block, but accepts an absent one",
    &OmniTest.rejects_null_omni_block/0,
    state
  )

state =
  OmniTest.testcase(
    "strict: an unknown entry field fails instead of passing vacuously",
    &OmniTest.strict_unknown_entry_field/0,
    state
  )

state =
  OmniTest.testcase(
    "strict: more than one of in, args, ctx fails",
    &OmniTest.strict_more_than_one_source/0,
    state
  )

state =
  OmniTest.testcase("strict: err together with out fails", &OmniTest.strict_err_with_out/0, state)

state =
  OmniTest.testcase(
    "strict: a null id fails even under null-normalisation",
    &OmniTest.strict_null_id/0,
    state
  )

state =
  OmniTest.testcase(
    "strict: an empty set fails unless marked empty",
    &OmniTest.strict_empty_set/0,
    state
  )

state =
  OmniTest.testcase(
    "a legacy spec (no OMNI block) stays lenient",
    &OmniTest.legacy_stays_lenient/0,
    state
  )

state =
  OmniTest.testcase(
    "deepequal: NaN equals NaN (no NaN in this runtime), number regressions",
    &OmniTest.deepequal_structural/0,
    state
  )

state =
  OmniTest.testcase(
    "numstr: a number's text is JavaScript's",
    &OmniTest.numstr_javascript/0,
    state
  )

state =
  OmniTest.testcase(
    "parse: a number past the double range is read, and written as null",
    &OmniTest.number_past_range/0,
    state
  )

state =
  OmniTest.testcase(
    "parse: an escaped surrogate pair is the literal character",
    &OmniTest.unicode_pair/0,
    state
  )

state =
  OmniTest.testcase(
    "parse: a lone surrogate escape is refused",
    &OmniTest.unicode_lone/0,
    state
  )

state =
  OmniTest.testcase(
    "parse: a number is spelled as JSON spells it",
    &OmniTest.number_grammar/0,
    state
  )

state =
  OmniTest.testcase(
    "match: a pattern's \\w and \\b are ASCII's",
    &OmniTest.pattern_classes/0,
    state
  )

{_only, passcount, failcount} = state

IO.puts("\n#{passcount} passed, #{failcount} failed")

System.halt(if 0 == failcount, do: 0, else: 1)
