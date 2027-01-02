// RUN: make test
// RUN-SOME: java -cp build ExtTest ctxargs
//
// The capability suite: spec/ext.json requires ctxargs, fn and wait, and
// every port that carries them runs it, beside the runner flag `all`.

import com.voxgig.omni.Json;
import com.voxgig.omni.Runner;
import com.voxgig.omni.Runner.OmniError;
import com.voxgig.omni.Runner.Provider;
import com.voxgig.omni.Runner.RunPack;
import com.voxgig.omni.Runner.Subject;
import com.voxgig.omni.Util;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.regex.Pattern;

public final class ExtTest {

  private static String only = null;
  private static int passcount = 0;
  private static int failcount = 0;

  private ExtTest() {}

  static final Subject FIB = FibTest.FIB;

  // The ctxargs subject: the context comes first, and must arrive
  // contextified with its client attached.
  static final Subject FIBSHIFTED =
      args -> {
        Map<?, ?> ctx = (Map<?, ?>) args[0];
        if (!"CTX".equals(ctx.get("mark")) || null == ctx.get("client")) {
          throw new IllegalArgumentException("fib: context not delivered");
        }
        double shift = ((Number) ctx.get("shift")).doubleValue();
        return Fib.fibrange(
            ((Number) args[1]).doubleValue() + shift, ((Number) args[2]).doubleValue() + shift);
      };

  // The pattern pins reach matchval and checkpattern through these subjects,
  // which count their calls so that the suite can tell a skipped entry.
  private static int patterncalls = 0;

  static final Subject MATCHVAL =
      args -> {
        patterncalls++;
        return Runner.matchval(args[0], args[1]);
      };

  static final Subject CHECKPATTERN =
      args -> {
        patterncalls++;
        String sentence = Runner.checkpattern((String) args[0]);
        return null == sentence ? "" : sentence;
      };

  static int patternentries(Object val) {
    int count = 0;
    if (val instanceof Map) {
      Object fn = ((Map<?, ?>) val).get("fn");
      if ("matchval".equals(fn) || "checkpattern".equals(fn)) {
        count++;
      }
      for (Object kid : ((Map<?, ?>) val).values()) {
        count += patternentries(kid);
      }
    } else if (val instanceof List) {
      for (Object kid : (List<?>) val) {
        count += patternentries(kid);
      }
    }
    return count;
  }

  static Provider fibprovider() {
    Map<String, Subject> subjects = new LinkedHashMap<>();
    subjects.put("fib", FibTest.FIB);
    subjects.put("fibseq", FibTest.FIBSEQ);
    subjects.put("fibrange", FibTest.FIBRANGE);
    subjects.put("fibinfo", FibTest.FIBINFO);
    subjects.put("matchval", MATCHVAL);
    subjects.put("checkpattern", CHECKPATTERN);

    Provider provider = new Provider();
    provider.subject = subjects::get;
    provider.contextify =
        val -> {
          if (!Util.ismap(val)) {
            return val;
          }
          @SuppressWarnings("unchecked")
          Map<String, Object> out = new LinkedHashMap<>((Map<String, Object>) val);
          out.put("mark", "CTX");
          return out;
        };
    return provider;
  }

  static RunPack runner(Object spec) {
    return Runner.makeRunner(spec, fibprovider()).runner("fib");
  }

  static Map<String, Object> map(Object... pairs) {
    return FibTest.map(pairs);
  }

  static List<Object> list(Object... entries) {
    return FibTest.list(entries);
  }

  static Object v1(List<Object> requires, Object... set) {
    return map(
        "OMNI", map("version", 1.0, "requires", requires),
        "fib", map("g", map("set", list(set))));
  }

  static void refuses(FibTest.Body run, String pattern) throws Exception {
    try {
      run.run();
    } catch (OmniError err) {
      if (Pattern.compile(pattern, Pattern.DOTALL).matcher(err.getMessage()).find()) {
        return;
      }
      throw new IllegalStateException(
          "omni: expected an OmniError matching [" + pattern + "], got: " + err.getMessage());
    }
    throw new IllegalStateException("omni: expected an OmniError matching [" + pattern + "]");
  }

