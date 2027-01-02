// RUN: make test
//
// The capability suite: the groups of spec/ext.json, which requires
// ctxargs, fn and wait, and the runner flag `all`.

package voxgig.omni.test

import java.util.Locale
import java.util.regex.Pattern
import scala.collection.immutable.ListMap

import voxgig.omni.*

object Ext:

  import Main.{FIB, testcase}

  // The ctxargs subject: the context comes first, and must arrive
  // contextified with its client attached.
  val FIBSHIFTED: Subject = args =>
    val ctx = args.head
    if !ctx.get("mark").asstr.contains("CTX") || ctx.get("client").isnone then
      throw FibError("fib: context not delivered")
    val shift = ctx.get("shift").asnum.getOrElse(0.0)
    def shifted(value: Json): Json = value.asnum.fold(value)(num => Json.num(num + shift))
    Fib.fibrange(shifted(args(1)), shifted(args(2)))

  // The pattern pins reach matchval and checkpattern through these subjects,
  // which count their calls so that the suite can tell a skipped entry.
  private var patterncalls = 0

  val MATCHVAL: Subject = args =>
    patterncalls += 1
    Json.Bool(Runner.matchval(args.head, args(1)))

  val CHECKPATTERN: Subject = args =>
    patterncalls += 1
    val source = args.head.asstr.getOrElse {
      throw IllegalArgumentException("checkpattern: the source is no text")
    }
    Json.str(Runner.checkpattern(source).getOrElse(""))

  def patternentries(value: Json): Int =
    val fn = value.get("fn").asstr
    val own = if fn.contains("matchval") || fn.contains("checkpattern") then 1 else 0
    val kids = value.asmap.map(_.values.toList).orElse(value.aslist).getOrElse(List())
    own + kids.map(patternentries).sum

  // Every group of the section, as the spec that was loaded names them.
  def patterngroups(): Unit =
    val P = Runner.makeRunner(Main.specfile("ext.json"), Main.fibprovider(0.0)).runner("pattern")
    for group <- P.spec.asmap.get.keys do P.runset(P.set(group))

  def runner(spec: Json): RunPack = Runner.makeRunner(spec, Main.fibprovider(0.0)).runner("fib")

  def refuses(pattern: String)(run: => Unit): Unit =
    try run
    catch
      case err: OmniError =>
        if !Pattern.compile(pattern).matcher(err.text).find() then
          throw IllegalStateException(s"omni: expected an OmniError matching [$pattern]: ${err.text}")
        return

    throw IllegalStateException(s"omni: expected an OmniError matching [$pattern]")

  def v1(requires: List[String], set: Json*): Json =
    Json.map(
      "OMNI" -> Json.map(
        "version" -> Json.num(1),
        "requires" -> Json.JList(requires.map(Json.str)),
      ),
      "fib" -> Json.map("g" -> Json.map("set" -> Json.list(set*))),
    )

  def waitflag(id: String, cause: String): Json =
    Json.map(id -> Json.map("cause" -> Json.str(cause)))

  val OUTSIDE = "pattern outside the subset: "
  val LAZY = "a lazy quantifier (the greedy one matches the same texts)"
  val HALF = "half of a character past the BMP"
  val HIGH = "\ud83d"
  val LOW = "\ude00"

  def raises(message: String)(run: => Unit): Unit =
    try run
    catch
      case err: OmniError =>
        if message != err.text then
          throw IllegalStateException(s"omni: expected [$message], got [${err.text}]")
        return

    throw IllegalStateException(s"omni: expected an OmniError: $message")

  def found(want: String, value: String, expected: Boolean): Unit =
    found(Json.str(want), Json.str(value), expected)

  def found(want: Json, value: Json, expected: Boolean): Unit =
    val got = Runner.matchval(want, value)
    if expected != got then
      val pair = Util.jsonstr(Json.list(want, value))
      throw IllegalStateException(s"omni: matchval $pair gave $got")

  // No sentence stands for a source inside the subset.
  def checked(source: String, what: Option[String]): Unit =
    val want = what.map(text => s"$OUTSIDE$text: /$source/")
    val got = Runner.checkpattern(source)
    if want != got then
      throw IllegalStateException(
        s"omni: checkpattern ${Util.jsonstr(Json.str(source))} gave [$got], not [$want]",
      )

  def nest(open: String, depth: Int): String = open * depth + "a" + ")" * depth

  def suite(): Unit =
    val R = Runner.makeRunner(Main.specfile("ext.json"), Main.fibprovider(0.0)).runner("fib")

    testcase("capabilities") {
      for cap <- List("ctxargs", "fn", "wait") do
        if !CAPABILITIES.contains(cap) then
          throw IllegalStateException(s"omni: missing capability: $cap")
    }

    testcase("ctxargs") { R.runset(R.set("ctxargs"), Some(FIBSHIFTED)) }
    testcase("fn") { R.runset(R.set("fn"), Some(FIB)) }
    testcase("wait") { R.runset(R.set("wait"), Some(FIB)) }

    testcase("pattern") {
      patterncalls = 0
      patterngroups()
      val entries = patternentries(Runner.loadspec(Main.specfile("ext.json")))
      if 0 == entries || entries != patterncalls then
        throw IllegalStateException(s"omni: pattern: ran $patterncalls of $entries entries")
    }

    testcase("pattern: every answer is the same in every locale") {
      val before = Locale.getDefault
      Locale.setDefault(Locale.forLanguageTag("tr-TR"))
      try patterngroups()
      finally Locale.setDefault(before)
    }

    testcase("a waiting entry that passes fails the set") {
      val W = runner(v1(List("wait"), Json.map(
        "in" -> Json.num(5), "out" -> Json.num(5),
        "wait" -> Json.map("cause" -> Json.str("gone#1")),
      )))
      refuses("""\[0\]: stale wait: gone#1""") { W.runset(W.set("g"), Some(FIB)) }
    }

    testcase("the wait flag holds an entry by id") {
      val W = runner(v1(List(),
        Json.map("id" -> Json.str("a"), "in" -> Json.num(6), "out" -> Json.num(9)),
        Json.map("in" -> Json.num(7), "out" -> Json.num(13)),
      ))
      W.runsetflags(W.set("g"), Flags(waits = waitflag("a", "flag#1")), Some(FIB))
    }

    testcase("the wait flag fails when its entry passes") {
      val W = runner(v1(List(),
        Json.map("id" -> Json.str("a"), "in" -> Json.num(6), "out" -> Json.num(8)),
      ))
      refuses("stale wait: flag#1") {
        W.runsetflags(W.set("g"), Flags(waits = waitflag("a", "flag#1")), Some(FIB))
      }
    }

    testcase("the wait flag must name an entry") {
      val W = runner(v1(List(),
        Json.map("id" -> Json.str("a"), "in" -> Json.num(6), "out" -> Json.num(8)),
      ))
      refuses("wait names no entry: zz") {
        W.runsetflags(W.set("g"), Flags(waits = waitflag("zz", "c")), Some(FIB))
      }
    }

    testcase("a wait needs a cause") {
      val W = runner(v1(List("wait"),
        Json.map("in" -> Json.num(6), "out" -> Json.num(9), "wait" -> Json.map()),
      ))
      refuses("entry wait has no cause") { W.runset(W.set("g"), Some(FIB)) }
    }

    testcase("wait and fn are unknown fields unless required") {
      val W = runner(v1(List(), Json.map(
        "in" -> Json.num(6), "out" -> Json.num(9),
        "wait" -> Json.map("cause" -> Json.str("c")),
      )))
      refuses("unknown entry field: wait") { W.runset(W.set("g"), Some(FIB)) }
      val F = runner(v1(List(),
        Json.map("fn" -> Json.str("fib"), "in" -> Json.num(6), "out" -> Json.num(8)),
      ))
      refuses("unknown entry field: fn") { F.runset(F.set("g"), Some(FIB)) }
    }

    testcase("an unknown fn is a spec error") {
      val F = runner(v1(List("fn"),
        Json.map("fn" -> Json.str("nope"), "in" -> Json.num(6), "out" -> Json.num(8)),
      ))
      refuses("unknown fn: nope") { F.runset(F.set("g"), Some(FIB)) }
    }

    testcase("ctx with args needs ctxargs, and never takes in") {
      val N = runner(v1(List(), Json.map(
        "ctx" -> Json.map("shift" -> Json.num(0)),
        "args" -> Json.list(Json.num(0), Json.num(1)),
        "out" -> Json.list(Json.num(0), Json.num(1)),
      )))
      refuses("more than one of in, args, ctx") { N.runset(N.set("g"), Some(FIBSHIFTED)) }
      val I = runner(v1(List("ctxargs"), Json.map(
        "in" -> Json.num(1),
        "ctx" -> Json.map("shift" -> Json.num(0)),
        "out" -> Json.list(Json.num(0)),
      )))
      refuses("entry has in beside args or ctx") { I.runset(I.set("g"), Some(FIBSHIFTED)) }
    }

    testcase("a legacy spec ignores fn and wait") {
      val L = runner(Json.map("fib" -> Json.map("g" -> Json.map("set" -> Json.list(
        Json.map(
          "in" -> Json.num(6), "out" -> Json.num(8), "fn" -> Json.str("nope"),
          "wait" -> Json.map("cause" -> Json.str("c")),
        ),
      )))))
      L.runset(L.set("g"), Some(FIB))
    }

    testcase("a raising hook is the entry's error, not the set's") {
      val provider = Provider(
        subject = Some(_ => Some(FIB)),
        contextify = Some(_ => throw RuntimeException("contextify boom")),
      )
      def run(spec: Json): RunPack = Runner.makeRunner(spec, provider).runner("fib")
      val E = run(v1(List(),
        Json.map("ctx" -> Json.map("n" -> Json.num(6)), "err" -> Json.str("contextify boom")),
      ))
      E.runset(E.set("g"), Some(FIB))
      val U = run(v1(List(),
        Json.map("ctx" -> Json.map("n" -> Json.num(6)), "out" -> Json.num(8)),
      ))
      refuses("""\[0\]: unexpected error\n\s+actual:\s+contextify boom""") {
        U.runset(U.set("g"), Some(FIB))
      }
      val W = run(v1(List("wait"), Json.map(
        "ctx" -> Json.map("n" -> Json.num(6)), "out" -> Json.num(8),
        "wait" -> Json.map("cause" -> Json.str("hook#1")),
      )))
      W.runset(W.set("g"), Some(FIB))
      val F = Runner.makeRunner(
        v1(List("fn"),
          Json.map("fn" -> Json.str("boom"), "in" -> Json.num(6), "err" -> Json.str("subject boom")),
        ),
        Provider(subject = Some { name =>
          if "boom" == name then throw RuntimeException("subject boom")
          Some(FIB)
        }),
      ).runner("fib")
      F.runset(F.set("g"), Some(FIB))
    }

    testcase("a waiting entry holds a hook's error raised before the subject starts") {
      val provider = Provider(subject = Some { name =>
        if "boom" == name then throw RuntimeException("subject boom")
        if "fib" == name then Some(FIB) else None
      })
      def run(spec: Json): RunPack = Runner.makeRunner(spec, provider).runner("fib")
      val H = run(v1(List("fn", "wait"), Json.map(
        "fn" -> Json.str("boom"), "in" -> Json.num(6), "out" -> Json.num(8),
        "wait" -> Json.map("cause" -> Json.str("hook#2")),
      )))
      H.runset(H.set("g"), Some(FIB))
      val S = run(v1(List("fn", "wait"), Json.map(
        "fn" -> Json.str("boom"), "in" -> Json.num(6), "err" -> Json.str("subject boom"),
        "wait" -> Json.map("cause" -> Json.str("hook#3")),
      )))
      refuses("""\[0\]: stale wait: hook#3""") { S.runset(S.set("g"), Some(FIB)) }
    }

    testcase("fn needs no default subject, but an entry without fn does") {
      val provider = Provider(subject = Some(name => if "fibx" == name then Some(FIB) else None))
      def run(spec: Json): RunPack = Runner.makeRunner(spec, provider).runner("fib")
      val R = run(v1(List("fn"),
        Json.map("fn" -> Json.str("fibx"), "in" -> Json.num(6), "out" -> Json.num(8)),
      ))
      R.runset(R.set("g"))
      val N = run(v1(List("fn"),
        Json.map("fn" -> Json.str("fibx"), "in" -> Json.num(6), "out" -> Json.num(8)),
        Json.map("in" -> Json.num(6), "out" -> Json.num(8)),
      ))
      refuses("^omni: no test subject for: fib$") { N.runset(N.set("g")) }
      val L = run(v1(List(), Json.map("in" -> Json.num(6), "out" -> Json.num(8))))
      refuses("^omni: no test subject for: fib$") { L.runset(L.set("g")) }
    }

    testcase("a wait is found by an id the entry owns, never an inherited one") {
      val R = runner(v1(List(),
        Json.map("id" -> Json.str("constructor"), "in" -> Json.num(6), "out" -> Json.num(8)),
        Json.map("id" -> Json.str("toString"), "in" -> Json.num(7), "out" -> Json.num(13)),
      ))
      R.runset(R.set("g"), Some(FIB))
      R.runsetflags(R.set("g"), Flags(waits = Json.map()), Some(FIB))
    }

    testcase("all reports every failure at once") {
      val A = runner(v1(List(),
        Json.map("in" -> Json.num(5), "out" -> Json.num(6)),
        Json.map("in" -> Json.num(6), "out" -> Json.num(8)),
        Json.map("in" -> Json.num(7), "out" -> Json.num(14)),
      ))
      refuses(
        """(?s)^omni: fib: 2 of 3 entries failed\n.*fib\[0\]: result mismatch.*fib\[2\]: result mismatch""",
      ) {
        A.runsetflags(A.set("g"), Flags(all = true), Some(FIB))
      }
      refuses("""^omni: fib\[0\]: result mismatch""") { A.runset(A.set("g"), Some(FIB)) }
    }

    testcase("an entry whose want is a pattern outside the subset fails, with the gate's sentence") {
      val R = runner(v1(List(),
        Json.map("in" -> Json.num(-3), "err" -> Json.str("/index+?/")),
        Json.map(
          "in" -> Json.num(5), "out" -> Json.num(5),
          "match" -> Json.map("out" -> Json.str("/5{,2}/")),
        ),
        Json.map("in" -> Json.num(6), "out" -> Json.num(8)),
      ))
      val lazyline = s"fib[0]: $OUTSIDE$LAZY at 6: /index+?/\n"
      val countline = s"fib[1]: ${OUTSIDE}a { that opens no count (write \\{) at 1: /5{,2}/\n"

      def message(run: => Unit): String =
        try
          run
          ""
        catch case err: OmniError => err.text

      val all = message(R.runsetflags(R.set("g"), Flags(all = true), Some(FIB)))
      val both = all.contains(lazyline) && all.contains(countline)
      if !all.startsWith("omni: fib: 2 of 3 entries failed\n") || !both then
        throw IllegalStateException(s"omni: with all, got [$all]")

      val first = message(R.runset(R.set("g"), Some(FIB)))
      if !first.startsWith("omni: " + lazyline) then
        throw IllegalStateException(s"omni: without all, got [$first]")
    }

    testcase("a pattern, or a text, that the engine gives up on fails its entry, and the run goes on") {
      val text = "a" + "x" * 1000000 + "b"
      val subject: Subject = args =>
        val n = args.head.asnum.getOrElse(0.0)
        if n < 0 then throw IllegalArgumentException(text)
        if 0 == n then Json.str(text) else args.head

      def message(run: => Unit): String =
        try
          run
          ""
        catch case err: OmniError => err.text

      for source <- List("a?" * 100000, "(a|x)*b") do
        val want = Json.str(s"/$source/")
        val refused = s"pattern the engine refuses: /$source/"
        checked(source, None)
        raises("omni: " + refused) { Runner.matchval(want, Json.str(text)) }

        val R = runner(v1(List("wait"),
          Json.map("in" -> Json.num(-1), "err" -> want),
          Json.map(
            "in" -> Json.num(-1), "err" -> Json.Bool(true),
            "match" -> Json.map("err" -> Json.map("message" -> want)),
          ),
          Json.map("in" -> Json.num(0), "match" -> Json.map("out" -> want)),
          Json.map(
            "in" -> Json.num(-1), "err" -> want,
            "wait" -> Json.map("cause" -> Json.str("engine#1")),
          ),
          Json.map("in" -> Json.num(1), "out" -> Json.num(1)),
        ))
        val all = message(R.runsetflags(R.set("g"), Flags(all = true), Some(subject)))
        val named = (0 to 2).forall(index => all.contains(s"fib[$index]: $refused\n"))
        if !all.startsWith("omni: fib: 3 of 5 entries failed\n") || !named then
          throw IllegalStateException(s"omni: with all, got [${all.take(200)}]")

        val first = message(R.runset(R.set("g"), Some(subject)))
        if !first.startsWith(s"omni: fib[0]: $refused\n") then
          throw IllegalStateException(s"omni: without all, got [${first.take(200)}]")
    }

    testcase("matchval raises on a pattern outside the subset") {
      raises(s"omni: $OUTSIDE$LAZY at 2: /a+?/") {
        Runner.matchval(Json.str("/a+?/"), Json.str("aa"))
      }
      raises(s"omni: ${OUTSIDE}a { that opens no count (write \\{) at 1: /a{,3}/") {
        Runner.matchval(Json.str("/a{,3}/"), Json.str("a{,3}"))
      }
    }

    testcase("equality and the form of a want come before the gate") {
      found("/a+?/", "/a+?/", true)
      found("a+?", "xA+?x", true)
      found("/a\n+?/", "x/A\n+?/x", true)
      found("/a\r+?/", "x/A\r+?/x", true)
      found("/a\u2028+?/", "x/A\u2028+?/x", true)
      found("/a\u2029+?/", "x/A\u2029+?/x", true)
      found("//", "a//b", true)
    }

    testcase("a want that is a mark stands for null, and is no text") {
      for want <- List(Json.str("__NULL__"), Json.str("__UNDEF__"), Json.Null, Json.Absent) do
        for base <- List(Json.Null, Json.Absent, Json.str("__NULL__")) do found(want, base, true)
        for text <- List("", "null", "a __null__ b", "a __undef__ b") do
          found(want, Json.str(text), false)
        found(want, Json.num(0.0), false)
        found(want, Json.Bool(false), false)
      found(Json.Null, Json.str("__UNDEF__"), false)
    }

    testcase("checkpattern answers with nothing or one sentence") {
      checked("a+", None)
      checked("a+?", Some(s"$LAZY at 2"))
      checked("", Some("an empty pattern at 0"))
    }

    testcase("half of a character past the BMP is outside, wherever it stands") {
      checked(HIGH, Some(s"$HALF at 0"))
      checked(LOW, Some(s"$HALF at 0"))
      checked("a" + LOW, Some(s"$HALF at 1"))
      checked(LOW + HIGH, Some(s"$HALF at 0"))
      checked("\\" + HIGH, Some(s"$HALF at 1"))
      checked("[" + HIGH + "]", Some(s"$HALF at 1"))
      checked("a" + HIGH + "+", Some(s"$HALF at 1"))
      checked("(?:" + HIGH + LOW + ")+", None)
      checked(HIGH + LOW + "+", Some("a quantifier on a character past the BMP (group it) at 2"))
      checked("[" + HIGH + LOW + "]", Some("a character past the BMP in a class at 1"))
      checked("\\ud83d", Some(s"$HALF at 0"))
      checked("\\ud83d\\ude00", Some(s"$HALF at 0"))
    }

    testcase("half of a character past the BMP in a text is a unit like any other") {
      found("/^.$/", HIGH, true)
      found("/^.$/", LOW, true)
      found("/^..$/", HIGH + LOW, true)
      found("/^.$/", HIGH + LOW, false)
      found("/^..$/", LOW + HIGH, true)
      found("/^[^a]$/", HIGH, true)
      found("/^\\W$/", LOW, true)
      found("/^\\w$/", LOW, false)
      found("/^\\S$/", HIGH, true)
      found("/a.b/", "a" + HIGH + "b", true)
      found("/^a.b$/", "a" + HIGH + LOW + "b", false)
      found("/\\bx/", HIGH + "x", true)
      found("/^\\D\\D$/", LOW + LOW, true)
      found("x", HIGH + "X" + LOW, true)
      found(HIGH, HIGH, true)
      found(HIGH, "a" + HIGH + "b", true)
      raises(s"omni: $OUTSIDE$HALF at 0: /$HIGH/") {
        Runner.matchval(Json.str("/" + HIGH + "/"), Json.str("a" + HIGH))
      }
    }

    testcase("a count and a nesting are held at their bounds, whatever the digits") {
      val inside = List(
        "a{0999}", "a{1000}", "a{0,1000}", "a{1000,}", "((a{10}){10}){10}", "(a{0}){1000}",
        "(a{1000}){0}", "(a?){1000}", "(a{1000})*", "\\xff", "\\uffff", "\\u0000",
        "[\\x00-\\uffff]", "\\ud7ff\\ue000",
      )
      for source <- inside do checked(source, None)
      val past = List(
        "a{1001}", "a{01000}", "a{1000,1001}", "a{4294967297}", "a{18446744073709551617}",
        "a{99999999999999999999}",
      )
      for source <- past do checked(source, Some("a count past 1000 at 1"))
      checked("a{2,1}", Some("a count out of order at 1"))
      checked("((a{10}){10}){11}", Some("counts that multiply past 1000 at 0"))
      checked("(a{2}){501}", Some("counts that multiply past 1000 at 0"))

      checked(nest("(", 50), None)
      checked(nest("(?:", 50), None)
      checked(nest("(", 51), Some("groups nested past 50 at 50"))

      val many = "a" * 70000
      checked(many + "b", None)
      checked(many + "+?", Some(s"$LAZY at 70001"))

      val text = "a" + "x" * 1000 + "b"
      found("/^a[^b]{1000}b$/", text, true)
      found("/^a[^b]{999}b$/", text, false)
      found("/^(?:ax*)+b$/", text, true)
    }

    testcase("jsonstr writes the keys of a map in the order of their code units") {
      val keys = List("b", "a", "\uffee", HIGH + LOW, "10", "9", "\u00e9", "e\u0301", "Z")
      val built = Json.JMap(ListMap.from(keys.map(key => key -> Json.num(1))))
      val want = "{\"10\":1,\"9\":1,\"Z\":1,\"a\":1,\"b\":1,\"e\u0301\":1,\"\u00e9\":1,\"" +
        HIGH + LOW + "\":1,\"\uffee\":1}"
      val got = Util.jsonstr(built)
      if want != got then throw IllegalStateException(s"omni: jsonstr gave $got")
    }
