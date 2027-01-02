// RUN: make test
// RUN-SOME: java -jar build/omnitest.jar 'ext wait'
//
// The capability suite: spec/ext.json requires ctxargs, fn and wait, and
// every port that carries them runs it, beside the runner flag `all`.

package voxgig.omni.test

import java.util.Locale
import voxgig.omni.CAPABILITIES
import voxgig.omni.Flags
import voxgig.omni.Json
import voxgig.omni.OmniError
import voxgig.omni.Provider
import voxgig.omni.RunPack
import voxgig.omni.Subject
import voxgig.omni.checkpattern
import voxgig.omni.jsonstr
import voxgig.omni.loadspec
import voxgig.omni.makeRunner
import voxgig.omni.matchval

// The ctxargs subject: the context comes first, and must arrive
// contextified with its client attached.
val FIBSHIFTED: Subject = { args ->
    val ctx = args[0]
    if ("CTX" != ctx.get("mark").asstr || ctx.get("client").isnone) {
        throw FibError("fib: context not delivered")
    }
    val shift = ctx.get("shift").asnum ?: 0.0
    Fib.fibrange(shifted(args[1], shift), shifted(args[2], shift))
}

private fun shifted(index: Json, shift: Double): Json {
    val num = index.asnum ?: return index
    return Json.num(num + shift)
}

// The pattern pins reach matchval and checkpattern through these subjects,
// which count their calls so that the suite can tell a skipped entry.
private var patterncalls = 0

val MATCHVAL: Subject = { args ->
    patterncalls++
    Json.Bool(matchval(args[0], args[1]))
}

val CHECKPATTERN: Subject = { args ->
    patterncalls++
    val source = args[0].asstr ?: throw IllegalArgumentException("checkpattern: the source is no text")
    Json.str(checkpattern(source) ?: "")
}

private fun patternentries(val_: Json): Int {
    val fn = val_.get("fn").asstr
    val own = if ("matchval" == fn || "checkpattern" == fn) 1 else 0
    val kids = val_.asmap?.values ?: val_.aslist ?: emptyList()
    return own + kids.sumOf { patternentries(it) }
}

// Every group of the section, as the spec that was loaded names them.
private fun patterngroups() {
    val P = makeRunner(specfile("ext.json"), fibprovider(0.0)).runner("pattern")
    for (group in P.spec.asmap!!.keys) {
        P.runset(P.set(group))
    }
}

private fun extrunner(spec: Json): RunPack = makeRunner(spec, fibprovider(0.0)).runner("fib")

private fun v1(requires: String, set: String): Json =
    Json.parse("""{"OMNI":{"version":1,"requires":$requires},"fib":{"g":{"set":$set}}}""")

private fun refuses(pattern: String, run: () -> Unit) {
    try {
        run()
    } catch (err: OmniError) {
        val msg = err.message ?: ""
        if (!Regex(pattern).containsMatchIn(msg)) {
            throw IllegalStateException("omni: expected an OmniError matching [$pattern], got: $msg")
        }
        return
    }

    throw IllegalStateException("omni: expected an OmniError matching [$pattern]")
}

private fun waitflag(text: String): Flags = Flags(wait = Json.parse(text))

private const val OUTSIDE = "pattern outside the subset: "
private const val LAZY = "a lazy quantifier (the greedy one matches the same texts)"
private const val HALF = "half of a character past the BMP"
private const val HIGH = "\ud83d"
private const val LOW = "\ude00"

private fun raises(message: String, run: () -> Unit) {
    try {
        run()
    } catch (err: OmniError) {
        if (message != err.message) {
            throw IllegalStateException("omni: expected [$message], got [${err.message}]")
        }
        return
    }

    throw IllegalStateException("omni: expected an OmniError: $message")
}

private fun found(want: String, value: String, expected: Boolean) =
    found(Json.str(want), Json.str(value), expected)

private fun found(want: Json, value: Json, expected: Boolean) {
    val got = matchval(want, value)
    if (expected != got) {
        throw IllegalStateException("omni: matchval ${jsonstr(Json.list(want, value))} gave $got")
    }
}

