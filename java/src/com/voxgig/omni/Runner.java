// Omni: the shared multi-language test runner.
//
// Port of the canonical TypeScript implementation
// (typescript/src/Runner.ts). Behaviour must match, case for case.

package com.voxgig.omni;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.BiFunction;
import java.util.function.Function;

public final class Runner {

  public static final String NULLMARK = Util.NULLMARK;
  public static final String UNDEFMARK = Util.UNDEFMARK;
  public static final String EXISTSMARK = Util.EXISTSMARK;

  // The newest spec format version this runner understands. A spec with no
  // OMNI block is version 0: the original, lenient format, frozen forever.
  // Version 1 turns on strict entry validation (see checkentry).
  public static final int SPECVERSION = 1;

  // Capability strings this runner supports beyond the version baseline. A
  // spec's OMNI.requires list is checked against this: an unknown
  // capability refuses the spec loudly at load time, instead of a lagging
  // port silently mis-running it. A spec turns each on only by requiring it.
  public static final List<String> CAPABILITIES =
      Collections.unmodifiableList(Arrays.asList("ctxargs", "fn", "wait"));

  // The complete set of fields an entry may carry. Under version 1
  // anything else is an error: an unrecognised key is almost always a
  // typo'd assertion, and a typo'd assertion is a test that silently
  // stopped testing.
  private static final List<String> ENTRYFIELDS =
      Collections.unmodifiableList(
          Arrays.asList("in", "args", "ctx", "out", "err", "match", "client", "id", "doc"));

  // Entry fields a capability adds, permitted only in a spec that requires it.
  private static final Map<String, String> CAPFIELDS = capfields();

  private static Map<String, String> capfields() {
    Map<String, String> out = new LinkedHashMap<>();
    out.put("fn", "fn");
    out.put("wait", "wait");
    return Collections.unmodifiableMap(out);
  }

  private Runner() {}

  /** The function under test. Arguments arrive as JSON values. */
  public interface Subject {
    Object call(Object... args) throws Exception;
  }

  /** A test failure (or a malformed spec). */
  public static class OmniError extends RuntimeException {
    private static final long serialVersionUID = 1L;

    public final transient Object entry;

    public OmniError(String message) {
      this(message, null);
    }

    public OmniError(String message, Object entry) {
      super(message);
      this.entry = entry;
    }
  }

  /** The host of the system under test. Every hook is optional. */
  public static class Provider {
    /** Resolve a test subject by name. */
    public Function<String, Subject> subject;

    /** Build a sub-provider from a DEF.client entry's options. */
    public Function<Object, Provider> client;

    /** Wrap a map argument as a call context. */
    public Function<Object, Object> contextify;

    /** Resolve references in client options against the store. */
    public BiFunction<Object, Object, Object> inject;

    /**
     * Build the {@code match.err} base from the raised error, REPLACING
     * {@link Runner#errify}. A library whose errors carry a code can then
     * assert on it with {@code match: {err: {code: "x"}}} instead of
     * pattern-matching prose.
     */
    public Function<Object, Object> errify;
  }