  static void raisinghook() throws Exception {
    Provider provider = new Provider();
    provider.subject = name -> FIB;
    provider.contextify =
        val -> {
          throw new IllegalStateException("contextify boom");
        };

    RunPack E =
        Runner.makeRunner(v1(list(), map("ctx", map("n", 6.0), "err", "contextify boom")), provider)
            .runner("fib");
    E.runset(E.set("g"), FIB);

    RunPack U =
        Runner.makeRunner(v1(list(), map("ctx", map("n", 6.0), "out", 8.0)), provider)
            .runner("fib");
    refuses(
        () -> U.runset(U.set("g"), FIB),
        "\\[0\\]: unexpected error\n\\s+actual:\\s+contextify boom");

    RunPack W =
        Runner.makeRunner(
                v1(
                    list("wait"),
                    map("ctx", map("n", 6.0), "out", 8.0, "wait", map("cause", "hook#1"))),
                provider)
            .runner("fib");
    W.runset(W.set("g"), FIB);

    Provider fnprovider = new Provider();
    fnprovider.subject =
        name -> {
          if ("boom".equals(name)) {
            throw new IllegalStateException("subject boom");
          }
          return FIB;
        };
    RunPack F =
        Runner.makeRunner(
                v1(list("fn"), map("fn", "boom", "in", 6.0, "err", "subject boom")), fnprovider)
            .runner("fib");
    F.runset(F.set("g"), FIB);
  }

  static void heldhook() throws Exception {
    Provider provider = new Provider();
    provider.subject =
        name -> {
          if ("boom".equals(name)) {
            throw new IllegalStateException("subject boom");
          }
          return "fib".equals(name) ? FIB : null;
        };

    RunPack H =
        Runner.makeRunner(
                v1(
                    list("fn", "wait"),
                    map("fn", "boom", "in", 6.0, "out", 8.0, "wait", map("cause", "hook#2"))),
                provider)
            .runner("fib");
    H.runset(H.set("g"), FIB);

    RunPack S =
        Runner.makeRunner(
                v1(
                    list("fn", "wait"),
                    map(
                        "fn", "boom", "in", 6.0, "err", "subject boom",
                        "wait", map("cause", "hook#3"))),
                provider)
            .runner("fib");
    refuses(() -> S.runset(S.set("g"), FIB), "\\[0\\]: stale wait: hook#3");
  }

  // runset takes the subject positionally, so null asks for the default.
  static void nodefault() throws Exception {
    Provider provider = new Provider();
    provider.subject = name -> "fibx".equals(name) ? FIB : null;

    RunPack R =
        Runner.makeRunner(v1(list("fn"), map("fn", "fibx", "in", 6.0, "out", 8.0)), provider)
            .runner("fib");
    R.runset(R.set("g"), null);

    RunPack N =
        Runner.makeRunner(
                v1(
                    list("fn"),
                    map("fn", "fibx", "in", 6.0, "out", 8.0),
                    map("in", 6.0, "out", 8.0)),
                provider)
            .runner("fib");
    refuses(() -> N.runset(N.set("g"), null), "^omni: no test subject for: fib$");

    RunPack L =
        Runner.makeRunner(v1(list(), map("in", 6.0, "out", 8.0)), provider).runner("fib");
    refuses(() -> L.runset(L.set("g"), null), "^omni: no test subject for: fib$");
  }

  // Every group of the section, as the spec that was loaded names them.
  static void patterngroups() {
    RunPack P = Runner.makeRunner(FibTest.specfile("ext.json"), fibprovider()).runner("pattern");
    for (Object name : ((Map<?, ?>) P.spec).keySet()) {
      P.runset(P.set((String) name), null);
    }
  }

  static void pattern() {
    patterncalls = 0;
    patterngroups();
    int entries = patternentries(Runner.loadspec(FibTest.specfile("ext.json")));
    FibTest.require(0 < entries, "the spec holds no pattern entry");
    FibTest.require(
        entries == patterncalls, "pattern: ran " + patterncalls + " of " + entries + " entries");
  }

  static void patternlocale() {
    Locale before = Locale.getDefault();
    Locale.setDefault(Locale.forLanguageTag("tr-TR"));
    try {
      patterngroups();
    } finally {
      Locale.setDefault(before);
    }
  }

