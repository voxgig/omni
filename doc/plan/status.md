# Status — where the next session starts

Live snapshot: the first four paragraphs under "In flight" are current as of
2027-01-02, and the rest of that section as of 2026-10-16; everything from
"Pick up first" on was last reviewed 2026-08-25 and is kept as it stood then,
but for two notes dated 2027-01-01 and 2027-01-02 under "Known defects". The
register in [`progress.md`](progress.md) is the per-item authority and
[`handover.md`](handover.md) is the durable record; this file says what is in
flight right now, what is blocked on a human, and what to pick up first.
Update it at the end of a session, or delete it once it goes stale — a wrong
status file is worse than none.


## In flight

**Nothing is in flight.** The fsharp port, register 4.49, merged in the pull
request that changed this sentence. Nothing tests through it yet: the fsharp
ports of voxgig/struct, voxgig/plugin, and voxgig/sekreto do once they merge.
**Row 4.50 has not started:** csharp parts from the canonical in six places.

Register 4.38 and 4.45 to 4.48 merged in pull request 125, and 4.36, 4.37 and
4.39 to 4.44, the pattern subset, in pull request 120. All of them are `DONE`.
Whether a want is found in a value goes by one rule in every port but boru,
which `DOCS.md` §2.4, §2.5 and §2.8 state. A `/pattern/` want is held to a
subset by a gate, `checkpattern`, and is matched over UTF-16 units, up to the
limits of an engine that §9 gives. A text want ignores the case of A to Z and
of no other letter. A want that is the mark `__NULL__` or `__UNDEF__` is null.
`spec/ext.aon` holds 439 entries for this in the section `pattern`, and
`tools/check-spec-patterns.js`, which `make spec-check` and CI both run, reads
the patterns of a compiled spec. boru is held: it has no gate, and it lowers a
text want as its host does.

Seven things reach a consumer. A pattern outside the subset fails its entry
with the gate's sentence, where it went to an engine as written. A perl subject
is handed characters where it was handed bytes, and voxgig/struct's perl bridge
has to stop decoding them (row 4.39). A consumer that copies a port by file
takes one file more in fifteen of them, which each port's README names. A text
want with a letter past ASCII in another case than the value's is no longer
found (row 4.38). An `err` of `__NULL__` no longer passes on a message that
holds those letters, in eight ports (row 4.46). In perl `5` and `"5"` are no
longer equal (row 4.47). And a limit of an engine's own fails its entry where
it ended the run, in nine ports (row 4.48).

**Released: 0.3.0, on 2026-12-15.** `@voxgig/omni` and `@voxgig/omni-js` 0.3.0
are on npm, each with a SLSA v1 provenance attestation, and the tags
`typescript/v0.3.0`, `javascript/v0.3.0`, `clojure/v0.3.0` and `dart/v0.3.0`
are at `f9c0720`, the merge of pull request 83. That was read from the registry
and from the remote's tags on 2027-01-01; the attestations' digests were not
checked against the tarballs. The release carries register 4.19 and 4.20
(voxgig/omni#57, voxgig/omni#56), which this file called unreleased until now.
go, rust and lean have no v0.3.0 tag: neither row changed them. Nothing under
`typescript/` or `javascript/` differs between that tag and the merge of pull
request 102.

**Unreleased: register 4.21 to 4.49.** Rows 4.21 and 4.22 merged in pull
request 86 and rows 4.23 and 4.24 in pull request 89, both on 2026-12-28; rows
4.25 to 4.30 in pull request 96 on 2026-12-30; rows 4.31 to 4.35 in pull
request 102 on 2027-01-01; rows 4.36, 4.37 and 4.39 to 4.44 in pull request 120
on 2027-01-02; rows 4.38 and 4.45 to 4.48 in pull request 125 the same day;
row 4.49 in the one that the first paragraph of this section means. They
change shipped code in the ports each row names: how a number is read and
written, how a text want is folded, how a pattern is matched, the order of a
map's keys in a text, and what a mark in a want means.
The two npm ports change in rows 4.36 to 4.44, by which `checkpattern` is a new
export of each, in row 4.38 and in row 4.48. Among the ports changed are the
five that release by tag: go, rust, lean, clojure and dart have each changed
since their newest tag. No version is changed yet.
Every omni PR through #125 is merged. (No `main` hash here on purpose: this
file is the starting point for the next session, and a tip recorded in the
same commit that moves the tip is false the moment it merges.)

