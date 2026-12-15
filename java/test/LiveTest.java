// RUN: make test
//
// Live-object safety: a runner driven with live values rather than pure
// JSON meets cyclic values and error-shaped maps, which no JSON spec can
// carry, so these are pinned here rather than in the shared corpus.

import com.voxgig.omni.Runner;
import com.voxgig.omni.Runner.OmniError;
import com.voxgig.omni.Util;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

public class LiveTest {

  private static int passcount = 0;
  private static int failcount = 0;

  interface Body {
    void run() throws Exception;
  }

  static void test(String name, Body body) {
    try {
      body.run();
      passcount++;
      System.out.println("ok   - " + name);
    } catch (Throwable err) {
      failcount++;
      System.out.println("FAIL - " + name + ": " + err);
    }
  }

  static void same(Object want, Object got) {
    if (!want.equals(got)) {
      throw new AssertionError("expected " + want + ", got " + got);
    }
  }

  static Map<String, Object> map(Object... kv) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i < kv.length; i += 2) {
      out.put((String) kv[i], kv[i + 1]);
    }
    return out;
  }

  // A parent that reaches a child, and a child that reaches the parent again.
  static Map<String, Object> cyclic() {
    Map<String, Object> client = map("name", "client");
    Map<String, Object> ctx = map("client", client, "opname", "load");
    client.put("rootctx", ctx);
    return ctx;
  }

  public static void main(String[] args) {
    test("match reads a cyclic base",
        () -> Runner.match(map(), 0, map(), map("opname", "load"), cyclic()));

    test("match still fails a mismatch on a cyclic base", () -> {
      try {
        Runner.match(map(), 0, map(), map("opname", "save"), cyclic());
      } catch (OmniError err) {
        return;
      }
      throw new AssertionError("a mismatch passed");
    });

    test("jsonstr renders a cycle", () -> {
      String out = Util.jsonstr(cyclic());
      same(true, out.contains("[Circular]"));
      same(true, out.contains("\"opname\":\"load\""));
    });

    test("jsonstr renders a shared value in full", () -> {
      Map<String, Object> shared = map("a", 1.0);
      same("{\"x\":{\"a\":1},\"y\":{\"a\":1}}", Util.jsonstr(map("x", shared, "y", shared)));
      same("[{\"a\":1},{\"a\":1}]", Util.jsonstr(List.of(shared, shared)));
    });

    test("errify keeps an error-shaped map", () -> {
      Map<String, Object> out =
          Runner.errify(map("name", "HttpError", "message", "not found", "status", 404.0));
      same("HttpError", out.get("name"));
      same("not found", out.get("message"));
      same(404.0, out.get("status"));
    });

    test("errify is unchanged for an exception and a bare value", () -> {
      Map<String, Object> err = Runner.errify(new IllegalArgumentException("bad input"));
      same("IllegalArgumentException", err.get("name"));
      same("bad input", err.get("message"));
      Map<String, Object> str = Runner.errify("plain string");
      same("Error", str.get("name"));
      same("plain string", str.get("message"));
    });

    System.out.println(passcount + " passed, " + failcount + " failed");
    System.exit(0 == failcount ? 0 : 1);
  }
}