  static final String OUTSIDE = "pattern outside the subset: ";
  static final String LAZY = "a lazy quantifier (the greedy one matches the same texts)";
  static final String HALF = "half of a character past the BMP";
  static final String HIGH = "\ud83d";
  static final String LOW = "\ude00";

  static void raises(FibTest.Body run, String message) throws Exception {
    try {
      run.run();
    } catch (OmniError err) {
      FibTest.require(
          message.equals(err.getMessage()),
          "expected [" + message + "], got [" + err.getMessage() + "]");
      return;
    }
    throw new IllegalStateException("omni: expected an OmniError: " + message);
  }

  static void found(Object want, Object value, boolean expected) {
    boolean got = Runner.matchval(want, value);
    FibTest.require(
        expected == got, "matchval " + Util.jsonstr(list(want, value)) + " gave " + got);
  }

  // A null sentence stands for a source inside the subset.
  static void checked(String source, String what) {
    String want = null == what ? null : OUTSIDE + what + ": /" + source + "/";
    String got = Runner.checkpattern(source);
    FibTest.require(
        null == want ? null == got : want.equals(got),
        "checkpattern " + Util.jsonstr(source) + " gave [" + got + "], not [" + want + "]");
  }

  static void matchvalraises() throws Exception {
    raises(() -> Runner.matchval("/a+?/", "aa"), "omni: " + OUTSIDE + LAZY + " at 2: /a+?/");
    raises(
        () -> Runner.matchval("/a{,3}/", "a{,3}"),
        "omni: " + OUTSIDE + "a { that opens no count (write \\{) at 1: /a{,3}/");
  }

  static void formbeforegate() {
    found("/a+?/", "/a+?/", true);
    found("a+?", "xA+?x", true);
    found("/a\n+?/", "x/A\n+?/x", true);
    found("/a\r+?/", "x/A\r+?/x", true);
    found("/a\u2028+?/", "x/A\u2028+?/x", true);
    found("/a\u2029+?/", "x/A\u2029+?/x", true);
    found("//", "a//b", true);
  }

  static void markisnull() {
    for (Object want : new Object[] {"__NULL__", "__UNDEF__", null, Json.ABSENT}) {
      for (Object base : new Object[] {null, Json.ABSENT, "__NULL__"}) {
        found(want, base, true);
      }
      for (Object base :
          new Object[] {"", "null", "a __null__ b", "a __undef__ b", 0.0, false}) {
        found(want, base, false);
      }
    }
    found(null, "__UNDEF__", false);
  }

  static void checkpatternanswers() {
    checked("a+", null);
    checked("a+?", LAZY + " at 2");
    checked("", "an empty pattern at 0");
  }

  static void halfoutside() {
    checked(HIGH, HALF + " at 0");
    checked(LOW, HALF + " at 0");
    checked("a" + LOW, HALF + " at 1");
    checked(LOW + HIGH, HALF + " at 0");
    checked("\\" + HIGH, HALF + " at 1");
    checked("[" + HIGH + "]", HALF + " at 1");
    checked("a" + HIGH + "+", HALF + " at 1");
    checked("(?:" + HIGH + LOW + ")+", null);
    checked(HIGH + LOW + "+", "a quantifier on a character past the BMP (group it) at 2");
    checked("[" + HIGH + LOW + "]", "a character past the BMP in a class at 1");
    checked("\\ud83d", HALF + " at 0");
    checked("\\ud83d\\ude00", HALF + " at 0");
  }

  static void halfintext() throws Exception {
    found("/^.$/", HIGH, true);
    found("/^.$/", LOW, true);
    found("/^..$/", HIGH + LOW, true);
    found("/^.$/", HIGH + LOW, false);
    found("/^..$/", LOW + HIGH, true);
    found("/^[^a]$/", HIGH, true);
    found("/^\\W$/", LOW, true);
    found("/^\\w$/", LOW, false);
    found("/^\\S$/", HIGH, true);
    found("/a.b/", "a" + HIGH + "b", true);
    found("/^a.b$/", "a" + HIGH + LOW + "b", false);
    found("/\\bx/", HIGH + "x", true);
    found("/^\\D\\D$/", LOW + LOW, true);
    found("x", HIGH + "X" + LOW, true);
    found(HIGH, HIGH, true);
    found(HIGH, "a" + HIGH + "b", true);
    raises(
        () -> Runner.matchval("/" + HIGH + "/", "a" + HIGH),
        "omni: " + OUTSIDE + HALF + " at 0: /" + HIGH + "/");
  }