  /** Run-time options for a set of test entries. */
  public static Map<String, Object> flags(Object... pairs) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int index = 0; index + 1 < pairs.length; index += 2) {
      out.put(String.valueOf(pairs[index]), pairs[index + 1]);
    }
    return out;
  }

  /** What a runner returns for one named spec section. */
  public static final class RunPack {
    public final Object spec;
    public final Subject subject;
    public final Provider client;

    private final String name;
    private final Provider provider;
    private final Map<String, Provider> clients;
    private final int specversion;
    private final List<String> requires;
    private final boolean ctxargs;
    private final boolean fnon;
    private final boolean waiton;

    RunPack(
        Object spec,
        Subject subject,
        Provider provider,
        Map<String, Provider> clients,
        String name,
        int specversion,
        List<String> requires) {
      this.spec = spec;
      this.subject = subject;
      this.client = provider;
      this.provider = provider;
      this.clients = clients;
      this.name = name;
      this.specversion = specversion;
      this.requires = requires;
      this.ctxargs = requires.contains("ctxargs");
      this.fnon = requires.contains("fn");
      this.waiton = requires.contains("wait");
    }

    /** A named group of the resolved spec. */
    @SuppressWarnings("unchecked")
    public Object set(String setname) {
      if (Util.ismap(spec)) {
        return ((Map<String, Object>) spec).get(setname);
      }
      return null;
    }

    /** Run one set of test entries. */
    public void runset(Object testspec, Subject testsubject) {
      runsetflags(testspec, new LinkedHashMap<>(), testsubject);
    }

    /** Run one set of test entries with flags. */
    @SuppressWarnings("unchecked")
    public void runsetflags(Object testspec, Map<String, Object> useflags, Subject testsubject) {
      Map<String, Object> flags = resolveflags(useflags);
      if (null == flags.get("name")) {
        flags.put("name", null == name || name.isEmpty() ? "set" : name);
      }

      Subject subject = null != testsubject ? testsubject : this.subject;
      if (null == subject && !fnon) {
        throw new OmniError("omni: no test subject for: " + flags.get("name"));
      }

      Object testspecmap = fixjson(testspec, flags);
      if (!Util.ismap(testspecmap)
          || !Util.islist(((Map<String, Object>) testspecmap).get("set"))) {
        throw new OmniError("omni: test spec has no set: " + flags.get("name"));
      }

      List<Object> testset = (List<Object>) ((Map<String, Object>) testspecmap).get("set");

      // Validate the AUTHORED group up front (before null-normalisation),
      // and before any entry runs. Absorbs the empty-set check: a
      // vacuously green group proves nothing, so version 1 makes an empty
      // set an error unless the group is deliberately marked empty.
      if (1 <= specversion) {
        checkset(flags, testspec, testset, requires);
      }

      List<Object> origset = testset;
      if (Util.ismap(testspec) && Util.islist(((Map<String, Object>) testspec).get("set"))) {
        origset = (List<Object>) ((Map<String, Object>) testspec).get("set");
      }
      Map<String, Object> waits = resolvewaits(flags, origset);
      List<String> failures = new ArrayList<>();

      for (int index = 0; index < testset.size(); index++) {
        Object rawentry = testset.get(index);

        try {
          if (specversion < 1 && !Util.ismap(rawentry)) {
            throw new OmniError(
                "omni: " + flags.get("name") + "[" + index + "]: entry is not a map");
          }

          Map<String, Object> entry = (Map<String, Object>) rawentry;
          TestPack testpack = null;
          Throwable prestart = null;

          // A hook's raw error before the subject starts is still the entry's.
          try {
            entry = resolveentry(entry, flags);
            testpack = resolvetestpack(name, entry, subject, provider, clients, fnon);
          } catch (OmniError err) {
            throw err;
          } catch (Throwable err) {
            prestart = err;
          }

          if (null == prestart && null == testpack.subject) {
            throw new OmniError("omni: no test subject for: " + flags.get("name"));
          }

          boolean entrywait = waiton && entry.containsKey("wait");
          Object id = entry.get("id");
          Object wait = entrywait ? entry.get("wait") : id instanceof String ? waits.get(id) : null;

          if (!entrywait && null == wait) {
            run(flags, index, entry, testpack, prestart);
          } else {
            boolean held = false;
            try {
              run(flags, index, entry, testpack, prestart);
            } catch (OmniError err) {
              held = true;
            }
            if (!held) {
              Object cause = Util.ismap(wait) ? ((Map<String, Object>) wait).get("cause") : null;
              throw fail(flags, index, entry, "stale wait: " + cause, null, null);
            }
          }
        } catch (OmniError err) {
          if (flagbool(flags, "all")) {
            failures.add(err.getMessage());
            continue;
          }
          throw err;
        }
      }

      if (!failures.isEmpty()) {
        throw new OmniError(
            "omni: " + flags.get("name") + ": " + failures.size() + " of " + testset.size()
                + " entries failed\n" + String.join("\n", failures));
      }
    }

    private void run(
        Map<String, Object> flags,
        int index,
        Map<String, Object> entry,
        TestPack testpack,
        Throwable prestart) {
      if (null == prestart) {
        runentry(flags, index, entry, testpack, provider, ctxargs);
      } else {
        handleerror(flags, index, entry, prestart, provider);
      }
    }
  }

  /** The client and subject one entry runs against. */
  static final class TestPack {
    Provider client;
    Subject subject;

    TestPack(Provider client, Subject subject) {
      this.client = client;
      this.subject = subject;
    }
  }

  /** Resolves one named section of a spec. */
  public static final class RunnerPack {
    private final Object alltests;
    private final Provider provider;
    private final int specversion;
    private final List<String> requires;

    RunnerPack(Object alltests, Provider provider, int specversion, List<String> requires) {
      this.alltests = alltests;
      this.provider = provider;
      this.specversion = specversion;
      this.requires = requires;
    }

    public RunPack runner(String name) {
      return runner(name, null);
    }

    public RunPack runner(String name, Object store) {
      Object spec = resolvespec(name, alltests);
      Map<String, Provider> clients = resolveclients(provider, spec, store);
      Subject subject = resolvesubject(name, provider);
      return new RunPack(spec, subject, provider, clients, name, specversion, requires);
    }
  }

  /** Make a runner for a spec file path (or spec value) and a provider. */
  public static RunnerPack makeRunner(Object specref, Provider provider) {
    Object alltests = loadspec(specref);
    // Fail fast: refuse a spec this runner cannot faithfully run before any
    // entry in it gets a chance to run.
    int specversion = resolveversion(alltests);
    return new RunnerPack(
        alltests,
        null == provider ? new Provider() : provider,
        specversion,
        resolverequires(alltests));
  }

  /** Load a spec: a path to a JSON file, or an already-parsed value. */
  public static Object loadspec(Object specref) {
    if (specref instanceof String) {
      try {
        String text = new String(Files.readAllBytes(Paths.get((String) specref)), StandardCharsets.UTF_8);
        return Json.parse(text);
      } catch (IOException err) {
        throw new OmniError("omni: cannot read spec: " + specref);
      }
    }
    return specref;
  }

  /**
   * Read the spec's format version from its optional top-level OMNI block,
   * and refuse a spec this runner cannot faithfully run: a version newer
   * than SPECVERSION, or a required capability not in CAPABILITIES.
   */
  @SuppressWarnings("unchecked")
  static int resolveversion(Object alltests) {
    // A genuinely absent OMNI key is legacy (version 0). A *present* OMNI
    // that is null (or otherwise not a map) is malformed, not legacy - so
    // this must be a presence check (containsKey), never a null check.
    if (!Util.ismap(alltests) || !((Map<String, Object>) alltests).containsKey("OMNI")) {
      return 0;
    }
    Object meta = ((Map<String, Object>) alltests).get("OMNI");

    Object rawversion = Util.ismap(meta) ? ((Map<String, Object>) meta).get("version") : null;
    if (!Util.ismap(meta)
        || !Util.isnum(rawversion)
        || ((Number) rawversion).doubleValue() != Math.rint(((Number) rawversion).doubleValue())) {
      throw new OmniError("omni: malformed OMNI version block");
    }

    double version = ((Number) rawversion).doubleValue();
    if (version < 0 || SPECVERSION < version) {
      throw new OmniError("omni: unsupported spec version: " + Util.numstr(version));
    }

    // A present-but-null `requires` is malformed, not "skip"; only a
    // genuinely absent key means no requirement was declared.
    if (((Map<String, Object>) meta).containsKey("requires")) {
      Object requires = ((Map<String, Object>) meta).get("requires");
      if (!Util.islist(requires)) {
        throw new OmniError("omni: malformed OMNI requires list");
      }
      for (Object cap : (List<Object>) requires) {
        if (!(cap instanceof String) || !CAPABILITIES.contains(cap)) {
          throw new OmniError("omni: spec requires unsupported capability: " + Util.stringify(cap));
        }
      }
    }

    return (int) version;
  }

  /**
   * The capabilities a spec requires, which resolveversion has already
   * checked against CAPABILITIES.
   */
  @SuppressWarnings("unchecked")
  static List<String> resolverequires(Object alltests) {
    List<String> out = new ArrayList<>();
    Object meta = Util.ismap(alltests) ? ((Map<String, Object>) alltests).get("OMNI") : null;
    Object requires = Util.ismap(meta) ? ((Map<String, Object>) meta).get("requires") : null;
    if (Util.islist(requires)) {
      for (Object cap : (List<Object>) requires) {
        if (cap instanceof String) {
          out.add((String) cap);
        }
      }
    }
    return out;
  }

  /**
   * Strict entry validation, applied when the spec declares version 1 or
   * later. The lenient format converts each of these mistakes into a
   * silent pass or a dead field; here they fail with the entry named.
   */
  @SuppressWarnings("unchecked")
  static void checkentry(
      Map<String, Object> flags, int index, Object rawentry, List<String> requires) {
    if (!Util.ismap(rawentry)) {
      throw fail(flags, index, rawentry, "entry is not a map", null, null);
    }

    Map<String, Object> entry = (Map<String, Object>) rawentry;

    for (String key : entry.keySet()) {
      if (!ENTRYFIELDS.contains(key)
          && !(CAPFIELDS.containsKey(key) && requires.contains(CAPFIELDS.get(key)))) {
        throw fail(flags, index, entry, "unknown entry field: " + key, null, null);
      }
    }

    if (requires.contains("ctxargs")) {
      if (entry.containsKey("in") && (entry.containsKey("args") || entry.containsKey("ctx"))) {
        throw fail(flags, index, entry, "entry has in beside args or ctx", null, null);
      }
    } else {
      int argsources = 0;
      for (String key : new String[] {"in", "args", "ctx"}) {
        if (entry.containsKey(key)) {
          argsources++;
        }
      }
      if (1 < argsources) {
        throw fail(flags, index, entry, "entry has more than one of in, args, ctx", null, null);
      }
    }

    Object fn = entry.get("fn");
    if (entry.containsKey("fn") && !(fn instanceof String && !((String) fn).isEmpty())) {
      throw fail(flags, index, entry, "entry fn is not a name", null, null);
    }

    if (entry.containsKey("wait") && !iswait(entry.get("wait"))) {
      throw fail(flags, index, entry, "entry wait has no cause", null, null);
    }

    if (null != entry.get("err") && entry.containsKey("out")) {
      throw fail(flags, index, entry, "entry has both err and out", null, null);
    }

    // Presence, not definedness: a present `id: null` must fail, not be
    // treated as though no id were given at all.
    if (entry.containsKey("id") && !(entry.get("id") instanceof String)) {
      throw fail(flags, index, entry, "entry id is not a string", null, null);
    }
  }

  /**
   * Validate a version-1 group up front, against the AUTHORED entries -
   * null-normalisation would otherwise rewrite an authored null (e.g.
   * id: null) into a sentinel string and hide it from validation. A
   * malformed spec is a spec error, not a test result, so it fails before
   * any subject runs.
   */
  @SuppressWarnings("unchecked")
  static void checkset(
      Map<String, Object> flags, Object testspec, List<Object> normalset, List<String> requires) {
    List<Object> origset = normalset;
    if (Util.ismap(testspec)) {
      Object rawset = ((Map<String, Object>) testspec).get("set");
      if (Util.islist(rawset)) {
        origset = (List<Object>) rawset;
      }
    }

    Object emptyflag = Util.ismap(testspec) ? ((Map<String, Object>) testspec).get("empty") : null;
    if (origset.isEmpty() && !Boolean.TRUE.equals(emptyflag)) {
      throw new OmniError("omni: empty test set: " + flags.get("name"));
    }

    for (int index = 0; index < origset.size(); index++) {
      checkentry(flags, index, origset.get(index), requires);
    }
  }

  /** Find `primary.<name>`, then `<name>`, then the whole spec. */
  @SuppressWarnings("unchecked")
  public static Object resolvespec(String name, Object alltests) {
    if (null == name || name.isEmpty()) {
      return alltests;
    }

    if (Util.ismap(alltests)) {
      Map<String, Object> allmap = (Map<String, Object>) alltests;

      Object primary = allmap.get("primary");
      if (Util.ismap(primary)) {
        Object section = ((Map<String, Object>) primary).get(name);
        if (null != section) {
          return section;
        }
      }

      Object section = allmap.get(name);
      if (null != section) {
        return section;
      }
    }

    return alltests;
  }

  /** Build the named clients declared by the spec's DEF.client block. */
  @SuppressWarnings("unchecked")
  static Map<String, Provider> resolveclients(Provider provider, Object spec, Object store) {
    Map<String, Provider> clients = new HashMap<>();

    if (!Util.ismap(spec)) {
      return clients;
    }

    Object def = ((Map<String, Object>) spec).get("DEF");
    if (!Util.ismap(def)) {
      return clients;
    }

    Object defclient = ((Map<String, Object>) def).get("client");
    if (!Util.ismap(defclient)) {
      return clients;
    }

    // A spec may define clients that a given test run never references.
    if (null == provider.client) {
      return clients;
    }

    for (Map.Entry<String, Object> entry : ((Map<String, Object>) defclient).entrySet()) {
      Object copts = new LinkedHashMap<String, Object>();
      Object cdef = entry.getValue();
      if (Util.ismap(cdef)) {
        Object ctest = ((Map<String, Object>) cdef).get("test");
        if (Util.ismap(ctest)) {
          Object options = ((Map<String, Object>) ctest).get("options");
          if (null != options) {
            copts = Util.clone(options);
          }
        }
      }

      if (null != provider.inject && Util.ismap(store)) {
        provider.inject.apply(copts, store);
      }

      clients.put(entry.getKey(), provider.client.apply(copts));
    }

    return clients;
  }

  static Subject resolvesubject(String name, Provider provider) {
    if (null == name || name.isEmpty() || null == provider || null == provider.subject) {
      return null;
    }
    return provider.subject.apply(name);
  }

  static Map<String, Object> resolveflags(Map<String, Object> flags) {
    Map<String, Object> out = new LinkedHashMap<>();
    if (null != flags) {
      out.putAll(flags);
    }
    if (null == out.get("null")) {
      out.put("null", Boolean.TRUE);
    }
    return out;
  }

  static boolean flagbool(Map<String, Object> flags, String name) {
    Object val = flags.get(name);
    return val instanceof Boolean && (Boolean) val;
  }

  /** An entry with no `out` expects a null (or absent) result. */
  static Map<String, Object> resolveentry(Map<String, Object> entry, Map<String, Object> flags) {
    if (null == entry.get("out") && flagbool(flags, "null")) {
      entry.put("out", NULLMARK);
    }
    return entry;
  }

  static TestPack resolvetestpack(
      String name,
      Map<String, Object> entry,
      Subject subject,
      Provider provider,
      Map<String, Provider> clients,
      boolean fnon) {
    TestPack testpack = new TestPack(provider, subject);

    Object clientname = entry.get("client");
    if (null != clientname) {
      Provider client = clients.get(String.valueOf(clientname));
      if (null == client) {
        throw new OmniError("omni: unknown client: " + clientname, entry);
      }
      testpack.client = client;
      Subject clientsubject = resolvesubject(name, client);
      if (null != clientsubject) {
        testpack.subject = clientsubject;
      }
    }

    Object fn = entry.get("fn");
    if (fnon && null != fn) {
      Subject fnsubject = resolvesubject(Util.stringify(fn), testpack.client);
      if (null == fnsubject) {
        throw new OmniError("omni: unknown fn: " + Util.stringify(fn), entry);
      }
      testpack.subject = fnsubject;
    }

    return testpack;
  }

  /**
   * Build the argument list: `ctx`, `args`, or `in`. Under `ctxargs` an
   * entry with both passes the context first, then each argument.
   */
  @SuppressWarnings("unchecked")
  static Object[] resolveargs(
      Map<String, Object> entry, Provider client, Provider provider, boolean ctxargs) {
    Object[] args;

    boolean hasctx = entry.containsKey("ctx");
    boolean hasargs = entry.containsKey("args");

    if (ctxargs && hasctx && hasargs) {
      List<Object> joined = new ArrayList<>();
      joined.add(entry.get("ctx"));
      Object rawargs = entry.get("args");
      if (Util.islist(rawargs)) {
        joined.addAll((List<Object>) rawargs);
      } else {
        joined.add(rawargs);
      }
      args = joined.toArray();
    } else if (hasctx) {
      args = new Object[] {entry.get("ctx")};
    } else if (hasargs) {
      Object rawargs = entry.get("args");
      if (Util.islist(rawargs)) {
        args = ((List<Object>) rawargs).toArray();
      } else {
        args = new Object[] {rawargs};
      }
    } else {
      // containsKey, not get: a Java Map cannot tell a missing key from one
      // holding null, and the corpus needs the difference. An entry carrying
      // none of `in`/`args`/`ctx` is called with one ABSENT argument, not
      // null - `typify()` is 1073741824 where `typify(null)` is 4194432.
      args =
          new Object[] {
            entry.containsKey("in") ? Util.clone(entry.get("in")) : Json.ABSENT
          };
    }

    if ((hasctx || hasargs) && 0 < args.length && Util.ismap(args[0])) {
      Object first = Util.clone(args[0]);
      if (null != provider.contextify) {
        first = provider.contextify.apply(first);
      }
      if (Util.ismap(first)) {
        ((Map<String, Object>) first).put("client", client);
      }
      args[0] = first;
      entry.put("ctx", first);
    }

    return args;
  }

  /** Nulls become NULLMARK, errors become {name,message}. Always a copy. */
  public static Object fixjson(Object val, Map<String, Object> flags) {
    boolean donull = null == flags || null == flags.get("null") || flagbool(flags, "null");
    return fixjsonval(val, donull);
  }

  @SuppressWarnings("unchecked")
  static Object fixjsonval(Object val, boolean donull) {
    if (null == val || Util.isabsent(val)) {
      // Canonical returns the value UNCHANGED when donull is false
      // (typescript/src/Runner.ts): absent stays absent and null stays null.
      // Answering null for both collapsed two states the corpus
      // distinguishes. Same defect omni-lua and omni-rust carried
      // (voxgig/omni#17, #23).
      return donull ? NULLMARK : val;
    }

    if (val instanceof Throwable) {
      return errify(val);
    }

    if (Util.islist(val)) {
      List<Object> out = new ArrayList<>();
      for (Object entry : (List<Object>) val) {
        out.add(fixjsonval(entry, donull));
      }
      return out;
    }

    if (Util.ismap(val)) {
      Map<String, Object> out = new LinkedHashMap<>();
      for (Map.Entry<String, Object> entry : ((Map<String, Object>) val).entrySet()) {
        out.put(entry.getKey(), fixjsonval(entry.getValue(), donull));
      }
      return out;
    }

    return val;
  }

  /** The JSON form of an error: always at least {name,message}. */
  @SuppressWarnings("unchecked")
  public static Map<String, Object> errify(Object err) {
    Map<String, Object> out = new LinkedHashMap<>();
    if (err instanceof Throwable) {
      out.put("name", err.getClass().getSimpleName());
      out.put("message", errmessage((Throwable) err));
    } else if (Util.ismap(err)) {
      out.put("name", "Error");
      out.putAll((Map<String, Object>) err);
    } else {
      out.put("name", "Error");
      out.put("message", String.valueOf(err));
    }
    return out;
  }

  static String errmessage(Throwable err) {
    String message = err.getMessage();
    return null == message ? err.getClass().getSimpleName() : message;
  }

  /** The label of one entry, for failure messages. */
  @SuppressWarnings("unchecked")
  static String entryref(Map<String, Object> flags, int index, Object entry) {
    Object label = flags.get("name");
    Object id = Util.ismap(entry) ? ((Map<String, Object>) entry).get("id") : null;
    String idpart = null == id ? "" : " (" + Util.stringify(id) + ")";
    return (null == label ? "set" : String.valueOf(label)) + "[" + index + "]" + idpart;
  }

  static OmniError fail(
      Map<String, Object> flags,
      int index,
      Object entry,
      String reason,
      String expected,
      String actual) {

    StringBuilder msg = new StringBuilder();
    msg.append("omni: ").append(entryref(flags, index, entry)).append(": ").append(reason);
    if (null != expected) {
      msg.append("\n  expected: ").append(expected);
    }
    if (null != actual) {
      msg.append("\n  actual:   ").append(actual);
    }
    msg.append("\n  entry:    ").append(Util.stringify(entrysummary(entry)));

    return new OmniError(msg.toString(), entry);
  }

  /** The spec-defined part of an entry (drop runner bookkeeping). */
  @SuppressWarnings("unchecked")
  static Object entrysummary(Object rawentry) {
    if (!Util.ismap(rawentry)) {
      return rawentry;
    }
    Map<String, Object> entry = (Map<String, Object>) rawentry;
    Map<String, Object> out = new LinkedHashMap<>();
    for (Map.Entry<String, Object> field : entry.entrySet()) {
      String key = field.getKey();
      if (!"res".equals(key) && !"thrown".equals(key) && !"ctx".equals(key)) {
        out.put(key, field.getValue());
      }
    }
    return out;
  }

  static void checkresult(
      Map<String, Object> flags, int index, Map<String, Object> entry, Object[] args, Object res) {

    boolean matched = false;

    Object entryerr = entry.get("err");
    if (null != entryerr) {
      throw fail(
          flags,
          index,
          entry,
          "expected error did not occur",
          Util.stringify(entryerr),
          Util.stringify(res));
    }

    Object check = entry.get("match");
    if (null != check) {
      Map<String, Object> base = new LinkedHashMap<>();
      base.put("in", entry.get("in"));
      base.put("args", new ArrayList<>(java.util.Arrays.asList(args)));
      base.put("out", entry.get("res"));
      base.put("ctx", entry.get("ctx"));
      match(flags, index, entry, check, base);
      matched = true;
    }

    // Same conflation as resolveargs: an entry with NO `out` expects an absent
    // result, and one with `out: null` expects a null. Reading it with get()
    // made both null, so a subject that correctly returned nothing was
    // compared against null and marked wrong.
    //
    // (Under `null: true` this never fires - resolveentry has already put
    // NULLMARK there.)
    Object out = entry.containsKey("out") ? entry.get("out") : Json.ABSENT;

    if (Util.deepequal(res, out)) {
      return;
    }

    // NOTE: a match with no explicit out is a complete check on its own.
    // `null == out` in canonical is true of undefined too, so absent counts.
    if (matched && (NULLMARK.equals(out) || null == out || Util.isabsent(out))) {
      return;
    }

    throw fail(flags, index, entry, "result mismatch", Util.stringify(out), Util.stringify(res));
  }

  /** The error base a {@code match.err} sees: the provider's own, when it has one. */
  static Object errbase(Object err, Provider provider) {
    return null != provider && null != provider.errify
        ? provider.errify.apply(err)
        : errify(err);
  }

  static void handleerror(
      Map<String, Object> flags,
      int index,
      Map<String, Object> entry,
      Throwable err,
      Provider provider) {

    Object entryerr = entry.get("err");

    if (null != entryerr) {
      boolean istrue = entryerr instanceof Boolean && (Boolean) entryerr;

      if (istrue || found(flags, index, entry, entryerr, errmessage(err))) {
        Object check = entry.get("match");
        if (null != check) {
          Map<String, Object> base = new LinkedHashMap<>();
          base.put("in", entry.get("in"));
          base.put("out", entry.get("res"));
          base.put("ctx", entry.get("ctx"));
          base.put("err", errbase(err, provider));
          match(flags, index, entry, check, base);
        }
        return;
      }

      throw fail(
          flags, index, entry, "error mismatch", Util.stringify(entryerr), errmessage(err));
    }

    throw fail(flags, index, entry, "unexpected error", null, errmessage(err));
  }

  /** Check that every leaf of `check` is present, and matches, in `base`. */
  public static void match(
      Map<String, Object> flags, int index, Map<String, Object> entry, Object check, Object base) {

    // Read the base directly: a clone recurses forever on a cyclic base.
    Object cbase = base;

    Util.walk(
        Util.clone(check),
        (key, val, parent, path) -> {
          String atpath = path.isEmpty() ? "<root>" : Util.pathify(path);

          if (Util.isnode(val)) {
            return val;
          }

          Object baseval = Util.getpath(cbase, path);

          // The sentinels are tested BEFORE the identity check below.
          // Otherwise a subject returning the literal string "__UNDEF__"
          // satisfies an assertion that the key is absent - two mutually
          // exclusive states passing one check. A sentinel that accepts its
          // own literal is not a sentinel. (NULLMARK still accepts NULLMARK:
          // under the default null flag a real null has already been
          // normalised to it, so the two are genuinely indistinguishable
          // here - that one needs a raw-value escape, not an ordering
          // change.)

          // Explicitly absent: satisfied only by a genuinely missing key,
          // never by a present null (the distinction the sentinels exist to
          // keep).
          if (UNDEFMARK.equals(val)) {
            if (Util.isabsent(baseval)) {
              return val;
            }
            throw fail(
                flags, index, entry, "expected absent at " + atpath,
                "absent", Util.stringify(baseval));
          }

          // Explicitly null: satisfied only by a present null.
          if (NULLMARK.equals(val)) {
            if (null == baseval || NULLMARK.equals(baseval)) {
              return val;
            }
            throw fail(
                flags, index, entry, "expected null at " + atpath,
                "null", Util.stringify(baseval));
          }

          // Explicitly present: any present value, including null.
          if (EXISTSMARK.equals(val)) {
            if (!Util.isabsent(baseval)) {
              return val;
            }
            throw fail(
                flags, index, entry, "expected present at " + atpath,
                "present", "absent");
          }

          // Identical values match. This sits below the sentinel branches
          // on purpose - see the note above.
          if (Util.deepequal(val, baseval)) {
            return val;
          }

          // A concrete expectation never matches a missing key - a match leaf
          // against an absent value must fail, not substring-match
          // "undefined".
          if (Util.isabsent(baseval)) {
            throw fail(
                flags, index, entry, "match failed at " + atpath,
                Util.stringify(val), "absent");
          }

          if (!found(flags, index, entry, val, baseval)) {
            throw fail(
                flags,
                index,
                entry,
                "match failed at " + atpath,
                Util.stringify(val),
                Util.stringify(baseval));
          }

          return val;
        });
  }

  /**
   * Match one leaf: for a string, a /pattern/ of the subset, or a substring
   * that ignores the case of A to Z. A pattern that is refused is an
   * OmniError.
   */
  public static boolean matchval(Object check, Object base) {
    Object verdict = matchleaf(check, base);
    if (verdict instanceof String) {
      throw new OmniError("omni: " + verdict);
    }
    return (Boolean) verdict;
  }

  /** Null when the source of a pattern is in the subset, otherwise one sentence. */
  public static String checkpattern(String source) {
    return Subset.checkpattern(source);
  }

  // The runner's own use of a want: a pattern that is refused fails the entry.
  static boolean found(
      Map<String, Object> flags, int index, Map<String, Object> entry, Object check, Object base) {
    Object verdict = matchleaf(check, base);
    if (verdict instanceof String) {
      throw fail(flags, index, entry, (String) verdict, null, null);
    }
    return (Boolean) verdict;
  }

  // The source of a want that is a pattern: it stands in slashes, with at
  // least one unit between them and no line end among them.
  private static String sourceof(String want) {
    int last = want.length() - 1;
    if (last < 2 || '/' != want.charAt(0) || '/' != want.charAt(last)) {
      return null;
    }
    for (int at = 1; at < last; at++) {
      int unit = want.charAt(at);
      if (0x0a == unit || 0x0d == unit || 0x2028 == unit || 0x2029 == unit) {
        return null;
      }
    }
    return want.substring(1, last);
  }

  // A to Z in lower case, and every other letter as it stands.
  private static String fold(String text) {
    char[] units = text.toCharArray();
    for (int at = 0; at < units.length; at++) {
      if ('A' <= units[at] && units[at] <= 'Z') {
        units[at] += 'a' - 'A';
      }
    }
    return new String(units);
  }

  // Whether the want is found in the value, a Boolean, or one sentence for a
  // pattern that is refused, a String.
  private static Object matchleaf(Object check, Object base) {
    if (Util.deepequal(check, base)) {
      return true;
    }

    // Either mark stands for null here.
    if (null == check || Util.isabsent(check) || UNDEFMARK.equals(check) || NULLMARK.equals(check)) {
      return null == base || Util.isabsent(base) || NULLMARK.equals(base);
    }

    if (check instanceof String) {
      String want = (String) check;

      // An empty want would substring-match anything.
      if (want.isEmpty()) {
        return false;
      }

      String basestr = Util.stringify(base);

      String source = sourceof(want);
      if (null != source) {
        return Subset.find(source, basestr);
      }

      return fold(basestr).contains(fold(want));
    }

    return Util.deepequal(check, base);
  }

  /** Convert NULLMARK sentinels back into real nulls. */
  @SuppressWarnings("unchecked")
  public static Object nullmodifier(Object key, Object val, Object parent, List<Object> path) {
    if (val instanceof String) {
      String text = (String) val;
      if (NULLMARK.equals(text)) {
        return null;
      }
      return text.replace(NULLMARK, "null");
    }
    return val;
  }

  @SuppressWarnings("unchecked")
  static boolean iswait(Object wait) {
    Object cause = Util.ismap(wait) ? ((Map<String, Object>) wait).get("cause") : null;
    return cause instanceof String && !((String) cause).isEmpty();
  }

  /**
   * The runner-side waits: entry id to its declaration. Each must name an
   * entry of the set, so a declaration cannot outlive the entry it held.
   */
  @SuppressWarnings("unchecked")
  static Map<String, Object> resolvewaits(Map<String, Object> flags, List<Object> origset) {
    Object waits = flags.get("wait");
    if (null == waits) {
      return new LinkedHashMap<>();
    }
    if (!Util.ismap(waits)) {
      throw new OmniError("omni: " + flags.get("name") + ": wait flag is not a map");
    }
    List<Object> ids = new ArrayList<>();
    for (Object entry : origset) {
      ids.add(Util.ismap(entry) ? ((Map<String, Object>) entry).get("id") : null);
    }
    for (Map.Entry<?, ?> wait : ((Map<?, ?>) waits).entrySet()) {
      String id = String.valueOf(wait.getKey());
      if (!ids.contains(id)) {
        throw new OmniError("omni: " + flags.get("name") + ": wait names no entry: " + id);
      }
      if (!iswait(wait.getValue())) {
        throw new OmniError("omni: " + flags.get("name") + ": wait for " + id + " has no cause");
      }
    }
    return (Map<String, Object>) waits;
  }

  static void runentry(
      Map<String, Object> flags,
      int index,
      Map<String, Object> entry,
      TestPack testpack,
      Provider provider,
      boolean ctxargs) {

    Object[] args;
    Object res;
    try {
      args = resolveargs(entry, testpack.client, provider, ctxargs);
      res = testpack.subject.call(args);
    } catch (OmniError omnierr) {
      throw omnierr;
    } catch (Throwable err) {
      handleerror(flags, index, entry, err, provider);
      return;
    }

    res = fixjson(res, flags);
    entry.put("res", res);

    checkresult(flags, index, entry, args, res);
  }
}
