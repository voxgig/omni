// RUN: make test
// RUN-SOME: java -jar build/omnitest.jar 'live jsonstr renders a cycle'
//
// Live-object safety: a runner driven with live values rather than pure
// JSON meets cyclic values, which no JSON spec can carry, so these are
// pinned here rather than in the shared corpus. A Throwable is the only
// thing Kotlin can throw, so no error-shaped map reaches `errify`.

package voxgig.omni.test

import voxgig.omni.Json
import voxgig.omni.OmniError
import voxgig.omni.Provider
import voxgig.omni.jsonstr
import voxgig.omni.makeRunner

// A parent that reaches a child, and a child that reaches the parent again.
private fun cyclic(): Json {
    val client = Json.map("name" to Json.str("client"))
    val ctx = Json.map("client" to client, "opname" to Json.str("load"))
    client.set("rootctx", ctx)
    return ctx
}

// The contextify hook hands back a live, cyclic context, which the entry's
// `match.ctx` then reads.
private fun liverun(opname: String) {
    val spec = Json.parse(
        """{"OMNI":{"version":1},"live":{"g":{"set":[""" +
            """{"ctx":{},"out":1,"match":{"ctx":{"opname":"$opname"}}}]}}}""",
    )
    val provider = Provider(contextify = { _ -> cyclic() })
    val pack = makeRunner(spec, provider).runner("live")
    pack.runset(pack.set("g")) { _ -> Json.num(1.0) }
}

private fun same(want: Any, got: Any) {
    if (want != got) {
        throw IllegalStateException("expected $want, got $got")
    }
}

fun livesuite() {
    testcase("live match reads a cyclic base") { liverun("load") }

    testcase("live match still fails a mismatch on a cyclic base") {
        try {
            liverun("save")
        } catch (err: OmniError) {
            return@testcase
        }
        throw IllegalStateException("a mismatch passed")
    }

    testcase("live jsonstr renders a cycle") {
        val out = jsonstr(cyclic())
        same(true, out.contains("[Circular]"))
        same(true, out.contains("\"opname\":\"load\""))
    }

    testcase("live jsonstr renders a shared value in full") {
        val shared = Json.map("a" to Json.num(1.0))
        same("""{"x":{"a":1},"y":{"a":1}}""", jsonstr(Json.map("x" to shared, "y" to shared)))
        same("""[{"a":1},{"a":1}]""", jsonstr(Json.list(shared, shared)))
    }
}
