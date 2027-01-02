# RUN: make test
# RUN-SOME: elixir -pa build test/ext.exs ctxargs
#
# The capability suite: spec/ext.json requires ctxargs, fn and wait, and
# every port that carries them runs it, beside the runner flag `all`.

defmodule OmniExtTest do
  @moduledoc "The omni capability harness for the Elixir port."

  alias Voxgig.Omni.OmniError
  alias Voxgig.Omni.Fib
  alias Voxgig.Omni.FibError
  alias Voxgig.Omni.Runner
  alias Voxgig.Omni.Util, as: U

  def specfile(name) do
    Enum.reduce_while(0..7, File.cwd!(), fn _step, dir ->
      cand = Path.join([dir, "spec", name])
      if File.exists?(cand), do: {:halt, cand}, else: {:cont, Path.dirname(dir)}
    end)
    |> case do
      path when is_binary(path) ->
        if String.ends_with?(path, name), do: path, else: raise("omni: spec not found: #{name}")
    end
  end

  def fib(args), do: Fib.fib(hd(args))

  # The pattern pins reach matchval and checkpattern through two subjects,
  # which count their calls so that the suite can tell a skipped entry.
  defp countcall, do: Process.put(:patterncalls, Process.get(:patterncalls) + 1)

  def fibprovider do
    subjects = %{
      "fib" => &fib/1,
      "fibseq" => fn args -> Fib.fibseq(hd(args)) end,
      "fibrange" => fn args -> Fib.fibrange(hd(args), Enum.at(args, 1)) end,
      "fibinfo" => fn args -> Fib.fibinfo(hd(args)) end,
      "matchval" => fn [want, base] ->
        countcall()
        Runner.matchval(want, base)
      end,
      "checkpattern" => fn [source] ->
        countcall()
        Runner.checkpattern(source) || ""
      end
    }

    %{
      subject: fn name -> Map.get(subjects, name) end,
      contextify: fn val -> Map.put(val, "mark", "CTX") end
    }
  end

  # The ctxargs subject: the context comes first, and must arrive
  # contextified with its client attached.
  def fibshifted(args) do
    ctx = Enum.at(args, 0)

    if "CTX" != U.get(ctx, "mark") or U.isnone(U.get(ctx, "client")) do
      raise FibError, message: "fib: context not delivered"
    end

    shift = U.get(ctx, "shift")
    Fib.fibrange(Enum.at(args, 1) + shift, Enum.at(args, 2) + shift)
  end

  def runner(spec), do: Runner.make_runner(spec, fibprovider()).("fib", nil)

  def v1(requires, set) do
    %{"OMNI" => %{"version" => 1, "requires" => requires}, "fib" => %{"g" => %{"set" => set}}}
  end

  def refuses(run, pattern) do
    try do
      run.()
      raise "omni: expected a failure matching #{inspect(pattern)}"
    rescue
      err in OmniError ->
        if not Regex.match?(pattern, err.message) do
          raise "omni: message does not match #{inspect(pattern)}: #{err.message}"
        end
    end
  end

  # The message of the OmniError that a function must raise.
  def message(run) do
    try do
      run.()
      raise "omni: expected OmniError"
    rescue
      err in OmniError -> err.message
    end
  end

  def same(want, got, what) do
    if want !== got do
      show = &String.slice(inspect(&1, binaries: :as_strings, printable_limit: 400), 0, 400)
      raise "omni: #{what}\n  expected: #{show.(want)}\n  actual:   #{show.(got)}"
    end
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

  def capabilities do
    Enum.each(["ctxargs", "fn", "wait"], fn cap ->
      if cap not in Runner.capabilities() do
        raise "omni: capability missing: #{cap}"
      end
    end)
  end

  def stale_entry_wait do
    r = runner(v1(["wait"], [%{"in" => 5, "out" => 5, "wait" => %{"cause" => "gone#1"}}]))
    refuses(fn -> r.runset.(r.set.("g"), &fib/1) end, ~r/\[0\]: stale wait: gone#1/)
  end

  def wait_flag_holds do
    r = runner(v1([], [%{"id" => "a", "in" => 6, "out" => 9}, %{"in" => 7, "out" => 13}]))
    r.runsetflags.(r.set.("g"), %{wait: %{"a" => %{"cause" => "flag#1"}}}, &fib/1)
  end

  def wait_flag_stale do
    r = runner(v1([], [%{"id" => "a", "in" => 6, "out" => 8}]))

    refuses(
      fn -> r.runsetflags.(r.set.("g"), %{wait: %{"a" => %{"cause" => "flag#1"}}}, &fib/1) end,
      ~r/stale wait: flag#1/
    )
  end

  def wait_flag_names_entry do
    r = runner(v1([], [%{"id" => "a", "in" => 6, "out" => 8}]))

    refuses(
      fn -> r.runsetflags.(r.set.("g"), %{wait: %{"zz" => %{"cause" => "c"}}}, &fib/1) end,
      ~r/wait names no entry: zz/
    )
  end

  def wait_needs_cause do
    r = runner(v1(["wait"], [%{"in" => 6, "out" => 9, "wait" => %{}}]))
    refuses(fn -> r.runset.(r.set.("g"), &fib/1) end, ~r/entry wait has no cause/)
  end

  def unknown_unless_required do
    w = runner(v1([], [%{"in" => 6, "out" => 9, "wait" => %{"cause" => "c"}}]))
    refuses(fn -> w.runset.(w.set.("g"), &fib/1) end, ~r/unknown entry field: wait/)
    f = runner(v1([], [%{"fn" => "fib", "in" => 6, "out" => 8}]))
    refuses(fn -> f.runset.(f.set.("g"), &fib/1) end, ~r/unknown entry field: fn/)
  end

  def unknown_fn do
    r = runner(v1(["fn"], [%{"fn" => "nope", "in" => 6, "out" => 8}]))
    refuses(fn -> r.runset.(r.set.("g"), &fib/1) end, ~r/unknown fn: nope/)
  end

  def ctx_with_args do
    n = runner(v1([], [%{"ctx" => %{"shift" => 0}, "args" => [0, 1], "out" => [0, 1]}]))

    refuses(
      fn -> n.runset.(n.set.("g"), &fibshifted/1) end,
      ~r/more than one of in, args, ctx/
    )

    i = runner(v1(["ctxargs"], [%{"in" => 1, "ctx" => %{"shift" => 0}, "out" => [0]}]))

    refuses(
      fn -> i.runset.(i.set.("g"), &fibshifted/1) end,
      ~r/entry has in beside args or ctx/
    )
  end

  def legacy_ignores do
    r =
      runner(%{
        "fib" => %{
          "g" => %{
            "set" => [%{"in" => 6, "out" => 8, "fn" => "nope", "wait" => %{"cause" => "c"}}]
          }
        }
      })

    r.runset.(r.set.("g"), &fib/1)
  end

  def raising_hook do
    boom = fn _val -> raise "contextify boom" end
    provider = %{subject: fn _name -> &fib/1 end, contextify: boom}
    run = fn spec -> Runner.make_runner(spec, provider).("fib", nil) end

    e = run.(v1([], [%{"ctx" => %{"n" => 6}, "err" => "contextify boom"}]))
    e.runset.(e.set.("g"), &fib/1)

    u = run.(v1([], [%{"ctx" => %{"n" => 6}, "out" => 8}]))

    refuses(
      fn -> u.runset.(u.set.("g"), &fib/1) end,
      ~r/\[0\]: unexpected error\n\s+actual:\s+contextify boom/
    )

    w = run.(v1(["wait"], [%{"ctx" => %{"n" => 6}, "out" => 8, "wait" => %{"cause" => "hook#1"}}]))
    w.runset.(w.set.("g"), &fib/1)

    subject = fn
      "boom" -> raise "subject boom"
      _name -> &fib/1
    end

    f =
      Runner.make_runner(
        v1(["fn"], [%{"fn" => "boom", "in" => 6, "err" => "subject boom"}]),
        %{subject: subject}
      ).("fib", nil)

    f.runset.(f.set.("g"), &fib/1)
  end

  def prestart_held do
    subject = fn
      "boom" -> raise "subject boom"
      "fib" -> &fib/1
      _name -> nil
    end

    run = fn spec -> Runner.make_runner(spec, %{subject: subject}).("fib", nil) end

    h =
      run.(
        v1(["fn", "wait"], [
          %{"fn" => "boom", "in" => 6, "out" => 8, "wait" => %{"cause" => "hook#2"}}
        ])
      )

    h.runset.(h.set.("g"), &fib/1)

    s =
      run.(
        v1(["fn", "wait"], [
          %{"fn" => "boom", "in" => 6, "err" => "subject boom", "wait" => %{"cause" => "hook#3"}}
        ])
      )

    refuses(fn -> s.runset.(s.set.("g"), &fib/1) end, ~r/\[0\]: stale wait: hook#3/)
  end

  def fn_no_default do
    provider = %{subject: fn name -> if "fibx" == name, do: &fib/1, else: nil end}
    run = fn spec -> Runner.make_runner(spec, provider).("fib", nil) end

    r = run.(v1(["fn"], [%{"fn" => "fibx", "in" => 6, "out" => 8}]))
    r.runset.(r.set.("g"), nil)

    n = run.(v1(["fn"], [%{"fn" => "fibx", "in" => 6, "out" => 8}, %{"in" => 6, "out" => 8}]))
    refuses(fn -> n.runset.(n.set.("g"), nil) end, ~r/\Aomni: no test subject for: fib\z/)

    l = run.(v1([], [%{"in" => 6, "out" => 8}]))
    refuses(fn -> l.runset.(l.set.("g"), nil) end, ~r/\Aomni: no test subject for: fib\z/)
  end

  def wait_own_id do
    r =
      runner(
        v1([], [
          %{"id" => "constructor", "in" => 6, "out" => 8},
          %{"id" => "toString", "in" => 7, "out" => 13}
        ])
      )

    r.runset.(r.set.("g"), &fib/1)
    r.runsetflags.(r.set.("g"), %{wait: %{}}, &fib/1)
  end

  def all_failures do
    r =
      runner(
        v1([], [
          %{"in" => 5, "out" => 6},
          %{"in" => 6, "out" => 8},
          %{"in" => 7, "out" => 14}
        ])
      )

    refuses(
      fn -> r.runsetflags.(r.set.("g"), %{all: true}, &fib/1) end,
      ~r/\Aomni: fib: 2 of 3 entries failed\n.*fib\[0\]: result mismatch.*fib\[2\]: result mismatch/s
    )

    refuses(fn -> r.runset.(r.set.("g"), &fib/1) end, ~r/\Aomni: fib\[0\]: result mismatch/)
  end

  @outside "pattern outside the subset: "
  @lazy "a lazy quantifier (the greedy one matches the same texts)"
  @refused "pattern the engine refuses: "

  # A character past the BMP: two units.
  @pair "\u{1F600}"

  # The entries of a loaded spec that go to one of the two pattern subjects.
  def patternentries(val) do
    own = if U.get(val, "fn") in ["matchval", "checkpattern"], do: 1, else: 0

    kids =
      cond do
        U.ismap(val) -> Map.values(val)
        U.islist(val) -> val
        true -> []
      end

    own + Enum.sum(Enum.map(kids, &patternentries/1))
  end

  def pattern_corpus do
    spec = Runner.loadspec(specfile("ext.json"))
    r = Runner.make_runner(spec, fibprovider()).("pattern", nil)
    Process.put(:patterncalls, 0)

    Enum.each(r.spec, fn {name, group} ->
      try do
        r.runset.(group, nil)
      rescue
        err in OmniError -> raise "#{name}: #{err.message}"
      end
    end)

    entries = patternentries(spec)
    calls = Process.get(:patterncalls)

    if 0 == entries or calls != entries do
      raise "omni: #{calls} pattern entries ran of #{entries}"
    end
  end

  def pattern_fails_entry do
    r =
      runner(
        v1([], [
          %{"in" => -3, "err" => "/index+?/"},
          %{"in" => 5, "out" => 5, "match" => %{"out" => "/5{,2}/"}},
          %{"in" => 6, "out" => 8}
        ])
      )

    lazy =
      "omni: fib[0]: #{@outside}#{@lazy} at 6: /index+?/\n" <>
        ~S(  entry:    {"err":"/index+?/","in":-3,"out":"__NULL__"})

    count =
      "omni: fib[1]: #{@outside}a { that opens no count (write \\{) at 1: /5{,2}/\n" <>
        ~S(  entry:    {"in":5,"match":{"out":"/5{,2}/"},"out":5})

    same(
      "omni: fib: 2 of 3 entries failed\n#{lazy}\n#{count}",
      message(fn -> r.runsetflags.(r.set.("g"), %{all: true}, &fib/1) end),
      "with all"
    )

    same(lazy, message(fn -> r.runset.(r.set.("g"), &fib/1) end), "without all")
  end

  def matchval_raises do
    for {want, base, sentence} <- [
          {"/a+?/", "aa", "#{@lazy} at 2: /a+?/"},
          {"/a{,3}/", "a{,3}", "a { that opens no count (write \\{) at 1: /a{,3}/"}
        ] do
      same("omni: " <> @outside <> sentence, message(fn -> Runner.matchval(want, base) end), want)
    end
  end

  def form_before_gate do
    for {want, base} <- [
          {"/a+?/", "/a+?/"},
          {"a+?", "xA+?x"},
          {"/a\n+?/", "x/A\n+?/x"},
          {"/a\r+?/", "x/A\r+?/x"},
          {"/a\u2028+?/", "x/A\u2028+?/x"},
          {"/a\u2029+?/", "x/A\u2029+?/x"},
          {"//", "a//b"}
        ] do
      same(true, Runner.matchval(want, base), want)
    end
  end

  def checkpattern_answers do
    same(nil, Runner.checkpattern("a+"), "a+")
    same("#{@outside}#{@lazy} at 2: /a+?/", Runner.checkpattern("a+?"), "a+?")
    same("#{@outside}an empty pattern at 0: //", Runner.checkpattern(""), "the empty source")
  end

  def pattern_bounds do
    for source <-
          ~w"a{0999} a{1000} a{0,1000} a{1000,} ((a{10}){10}){10} (a{0}){1000} (a{1000}){0}" ++
            ~w"(a?){1000} (a{1000})*" ++
            ~w"\\xff \\uffff \\u0000 [\\x00-\\uffff] \\ud7ff\\ue000" do
      same(nil, Runner.checkpattern(source), source)
    end

    for source <-
          ~w"a{1001} a{01000} a{1000,1001} a{4294967297} a{18446744073709551617}" ++
            ~w"a{99999999999999999999}" do
      want = "#{@outside}a count past 1000 at 1: /#{source}/"
      same(want, Runner.checkpattern(source), source)
    end

    want = "#{@outside}a count out of order at 1: /a{2,1}/"
    same(want, Runner.checkpattern("a{2,1}"), "a{2,1}")

    for source <- ["((a{10}){10}){11}", "(a{2}){501}"] do
      want = "#{@outside}counts that multiply past 1000 at 0: /#{source}/"
      same(want, Runner.checkpattern(source), source)
    end

    nest = fn opening, depth ->
      String.duplicate(opening, depth) <> "a" <> String.duplicate(")", depth)
    end

    same(nil, Runner.checkpattern(nest.("(", 50)), "50 groups")
    same(nil, Runner.checkpattern(nest.("(?:", 50)), "50 groups of the other spelling")
    deep = nest.("(", 51)
    want = "#{@outside}groups nested past 50 at 50: /#{deep}/"
    same(want, Runner.checkpattern(deep), "51 groups")

    long = String.duplicate("a", 70_000)
    same(nil, Runner.checkpattern(long <> "b"), "a long source")
    want = "#{@outside}#{@lazy} at 70001: /#{long}+?/"
    same(want, Runner.checkpattern(long <> "+?"), "the end of a long source")
  end

  def pattern_whole_text do
    text = "a" <> String.duplicate("x", 1000) <> "b"
    pairs = String.duplicate(@pair, 500)

    for {want, base, found} <- [
          {"/^$/", "", true},
          {"/a/", "", false},
          {"/^a[^b]{1000}b$/", text, true},
          {"/^a[^b]{999}b$/", text, false},
          {"/^(?:ax*)+b$/", text, true},
          {"/^.{1000}$/", pairs, true},
          {"/^.{999}$/", pairs, false}
        ] do
      same(found, Runner.matchval(want, base), want)
    end
  end

  # The bytes of a text, a want, and whether the want is found. A pattern reads
  # a run of bytes that is no UTF-8 as one U+FFFD, and the byte that ended the
  # run again. A want that is a text is searched for by its bytes.
  @illformed [
    {<<0x41>>, ~S(/^\u0041$/), true},
    {<<0x7F>>, ~S(/^\u007f$/), true},
    {<<0xC2, 0x80>>, ~S(/^\u0080$/), true},
    {<<0xC3, 0xA9>>, ~S(/^\u00e9$/), true},
    {<<0xDF, 0xBF>>, ~S(/^\u07ff$/), true},
    {<<0xE0, 0xA0, 0x80>>, ~S(/^\u0800$/), true},
    {<<0xE4, 0xB8, 0xAD>>, ~S(/^\u4e2d$/), true},
    {<<0xED, 0x9F, 0xBF>>, ~S(/^\ud7ff$/), true},
    {<<0xEE, 0x80, 0x80>>, ~S(/^\ue000$/), true},
    {<<0xEF, 0xBF, 0xBD>>, ~S(/^\ufffd$/), true},
    {<<0xEF, 0xBF, 0xBF>>, ~S(/^\uffff$/), true},
    {<<0xF0, 0x90, 0x80, 0x80>>, "/^\u{10000}$/", true},
    {<<0xF0, 0x9F, 0x98, 0x80>>, "/^#{@pair}$/", true},
    {<<0xF4, 0x8F, 0xBF, 0xBF>>, "/^\u{10FFFF}$/", true},
    {<<0xEF, 0xBB, 0xBF, 0x41>>, ~S(/^\ufeff\u0041$/), true},
    {<<0x80>>, ~S(/^\ufffd$/), true},
    {<<0xBF>>, ~S(/^\ufffd$/), true},
    {<<0xC3>>, ~S(/^\ufffd$/), true},
    {<<0xC3, 0x41>>, ~S(/^\ufffd\u0041$/), true},
    {<<0xE2, 0x82>>, ~S(/^\ufffd$/), true},
    {<<0xE2, 0x82, 0x41>>, ~S(/^\ufffd\u0041$/), true},
    {<<0xF0, 0x9F, 0x98>>, ~S(/^\ufffd$/), true},
    {<<0xF0, 0x9F, 0x41>>, ~S(/^\ufffd\u0041$/), true},
    {<<0xC0, 0x80>>, ~S(/^\ufffd\ufffd$/), true},
    {<<0xC1, 0xBF>>, ~S(/^\ufffd\ufffd$/), true},
    {<<0xE0, 0x80, 0x80>>, ~S(/^\ufffd\ufffd\ufffd$/), true},
    {<<0xE0, 0x9F, 0xBF>>, ~S(/^\ufffd\ufffd\ufffd$/), true},
    {<<0xF0, 0x80, 0x80, 0x80>>, ~S(/^\ufffd\ufffd\ufffd\ufffd$/), true},
    {<<0xF0, 0x8F, 0xBF, 0xBF>>, ~S(/^\ufffd\ufffd\ufffd\ufffd$/), true},
    {<<0xED, 0xA0, 0x80>>, ~S(/^\ufffd\ufffd\ufffd$/), true},
    {<<0xED, 0xBF, 0xBF>>, ~S(/^\ufffd\ufffd\ufffd$/), true},
    {<<0xED, 0xA0, 0xBD, 0xED, 0xB8, 0x80>>, ~S(/^\ufffd\ufffd\ufffd\ufffd\ufffd\ufffd$/), true},
    {<<0xF4, 0x90, 0x80, 0x80>>, ~S(/^\ufffd\ufffd\ufffd\ufffd$/), true},
    {<<0xF5, 0x80, 0x80, 0x80>>, ~S(/^\ufffd\ufffd\ufffd\ufffd$/), true},
    {<<0xF8, 0x88, 0x80, 0x80, 0x80>>, ~S(/^\ufffd\ufffd\ufffd\ufffd\ufffd$/), true},
    {<<0xFE>>, ~S(/^\ufffd$/), true},
    {<<0xFF>>, ~S(/^\ufffd$/), true},
    {<<0x41, 0xFF, 0x42>>, ~S(/^\u0041\ufffd\u0042$/), true},
    {
      <<0x61, 0xF1, 0x80, 0x80, 0xE1, 0x80, 0xC2, 0x62, 0x80, 0x63, 0x80, 0xBF, 0x64>>,
      ~S(/^\u0061\ufffd\ufffd\ufffd\u0062\ufffd\u0063\ufffd\ufffd\u0064$/),
      true
    },
    {<<0xC3>>, ~S(/^\u00c3$/), false},
    {<<0xC3>>, "/^$/", false},
    {<<0xC3>>, ~S(/^\ufffd\ufffd$/), false},
    {<<0xE2, 0x82>>, ~S(/^\ufffd\ufffd$/), false},
    {<<0xF0, 0x9F, 0x98>>, ~S(/^\ufffd\ufffd\ufffd$/), false},
    {<<0xED, 0xA0, 0x80>>, ~S(/^\ufffd$/), false},
    {<<0xED, 0xA0, 0x80>>, "/^.$/", false},
    {<<0xF0, 0x9F, 0x98, 0x80>>, "/^.$/", false},
    {<<0xEF, 0xBB, 0xBF, 0x41>>, "/^A$/", false},
    {<<0x41, 0xFF, 0x42>>, "/^AB$/", false},
    {<<0x41, 0xFF, 0x42>>, "b", true},
    {<<0xC3>>, "a", false},
    {<<0xF0, 0x9F, 0x98>>, "x", false},
    {<<0xC3, 0x41>>, "a", true},
    {<<0x41, 0xFF, 0x42>>, <<0xFF, ?b>>, true},
    {<<0xE2, 0x82>>, "\uFFFD", false},
    {<<0xFF>>, <<0xFE>>, false}
  ]

  def illformed_text do
    for {bytes, want, found} <- @illformed do
      same(found, Runner.matchval(want, bytes), "#{want} on #{inspect(bytes, base: :hex)}")
    end
  end

  def illformed_node do
    same(true, Runner.matchval(~S(/^\["a","\ufffd"\]$/), ["a", <<0xFF>>]), "FF in a list")
    same(true, Runner.matchval(~S(/^\{"k":"\ufffd"\}$/), %{"k" => <<0xC3>>}), "C3 in a map")
    r = runner(v1([], [%{"in" => <<0xFF>>, "out" => <<0xC3>>}]))

    same(
      "omni: fib[0]: unexpected error\n  actual:   not a number\n" <>
        "  entry:    {\"in\":\"\uFFFD\",\"out\":\"\uFFFD\"}",
      message(fn ->
        r.runset.(r.set.("g"), fn _args -> raise FibError, message: "not a number" end)
      end),
      "a failing entry"
    )
  end

  def illformed_source do
    same(
      "#{@outside}#{@lazy} at 2: /" <> <<0xFF>> <> "+?/",
      Runner.checkpattern(<<0xFF, "+?">>),
      "FF, then +?"
    )

    same(
      "#{@outside}the escape \\\uFFFD at 0: /\\" <> <<0xC3>> <> "/",
      Runner.checkpattern(<<"\\", 0xC3>>),
      "a backslash, then C3"
    )

    same(
      "#{@outside}the escape \\#{@pair} at 0: /\\#{@pair}/",
      Runner.checkpattern("\\" <> @pair),
      "an escaped pair"
    )

    same(nil, Runner.checkpattern(<<0xFF, "+">>), "FF, then +")
  end

  # The engine copies a repeated group out, and compiles no more than 64K.
  def too_large do
    want = ~S"/^(\bx ){1000}$/"
    r = runner(v1([], [%{"in" => 5, "match" => %{"out" => want}}]))

    same(
      "omni: #{@refused}#{want}",
      message(fn -> Runner.matchval(want, String.duplicate("x ", 1000)) end),
      "matchval"
    )

    same(
      "omni: fib[0]: #{@refused}#{want}\n" <>
        ~S'  entry:    {"in":5,"match":{"out":"/^(\\bx ){1000}$/"},"out":"__NULL__"}',
      message(fn -> r.runset.(r.set.("g"), &fib/1) end),
      "the entry"
    )
  end

  def gives_up do
    text = &String.duplicate("ab;", &1)
    same(true, Runner.matchval("/^(.*;){10}$/", text.(10)), "10 turns")

    same(
      "omni: #{@refused}/^(.*;){30}$/",
      message(fn -> Runner.matchval("/^(.*;){30}$/", text.(30)) end),
      "30 turns"
    )
  end

  def key_order do
    keys = ["b", "a", "\uFFEE", @pair, "10", "9", "\u00E9", "e\u0301", "Z"]
    sorted = ["10", "9", "Z", "a", "b", "e\u0301", "\u00E9", @pair, "\uFFEE"]
    want = "{" <> Enum.map_join(sorted, ",", &"\"#{&1}\":1") <> "}"
    same(want, U.jsonstr(Map.new(keys, &{&1, 1})), "the keys")
  end
end

only = List.first(System.argv())

fib = &OmniExtTest.fib/1
pack = OmniExtTest.runner(OmniExtTest.specfile("ext.json"))

state = {only, 0, 0}

state = OmniExtTest.testcase("capabilities", &OmniExtTest.capabilities/0, state)

state =
  OmniExtTest.testcase(
    "ctxargs",
    fn -> pack.runset.(pack.set.("ctxargs"), &OmniExtTest.fibshifted/1) end,
    state
  )

state = OmniExtTest.testcase("fn", fn -> pack.runset.(pack.set.("fn"), fib) end, state)
state = OmniExtTest.testcase("wait", fn -> pack.runset.(pack.set.("wait"), fib) end, state)
state = OmniExtTest.testcase("pattern", &OmniExtTest.pattern_corpus/0, state)

state =
  OmniExtTest.testcase(
    "a waiting entry that passes fails the set",
    &OmniExtTest.stale_entry_wait/0,
    state
  )

state =
  OmniExtTest.testcase("the wait flag holds an entry by id", &OmniExtTest.wait_flag_holds/0, state)

state =
  OmniExtTest.testcase(
    "the wait flag fails when its entry passes",
    &OmniExtTest.wait_flag_stale/0,
    state
  )

state =
  OmniExtTest.testcase(
    "the wait flag must name an entry",
    &OmniExtTest.wait_flag_names_entry/0,
    state
  )

state = OmniExtTest.testcase("a wait needs a cause", &OmniExtTest.wait_needs_cause/0, state)

state =
  OmniExtTest.testcase(
    "wait and fn are unknown fields unless required",
    &OmniExtTest.unknown_unless_required/0,
    state
  )

state = OmniExtTest.testcase("an unknown fn is a spec error", &OmniExtTest.unknown_fn/0, state)

state =
  OmniExtTest.testcase(
    "ctx with args needs ctxargs, and never takes in",
    &OmniExtTest.ctx_with_args/0,
    state
  )

state =
  OmniExtTest.testcase("a legacy spec ignores fn and wait", &OmniExtTest.legacy_ignores/0, state)

state =
  OmniExtTest.testcase(
    "a raising hook is the entry's error, not the set's",
    &OmniExtTest.raising_hook/0,
    state
  )

state =
  OmniExtTest.testcase(
    "a waiting entry holds a hook's error raised before the subject starts",
    &OmniExtTest.prestart_held/0,
    state
  )

state =
  OmniExtTest.testcase(
    "fn needs no default subject, but an entry without fn does",
    &OmniExtTest.fn_no_default/0,
    state
  )

state =
  OmniExtTest.testcase(
    "a wait is found by an id the entry owns, never an inherited one",
    &OmniExtTest.wait_own_id/0,
    state
  )

state =
  OmniExtTest.testcase("all reports every failure at once", &OmniExtTest.all_failures/0, state)

state =
  OmniExtTest.testcase(
    "pattern: one outside the subset fails its entry",
    &OmniExtTest.pattern_fails_entry/0,
    state
  )

state =
  OmniExtTest.testcase(
    "pattern: matchval raises on one outside the subset",
    &OmniExtTest.matchval_raises/0,
    state
  )

state =
  OmniExtTest.testcase(
    "pattern: equality and the form of a want come before the gate",
    &OmniExtTest.form_before_gate/0,
    state
  )

state =
  OmniExtTest.testcase(
    "pattern: checkpattern answers with nothing or one sentence",
    &OmniExtTest.checkpattern_answers/0,
    state
  )

state =
  OmniExtTest.testcase(
    "pattern: a count and a nesting are held at their bounds whatever the digits",
    &OmniExtTest.pattern_bounds/0,
    state
  )

state =
  OmniExtTest.testcase(
    "pattern: a text is matched whole, from the empty one to a thousand units",
    &OmniExtTest.pattern_whole_text/0,
    state
  )

state =
  OmniExtTest.testcase(
    "pattern: a text that is no UTF-8 is read as a browser reads it",
    &OmniExtTest.illformed_text/0,
    state
  )

state =
  OmniExtTest.testcase(
    "pattern: a text that is no UTF-8 is read so in a list, a map and a failure",
    &OmniExtTest.illformed_node/0,
    state
  )

state =
  OmniExtTest.testcase(
    "pattern: the sentence holds a source that is no UTF-8 byte for byte",
    &OmniExtTest.illformed_source/0,
    state
  )

state =
  OmniExtTest.testcase(
    "pattern: one too large for the engine fails its entry",
    &OmniExtTest.too_large/0,
    state
  )

state =
  OmniExtTest.testcase(
    "pattern: a match that the engine gives up on is an error, and not a no",
    &OmniExtTest.gives_up/0,
    state
  )

state =
  OmniExtTest.testcase(
    "jsonstr: the keys of a map are written in the order of their code units",
    &OmniExtTest.key_order/0,
    state
  )

{_only, passcount, failcount} = state

IO.puts("\n#{passcount} passed, #{failcount} failed")

System.halt(if 0 == failcount, do: 0, else: 1)