  static String nest(String open, int depth) {
    return open.repeat(depth) + "a" + ")".repeat(depth);
  }

  static void bounds() {
    for (String source :
        new String[] {
          "a{0999}", "a{1000}", "a{0,1000}", "a{1000,}", "((a{10}){10}){10}", "(a{0}){1000}",
          "(a{1000}){0}", "(a?){1000}", "(a{1000})*", "\\xff", "\\uffff", "\\u0000",
          "[\\x00-\\uffff]", "\\ud7ff\\ue000"
        }) {
      checked(source, null);
    }
    for (String source :
        new String[] {
          "a{1001}", "a{01000}", "a{1000,1001}", "a{4294967297}", "a{18446744073709551617}",
          "a{99999999999999999999}"
        }) {
      checked(source, "a count past 1000 at 1");
    }
    checked("a{2,1}", "a count out of order at 1");
    checked("((a{10}){10}){11}", "counts that multiply past 1000 at 0");
    checked("(a{2}){501}", "counts that multiply past 1000 at 0");

    checked(nest("(", 50), null);
    checked(nest("(?:", 50), null);
    checked(nest("(", 51), "groups nested past 50 at 50");

    String many = "a".repeat(70000);
    checked(many + "b", null);
    checked(many + "+?", LAZY + " at 70001");

    String text = "a" + "x".repeat(1000) + "b";
    found("/^a[^b]{1000}b$/", text, true);
    found("/^a[^b]{999}b$/", text, false);
    found("/^(?:ax*)+b$/", text, true);
  }

  static void keyorder() {
    Map<String, Object> built = new LinkedHashMap<>();
    for (String key :
        new String[] {
          "b", "a", "\uffee", HIGH + LOW, "10", "9", "\u00e9", "e\u0301", "Z"
        }) {
      built.put(key, 1.0);
    }
    String want =
        "{\"10\":1,\"9\":1,\"Z\":1,\"a\":1,\"b\":1,\"e\u0301\":1,\"\u00e9\":1,\""
            + HIGH + LOW + "\":1,\"\uffee\":1}";
    String got = Util.jsonstr(built);
    FibTest.require(want.equals(got), "jsonstr gave " + got);
  }

  static void outsideentry() throws Exception {
    RunPack R =
        runner(
            v1(
                list(),
                map("in", -3.0, "err", "/index+?/"),
                map("in", 5.0, "out", 5.0, "match", map("out", "/5{,2}/")),
                map("in", 6.0, "out", 8.0)));
    String lazy = "fib[0]: " + OUTSIDE + LAZY + " at 6: /index+?/\n";
    String count = "fib[1]: " + OUTSIDE + "a { that opens no count (write \\{) at 1: /5{,2}/\n";

    String all = "";
    try {
      R.runsetflags(R.set("g"), Runner.flags("all", true), FIB);
    } catch (OmniError err) {
      all = err.getMessage();
    }
    FibTest.require(
        all.startsWith("omni: fib: 2 of 3 entries failed\n")
            && all.contains(lazy)
            && all.contains(count),
        "with all, got [" + all + "]");

    String first = "";
    try {
      R.runset(R.set("g"), FIB);
    } catch (OmniError err) {
      first = err.getMessage();
    }
    FibTest.require(first.startsWith("omni: " + lazy), "without all, got [" + first + "]");
  }

