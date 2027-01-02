// Omni: the shared multi-language test runner (Scala port).
//
// Port of the canonical TypeScript implementation
// (typescript/src/Runner.ts). Behaviour must match, case for case.

package voxgig.omni

import java.nio.file.{Files, Paths}
import scala.collection.immutable.ListMap
import scala.collection.mutable.ListBuffer
import scala.util.control.NonFatal

import Util.*

/** The function under test. Arguments arrive as JSON values; failure is
  * reported by throwing.
  */
type Subject = List[Json] => Json

/** A subject that may REPLACE its arguments, which `match.args` can then
  * assert on. `minor/setpath` is the case in point: eight of its nine entries
  * assert that the store was rewritten in place, and `merge/integrity` all
  * six.
  *
  * This port's [[Json]] is an immutable value model, so a consumer holding a
  * converted copy has no way to write through the argument list even when its
  * own nodes are mutable (struct/scala's are `ArrayBuffer` / `LinkedHashMap`).
  * Returning the arguments alongside the result is the only channel there is.
  *
  * Separate from [[Subject]] rather than replacing it: a signature change
  * would break every consumer for a capability most subjects do not need.
  * omni-rust, -cpp, -ocaml, -elixir, -haskell and -clojure carry the same
  * pair, for the same reason.
  */
type SubjectArgs = List[Json] => (List[Json], Json)

/** A test failure (or a malformed spec). Distinct from an exception thrown
  * by the subject under test, which is a candidate for an `err` expectation.
  */
class OmniError(val text: String, val entry: Json = Json.Absent) extends RuntimeException(text)

/** Run-time options for a set of test entries. */
case class Flags(
    nulls: Boolean = true,
    name: Option[String] = None,
    all: Boolean = false,
    // The canonical `wait` flag: `wait` is final on java.lang.Object.
    waits: Json = Json.Absent,
)

object Flags:
  def nonull(): Flags = Flags(nulls = false)

/** The host of the system under test. Every hook is optional. */
case class Provider(
    subject: Option[String => Option[Subject]] = None,
    client: Option[Json => Provider] = None,
    contextify: Option[Json => Json] = None,
    inject: Option[(Json, Json) => Json] = None,
    // Build the `match.err` base from the raised error, REPLACING `errify`.
    // A library whose errors carry a code can then assert on it with
    // `match: {err: {code: "x"}}` instead of pattern-matching prose.
    errify: Option[Throwable => Json] = None,
)

// The newest spec format version this runner understands. A spec with no
// OMNI block is version 0: the original, lenient format, frozen forever.
// Version 1 turns on strict entry validation (see checkentry).
val SPECVERSION: Int = 1

// Capability strings this runner supports beyond the version baseline. A
// spec's OMNI.requires list is checked against this: an unknown capability
// refuses the spec loudly at load time, instead of a lagging port silently
// mis-running it. A spec turns each on only by requiring it.
val CAPABILITIES: List[String] = List("ctxargs", "fn", "wait")

// The complete set of fields an entry may carry. Under version 1 anything
// else is an error: an unrecognised key is almost always a typo'd
// assertion, and a typo'd assertion is a test that silently stopped
// testing.
private val ENTRYFIELDS =
  List("in", "args", "ctx", "out", "err", "match", "client", "id", "doc")

// Entry fields a capability adds, permitted only in a spec that requires it.
private val CAPFIELDS = Map("fn" -> "fn", "wait" -> "wait")

// The client and subject one entry runs against.
private case class TestPack(client: Provider, subject: Option[Subject])