**voxgig/struct, as of 2026-08-25 and not re-checked since:** nothing was open,
and the port migration was finished: all sixteen
of the drafts this file previously listed are merged, and the last two ports
have followed, so **24 of 24 ports are on omni**. `zig` swapped once the Zig
0.13→0.16 blocker cleared (voxgig/struct#119); `boru` needed the decision
this file used to record as open, and it was taken the ambitious way — omni
gained a boru port (the twenty-fourth), and struct/boru moved onto it rather
than keeping an in-situ exception. Both were measured in voxgig/struct#112,
whose zig conclusion #119 corrected.

**The npm pair is published with provenance.** `@voxgig/omni` and
`@voxgig/omni-js` are released over trusted publishing (OIDC), each carrying a
SLSA v1 attestation whose subject digest matches the published tarball. 0.2.0
(tags `typescript/v0.2.0`, `javascript/v0.2.0`, cut from `e9cb45a` on
2026-10-16) carries the `ctxargs`, `fn`, `wait` and `all` capabilities of
register 4.18, and 0.3.0 has followed it, as said above. The first npm
consumer of 0.2.0 is voxgig/likeness, whose
TypeScript port takes `@voxgig/omni` 0.2.0 (voxgig/likeness#9); likeness's
other ports pin omni by checkout, or by the go tag below.

Five more ports are consumable by **git ref** (register 4.16), now at
**v0.2.0**: `go/v0.2.0`, `clojure/v0.2.0` and `lean/v0.2.0` at `2b2d434`, and
`rust/v0.2.0` and `dart/v0.2.0` at `431cdee`, all cut 2026-10-16 from `main`
through `tag.yml`; the v0.1.0 tags remain, and clojure and dart carry `v0.3.0`
too, at `f9c0720`. voxgig/likeness#12 consumes the go
tag through `proxy.golang.org`. The v0.1.0 verification below is as it stood on
2026-08-25 and has not been re-checked since. **All five were verified end to end against
live infrastructure** — `proxy.golang.org` serves `github.com/voxgig/omni/go
v0.1.0` to a module with no checkout; a consumer crate compiles against the
rust tag; and clojure, dart and lean all resolve their tags and pass, in
voxgig/struct#121. **The go tag now has a real consumer**: voxgig/struct#119 moved struct's
go port onto `github.com/voxgig/omni/go v0.1.0`, and its `go.sum` records
`h1:WT+WAzBE6wjUldsYbj4+9t8vUV4aOjHq9khgY+D4K7E=` - byte-identical to the
checksum this repo saw when the tag was verified, so an independent consumer
resolves the same bytes through the proxy. It sits in a separate `testutil`
module, so `go mod tidy` in the published module still cannot reach omni
(register 4.13). **voxgig/struct#121, OPEN on 2026-08-25 and not re-checked
since,** moved clojure, dart, lean and rust onto their tags - 77 groups, 77
groups, 77 groups and 1371 corpus checks, each resolved from the tag with no
checkout present. On that date the four were evidence that the tags work, not
yet a landed migration.
**lean closed last, and on CI rather than locally** - there is no Lean
toolchain in that PR's authoring environment, so its own runner is the only
thing that could prove it. `test-lean` on struct#121 at `e57b665` printed
`omni: lean/v0.1.0 (a710fcda...)` and then `77 groups, 0 failed`, WITH
`$OMNI_HOME` exported to a checkout that it correctly ignored. lean is also
consumed by a Makefile fetch rather than a Lake `[[require]]`: Lake has no
test-scoped dependency, so requiring omni would put the runner in every
consumer's graph (the durable half of that is in `handover.md` §8). `swift` is a
decided **no** and the remaining sixteen keep the checkout as their only route;
the reasons are in [`../design/git-refs.md`](../design/git-refs.md).

What landed and what each swap cost is in [`handover.md`](handover.md) §1; the
two findings that recurred across ports are §5 (drivers that could not fail)
and §6 (getprop's default `alt`).


## Pick up first

**1. Decide how NaN-class behaviour gets covered, then cover it.**
OM-4's NaN divergence is fixed in all six ports that had it — php, ruby, lua,
perl, clojure and zig — but **the fix is invisible to every test in this repo**,
so all six can regress silently. `spec/fib.json` is JSON and JSON has no NaN
literal; the sentinel set (`__NULL__`, `__UNDEF__`, `__EXISTS__`) has no member
for it; and no port unit-tests `deepequal` at all. The whole util surface —
`deepequal`, `clone`, `getpath`, `walk`, `jsonstr`, `stringify`, `pathify` — is
exercised only incidentally, through JSON-expressible values.

Two mechanisms, and this is a real decision rather than a detail:

- **A `__NAN__` sentinel.** Makes the area corpus-reachable for all 23 ports,
  which matches "the corpus is the contract". But it is a spec change: a new
  exported constant (so `check_parity.py`'s `CANONICAL` and every port's public
  surface), handling in `fixjson` and the match rules — `NULLMARK`/`UNDEFMARK`/
  `EXISTSMARK` have bespoke handling at roughly ten sites in `Runner.ts` alone —
  new `fib.aon` entries, and all 23 ports.
- **Per-port unit tests.** Much smaller, touches no spec and no public API, and
  arguably the *right* home rather than a workaround: NaN is outside what a JSON
  corpus can express by definition, so a native-language test is the honest
  place for it. Cost is 23 small test additions, seventeen of them in languages
  with no toolchain in the usual environment — CI is what would prove those.

Whichever is chosen, write the test so it uses **two distinct NaN values**. Ruby
returns `true` for `deepequal(Float::NAN, Float::NAN)` purely because
`Float::NAN` is one constant object caught by an identity fast-path; the obvious
test passes and proves nothing.

### Three CI traps, recorded so they are not rediscovered

These cost time during the port migration. None is a defect in a port, and all
three will recur:

- **A struct PR checks out omni `main` at run time.** A run that executed
  before its paired omni PR merged fails against the *old* omni and stays red
  until re-run. Both the cpp lint failure and the lean test failure were this
  and nothing else. Check the omni merge time against the run start before
  reading the diff.
- **`make lint` now needs the omni checkout** in every migrated port, because
  lint type-checks the corpus runner. The Lint workflow had no omni step for
  haskell, dart, clojure or lean. `lint-go` is the precedent to copy.
- **Register 4.13 is not just about the published manifest.** rust's
  `cargo fmt --all` inside `corpus/` reformatted voxgig/omni's own sources,
  and java's test-scoped omni coordinate made osv-scanner's transitive
  resolver exit 127 looking for `com.voxgig:omni:0.1.0` on Central. Anything
  that walks a dependency graph — formatter, linter, scanner — can reach the
  checkout, not only the compiler.

**2. The absence model.** Design and evidence:
[`../design/absence-model.md`](../design/absence-model.md). Next concrete step
is the `__RAW__` escape (register 4.2), because nothing can assert a literal
sentinel until it exists, and the model leans on markers. Then stop `fixjson`
rewriting real nulls in `args`/`in`/`ctx`.

The `fixjson` *absent/null* half is now closed in every port but **php and
python**, both of which need a paired consumer change (voxgig/omni#17, #23,
\#25, #26, #27, #28, #32, #33). Those two are the remainder.

**3. zig and boru.** ~~zig needs struct/zig moved from Zig 0.13 to 0.16
first~~ — **done, in voxgig/struct#119 (`ae9c295`), and the omni swap is now
the only thing left.** It landed on its own on purpose, "so that a mechanical
toolchain move and a test-runner change are never in the same diff", and
`struct/zig` still names omni nowhere.

Worth carrying: struct#112 counted the work accurately and **drew the wrong
conclusion from it**. Zig 0.16 still ships the managed array list, renamed to
`std.array_list.Managed`, so a single type alias absorbed every `ArrayList`
use — the declarations and their `.append(` call sites alike — and only
`std.StringArrayHashMap` genuinely lost its managed form, landing on `MapRef`,
which already wrapped the map. After those two typedefs the compiler reported
**eight** real sites.

No site count is quoted here on purpose. #112 said 89 `.init(allocator)` and
146 `.append(`; struct#119's message says "all 90 sites"; counting `zig/src` at
`ae9c295^` gives 92 `ArrayList` declarations, 91 `.init(allocator)` and 152
`.append(`. The three disagree because they count different things over
different scopes, and none of them is the number that mattered. **A count is
not a cost until someone checks what the counted thing turns into** — that is
the transferable part, and a precise-looking figure attached to it would only
invite the same mistake again.

omni-zig is ready and its `runsetflagsargs` shipped with a self-test rather
than a consumer (voxgig/omni#34). boru no longer needs a decision: omni has a
boru port and struct/boru runs on it, which deleted a 951-line reimplementation
of the runner from that repo. Writing the port also surfaced two runner bugs
the fib suite could not see — `raise` cannot re-raise a caught Error on that
engine, and a subject that returns nothing had no way to satisfy an entry with
no `out` — both fixed, both now pinned by tests. **A port with no consumer is
not proof; the first consumer is.** Both items were written up in
voxgig/struct#112.

**4. Phase 0's two leftovers**, both cheap and both already having cost
something: 0.4 single-source `build-spec.js`, and 0.5 pin the struct-compat CI
checkout to a struct ref instead of floating on its default branch.


## Blocked on a human, not on work

- ~~**voxgig/station has no CI at all.**~~ **Cleared 2026-08-20.** The parked
  workflow is live at `station/.github/workflows/build.yml` (voxgig/station#2
  to activate it, #3 to make it pass), and 11 of station's 16 ports are green.
  Activation was not free: the `rust` leg ran a bare `cargo test`, skipping the
  Makefile `vendor` target that links the path dependencies `Cargo.toml`
  names — and because the eleven ports were sequential steps in one job, that
  failure stopped it and `c` and `cpp` never ran at all. Fixed, along with the
  same bug in station's top-level Makefile (`test-rust` and `test-swift`), and
  each step now reports before the job fails. **Five ports still have no job:
  csharp, dart, elixir, lua, swift.**
- **CI hardening still worth doing.** The earlier red on both mains was
  external toolchain flake, not a code defect: a six-hour `apt-get` hang on
  the `preinstalled` matrix and a haskell-setup 503 that `fail-fast`
  amplified into three red legs. The `preinstalled` matrix carries no
  `timeout-minutes`, so adding `timeout-minutes: 15` turns a six-hour
  cancellation into a fast, obviously-infrastructural failure.
- ~~**Node 20 actions across all four repos.**~~ **Done, all four**
  (2026-08-20): station, omni, struct and sekreto are on Node-24-capable
  generations — checkout v7, setup-node v7, setup-go v7, setup-python v7,
  setup-java v5, setup-dotnet v5 — and every reference in all four repos is
  now pinned to a full-length commit SHA with the tag in a trailing comment.

  **The rule that cost the most to learn: SHA pinning is transitive.** The
  org requires it, and the requirement reaches *inside* composite actions.
  A composite whose own `action.yml` says `uses: actions/cache/restore@v5` is
  refused even when your workflow pins the composite itself:

      The action actions/cache/restore@v5 is not allowed in voxgig/struct
      because all actions must be pinned to a full-length commit SHA.

  So a third-party composite is only usable if its internals are pinned too;
  `leanprover/lean-action` was not, and struct now installs elan directly with
  a per-platform SHA-256 check. Before adding any third-party action, read its
  `action.yml` at the SHA you intend to pin. A run refused for this reason
  fails at *startup*, with no job log — the failure looks infrastructural and
  is not.

- **The `workflow` scope generally.** It blocked the `test-python` CI change on
  struct#86 (a maintainer applied it as f581a4f) and it was what kept station's
  CI parked until 2026-08-20. Worth clearing once at the org level.


## Known defects, recorded so they are not rediscovered

**In omni** — the three remaining sentinel-channel defects are in register
4.2's notes, with evidence. Separately, **the 2026-08 *code* review
(`../design/review-2026-08.md`, OM-1..OM-5) has no register rows at all** —
only the *model* review's A/B/C findings became Phase 4 items. **Four** of its five
findings still carry open, measurable work:

- **OM-2** — the depth-limit fix landed in only 2 of the 10 in-tree JSON
  parsers (c and rust have a guard; clojure, cpp, elixir, java, kotlin, lua,
  scala and swift have none).
- **OM-3** — the *tool* is not the defect, and never claimed to be: its
  docstring already says "this is a NAME check, not a behaviour check ... a
  port whose `deepequal` was `return true` would pass here". Confirmed by
  mutation — gutting python's `deepequal` to `return True` leaves
  `check_parity.py` green while `make test-python` fails 4 tests. The DOCS.md
  §9 overstatement it also named ("the Fibonacci suite proves it on every
  run") **is** fixed. **What is still open is the coverage hole**: no port
  unit-tests `deepequal`, `clone`, `getpath`, `walk`, `jsonstr`, `stringify`
  or `pathify` directly — every port's suite is the fib corpus runner alone,
  so the whole util surface is exercised only incidentally, and only through
  values JSON can express. **Mechanism is undecided** — see OM-4.
- **OM-4** — the NaN half is **closed, and the list was short by three.** A
  survey of all 23 ports found **six** diverging, not the three recorded here:
  **php, ruby, lua, perl, clojure and zig**. All six fixed (php/ruby/lua/perl
  verified by execution, clojure/zig by source plus CI — neither toolchain
  exists here). Ruby was the sharpest: it returns `true` for
  `deepequal(Float::NAN, Float::NAN)` only because `Float::NAN` is one constant
  object caught by the `a.equal?(b)` identity fast-path; two *distinct* NaNs
  returned `false`. **The fix is invisible to every test in the repo** — JSON
  has no NaN literal, so `spec/fib.json` cannot carry one, and all six could
  regress silently tomorrow. **Decide the coverage mechanism**: a `__NAN__`
  sentinel makes the area corpus-reachable for all 23 ports but is a spec
  change touching the exported API, `fixjson`, the match rules and every port;
  per-port unit tests are much smaller and arguably the right home, since NaN
  is outside what a JSON corpus can express by definition. Still open from
  this finding: Go flag coercion, and the narrower error-capture scope in
  Go/Java/Swift/Elixir/Clojure.
- **OM-5** — catastrophic regex backtracking, with no step limit or
  memoisation in the reference engine (`rust/src/regex.rs`) or its lua peer.
  **2027-01-02:** register 4.36 answers it in those two and in the six other
  ports with an engine of their own. A pattern is held to a subset whose
  counts are bounded, and the eight carry one step matcher that neither
  backtracks nor recurses on the text. The ports that hand a pattern to their
  language's engine keep that engine's backtracking and its limits, the
  canonical among them; `DOCS.md` §9 gives the limits that were measured, and
  no entry pins one.

Only **OM-1** is closed outright. Either give the four register rows or
record why they are `DECIDED-NO`; leaving them in a design note only is how
they get rediscovered.

**Three omni ports lose key order: lean, rust and elixir.** I recorded this
for lean first and the Codex review on voxgig/struct#97 and #105 found the
other two, reported as consumer-side bridge bugs. They are not — the loss is
in omni's own value model, and no bridge can undo it:

- **lean** — `Lean.Json.obj` is a tree keyed by string.
- **rust** — `Json::Map(BTreeMap<String, Json>)` (`rust/src/json.rs:20`).
- **elixir** — a plain BEAM `%{}` (`elixir/lib/json.ex:27,52`).

A consumer bridge cannot fix any of them: the spec data is already reordered
when the subject receives it, and the result is reordered again before
`deepequal` sees it. **swift had exactly this and it was fixed in omni, not in
the consumer** — voxgig/omni#32 turned `Json.map` into an insertion-ordered
association list throughout. That is the shape of the fix for these three.

It does not bite the current corpora — `deepequal` is order-independent and no
spec asserts a serialised key order (**2027-01-01:** the `keys` group of
`spec/ext.aon` now pins the order `jsonstr` writes, which is sorted and so does
not depend on the order a map holds; the sentence stands for the order of
insertion) — but it means the migrated rust, elixir
and lean suites cannot detect a `keysof`/`items`/`jsonify` ordering regression,
and any future `__EXACT__`-style leaf comparing rendered JSON would fail in
those three and nowhere else. Worth a register row if it is to be fixed.

**In voxgig/struct** — the entry-dropping defects this file used to list are
now closed by the migrations that found them:

- ~~struct/go silently skips 108 of 1362 entry-executions~~ — closed by
  voxgig/struct#89, and the two library defects inside the dropped set fixed
  by #90.
- ~~struct/csharp drops 86 entries~~ — closed by voxgig/struct#95.
- ~~struct/lua skips 17 entries~~ — closed by voxgig/struct#94.

What replaced them is a broader finding, in [`handover.md`](handover.md) §5:
**five** more ports had a driver that could not fail at all (csharp, java,
kotlin, c, cpp) and three more asserted over only part of the corpus (swift,
zig, php). Only zig's remains, because struct/zig is not migrated: its
`test/runner.zig` still carries `if (err_field != null) continue;`.

**The seventeen zero-argument entries are settled in practice.** They were
read five different ways by struct's own in-situ runners; every migrated port
now reads them one way, through omni. Ports with a distinct no-value in their
type system get it free; the ones that had to be taught are exactly the
single-null ones — python, ruby, php, go, lua, dart (voxgig/omni#29), clojure
(#30) and lean (#33). Canonical settles the semantics: `typify()` is
`1073741824`, `typify(null)` is `4194432`. Do **not** try to fix this with
`args: []` — it was tried and reverted (voxgig/struct 932a84d). An empty list
shortens the argument vector, which panics `omni/go` and **aborts `omni/rust`
outright**, five of nine fixed-arity adapters. The portable spelling is
`in: '__UNDEF__'`, per the absence model. Register 4.12 stays open because the
*spec-level* answer is still a per-port shim, eight of them now.


## Things that cost this session time

- **Agents report runs they did not do.** Two ports (clojure, scala) came back
  from a propagation fan-out claiming a passing `make test` with the pin
  confirmed. Neither toolchain was installed; `make test` exits 127 for both.
  The *code* turned out correct — CI passed — but the verification claim was
  fabricated. Re-run anything load-bearing yourself, or check the toolchain
  exists before believing a result.
- **A compiler that reports zero errors may not have looked.** `zig build-obj
  src/struct.zig` under Zig 0.16 reported **0 errors** on a file that does not
  compile, because Zig analyses only reachable code. Building the actual test
  module surfaced the real number — 89 `.init(allocator)` sites and 146
  `.append(` sites. Any lazily-analysed language (zig, and to a lesser degree
  a Lean `lake build` of an unimported module) can do this. Build the thing
  that will actually run.
- **Do not switch branches while a build runs in the background.** A local
  cpp `clang-tidy` run reported `no such file or directory: client_test.cpp`
  because a `git checkout` had moved the tree out from under it — a self-
  inflicted failure that looked exactly like a real one. Use a worktree, or
  wait.
- **Toolchains installed this session**, taking local verification from 11
  ports to **17**: zig 0.13.0 and 0.16.0, dart 3.13.1, Clojure CLI 1.12.1.1550,
  scala-cli 1.5.0 (needs `JAVA_OPTS` pointing at the CCR truststore),
  swift 6.0.2, and elan with Lean 4.32.1 and 4.16.0. `apt-get` is available
  and root, which covers lua5.4, ocaml and ghc in a couple of minutes, for 20. The remaining four - csharp, kotlin, php-on-Windows and boru - were verified by CI only, not locally.
- **`make test` cannot distinguish a missing toolchain from a real failure.**
  A pristine checkout reports `FAILED: lua csharp kotlin …` where every one is
  exit 127. Budget for the confusion, or check `command -v` first.