  static void enginelimits() throws Exception {
    String text = "a" + "x".repeat(1_000_000) + "b";
    Subject subject =
        args -> {
          double n = ((Number) args[0]).doubleValue();
          if (n < 0) {
            throw new IllegalArgumentException(text);
          }
          return 0 == n ? text : args[0];
        };

    for (String source : new String[] {"a?".repeat(100_000), "(a|x)*b"}) {
      String want = "/" + source + "/";
      String refused = "pattern the engine refuses: " + want;
      checked(source, null);
      raises(() -> Runner.matchval(want, text), "omni: " + refused);

      RunPack R =
          runner(
              v1(
                  list("wait"),
                  map("in", -1.0, "err", want),
                  map("in", -1.0, "err", true, "match", map("err", map("message", want))),
                  map("in", 0.0, "match", map("out", want)),
                  map("in", -1.0, "err", want, "wait", map("cause", "engine#1")),
                  map("in", 1.0, "out", 1.0)));

      String all = "";
      try {
        R.runsetflags(R.set("g"), Runner.flags("all", true), subject);
      } catch (OmniError err) {
        all = err.getMessage();
      }
      FibTest.require(
          all.startsWith("omni: fib: 3 of 5 entries failed\n"), "with all, " + all.length());
      for (int index = 0; index < 3; index++) {
        FibTest.require(
            all.contains("fib[" + index + "]: " + refused + "\n"), "with all, entry " + index);
      }

      String first = "";
      try {
        R.runset(R.set("g"), subject);
      } catch (OmniError err) {
        first = err.getMessage();
      }
      FibTest.require(
          first.startsWith("omni: fib[0]: " + refused + "\n"), "without all, " + first.length());
    }
  }

  static void testcase(String name, FibTest.Body body) {
    if (null != only && !name.equals(only)) {
      return;
    }

    try {
      body.run();
      passcount++;
      System.out.println("ok   - " + name);
    } catch (Throwable err) {
      failcount++;
      System.out.println("FAIL - " + name);
      System.out.println(err.getMessage());
    }
  }