object Runner:

  /** Load a spec: a path to a JSON file. */
  def loadspec(path: String): Json =
    val file = Paths.get(path)
    if !Files.exists(file) then throw OmniError(s"omni: cannot read spec: $path")
    Json.parse(Files.readString(file))

  // Read the spec's format version from its optional top-level OMNI block,
  // and refuse a spec this runner cannot faithfully run: a version newer
  // than SPECVERSION, or a required capability not in CAPABILITIES. A
  // present-but-null OMNI block is malformed - only a genuinely absent key
  // means legacy version 0.
  def resolveversion(alltests: Json): Int =
    if !alltests.has("OMNI") then return 0

    val meta = alltests.get("OMNI")
    val version = meta.get("version").asnum

    if !meta.ismap || version.isEmpty || version.get != math.floor(version.get) then
      throw OmniError("omni: malformed OMNI version block")

    val versionval = version.get

    if versionval < 0 || SPECVERSION < versionval then
      throw OmniError(s"omni: unsupported spec version: ${numstr(versionval)}")

    if meta.has("requires") then
      val requires = meta.get("requires").aslist.getOrElse {
        throw OmniError("omni: malformed OMNI requires list")
      }
      for cap <- requires do
        cap.asstr match
          case Some(text) if CAPABILITIES.contains(text) => ()
          case _ =>
            throw OmniError(s"omni: spec requires unsupported capability: ${stringify(cap)}")

    versionval.toInt

  // The capabilities a spec requires, which resolveversion has already
  // checked against CAPABILITIES.
  def resolverequires(alltests: Json): List[String] =
    alltests.get("OMNI").get("requires").aslist.getOrElse(List()).flatMap(_.asstr)

  /** Find `primary.<name>`, then `<name>`, then the whole spec. */
  def resolvespec(name: String, alltests: Json): Json =
    if name.isEmpty then return alltests

    val primary = alltests.get("primary").get(name)
    if !primary.isabsent then return primary

    val section = alltests.get(name)
    if !section.isabsent then return section

    alltests

  /** Nulls (and absent values) become NULLMARK. Always a fresh copy. */
  def fixjson(value: Json, donull: Boolean): Json =
    // Canonical returns the value UNCHANGED when donull is false
    // (typescript/src/Runner.ts): absent stays absent and null stays null.
    // Answering Json.Null for both collapsed two states the corpus
    // distinguishes. Same defect omni-lua and omni-rust carried
    // (voxgig/omni#17, #23).
    if value.isnone then (if donull then Json.str(NULLMARK) else value)
    else
      value match
        case Json.JList(entries) => Json.JList(entries.map(fixjson(_, donull)))
        case Json.JMap(entries) =>
          Json.JMap(ListMap.from(entries.map((key, entry) => (key, fixjson(entry, donull)))))
        case other => other

  /** The JSON form of an error: always at least {name,message}. */
  def errify(err: Throwable): Json =
    Json.map("name" -> Json.str(err.getClass.getSimpleName), "message" -> Json.str(errmessage(err)))

  def errmessage(err: Throwable): String =
    Option(err.getMessage).getOrElse(err.getClass.getSimpleName)

  /** Match one leaf: for a string, a /pattern/ of the subset, or a substring
    * that ignores the case of A to Z. A pattern that is refused is an
    * OmniError.
    */
  def matchval(check: Json, base: Json): Boolean =
    matchleaf(check, base) match
      case Left(sentence) => throw OmniError(s"omni: $sentence")
      case Right(verdict) => verdict

  /** Nothing when the source of a pattern is in the subset, otherwise one sentence. */
  def checkpattern(source: String): Option[String] = Subset.checkpattern(source)

  // The source of a want that is a pattern: it stands in slashes, with at
  // least one unit between them and no line end among them.
  private def sourceof(want: String): Option[String] =
    val last = want.length - 1
    if last < 2 || '/' != want.charAt(0) || '/' != want.charAt(last) then None
    else
      val source = want.substring(1, last)
      if source.exists(islineend) then None else Some(source)

  private def islineend(unit: Char): Boolean =
    0x0a == unit || 0x0d == unit || 0x2028 == unit || 0x2029 == unit

  // A to Z in lower case, and every other letter as it stands.
  private def fold(text: String): String =
    text.map(unit => if 'A' <= unit && unit <= 'Z' then (unit + ('a' - 'A')).toChar else unit)

  // Whether the want is found in the value, on the right, or one sentence for
  // a pattern that is refused, on the left.
  private[omni] def matchleaf(check: Json, base: Json): Either[String, Boolean] =
    if deepequal(check, base) then return Right(true)

    // Either mark stands for null here.
    if check.isnone || check.asstr.exists(text => UNDEFMARK == text || NULLMARK == text) then
      return Right(base.isnone || base.asstr.contains(NULLMARK))

    check.asstr match
      case Some(want) =>
        // An empty want would substring-match anything.
        if want.isEmpty then return Right(false)

        val basestr = stringify(base)

        sourceof(want) match
          case Some(source) => Subset.find(source, basestr)
          case None         => Right(fold(basestr).contains(fold(want)))

      case None => Right(deepequal(check, base))

  /** Convert NULLMARK sentinels back into real nulls. */
  def nullmodifier(value: Json): Json = value.asstr match
    case Some(NULLMARK) => Json.Null
    case Some(text)     => Json.str(text.replace(NULLMARK, "null"))
    case None           => value

  /** Make a runner for a spec file path and a provider. */
  def makeRunner(path: String, provider: Provider): RunnerPack =
    RunnerPack(loadspec(path), provider)

  /** Make a runner for an in-memory spec and a provider. */
  def makeRunner(spec: Json, provider: Provider = Provider()): RunnerPack =
    RunnerPack(spec, provider)