// A null sentence stands for a source inside the subset.
private fun checked(source: String, what: String?) {
    val want = what?.let { "$OUTSIDE$it: /$source/" }
    val got = checkpattern(source)
    if (want != got) {
        throw IllegalStateException("omni: checkpattern ${jsonstr(Json.str(source))} gave [$got], not [$want]")
    }
}

private fun nest(open: String, depth: Int): String = open.repeat(depth) + "a" + ")".repeat(depth)

fun extsuite() {
    testcase("ext capabilities") {
        for (cap in listOf("ctxargs", "fn", "wait")) {
            if (cap !in CAPABILITIES) {
                throw IllegalStateException("omni: missing capability: $cap")
            }
        }
    }

    for ((group, subject) in listOf("ctxargs" to FIBSHIFTED, "fn" to FIB, "wait" to FIB)) {
        testcase("ext $group") {
            val R = makeRunner(specfile("ext.json"), fibprovider(0.0)).runner("fib")
            R.runset(R.set(group), subject)
        }
    }

    testcase("ext pattern") {
        patterncalls = 0
        patterngroups()
        val entries = patternentries(loadspec(specfile("ext.json")))
        if (0 == entries || entries != patterncalls) {
            throw IllegalStateException("omni: pattern: ran $patterncalls of $entries entries")
        }
    }

    testcase("ext pattern: every answer is the same in every locale") {
        val before = Locale.getDefault()
        Locale.setDefault(Locale.forLanguageTag("tr-TR"))
        try {
            patterngroups()
        } finally {
            Locale.setDefault(before)
        }
    }

    testcase("a waiting entry that passes fails the set") {
        val R = extrunner(v1("""["wait"]""", """[{"in":5,"out":5,"wait":{"cause":"gone#1"}}]"""))
        refuses("""\[0\]: stale wait: gone#1""") { R.runset(R.set("g"), FIB) }
    }

    testcase("the wait flag holds an entry by id") {
        val R = extrunner(v1("[]", """[{"id":"a","in":6,"out":9},{"in":7,"out":13}]"""))
        R.runsetflags(R.set("g"), waitflag("""{"a":{"cause":"flag#1"}}"""), FIB)
    }

    testcase("the wait flag fails when its entry passes") {
        val R = extrunner(v1("[]", """[{"id":"a","in":6,"out":8}]"""))
        refuses("stale wait: flag#1") {
            R.runsetflags(R.set("g"), waitflag("""{"a":{"cause":"flag#1"}}"""), FIB)
        }
    }

    testcase("the wait flag must name an entry") {
        val R = extrunner(v1("[]", """[{"id":"a","in":6,"out":8}]"""))
        refuses("wait names no entry: zz") {
            R.runsetflags(R.set("g"), waitflag("""{"zz":{"cause":"c"}}"""), FIB)
        }
    }

    testcase("a wait needs a cause") {
        val R = extrunner(v1("""["wait"]""", """[{"in":6,"out":9,"wait":{}}]"""))
        refuses("entry wait has no cause") { R.runset(R.set("g"), FIB) }
    }

    testcase("wait and fn are unknown fields unless required") {
        val W = extrunner(v1("[]", """[{"in":6,"out":9,"wait":{"cause":"c"}}]"""))
        refuses("unknown entry field: wait") { W.runset(W.set("g"), FIB) }
        val F = extrunner(v1("[]", """[{"fn":"fib","in":6,"out":8}]"""))
        refuses("unknown entry field: fn") { F.runset(F.set("g"), FIB) }
    }

    testcase("an unknown fn is a spec error") {
        val R = extrunner(v1("""["fn"]""", """[{"fn":"nope","in":6,"out":8}]"""))
        refuses("unknown fn: nope") { R.runset(R.set("g"), FIB) }
    }

    testcase("ctx with args needs ctxargs, and never takes in") {
        val N = extrunner(v1("[]", """[{"ctx":{"shift":0},"args":[0,1],"out":[0,1]}]"""))
        refuses("more than one of in, args, ctx") { N.runset(N.set("g"), FIBSHIFTED) }
        val I = extrunner(v1("""["ctxargs"]""", """[{"in":1,"ctx":{"shift":0},"out":[0]}]"""))
        refuses("entry has in beside args or ctx") { I.runset(I.set("g"), FIBSHIFTED) }
    }

    testcase("a legacy spec ignores fn and wait") {
        val R = extrunner(
            Json.parse("""{"fib":{"g":{"set":[{"in":6,"out":8,"fn":"nope","wait":{"cause":"c"}}]}}}"""),
        )
        R.runset(R.set("g"), FIB)
    }

    testcase("a raising hook is the entry's error, not the set's") {
        val provider = Provider(
            subject = { _ -> FIB },
            contextify = { _ -> throw RuntimeException("contextify boom") },
        )
        val hooked = { spec: Json -> makeRunner(spec, provider).runner("fib") }
        val E = hooked(v1("[]", """[{"ctx":{"n":6},"err":"contextify boom"}]"""))
        E.runset(E.set("g"), FIB)
        val U = hooked(v1("[]", """[{"ctx":{"n":6},"out":8}]"""))
        refuses("""\[0\]: unexpected error\n\s+actual:\s+contextify boom""") { U.runset(U.set("g"), FIB) }
        val W = hooked(v1("""["wait"]""", """[{"ctx":{"n":6},"out":8,"wait":{"cause":"hook#1"}}]"""))
        W.runset(W.set("g"), FIB)
        val F = makeRunner(
            v1("""["fn"]""", """[{"fn":"boom","in":6,"err":"subject boom"}]"""),
            Provider(subject = { name -> if ("boom" == name) throw RuntimeException("subject boom") else FIB }),
        ).runner("fib")
        F.runset(F.set("g"), FIB)
    }

    testcase("a waiting entry holds a hook's error raised before the subject starts") {
        val provider = Provider(
            subject = { name ->
                if ("boom" == name) {
                    throw RuntimeException("subject boom")
                }
                if ("fib" == name) FIB else null
            },
        )
        val hooked = { spec: Json -> makeRunner(spec, provider).runner("fib") }
        val H = hooked(v1("""["fn","wait"]""", """[{"fn":"boom","in":6,"out":8,"wait":{"cause":"hook#2"}}]"""))
        H.runset(H.set("g"), FIB)
        val S = hooked(
            v1("""["fn","wait"]""", """[{"fn":"boom","in":6,"err":"subject boom","wait":{"cause":"hook#3"}}]"""),
        )
        refuses("""\[0\]: stale wait: hook#3""") { S.runset(S.set("g"), FIB) }
    }

    testcase("fn needs no default subject, but an entry without fn does") {
        val provider = Provider(subject = { name -> if ("fibx" == name) FIB else null })
        val R = makeRunner(v1("""["fn"]""", """[{"fn":"fibx","in":6,"out":8}]"""), provider).runner("fib")
        R.runset(R.set("g"))
        val N = makeRunner(
            v1("""["fn"]""", """[{"fn":"fibx","in":6,"out":8},{"in":6,"out":8}]"""),
            provider,
        ).runner("fib")
        refuses("^omni: no test subject for: fib$") { N.runset(N.set("g")) }
        val L = makeRunner(v1("[]", """[{"in":6,"out":8}]"""), provider).runner("fib")
        refuses("^omni: no test subject for: fib$") { L.runset(L.set("g")) }
    }

    testcase("a wait is found by an id the entry owns, never an inherited one") {
        val R = extrunner(v1("[]", """[{"id":"constructor","in":6,"out":8},{"id":"toString","in":7,"out":13}]"""))
        R.runset(R.set("g"), FIB)
        R.runsetflags(R.set("g"), Flags(wait = Json.map()), FIB)
    }

    testcase("all reports every failure at once") {
        val R = extrunner(v1("[]", """[{"in":5,"out":6},{"in":6,"out":8},{"in":7,"out":14}]"""))
        refuses("""(?s)^omni: fib: 2 of 3 entries failed\n.*fib\[0\]: result mismatch.*fib\[2\]: result mismatch""") {
            R.runsetflags(R.set("g"), Flags(all = true), FIB)
        }
        refuses("""^omni: fib\[0\]: result mismatch""") { R.runset(R.set("g"), FIB) }
    }

    testcase("an entry whose want is a pattern outside the subset fails, with the gate's sentence") {
        val R = extrunner(
            v1("[]", """[{"in":-3,"err":"/index+?/"},{"in":5,"out":5,"match":{"out":"/5{,2}/"}},{"in":6,"out":8}]"""),
        )
        val lazy = "fib[0]: $OUTSIDE$LAZY at 6: /index+?/\n"
        val count = "fib[1]: ${OUTSIDE}a { that opens no count (write \\{) at 1: /5{,2}/\n"

        val all = runCatching { R.runsetflags(R.set("g"), Flags(all = true), FIB) }.exceptionOrNull()
        val allmsg = (all as? OmniError)?.message ?: ""
        if (!allmsg.startsWith("omni: fib: 2 of 3 entries failed\n") || lazy !in allmsg || count !in allmsg) {
            throw IllegalStateException("omni: with all, got [$allmsg]")
        }

        val first = runCatching { R.runset(R.set("g"), FIB) }.exceptionOrNull()
        val firstmsg = (first as? OmniError)?.message ?: ""
        if (!firstmsg.startsWith("omni: $lazy")) {
            throw IllegalStateException("omni: without all, got [$firstmsg]")
        }
    }

    testcase("a pattern, or a text, that the engine gives up on fails its entry, and the run goes on") {
        val text = "a" + "x".repeat(1_000_000) + "b"
        val subject: Subject = { args ->
            val n = args[0].asnum ?: 0.0
            if (n < 0) {
                throw IllegalArgumentException(text)
            }
            if (0.0 == n) Json.str(text) else args[0]
        }

        for (source in listOf("a?".repeat(100_000), "(a|x)*b")) {
            val want = "/$source/"
            val refused = "pattern the engine refuses: $want"
            checked(source, null)
            raises("omni: $refused") { matchval(Json.str(want), Json.str(text)) }

            val R = extrunner(
                v1(
                    """["wait"]""",
                    """[{"in":-1,"err":"$want"},{"in":-1,"err":true,"match":{"err":{"message":"$want"}}},""" +
                        """{"in":0,"match":{"out":"$want"}},{"in":-1,"err":"$want","wait":{"cause":"engine#1"}},""" +
                        """{"in":1,"out":1}]""",
                ),
            )
            val all = runCatching { R.runsetflags(R.set("g"), Flags(all = true), subject) }.exceptionOrNull()
            val allmsg = (all as? OmniError)?.message ?: ""
            val named = (0..2).all { "fib[$it]: $refused\n" in allmsg }
            if (!allmsg.startsWith("omni: fib: 3 of 5 entries failed\n") || !named) {
                throw IllegalStateException("omni: with all, got [${allmsg.take(200)}]")
            }

            val first = runCatching { R.runset(R.set("g"), subject) }.exceptionOrNull()
            val firstmsg = (first as? OmniError)?.message ?: ""
            if (!firstmsg.startsWith("omni: fib[0]: $refused\n")) {
                throw IllegalStateException("omni: without all, got [${firstmsg.take(200)}]")
            }
        }
    }

    testcase("matchval raises on a pattern outside the subset") {
        raises("omni: $OUTSIDE$LAZY at 2: /a+?/") { matchval(Json.str("/a+?/"), Json.str("aa")) }
        raises("omni: ${OUTSIDE}a { that opens no count (write \\{) at 1: /a{,3}/") {
            matchval(Json.str("/a{,3}/"), Json.str("a{,3}"))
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
        for (want in listOf(Json.str("__NULL__"), Json.str("__UNDEF__"), Json.Null, Json.Absent)) {
            for (base in listOf(Json.Null, Json.Absent, Json.str("__NULL__"))) {
                found(want, base, true)
            }
            for (text in listOf("", "null", "a __null__ b", "a __undef__ b")) {
                found(want, Json.str(text), false)
            }
            found(want, Json.num(0.0), false)
            found(want, Json.Bool(false), false)
        }
        found(Json.Null, Json.str("__UNDEF__"), false)
    }

    testcase("checkpattern answers with nothing or one sentence") {
        checked("a+", null)
        checked("a+?", "$LAZY at 2")
        checked("", "an empty pattern at 0")
    }

    testcase("half of a character past the BMP is outside, wherever it stands") {
        checked(HIGH, "$HALF at 0")
        checked(LOW, "$HALF at 0")
        checked("a$LOW", "$HALF at 1")
        checked(LOW + HIGH, "$HALF at 0")
        checked("\\" + HIGH, "$HALF at 1")
        checked("[$HIGH]", "$HALF at 1")
        checked("a$HIGH+", "$HALF at 1")
        checked("(?:$HIGH$LOW)+", null)
        checked("$HIGH$LOW+", "a quantifier on a character past the BMP (group it) at 2")
        checked("[$HIGH$LOW]", "a character past the BMP in a class at 1")
        checked("\\ud83d", "$HALF at 0")
        checked("\\ud83d\\ude00", "$HALF at 0")
    }

    testcase("half of a character past the BMP in a text is a unit like any other") {
        found("/^.\$/", HIGH, true)
        found("/^.\$/", LOW, true)
        found("/^..\$/", HIGH + LOW, true)
        found("/^.\$/", HIGH + LOW, false)
        found("/^..\$/", LOW + HIGH, true)
        found("/^[^a]\$/", HIGH, true)
        found("/^\\W\$/", LOW, true)
        found("/^\\w\$/", LOW, false)
        found("/^\\S\$/", HIGH, true)
        found("/a.b/", "a${HIGH}b", true)
        found("/^a.b\$/", "a$HIGH${LOW}b", false)
        found("/\\bx/", "${HIGH}x", true)
        found("/^\\D\\D\$/", LOW + LOW, true)
        found("x", "${HIGH}X$LOW", true)
        found(HIGH, HIGH, true)
        found(HIGH, "a${HIGH}b", true)
        raises("omni: $OUTSIDE$HALF at 0: /$HIGH/") { matchval(Json.str("/$HIGH/"), Json.str("a$HIGH")) }
    }

    testcase("a count and a nesting are held at their bounds, whatever the digits") {
        val inside = listOf(
            "a{0999}", "a{1000}", "a{0,1000}", "a{1000,}", "((a{10}){10}){10}", "(a{0}){1000}",
            "(a{1000}){0}", "(a?){1000}", "(a{1000})*", "\\xff", "\\uffff", "\\u0000",
            "[\\x00-\\uffff]", "\\ud7ff\\ue000",
        )
        for (source in inside) {
            checked(source, null)
        }
        val past = listOf(
            "a{1001}", "a{01000}", "a{1000,1001}", "a{4294967297}", "a{18446744073709551617}",
            "a{99999999999999999999}",
        )
        for (source in past) {
            checked(source, "a count past 1000 at 1")
        }
        checked("a{2,1}", "a count out of order at 1")
        checked("((a{10}){10}){11}", "counts that multiply past 1000 at 0")
        checked("(a{2}){501}", "counts that multiply past 1000 at 0")

        checked(nest("(", 50), null)
        checked(nest("(?:", 50), null)
        checked(nest("(", 51), "groups nested past 50 at 50")

        val many = "a".repeat(70000)
        checked(many + "b", null)
        checked("$many+?", "$LAZY at 70001")

        val text = "a" + "x".repeat(1000) + "b"
        found("/^a[^b]{1000}b\$/", text, true)
        found("/^a[^b]{999}b\$/", text, false)
        found("/^(?:ax*)+b\$/", text, true)
    }

    testcase("jsonstr writes the keys of a map in the order of their code units") {
        val built = LinkedHashMap<String, Json>()
        for (key in listOf("b", "a", "\uffee", HIGH + LOW, "10", "9", "\u00e9", "e\u0301", "Z")) {
            built[key] = Json.num(1)
        }
        val want = "{\"10\":1,\"9\":1,\"Z\":1,\"a\":1,\"b\":1,\"e\u0301\":1,\"\u00e9\":1,\"" +
            HIGH + LOW + "\":1,\"\uffee\":1}"
        val got = jsonstr(Json.JMap(built))
        if (want != got) {
            throw IllegalStateException("omni: jsonstr gave $got")
        }
    }
}