  public static void main(String[] args) {
    if (0 < args.length) {
      only = args[0];
    }

    RunPack R = runner(FibTest.specfile("ext.json"));

    testcase(
        "capabilities",
        () -> {
          for (String cap : new String[] {"ctxargs", "fn", "wait"}) {
            FibTest.require(Runner.CAPABILITIES.contains(cap), "missing capability: " + cap);
          }
        });
    testcase("ctxargs", () -> R.runset(R.set("ctxargs"), FIBSHIFTED));
    testcase("fn", () -> R.runset(R.set("fn"), FIB));
    testcase("wait", () -> R.runset(R.set("wait"), FIB));
    testcase("pattern", ExtTest::pattern);
    testcase("pattern: every answer is the same in every locale", ExtTest::patternlocale);

    testcase(
        "a waiting entry that passes fails the set",
        () -> {
          RunPack W =
              runner(v1(list("wait"), map("in", 5.0, "out", 5.0, "wait", map("cause", "gone#1"))));
          refuses(() -> W.runset(W.set("g"), FIB), "\\[0\\]: stale wait: gone#1");
        });

    testcase(
        "the wait flag holds an entry by id",
        () -> {
          RunPack W =
              runner(v1(list(), map("id", "a", "in", 6.0, "out", 9.0), map("in", 7.0, "out", 13.0)));
          W.runsetflags(W.set("g"), Runner.flags("wait", map("a", map("cause", "flag#1"))), FIB);
        });

    testcase(
        "the wait flag fails when its entry passes",
        () -> {
          RunPack W = runner(v1(list(), map("id", "a", "in", 6.0, "out", 8.0)));
          refuses(
              () ->
                  W.runsetflags(
                      W.set("g"), Runner.flags("wait", map("a", map("cause", "flag#1"))), FIB),
              "stale wait: flag#1");
        });

    testcase(
        "the wait flag must name an entry",
        () -> {
          RunPack W = runner(v1(list(), map("id", "a", "in", 6.0, "out", 8.0)));
          refuses(
              () ->
                  W.runsetflags(W.set("g"), Runner.flags("wait", map("zz", map("cause", "c"))), FIB),
              "wait names no entry: zz");
        });

    testcase(
        "a wait needs a cause",
        () -> {
          RunPack W = runner(v1(list("wait"), map("in", 6.0, "out", 9.0, "wait", map())));
          refuses(() -> W.runset(W.set("g"), FIB), "entry wait has no cause");
        });

    testcase(
        "wait and fn are unknown fields unless required",
        () -> {
          RunPack W = runner(v1(list(), map("in", 6.0, "out", 9.0, "wait", map("cause", "c"))));
          refuses(() -> W.runset(W.set("g"), FIB), "unknown entry field: wait");
          RunPack F = runner(v1(list(), map("fn", "fib", "in", 6.0, "out", 8.0)));
          refuses(() -> F.runset(F.set("g"), FIB), "unknown entry field: fn");
        });

    testcase(
        "an unknown fn is a spec error",
        () -> {
          RunPack F = runner(v1(list("fn"), map("fn", "nope", "in", 6.0, "out", 8.0)));
          refuses(() -> F.runset(F.set("g"), FIB), "unknown fn: nope");
        });

    testcase(
        "ctx with args needs ctxargs, and never takes in",
        () -> {
          RunPack N =
              runner(
                  v1(
                      list(),
                      map("ctx", map("shift", 0.0), "args", list(0.0, 1.0), "out", list(0.0, 1.0))));
          refuses(() -> N.runset(N.set("g"), FIBSHIFTED), "more than one of in, args, ctx");
          RunPack I =
              runner(v1(list("ctxargs"), map("in", 1.0, "ctx", map("shift", 0.0), "out", list(0.0))));
          refuses(() -> I.runset(I.set("g"), FIBSHIFTED), "entry has in beside args or ctx");
        });

    testcase(
        "a legacy spec ignores fn and wait",
        () -> {
          RunPack L =
              runner(
                  map(
                      "fib",
                      map(
                          "g",
                          map(
                              "set",
                              list(
                                  map("in", 6.0, "out", 8.0, "fn", "nope", "wait",
                                      map("cause", "c")))))));
          L.runset(L.set("g"), FIB);
        });

    testcase("a raising hook is the entry's error, not the set's", ExtTest::raisinghook);

    testcase(
        "a waiting entry holds a hook's error raised before the subject starts",
        ExtTest::heldhook);

    testcase("fn needs no default subject, but an entry without fn does", ExtTest::nodefault);

    testcase(
        "a wait is found by an id the entry owns, never an inherited one",
        () -> {
          RunPack W =
              runner(
                  v1(
                      list(),
                      map("id", "constructor", "in", 6.0, "out", 8.0),
                      map("id", "toString", "in", 7.0, "out", 13.0)));
          W.runset(W.set("g"), FIB);
          W.runsetflags(W.set("g"), Runner.flags("wait", map()), FIB);
        });

    testcase(
        "all reports every failure at once",
        () -> {
          RunPack A =
              runner(
                  v1(
                      list(),
                      map("in", 5.0, "out", 6.0),
                      map("in", 6.0, "out", 8.0),
                      map("in", 7.0, "out", 14.0)));
          refuses(
              () -> A.runsetflags(A.set("g"), Runner.flags("all", true), FIB),
              "^omni: fib: 2 of 3 entries failed\n.*fib\\[0\\]: result mismatch"
                  + ".*fib\\[2\\]: result mismatch");
          refuses(() -> A.runset(A.set("g"), FIB), "^omni: fib\\[0\\]: result mismatch");
        });

    testcase(
        "an entry whose want is a pattern outside the subset fails, with the gate's sentence",
        ExtTest::outsideentry);
    testcase(
        "a pattern, or a text, that the engine gives up on fails its entry, and the run goes on",
        ExtTest::enginelimits);

    testcase("matchval raises on a pattern outside the subset", ExtTest::matchvalraises);
    testcase("equality and the form of a want come before the gate", ExtTest::formbeforegate);
    testcase("a want that is a mark stands for null, and is no text", ExtTest::markisnull);
    testcase("checkpattern answers with nothing or one sentence", ExtTest::checkpatternanswers);
    testcase(
        "half of a character past the BMP is outside, wherever it stands", ExtTest::halfoutside);
    testcase(
        "half of a character past the BMP in a text is a unit like any other",
        ExtTest::halfintext);
    testcase(
        "a count and a nesting are held at their bounds, whatever the digits", ExtTest::bounds);
    testcase(
        "jsonstr writes the keys of a map in the order of their code units", ExtTest::keyorder);

    System.out.println("\n" + passcount + " passed, " + failcount + " failed");
    System.exit(0 == failcount ? 0 : 1);
  }
}