/** A loaded spec plus its provider. */
class RunnerPack(alltests: Json, provider: Provider):

  // Resolved once, at construction (i.e. inside makeRunner) - fail fast on
  // a spec version this runner cannot faithfully run, before any set runs.
  private val specversion: Int = Runner.resolveversion(alltests)
  private val requires: List[String] = Runner.resolverequires(alltests)

  /** Resolve one named section of the spec. */
  def runner(name: String, store: Json = Json.Absent): RunPack =
    val spec = Runner.resolvespec(name, alltests)
    var clients = Map.empty[String, Provider]

    val defclient = spec.get("DEF").get("client").asmap

    // A spec may define clients that a given test run never references.
    (defclient, provider.client) match
      case (Some(entries), Some(clientmaker)) =>
        for (clientname, cdef) <- entries do
          var copts = cdef.get("test").get("options")
          if copts.isabsent then copts = Json.map()
          provider.inject.foreach { inject =>
            if store.ismap then copts = inject(copts, store)
          }
          clients = clients.updated(clientname, clientmaker(copts))
      case _ => ()

    val subject = if name.isEmpty then None else provider.subject.flatMap(_(name))

    RunPack(spec, subject, provider, clients, name, specversion, requires)

/** What a runner returns for one named spec section. */
class RunPack(
    val spec: Json,
    val subject: Option[Subject],
    val client: Provider,
    clients: Map[String, Provider],
    name: String,
    specversion: Int,
    requires: List[String] = List(),
):

  private val ctxargs = requires.contains("ctxargs")
  private val fnon = requires.contains("fn")
  private val waiton = requires.contains("wait")

  /** A named group of the resolved spec. */
  def set(setname: String): Json = spec.get(setname)

  /** Run one set of test entries. */
  def runset(testspec: Json, testsubject: Option[Subject] = None): Unit =
    runsetflags(testspec, Flags(), testsubject)

  /** Run one set of test entries with flags. */
  def runsetflags(testspec: Json, flags: Flags, testsubject: Option[Subject] = None): Unit =
    drive(testspec, flags, testsubject, None)

  /** Everything [[runsetflags]] does, for a subject that may replace its
    * arguments. See [[SubjectArgs]].
    */
  def runsetflagsargs(testspec: Json, flags: Flags, argsubject: SubjectArgs): Unit =
    drive(testspec, flags, None, Some(argsubject))

  private def drive(
      testspec: Json,
      flags: Flags,
      testsubject: Option[Subject],
      argsubject: Option[SubjectArgs],
  ): Unit =
    val label = flags.name.getOrElse(if name.isEmpty then "set" else name)

    val usesubject = if argsubject.isDefined then None else testsubject.orElse(subject)
    if usesubject.isEmpty && argsubject.isEmpty && !fnon then
      throw OmniError(s"omni: no test subject for: $label")

    val testspecmap = Runner.fixjson(testspec, flags.nulls)
    val testset = testspecmap.get("set").aslist.getOrElse {
      throw OmniError(s"omni: test spec has no set: $label")
    }

    // Validated against the AUTHORED group (testspec, not testspecmap) -
    // null-normalisation above would otherwise hide an authored null from
    // checkentry. A malformed spec fails here, before any subject runs.
    if 1 <= specversion then
      checkset(label, testspec, testset, requires)

    val origset = testspec.get("set").aslist.getOrElse(testset)
    val waits = resolvewaits(label, flags, origset)
    val failures = ListBuffer.empty[String]

    for (rawentry, index) <- testset.zipWithIndex do
      try
        if !rawentry.ismap then
          throw OmniError(s"omni: $label[$index]: entry is not a map")

        var entry = rawentry
        var testpack = TestPack(client, None)
        var prestart: Option[Throwable] = None

        // A hook's raw error before the subject starts is still the entry's.
        try
          entry = resolveentry(rawentry, flags)
          testpack = resolvetestpack(entry, usesubject, argsubject)
        catch
          case omnierr: OmniError => throw omnierr
          case NonFatal(err)      => prestart = Some(err)

        if prestart.isEmpty && testpack.subject.isEmpty && argsubject.isEmpty then
          throw OmniError(s"omni: no test subject for: $label")

        val wait =
          if waiton && entry.has("wait") then Some(entry.get("wait"))
          else entry.get("id").asstr.flatMap(waits.get)

        def run(): Json = prestart match
          case Some(err) =>
            handleerror(label, index, entry, err)
            entry
          case None => runentry(label, index, entry, testpack, argsubject, flags)

        wait match
          case None => run()
          case Some(held) =>
            val stale =
              try Some(run())
              catch case _: OmniError => None
            stale.foreach { ran =>
              throw fail(label, index, ran, s"stale wait: ${stringify(held.get("cause"))}")
            }
      catch
        case err: OmniError if flags.all => failures += err.text

    if failures.nonEmpty then
      throw OmniError(
        s"omni: $label: ${failures.length} of ${testset.length} entries failed\n" +
          failures.mkString("\n"),
      )

  // An entry with no `out` expects a null (or absent) result.
  private def resolveentry(entry: Json, flags: Flags): Json =
    if flags.nulls && entry.get("out").isnone then entry.set("out", Json.str(NULLMARK))
    else entry

  private def resolvetestpack(
      entry: Json,
      usesubject: Option[Subject],
      argsubject: Option[SubjectArgs],
  ): TestPack =
    var testpack = TestPack(client, usesubject)

    entry.get("client").asstr.foreach { clientname =>
      val found = clients.getOrElse(
        clientname,
        throw OmniError(s"omni: unknown client: $clientname", entry),
      )
      testpack = testpack.copy(client = found)
      if argsubject.isEmpty then
        found.subject.flatMap(_(name)).foreach { clientsubject =>
          testpack = testpack.copy(subject = Some(clientsubject))
        }
    }

    if fnon then
      entry.get("fn").asstr.foreach { fn =>
        val fnsubject = testpack.client.subject.flatMap(_(fn)).getOrElse {
          throw OmniError(s"omni: unknown fn: $fn", entry)
        }
        testpack = testpack.copy(subject = Some(fnsubject))
      }

    testpack

  private def runentry(
      label: String,
      index: Int,
      rawentry: Json,
      testpack: TestPack,
      argsubject: Option[SubjectArgs],
      flags: Flags,
  ): Json =
    var entry = rawentry
    try
      val (args, withctx) = resolveargs(entry, testpack.client)
      entry = withctx

      // An args-subject returns its arguments alongside the result, so
      // `match.args` sees what the subject actually did with them. Under
      // one, only an entry's `fn` sets testpack.subject, and `fn` wins.
      val (callargs, rawres) = (testpack.subject, argsubject) match
        case (Some(call), _)    => (args, call(args))
        case (None, Some(call)) => call(args)
        case (None, None)       => throw OmniError(s"omni: no test subject for: $label")
      val res = Runner.fixjson(rawres, flags.nulls)
      entry = entry.set("res", res)
      checkresult(label, index, entry, callargs, res)
    catch
      case omnierr: OmniError => throw omnierr
      case NonFatal(err)      => handleerror(label, index, entry, err)

    entry

  private def iswait(wait: Json): Boolean =
    wait.ismap && wait.get("cause").asstr.exists(_.nonEmpty)

  // The runner-side waits: entry id to its declaration. Each must name an
  // entry of the set, so a declaration cannot outlive the entry it held.
  private def resolvewaits(label: String, flags: Flags, origset: List[Json]): ListMap[String, Json] =
    if flags.waits.isnone then return ListMap.empty

    val waits = flags.waits.asmap.getOrElse {
      throw OmniError(s"omni: $label: wait flag is not a map")
    }
    val ids = origset.flatMap(_.get("id").asstr)

    for (id, wait) <- waits do
      if !ids.contains(id) then throw OmniError(s"omni: $label: wait names no entry: $id")
      if !iswait(wait) then throw OmniError(s"omni: $label: wait for $id has no cause")

    waits

  // Build the argument list: `ctx`, `args`, or `in`. Under `ctxargs` an
  // entry with both passes the context first, then each argument.
  // `entryclient` is this entry's provider: the root, or its `client:`.
  private def resolveargs(entry: Json, entryclient: Provider): (List[Json], Json) =
    val hasctx = entry.has("ctx")
    val hasargs = entry.has("args")
    def arglist = entry.get("args").aslist.getOrElse(List(entry.get("args")))

    var args =
      if ctxargs && hasctx && hasargs then entry.get("ctx") :: arglist
      else if hasctx then List(entry.get("ctx"))
      else if hasargs then arglist
      else List(entry.get("in"))

    var out = entry

    if (hasctx || hasargs) && args.nonEmpty && args.head.ismap then
      var first = args.head
      client.contextify.foreach { contextify => first = contextify(first) }

      // The resolved client is a live Provider (closures over the system
      // under test), and this port's Json is a closed value model with no
      // host-object variant to hold one - so canonical's
      // `first.client = testpack.client` becomes presence, not identity:
      // enough for a subject to prove the runner attached a client at
      // all. `entryclient` is always set by the caller, so the marker is
      // unconditional once we get here.
      if first.ismap then first = first.set("client", Json.Bool(true))

      args = first :: args.tail
      out = out.set("ctx", first)

    (args, out)

  // Validate a version-1 group up front, against the AUTHORED entries -
  // null-normalisation would otherwise rewrite an authored null (e.g.
  // id: null) into a sentinel string and hide it from validation. A
  // malformed spec is a spec error, not a test result, so it fails before
  // any subject runs.
  private def checkset(
      label: String,
      testspec: Json,
      normalset: List[Json],
      requires: List[String],
  ): Unit =
    val origset = testspec.get("set").aslist.getOrElse(normalset)

    val markedempty = testspec.get("empty") match
      case Json.Bool(true) => true
      case _               => false

    if origset.isEmpty && !markedempty then
      throw OmniError(s"omni: empty test set: $label")

    for (entry, index) <- origset.zipWithIndex do
      checkentry(label, index, entry, requires)

  // Strict entry validation, applied when the spec declares version 1 or
  // later. The lenient format converts each of these mistakes into a
  // silent pass or a dead field; here they fail with the entry named.
  private def checkentry(label: String, index: Int, entry: Json, requires: List[String]): Unit =
    if !entry.ismap then throw fail(label, index, entry, "entry is not a map")

    for key <- entry.asmap.get.keys do
      if !ENTRYFIELDS.contains(key) && !CAPFIELDS.get(key).exists(requires.contains) then
        throw fail(label, index, entry, s"unknown entry field: $key")

    if requires.contains("ctxargs") then
      if entry.has("in") && (entry.has("args") || entry.has("ctx")) then
        throw fail(label, index, entry, "entry has in beside args or ctx")
    else
      val argsources = List("in", "args", "ctx").count(entry.has)
      if 1 < argsources then
        throw fail(label, index, entry, "entry has more than one of in, args, ctx")

    if entry.has("fn") && !entry.get("fn").asstr.exists(_.nonEmpty) then
      throw fail(label, index, entry, "entry fn is not a name")

    if entry.has("wait") && !iswait(entry.get("wait")) then
      throw fail(label, index, entry, "entry wait has no cause")

    if !entry.get("err").isnone && entry.has("out") then
      throw fail(label, index, entry, "entry has both err and out")

    if entry.has("id") && entry.get("id").asstr.isEmpty then
      throw fail(label, index, entry, "entry id is not a string")

  private def checkresult(
      label: String,
      index: Int,
      entry: Json,
      args: List[Json],
      res: Json,
  ): Unit =
    var matched = false

    val entryerr = entry.get("err")
    if !entryerr.isnone then
      throw fail(
        label, index, entry, "expected error did not occur",
        Some(stringify(entryerr)), Some(stringify(res)),
      )

    val check = entry.get("match")
    if !check.isnone then
      val base = Json.map(
        "in" -> entry.get("in"),
        "args" -> Json.JList(args),
        "out" -> entry.get("res"),
        "ctx" -> entry.get("ctx"),
      )
      matchcheck(label, index, entry, check, base)
      matched = true

    val out = entry.get("out")

    if deepequal(res, out) then return

    // NOTE: a match with no explicit out is a complete check on its own.
    if matched && (out.isnone || out.asstr.contains(NULLMARK)) then return

    throw fail(label, index, entry, "result mismatch", Some(stringify(out)), Some(stringify(res)))

  /** The error base a `match.err` sees: the provider's own, when it has one. */
  private def errbase(err: Throwable): Json =
    client.errify match
      case Some(hook) => hook(err)
      case None       => Runner.errify(err)

  private def handleerror(label: String, index: Int, entry: Json, err: Throwable): Unit =
    val entryerr = entry.get("err")

    if !entryerr.isnone then
      val istrue = entryerr match
        case Json.Bool(true) => true
        case _               => false

      if istrue || found(label, index, entry, entryerr, Json.str(Runner.errmessage(err))) then
        val check = entry.get("match")
        if !check.isnone then
          val base = Json.map(
            "in" -> entry.get("in"),
            "out" -> entry.get("res"),
            "ctx" -> entry.get("ctx"),
            "err" -> errbase(err),
          )
          matchcheck(label, index, entry, check, base)
        return

      throw fail(
        label, index, entry, "error mismatch",
        Some(stringify(entryerr)), Some(Runner.errmessage(err)),
      )

    throw fail(label, index, entry, "unexpected error", None, Some(Runner.errmessage(err)))

  // Check that every leaf of `check` is present, and matches, in `base`.
  private def matchcheck(
      label: String,
      index: Int,
      entry: Json,
      check: Json,
      base: Json,
      path: List[String] = List(),
  ): Unit =
    val where = if path.isEmpty then "<root>" else pathify(path)

    check match
      case Json.JList(entries) =>
        for (subcheck, at) <- entries.zipWithIndex do
          matchcheck(label, index, entry, subcheck, base, path :+ at.toString)

      case Json.JMap(entries) =>
        for (key, subcheck) <- entries do
          matchcheck(label, index, entry, subcheck, base, path :+ key)

      case leaf =>
        val baseval = getpath(base, path)

        // The sentinels are tested BEFORE the identity check below.
        // Otherwise a subject returning the literal string "__UNDEF__"
        // satisfies an assertion that the key is absent - two mutually
        // exclusive states passing one check. A sentinel that accepts its
        // own literal is not a sentinel. (NULLMARK still accepts NULLMARK:
        // under the default null flag a real null has already been
        // normalised to it, so the two are genuinely indistinguishable here
        // - that one needs a raw-value escape, not an ordering change.)

        // Explicitly absent: satisfied only by a genuinely missing key,
        // never by a present null (the distinction the sentinels exist to
        // keep).
        if leaf.asstr.contains(UNDEFMARK) then
          if !baseval.isabsent then
            throw fail(
              label, index, entry, s"expected absent at $where",
              Some("absent"), Some(stringify(baseval)),
            )

        // Explicitly null: satisfied only by a present null.
        else if leaf.asstr.contains(NULLMARK) then
          if !(baseval.isnull || baseval.asstr.contains(NULLMARK)) then
            throw fail(
              label, index, entry, s"expected null at $where",
              Some("null"), Some(stringify(baseval)),
            )

        // Explicitly present: any present value, including null.
        else if leaf.asstr.contains(EXISTSMARK) then
          if baseval.isabsent then
            throw fail(
              label, index, entry, s"expected present at $where",
              Some("present"), Some("absent"),
            )

        // Identical values match. This sits below the sentinel branches on
        // purpose - see the note above.
        else if deepequal(leaf, baseval) then ()

        // A concrete expectation never matches a missing key - a match leaf
        // against an absent value must fail, not substring-match
        // "undefined".
        else if baseval.isabsent then
          throw fail(
            label, index, entry, s"match failed at $where",
            Some(stringify(leaf)), Some("absent"),
          )

        else if !found(label, index, entry, leaf, baseval) then
          throw fail(
            label, index, entry, s"match failed at $where",
            Some(stringify(leaf)), Some(stringify(baseval)),
          )

  // The runner's own use of a want: a pattern that is refused fails the entry.
  private def found(label: String, index: Int, entry: Json, check: Json, base: Json): Boolean =
    Runner.matchleaf(check, base) match
      case Left(sentence) => throw fail(label, index, entry, sentence)
      case Right(verdict) => verdict

  // The label of one entry, for failure messages.
  private def entryref(label: String, index: Int, entry: Json): String =
    val id = entry.get("id")
    val idpart = if id.isabsent then "" else s" (${stringify(id)})"
    s"$label[$index]$idpart"

  private def fail(
      label: String,
      index: Int,
      entry: Json,
      reason: String,
      expected: Option[String] = None,
      actual: Option[String] = None,
  ): OmniError =
    val msg = StringBuilder(s"omni: ${entryref(label, index, entry)}: $reason")

    expected.foreach(text => msg.append(s"\n  expected: $text"))
    actual.foreach(text => msg.append(s"\n  actual:   $text"))

    val summary = entry.asmap
      .map(entries => entries.filterNot((key, _) => Set("res", "thrown", "ctx").contains(key)))
      .getOrElse(ListMap.empty[String, Json])

    msg.append(s"\n  entry:    ${stringify(Json.JMap(summary))}")

    OmniError(msg.toString, entry)
