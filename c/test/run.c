/* RUN: make test
 * RUN-SOME: ./build/omnitest basic
 *
 * The Fibonacci conformance suite: every omni port runs this same set of
 * groups, from the same spec/fib.json, against the same fib library.
 *
 * No third-party test framework: a failing omni check returns a message,
 * which this harness reports. Any host framework can do the same.
 */

#define _POSIX_C_SOURCE 200809L

#include <locale.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "../src/omni.h"
#include "fib.h"

static omni_pool *POOL = NULL;
static const char *ONLY = NULL;
static int PASSCOUNT = 0;
static int FAILCOUNT = 0;

/* ---- subjects ------------------------------------------------------ */

typedef struct {
  double shift;
} fibdata;

static omni_result subject_fib(omni_subject *self, omni_json **args, size_t nargs) {
  fibdata *data = (fibdata *)self->data;
  const omni_json *val = 0 < nargs ? args[0] : NULL;

  if (NULL != data && 0 != data->shift && omni_isnum(val)) {
    val = omni_num(POOL, omni_numval(val) + data->shift);
  }

  return fib_fib(POOL, val);
}

static omni_result subject_fibseq(omni_subject *self, omni_json **args, size_t nargs) {
  (void)self;
  return fib_seq(POOL, 0 < nargs ? args[0] : NULL);
}

static omni_result subject_fibrange(omni_subject *self, omni_json **args, size_t nargs) {
  (void)self;
  return fib_range(POOL, 0 < nargs ? args[0] : NULL, 1 < nargs ? args[1] : NULL);
}

static omni_result subject_fibinfo(omni_subject *self, omni_json **args, size_t nargs) {
  (void)self;
  return fib_info(POOL, 0 < nargs ? args[0] : NULL);
}

/* The context-group subject: reports what the runner delivered - the
 * contextify mark and the attached client - as plain data, so the spec
 * can pin both with an ordinary `out` comparison. */
static omni_result subject_fibctx(omni_subject *self, omni_json **args, size_t nargs) {
  omni_json *ctx = 0 < nargs ? args[0] : NULL;
  omni_json *nval = omni_map_get(ctx, "n");
  omni_result out;
  long index = 0;

  (void)self;

  out.val = NULL;
  out.err = NULL;

  if (0 != fib_index(POOL, nval, &index, &out.err)) {
    return out;
  }

  out.val = omni_map(POOL);
  omni_map_set(out.val, "n", nval);
  omni_map_set(out.val, "val", omni_num(POOL, (double)fib_num(index)));
  omni_map_set(out.val, "mark", omni_map_get(ctx, "mark"));
  omni_map_set(out.val, "hasclient", omni_bool(POOL, omni_ismap(ctx) && NULL != ctx->client));

  return out;
}

/* Returns the sentinel text "__UNDEF__" as ordinary string data, so the
 * negative test can prove that a __UNDEF__ match leaf is not satisfied by
 * a subject that merely echoes the literal. */
static omni_result subject_undefliteral(omni_subject *self, omni_json **args, size_t nargs) {
  omni_result out;

  (void)self;
  (void)args;
  (void)nargs;

  out.err = NULL;
  out.val = omni_map(POOL);
  omni_map_set(out.val, "a", omni_str(POOL, OMNI_UNDEFMARK));

  return out;
}

/* The pattern pins reach omni_matchval and omni_checkpattern through these
 * subjects, which count their calls so that the suite can tell a skipped
 * entry. */
static size_t PATTERNCALLS = 0;

static omni_result subject_matchval(omni_subject *self, omni_json **args, size_t nargs) {
  omni_result out = {NULL, NULL};

  (void)self;
  PATTERNCALLS++;

  if (2 != nargs) {
    out.err = "matchval: not a want and a value";
    return out;
  }
  out.val = omni_bool(POOL, omni_matchval(POOL, args[0], args[1]));
  return out;
}

static omni_result subject_checkpattern(omni_subject *self, omni_json **args, size_t nargs) {
  omni_result out = {NULL, NULL};
  const char *source = 1 == nargs ? omni_strval(args[0]) : NULL;
  const char *said;

  (void)self;
  PATTERNCALLS++;

  if (NULL == source) {
    out.err = "checkpattern: not a source";
    return out;
  }
  said = omni_checkpattern(POOL, source);
  out.val = omni_str(POOL, NULL == said ? "" : said);
  return out;
}

static omni_subject *makesubject(omni_result (*call)(omni_subject *, omni_json **, size_t),
                                 void *data) {
  omni_subject *subject = (omni_subject *)omni_pool_alloc(POOL, sizeof(omni_subject));
  subject->call = call;
  subject->data = data;
  return subject;
}

/* ---- provider ------------------------------------------------------ */

static omni_provider *fibprovider(double shift);

static omni_subject *provider_subject(omni_provider *self, const char *name) {
  if (0 == strcmp(name, "fib")) {
    return makesubject(subject_fib, self->data);
  }
  if (0 == strcmp(name, "fibseq")) {
    return makesubject(subject_fibseq, NULL);
  }
  if (0 == strcmp(name, "fibrange")) {
    return makesubject(subject_fibrange, NULL);
  }
  if (0 == strcmp(name, "fibinfo")) {
    return makesubject(subject_fibinfo, NULL);
  }
  if (0 == strcmp(name, "fibctx")) {
    return makesubject(subject_fibctx, NULL);
  }
  if (0 == strcmp(name, "matchval")) {
    return makesubject(subject_matchval, NULL);
  }
  if (0 == strcmp(name, "checkpattern")) {
    return makesubject(subject_checkpattern, NULL);
  }
  return NULL;
}

static omni_provider *provider_client(omni_provider *self, omni_json *options) {
  omni_json *shift = omni_map_get(options, "shift");
  (void)self;
  return fibprovider(omni_isnum(shift) ? omni_numval(shift) : 0);
}

/* Marks the map, so the context group can prove the hook ran. The map is
 * already a fresh copy by the time the runner calls this (see
 * omni_runsetflags), so mutating it in place is safe. */
static omni_json *provider_contextify(omni_provider *self, omni_json *val) {
  (void)self;
  omni_map_set(val, "mark", omni_str(POOL, "CTX"));
  return val;
}

/* The provider hosts the system under test. `shift` offsets the Fibonacci
 * index, so that a client-specific subject is observably different. */
static omni_provider *fibprovider(double shift) {
  omni_provider *provider = (omni_provider *)omni_pool_alloc(POOL, sizeof(omni_provider));
  fibdata *data = (fibdata *)omni_pool_alloc(POOL, sizeof(fibdata));

  data->shift = shift;

  provider->subject = provider_subject;
  provider->client = provider_client;
  provider->contextify = provider_contextify;
  provider->data = data;
  provider->errify = NULL;

  return provider;
}

/* Derive fib's error code from its message. */
static const char *fiberrcode(const char *message) {
  if (NULL != strstr(message, "negative index")) {
    return "fib_negative";
  }
  if (NULL != strstr(message, "non-integer")) {
    return "fib_noninteger";
  }
  if (NULL != strstr(message, "not a number")) {
    return "fib_notanumber";
  }
  return "fib_unknown";
}

static omni_json *provider_errify(omni_provider *self, omni_pool *pool,
                                  const char *message) {
  omni_json *out = omni_map(pool);
  (void)self;
  omni_map_set(out, "name", omni_str(pool, "Error"));
  omni_map_set(out, "message", omni_str(pool, message));
  omni_map_set(out, "code", omni_str(pool, fiberrcode(message)));
  return out;
}

/* The same provider, plus the errify hook: fib's errors gain a CODE.
 *
 * A SECOND runner rather than a hook on fibprovider, so that the `error`
 * group keeps exercising the DEFAULT errify. */
static omni_provider *fibcodedprovider(void) {
  omni_provider *provider = fibprovider(0);
  provider->errify = provider_errify;
  return provider;
}

/* ---- harness ------------------------------------------------------- */

static void report(const char *name, int failed, const char *message) {
  if (failed) {
    FAILCOUNT++;
    printf("FAIL - %s\n%s\n", name, NULL == message ? "" : message);
  } else {
    PASSCOUNT++;
    printf("ok   - %s\n", name);
  }
}

static int wanted(const char *name) { return NULL == ONLY || 0 == strcmp(ONLY, name); }

/* Find the shared spec directory by walking up from the working dir. */
static char *specfile(const char *name) {
  static char path[4200];
  char dir[4096];
  int step;

  if (NULL == getcwd(dir, sizeof(dir))) {
    return NULL;
  }

  for (step = 0; step < 8; step++) {
    FILE *probe;
    snprintf(path, sizeof(path), "%s/spec/%s", dir, name);
    probe = fopen(path, "rb");
    if (NULL != probe) {
      fclose(probe);
      return path;
    }

    {
      char *slash = strrchr(dir, '/');
      if (NULL == slash || dir == slash) {
        break;
      }
      *slash = '\0';
    }
  }

  return NULL;
}

static void rungroup(omni_runpack *pack, const char *name, omni_subject *subject,
                     omni_flags flags) {
  char *err = NULL;
  int failed;

  if (!wanted(name)) {
    return;
  }

  failed = omni_runsetflags(pack, omni_set(pack, name), flags, subject, &err);
  report(name, failed, err);
}

/* The runner must fail when the subject is wrong - otherwise a green
 * suite means nothing. */
static omni_json *badspec(void) {
  omni_json *spec = omni_map(POOL);
  omni_json *fibgroup = omni_map(POOL);
  omni_json *group;
  omni_json *set;
  omni_json *entry;

  /* wrongout */
  group = omni_map(POOL);
  set = omni_list(POOL);
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 5));
  omni_map_set(entry, "out", omni_num(POOL, 5));
  omni_list_push(set, entry);
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 6));
  omni_map_set(entry, "out", omni_num(POOL, 999));
  omni_list_push(set, entry);
  omni_map_set(group, "set", set);
  omni_map_set(fibgroup, "wrongout", group);

  /* wrongerr */
  group = omni_map(POOL);
  set = omni_list(POOL);
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 1));
  omni_map_set(entry, "err", omni_str(POOL, "never happens"));
  omni_list_push(set, entry);
  omni_map_set(group, "set", set);
  omni_map_set(fibgroup, "wrongerr", group);

  /* wrongmatch */
  group = omni_map(POOL);
  set = omni_list(POOL);
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 6));
  {
    omni_json *check = omni_map(POOL);
    omni_map_set(check, "out", omni_num(POOL, 999));
    omni_map_set(entry, "match", check);
  }
  omni_list_push(set, entry);
  omni_map_set(group, "set", set);
  omni_map_set(fibgroup, "wrongmatch", group);

  /* missing */
  group = omni_map(POOL);
  set = omni_list(POOL);
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 6));
  {
    omni_json *inner = omni_map(POOL);
    omni_json *check = omni_map(POOL);
    omni_map_set(inner, "nope", omni_str(POOL, OMNI_EXISTSMARK));
    omni_map_set(check, "out", inner);
    omni_map_set(entry, "match", check);
  }
  omni_list_push(set, entry);
  omni_map_set(group, "set", set);
  omni_map_set(fibgroup, "missing", group);

  /* matchabsent: a concrete match leaf against a missing key must fail,
   * not substring-match the text "undefined". */
  group = omni_map(POOL);
  set = omni_list(POOL);
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 6));
  {
    omni_json *inner = omni_map(POOL);
    omni_json *check = omni_map(POOL);
    omni_map_set(inner, "nope", omni_str(POOL, "fine"));
    omni_map_set(check, "out", inner);
    omni_map_set(entry, "match", check);
  }
  omni_list_push(set, entry);
  omni_map_set(group, "set", set);
  omni_map_set(fibgroup, "matchabsent", group);

  /* undefonnull: __UNDEF__ (absent) must not be satisfied by a present
   * null. */
  group = omni_map(POOL);
  set = omni_list(POOL);
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 0));
  {
    omni_json *inner = omni_map(POOL);
    omni_json *check = omni_map(POOL);
    omni_map_set(inner, "prev", omni_str(POOL, OMNI_UNDEFMARK));
    omni_map_set(check, "out", inner);
    omni_map_set(entry, "match", check);
  }
  omni_list_push(set, entry);
  omni_map_set(group, "set", set);
  omni_map_set(fibgroup, "undefonnull", group);

  /* nullonabsent: __NULL__ (present null) must not be satisfied by an
   * absent key. */
  group = omni_map(POOL);
  set = omni_list(POOL);
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 6));
  {
    omni_json *inner = omni_map(POOL);
    omni_json *check = omni_map(POOL);
    omni_map_set(inner, "nope", omni_str(POOL, OMNI_NULLMARK));
    omni_map_set(check, "out", inner);
    omni_map_set(entry, "match", check);
  }
  omni_list_push(set, entry);
  omni_map_set(group, "set", set);
  omni_map_set(fibgroup, "nullonabsent", group);

  /* emptystr: an empty-string want is a substring of everything, not a
   * wildcard. */
  group = omni_map(POOL);
  set = omni_list(POOL);
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 6));
  {
    omni_json *inner = omni_map(POOL);
    omni_json *check = omni_map(POOL);
    omni_map_set(inner, "label", omni_str(POOL, ""));
    omni_map_set(check, "out", inner);
    omni_map_set(entry, "match", check);
  }
  omni_list_push(set, entry);
  omni_map_set(group, "set", set);
  omni_map_set(fibgroup, "emptystr", group);

  /* wrongundef: __UNDEF__ asserts the key is ABSENT, so a subject that
   * returns the literal string "__UNDEF__" as data must not satisfy it -
   * otherwise two mutually exclusive states pass one assertion. */
  group = omni_map(POOL);
  set = omni_list(POOL);
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 6));
  {
    omni_json *inner = omni_map(POOL);
    omni_json *check = omni_map(POOL);
    omni_map_set(inner, "a", omni_str(POOL, OMNI_UNDEFMARK));
    omni_map_set(check, "out", inner);
    omni_map_set(entry, "match", check);
  }
  omni_list_push(set, entry);
  omni_map_set(group, "set", set);
  omni_map_set(fibgroup, "wrongundef", group);

  omni_map_set(spec, "fib", fibgroup);

  return spec;
}

static void expectfail(const char *label, const char *setname, omni_subject *subject) {
  char *err = NULL;
  omni_runner *runner;
  omni_runpack *pack;
  int failed;

  if (!wanted(label)) {
    return;
  }

  runner = omni_make_runner(POOL, NULL, badspec(), NULL, &err);
  pack = omni_runner_run(runner, "fib", NULL, &err);

  failed = omni_runset(pack, omni_set(pack, setname), subject, &err);

  report(label, !failed, "omni: expected a failure, got none");
}

/* ---- version and strict-entry negative tests ------------------------ */

/* omni_make_runner itself must refuse the spec; there is no pack to run
 * against. */
static void expectloadfail(const char *label, omni_json *spec, const char *wantsubstr) {
  char *err = NULL;
  omni_runner *runner;

  if (!wanted(label)) {
    return;
  }

  runner = omni_make_runner(POOL, NULL, spec, NULL, &err);

  if (NULL != runner) {
    report(label, 1, "omni: expected make_runner to fail, got a runner");
    return;
  }

  if (NULL == err || NULL == strstr(err, wantsubstr)) {
    report(label, 1, err);
    return;
  }

  report(label, 0, NULL);
}

static omni_json *emptysetgroup(void) {
  omni_json *group = omni_map(POOL);
  omni_map_set(group, "set", omni_list(POOL));
  return group;
}

static void versionnegatives(void) {
  omni_json *spec;
  omni_json *meta;
  omni_json *fibgroup;

  /* unsupported spec version */
  spec = omni_map(POOL);
  meta = omni_map(POOL);
  omni_map_set(meta, "version", omni_num(POOL, 99));
  fibgroup = omni_map(POOL);
  omni_map_set(fibgroup, "g", emptysetgroup());
  omni_map_set(spec, "OMNI", meta);
  omni_map_set(spec, "fib", fibgroup);
  expectloadfail("rejects an unsupported spec version", spec, "unsupported spec version");

  /* unknown required capability */
  spec = omni_map(POOL);
  meta = omni_map(POOL);
  omni_map_set(meta, "version", omni_num(POOL, 1));
  {
    omni_json *requires = omni_list(POOL);
    omni_list_push(requires, omni_str(POOL, "nosuchfeature"));
    omni_map_set(meta, "requires", requires);
  }
  fibgroup = omni_map(POOL);
  omni_map_set(fibgroup, "g", emptysetgroup());
  omni_map_set(spec, "OMNI", meta);
  omni_map_set(spec, "fib", fibgroup);
  expectloadfail("rejects an unknown required capability", spec, "unsupported capability");

  /* malformed version block */
  spec = omni_map(POOL);
  meta = omni_map(POOL);
  omni_map_set(meta, "version", omni_str(POOL, "one"));
  fibgroup = omni_map(POOL);
  omni_map_set(fibgroup, "g", emptysetgroup());
  omni_map_set(spec, "OMNI", meta);
  omni_map_set(spec, "fib", fibgroup);
  expectloadfail("rejects a malformed version block", spec, "malformed OMNI");
}

/* A present-but-null block is malformed; only a genuinely absent OMNI
 * key is legacy. A port that tests definedness rather than presence
 * silently skips strict mode here, so both cases are pinned. */
static omni_json *onegroup(void) {
  omni_json *group = omni_map(POOL);
  omni_json *set = omni_list(POOL);
  omni_json *entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 1));
  omni_map_set(entry, "out", omni_num(POOL, 1));
  omni_list_push(set, entry);
  omni_map_set(group, "set", set);
  return group;
}

static void nullomninegative(void) {
  const char *label = "rejects a null OMNI block, but accepts an absent one";
  omni_json *spec;
  omni_json *meta;
  omni_json *fibgroup;
  char *err;
  omni_runner *runner;

  if (!wanted(label)) {
    return;
  }

  /* OMNI: null refuses with "malformed OMNI". */
  spec = omni_map(POOL);
  omni_map_set(spec, "OMNI", omni_null(POOL));
  fibgroup = omni_map(POOL);
  omni_map_set(fibgroup, "g", onegroup());
  omni_map_set(spec, "fib", fibgroup);

  err = NULL;
  runner = omni_make_runner(POOL, NULL, spec, NULL, &err);
  if (NULL != runner || NULL == err || NULL == strstr(err, "malformed OMNI")) {
    report(label, 1, NULL == err ? "omni: expected malformed OMNI, got a runner" : err);
    return;
  }

  /* {version: 1, requires: null} refuses with "malformed OMNI requires
   * list". */
  spec = omni_map(POOL);
  meta = omni_map(POOL);
  omni_map_set(meta, "version", omni_num(POOL, 1));
  omni_map_set(meta, "requires", omni_null(POOL));
  omni_map_set(spec, "OMNI", meta);
  fibgroup = omni_map(POOL);
  omni_map_set(fibgroup, "g", onegroup());
  omni_map_set(spec, "fib", fibgroup);

  err = NULL;
  runner = omni_make_runner(POOL, NULL, spec, NULL, &err);
  if (NULL != runner || NULL == err || NULL == strstr(err, "malformed OMNI requires list")) {
    report(label, 1, NULL == err ? "omni: expected malformed OMNI requires list, got a runner" : err);
    return;
  }

  /* A spec with no OMNI key at all loads fine. */
  spec = omni_map(POOL);
  fibgroup = omni_map(POOL);
  omni_map_set(fibgroup, "g", onegroup());
  omni_map_set(spec, "fib", fibgroup);

  err = NULL;
  runner = omni_make_runner(POOL, NULL, spec, NULL, &err);
  if (NULL == runner) {
    report(label, 1, err);
    return;
  }

  report(label, 0, NULL);
}

/* A version-1 spec with one bad entry in group "g"; the runner must
 * refuse it at runset time with `wantsubstr` in the message. */
static void expectstrictfail(const char *label, omni_json *entry, const char *wantsubstr,
                             omni_subject *subject) {
  omni_json *spec = omni_map(POOL);
  omni_json *meta = omni_map(POOL);
  omni_json *fibgroup = omni_map(POOL);
  omni_json *group = omni_map(POOL);
  omni_json *set = omni_list(POOL);
  char *err = NULL;
  omni_runner *runner;
  omni_runpack *pack;
  int failed;

  if (!wanted(label)) {
    return;
  }

  omni_map_set(meta, "version", omni_num(POOL, 1));
  omni_list_push(set, entry);
  omni_map_set(group, "set", set);
  omni_map_set(fibgroup, "g", group);
  omni_map_set(spec, "OMNI", meta);
  omni_map_set(spec, "fib", fibgroup);

  runner = omni_make_runner(POOL, NULL, spec, NULL, &err);
  pack = omni_runner_run(runner, "fib", NULL, &err);
  failed = omni_runset(pack, omni_set(pack, "g"), subject, &err);

  if (!failed) {
    report(label, 1, "omni: expected a failure, got none");
    return;
  }

  if (NULL == err || NULL == strstr(err, wantsubstr)) {
    report(label, 1, err);
    return;
  }

  report(label, 0, NULL);
}

static void strictnegatives(void) {
  omni_json *entry;

  /* an unknown entry field fails instead of passing vacuously */
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 6));
  {
    omni_json *check = omni_map(POOL);
    omni_map_set(check, "out", omni_num(POOL, 999));
    omni_map_set(entry, "matches", check);
  }
  expectstrictfail("strict: an unknown entry field fails instead of passing vacuously", entry,
                   "unknown entry field: matches", makesubject(subject_fibinfo, NULL));

  /* more than one of in, args, ctx */
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 5));
  {
    omni_json *args = omni_list(POOL);
    omni_list_push(args, omni_num(POOL, 5));
    omni_map_set(entry, "args", args);
  }
  omni_map_set(entry, "out", omni_num(POOL, 5));
  expectstrictfail("strict: more than one of in, args, ctx fails", entry,
                   "more than one of in, args, ctx", makesubject(subject_fib, NULL));

  /* err together with out */
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, -1));
  omni_map_set(entry, "err", omni_bool(POOL, 1));
  omni_map_set(entry, "out", omni_num(POOL, 5));
  expectstrictfail("strict: err together with out fails", entry, "both err and out",
                   makesubject(subject_fib, NULL));

  /* a null id fails even under null-normalisation: checkset must
   * validate the AUTHORED entry (real null), not the fixjson-normalised
   * one (which would have turned the null into the NULLMARK string and
   * hidden it from the "is a string" check). */
  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 1));
  omni_map_set(entry, "out", omni_num(POOL, 1));
  omni_map_set(entry, "id", omni_null(POOL));
  expectstrictfail("strict: a null id fails even under null-normalisation", entry,
                   "entry id is not a string", makesubject(subject_fib, NULL));
}

static void emptysetnegative(void) {
  const char *label = "strict: an empty set fails unless marked empty";
  omni_json *spec = omni_map(POOL);
  omni_json *meta = omni_map(POOL);
  omni_json *fibgroup = omni_map(POOL);
  omni_json *g = emptysetgroup();
  omni_json *h = emptysetgroup();
  char *err = NULL;
  omni_runner *runner;
  omni_runpack *pack;
  int failed;

  if (!wanted(label)) {
    return;
  }

  omni_map_set(meta, "version", omni_num(POOL, 1));
  omni_map_set(h, "empty", omni_bool(POOL, 1));
  omni_map_set(fibgroup, "g", g);
  omni_map_set(fibgroup, "h", h);
  omni_map_set(spec, "OMNI", meta);
  omni_map_set(spec, "fib", fibgroup);

  runner = omni_make_runner(POOL, NULL, spec, NULL, &err);
  pack = omni_runner_run(runner, "fib", NULL, &err);

  err = NULL;
  failed = omni_runset(pack, omni_set(pack, "g"), makesubject(subject_fib, NULL), &err);
  if (!failed || NULL == err || NULL == strstr(err, "empty test set")) {
    report(label, 1, NULL == err ? "omni: expected a failure, got none" : err);
    return;
  }

  err = NULL;
  failed = omni_runset(pack, omni_set(pack, "h"), makesubject(subject_fib, NULL), &err);
  if (failed) {
    report(label, 1, err);
    return;
  }

  report(label, 0, NULL);
}

static void legacylenient(void) {
  const char *label = "a legacy spec (no OMNI block) stays lenient";
  omni_json *spec = omni_map(POOL);
  omni_json *fibgroup = omni_map(POOL);
  omni_json *group = omni_map(POOL);
  omni_json *set = omni_list(POOL);
  omni_json *entry = omni_map(POOL);
  char *err = NULL;
  omni_runner *runner;
  omni_runpack *pack;
  int failed;

  if (!wanted(label)) {
    return;
  }

  omni_map_set(entry, "in", omni_num(POOL, 6));
  {
    omni_json *check = omni_map(POOL);
    omni_map_set(check, "out", omni_num(POOL, 999));
    omni_map_set(entry, "matches", check);
  }
  omni_map_set(entry, "out", omni_num(POOL, 8));
  omni_list_push(set, entry);
  omni_map_set(group, "set", set);
  omni_map_set(fibgroup, "g", group);
  omni_map_set(spec, "fib", fibgroup);

  runner = omni_make_runner(POOL, NULL, spec, NULL, &err);
  pack = omni_runner_run(runner, "fib", NULL, &err);

  failed = omni_runset(pack, omni_set(pack, "g"), makesubject(subject_fib, NULL), &err);
  report(label, failed, err);
}

static void checkmessage(void) {
  const char *label = "reports entry index and id";
  omni_json *spec = omni_map(POOL);
  omni_json *fibgroup = omni_map(POOL);
  omni_json *group = omni_map(POOL);
  omni_json *set = omni_list(POOL);
  omni_json *entry;
  omni_runner *runner;
  omni_runpack *pack;
  char *err = NULL;
  int failed;
  size_t index;
  const char *wants[3];

  if (!wanted(label)) {
    return;
  }

  entry = omni_map(POOL);
  omni_map_set(entry, "in", omni_num(POOL, 1));
  omni_map_set(entry, "out", omni_num(POOL, 1));
  omni_list_push(set, entry);

  entry = omni_map(POOL);
  omni_map_set(entry, "id", omni_str(POOL, "x#2"));
  omni_map_set(entry, "in", omni_num(POOL, 2));
  omni_map_set(entry, "out", omni_num(POOL, 42));
  omni_list_push(set, entry);

  omni_map_set(group, "set", set);
  omni_map_set(fibgroup, "g", group);
  omni_map_set(spec, "fib", fibgroup);

  runner = omni_make_runner(POOL, NULL, spec, NULL, &err);
  pack = omni_runner_run(runner, "fib", NULL, &err);

  failed = omni_runset(pack, omni_set(pack, "g"), makesubject(subject_fib, NULL), &err);

  if (!failed || NULL == err) {
    report(label, 1, "omni: expected a failure, got none");
    return;
  }

  wants[0] = "fib[1] (x#2)";
  wants[1] = "expected: 42";
  wants[2] = "actual:   1";

  for (index = 0; index < 3; index++) {
    if (NULL == strstr(err, wants[index])) {
      report(label, 1, err);
      return;
    }
  }

  report(label, 0, NULL);
}

/* ---- NaN structural equality ---------------------------------------- */

/* deepequal is structural, not IEEE: NaN equals NaN, at the top level and
 * nested inside containers. spec/fib.json cannot pin this - JSON has no
 * NaN literal - so it is pinned here instead.
 *
 * The two NaNs come from two DIFFERENT expressions and land in two
 * separately allocated omni_json nodes, so neither the `a == b` pointer
 * fast-path at the top of omni_deepequal nor a single shared constant can
 * be what makes the comparison come out true. The `volatile` reads keep
 * the compiler from folding the two expressions into one constant.
 */
static void nanequality(void) {
  const char *label = "deepequal: two distinct NaNs are structurally equal";
  volatile double zero = 0.0;
  volatile double huge = INFINITY;
  double nan1 = zero / zero; /* 0.0 / 0.0 */
  double nan2 = huge - huge; /* INFINITY - INFINITY */
  const char *bad = NULL;
  omni_json *n1;
  omni_json *n2;
  omni_json *list1;
  omni_json *list2;
  omni_json *map1;
  omni_json *map2;

  if (!wanted(label)) {
    return;
  }

  n1 = omni_num(POOL, nan1);
  n2 = omni_num(POOL, nan2);

  list1 = omni_list(POOL);
  omni_list_push(list1, n1);
  list2 = omni_list(POOL);
  omni_list_push(list2, n2);

  map1 = omni_map(POOL);
  omni_map_set(map1, "x", n1);
  map2 = omni_map(POOL);
  omni_map_set(map2, "x", n2);

  if (!isnan(nan1) || !isnan(nan2)) {
    bad = "omni: expected two NaN values";
  } else if (nan1 == nan2) {
    bad = "omni: the two NaNs must not be IEEE-equal";
  } else if (n1 == n2) {
    bad = "omni: expected two distinct nodes, not one shared node";
  } else if (!omni_deepequal(n1, n2)) {
    bad = "omni: expected deepequal(NaN, NaN)";
  } else if (!omni_deepequal(list1, list2)) {
    bad = "omni: expected deepequal([NaN], [NaN])";
  } else if (!omni_deepequal(map1, map2)) {
    bad = "omni: expected deepequal({x:NaN}, {x:NaN})";
  } else if (!omni_deepequal(omni_num(POOL, 1), omni_num(POOL, 1.0))) {
    bad = "omni: expected deepequal(1, 1.0)";
  } else if (omni_deepequal(n1, omni_num(POOL, 1.0))) {
    bad = "omni: expected deepequal(NaN, 1.0) to be false";
  } else if (omni_deepequal(omni_bool(POOL, 1), omni_num(POOL, 1))) {
    bad = "omni: expected deepequal(true, 1) to be false";
  } else if (omni_deepequal(omni_num(POOL, 1), omni_num(POOL, 2))) {
    bad = "omni: expected deepequal(1, 2) to be false";
  }

  report(label, NULL != bad, bad);
}

static omni_json *parsefield(omni_json *spec, const char *key) {
  return NULL == spec ? NULL : omni_map_get(spec, key);
}

static void unicodeescapes(void) {
  const char *pairlabel = "parse: an escaped surrogate pair is the literal character";
  const char *lonelabel = "parse: a lone surrogate escape is refused";
  const char *nullabel = "parse: a \\u0000 escape is refused, not dropped";
  static const char *lone[] = {
      "\"\\ud800\"",       "\"\\ude00\"",        "\"\\ude00\\ud83d\"",
      "\"\\ud83dx\"",      "\"\\ud83d\\u0041\"", "\"\\ud83d\\ud83d\"",
  };
  const char *bad = NULL;
  char *err = NULL;
  size_t index;

  if (wanted(pairlabel)) {
    char *text = omni_readfile(POOL, "test/unicode.json");
    omni_json *spec = NULL == text ? NULL : omni_parse(POOL, text, &err);
    omni_json *literal = parsefield(spec, "literal");
    omni_json *bmp = omni_parse(POOL, "\"\\u0041\\u00e9\\u20ac\"", &err);

    if (NULL == spec) {
      bad = NULL == text ? "omni: cannot read test/unicode.json" : err;
    } else if (!omni_isstr(literal) || 0 != strcmp("\xf0\x9f\x98\x80", omni_strval(literal))) {
      bad = "omni: the literal must be the 4-byte UTF-8 of U+1F600";
    } else if (!omni_deepequal(parsefield(spec, "escaped"), literal)) {
      bad = "omni: the escaped pair must deep-equal the literal";
    } else if (!omni_deepequal(parsefield(spec, "upper"), literal)) {
      bad = "omni: the upper-case escaped pair must deep-equal the literal";
    } else if (NULL == bmp || 0 != strcmp("A\xc3\xa9\xe2\x82\xac", omni_strval(bmp))) {
      bad = "omni: a BMP escape must still encode as itself";
    }
    report(pairlabel, NULL != bad, bad);
  }

  if (wanted(lonelabel)) {
    bad = NULL;
    for (index = 0; NULL == bad && index < sizeof(lone) / sizeof(lone[0]); index++) {
      err = NULL;
      if (NULL != omni_parse(POOL, lone[index], &err)) {
        bad = omni_jsonstr(POOL, omni_str(POOL, lone[index]));
      } else if (NULL == strstr(err, "lone surrogate")) {
        bad = err;
      }
    }
    report(lonelabel, NULL != bad, bad);
  }

  if (wanted(nullabel)) {
    err = NULL;
    bad = NULL;
    if (NULL != omni_parse(POOL, "\"a\\u0000b\"", &err)) {
      bad = "omni: expected a parse error";
    } else if (NULL == strstr(err, "\\u0000")) {
      bad = err;
    }
    report(nullabel, NULL != bad, bad);
  }
}

static const char *said(const char *a, const char *b, const char *c, const char *d) {
  static char text[512];
  snprintf(text, sizeof(text), "%s%s%s%s", a, b, c, d);
  return text;
}

/* A pattern matches the same text whatever the process's locale: a range
 * goes by UTF-16 unit, so a-z holds i in Turkish and no letter past ASCII,
 * and a character past ASCII is its units, not its bytes. */
static void patternlocale(void) {
  const char *label = "match: a pattern reads the same in any locale";
  static const struct {
    const char *pattern;
    const char *text;
    int found;
  } cases[] = {
      {"^[a-z]+$", "fib", 1},
      {"^[A-Z]+$", "INDEX", 1},
      {"^\\w+$", "index", 1},
      {"^[a-z ]+: -3$", "negative index: -3", 1},
      {"^[a-z]$", "B", 0},
      {"^\\w$", "\xC3\xA9", 0},
      {"^\\d$", "\xD9\xA3", 0},
      {"^\\d$", "\xC2\xB2", 0},
      {"^\\S$", "\xC2\xA0", 0},
      {"^.$", "\xC3\xA9", 1},
      {"^..$", "\xC3\xA9", 0},
      {"^[^a]$", "\xC3\xA9", 1},
  };
  const char *want = getenv("OMNI_DECIMAL_POINT");
  const char *bad = NULL;
  size_t index;

  if (!wanted(label)) {
    return;
  }

  for (index = 0; NULL == bad && index < sizeof(cases) / sizeof(cases[0]); index++) {
    if (cases[index].found != omni_regex_find(cases[index].pattern, cases[index].text)) {
      bad = said("omni: ", cases[index].pattern, cases[index].found ? " must match " : " must not match ",
                 cases[index].text);
    }
  }

  if (NULL == bad && NULL != want && 0 != strcmp(want, localeconv()->decimal_point)) {
    bad = "omni: the locale was not put back after a match";
  }

  report(label, NULL != bad, bad);
}

/* A number is read and written as JSON spells it, whatever decimal point the
 * process's locale has. tools/comma_locale.sh names the one it set in
 * OMNI_DECIMAL_POINT, so a locale that did not load is a failure here. */
static void numbertext(void) {
  const char *pointlabel = "locale: the decimal point is the one this run asks for";
  const char *writelabel = "numstr: a number's text is JavaScript's, in any locale";
  const char *readlabel = "parse: a number is read with '.', in any locale";
  static const struct {
    double val;
    const char *text;
  } cases[] = {
      {0.1, "0.1"},
      {1.5, "1.5"},
      {-2.25, "-2.25"},
      {0.1 + 0.2, "0.30000000000000004"},
      {123456.789, "123456.789"},
      {0.000001, "0.000001"},
      {1e-7, "1e-7"},
      {1.5e-10, "1.5e-10"},
      {1e21, "1e+21"},
      {123456789012345680000.0, "123456789012345680000"},
      {9007199254740993.0, "9007199254740992"},
      {5e-324, "5e-324"},
      {1.7976931348623157e308, "1.7976931348623157e+308"},
      {7.120236347223045e-307, "7.120236347223045e-307"},
      {5.0, "5"},
      {-0.0, "0"},
  };
  static const char *refused[] = {"[1-2]", "[1.2.3]", "[1e]", "[--1]"};
  const char *want = getenv("OMNI_DECIMAL_POINT");
  const char *bad = NULL;
  size_t index;

  if (NULL != want && wanted(pointlabel)) {
    const char *have = localeconv()->decimal_point;
    report(pointlabel, 0 != strcmp(want, have), said("omni: the locale's is ", have, "", ""));
  }

  if (wanted(writelabel)) {
    for (index = 0; NULL == bad && index < sizeof(cases) / sizeof(cases[0]); index++) {
      const char *got = omni_numstr(POOL, cases[index].val);
      if (0 != strcmp(cases[index].text, got)) {
        bad = said("omni: expected ", cases[index].text, " but got ", got);
      }
    }
    report(writelabel, NULL != bad, bad);
  }

  if (wanted(readlabel)) {
    bad = NULL;
    for (index = 0; NULL == bad && index < sizeof(cases) / sizeof(cases[0]); index++) {
      char *err = NULL;
      char json[64];
      omni_json *list;

      snprintf(json, sizeof(json), "[%s]", cases[index].text);
      list = omni_parse(POOL, json, &err);
      if (NULL == list) {
        bad = said(json, ": ", err, "");
      } else if (1 != list->listlen || !omni_isnum(list->list[0]) ||
                 omni_numval(list->list[0]) != cases[index].val) {
        bad = said("omni: ", json, " was read as ", omni_jsonstr(POOL, list));
      }
    }
    for (index = 0; NULL == bad && index < sizeof(refused) / sizeof(refused[0]); index++) {
      char *err = NULL;
      if (NULL != omni_parse(POOL, refused[index], &err)) {
        bad = said("omni: expected a parse error for ", refused[index], "", "");
      }
    }
    report(readlabel, NULL != bad, bad);
  }
}

/* JSON spells a number one way: an optional '-', a whole part with no
 * leading zero, an optional fraction, an optional exponent. strtod reads
 * more than that, so the texts it would take are named here. */
static void numbergrammar(void) {
  const char *label = "parse: a number is spelled as JSON spells it";
  const char *finitelabel = "numstr: a number that is not finite is null";
  static const char *refused[] = {
      "+1",  "01",  "-01", "1.",   ".5",    "-.5",   "+.5",      "1.e5",      "00",
      "-00", "0.",  "1e",  "1e+",  "-",     "+",     ".",        "--1",       "0x10",
      "1_0", "1-2", "1.2.3", "1e1.5", "1.5.", "Infinity", "-Infinity", "NaN", "\xd9\xa3",
  };
  static const struct {
    const char *text;
    const char *written;
  } read[] = {
      {"0", "0"},
      {"-0", "0"},
      {"10", "10"},
      {"1.5", "1.5"},
      {"-2.25", "-2.25"},
      {"0.5", "0.5"},
      {"1e5", "100000"},
      {"1E+5", "100000"},
      {"1e05", "100000"},
      {"-1.25e-3", "-0.00125"},
      {"0e0", "0"},
      {"0.0e-0", "0"},
      {"1.0", "1"},
      {"123456.789", "123456.789"},
      /* No shorter than the buffer a number was once copied into. */
      {"1.0000000000000000000000000000000000000000000000000000000000000000000000", "1"},
      {"0.0000000000000000000000000000000000000000000000000000000000000000000001", "1e-70"},
  };
  char json[128];
  char taken[512];
  size_t index;

  if (wanted(label)) {
    const char *bad = NULL;

    taken[0] = '\0';
    for (index = 0; index < sizeof(refused) / sizeof(refused[0]); index++) {
      char *err = NULL;
      snprintf(json, sizeof(json), "[%s]", refused[index]);
      if (NULL != omni_parse(POOL, json, &err)) {
        strcat(taken, " ");
        strcat(taken, refused[index]);
      }
    }
    if ('\0' != taken[0]) {
      bad = said("omni: read as a number:", taken, "", "");
    }

    for (index = 0; NULL == bad && index < sizeof(read) / sizeof(read[0]); index++) {
      char *err = NULL;
      char want[128];
      omni_json *list;

      snprintf(json, sizeof(json), "[%s]", read[index].text);
      snprintf(want, sizeof(want), "[%s]", read[index].written);
      list = omni_parse(POOL, json, &err);
      if (NULL == list) {
        bad = said(json, ": ", err, "");
      } else if (0 != strcmp(want, omni_jsonstr(POOL, list))) {
        bad = said("omni: ", json, " was read as ", omni_jsonstr(POOL, list));
      }
    }
    report(label, NULL != bad, bad);
  }

  if (wanted(finitelabel)) {
    static const char *huge[] = {"[1e999]", "[-1e999]", "[1e999,2]"};
    static const char *written[] = {"[null]", "[null]", "[null,2]"};
    const char *bad = NULL;

    for (index = 0; NULL == bad && index < sizeof(huge) / sizeof(huge[0]); index++) {
      char *err = NULL;
      omni_json *list = omni_parse(POOL, huge[index], &err);
      if (NULL == list) {
        bad = said(huge[index], ": ", err, "");
      } else if (0 != strcmp(written[index], omni_jsonstr(POOL, list))) {
        bad = said("omni: ", huge[index], " was written as ", omni_jsonstr(POOL, list));
      }
    }
    if (NULL == bad && 0 != strcmp("null", omni_numstr(POOL, HUGE_VAL - HUGE_VAL))) {
      bad = "omni: a number that is not a number was not written as null";
    }
    report(finitelabel, NULL != bad, bad);
  }
}

/* ---- capabilities (spec/ext.json) --------------------------------- */

/* The ctxargs subject: the context comes first, and must arrive
 * contextified with its client attached. */
static omni_result subject_fibshifted(omni_subject *self, omni_json **args, size_t nargs) {
  omni_result fault = {NULL, "fib: context not delivered"};
  double shift;
  const char *mark;

  (void)self;
  if (3 > nargs || !omni_ismap(args[0])) {
    return fault;
  }
  mark = omni_strval(omni_map_get(args[0], "mark"));
  if (NULL == mark || 0 != strcmp(mark, "CTX") || NULL == args[0]->client) {
    return fault;
  }
  shift = omni_numval(omni_map_get(args[0], "shift"));
  return fib_range(POOL, omni_num(POOL, omni_numval(args[1]) + shift),
                   omni_num(POOL, omni_numval(args[2]) + shift));
}

static omni_json *jsonof(const char *text) {
  char *err = NULL;
  return omni_parse(POOL, text, &err);
}

/* Run group "g" of an inline spec. Returns 0 on a pass, or 1 with *errout
 * set. */
static int extrun(omni_provider *provider, const char *spectext, omni_flags flags,
                  omni_subject *subject, char **errout) {
  omni_runner *runner = omni_make_runner(POOL, NULL, jsonof(spectext), provider, errout);
  omni_runpack *pack;

  if (NULL == runner) {
    return 1;
  }
  pack = omni_runner_run(runner, "fib", NULL, errout);
  return omni_runsetflags(pack, omni_set(pack, "g"), flags, subject, errout);
}

/* Run group "g" of an inline spec. A NULL `want` means the group must
 * pass; otherwise it must fail with each non-NULL substring present. */
static void extexpect(const char *label, const char *spectext, omni_flags flags,
                      omni_subject *subject, const char *want, const char *want2) {
  char *err = NULL;
  int failed;

  if (!wanted(label)) {
    return;
  }

  failed = extrun(fibprovider(0), spectext, flags, subject, &err);

  if (NULL == want) {
    report(label, failed, err);
    return;
  }
  if (!failed) {
    report(label, 1, "omni: expected a failure, got none");
    return;
  }
  if (NULL == err || NULL == strstr(err, want) || (NULL != want2 && NULL == strstr(err, want2))) {
    report(label, 1, err);
    return;
  }
  report(label, 0, NULL);
}

/* ---- the pattern subset ------------------------------------------- */

#define OUTSIDE "pattern outside the subset: "
#define LAZY "a lazy quantifier (the greedy one matches the same texts)"
#define NOCOUNT "a { that opens no count (write \\{)"

static char *pooled(const char *a, const char *b, const char *c, const char *d) {
  size_t size = strlen(a) + strlen(b) + strlen(c) + strlen(d) + 1;
  char *out = (char *)omni_pool_alloc(POOL, size);
  snprintf(out, size, "%s%s%s%s", a, b, c, d);
  return out;
}

static char *repeated(const char *part, size_t times, const char *tail) {
  size_t partlen = strlen(part);
  char *out = (char *)omni_pool_alloc(POOL, partlen * times + strlen(tail) + 1);
  size_t turn;

  for (turn = 0; turn < times; turn++) {
    memcpy(out + partlen * turn, part, partlen);
  }
  strcpy(out + partlen * times, tail);
  return out;
}

static int found(const char *want, const char *text) {
  return omni_matchval(POOL, omni_str(POOL, want), omni_str(POOL, text));
}

/* NULL when the gate answers as wanted: `want` is its sentence, or NULL for
 * a source inside the subset. Otherwise what it answered instead. */
static const char *gatesays(const char *source, const char *want) {
  const char *got = omni_checkpattern(POOL, source);

  if (NULL == want ? NULL == got : (NULL != got && 0 == strcmp(got, want))) {
    return NULL;
  }
  return pooled("omni: the gate said of ", source, ": ", NULL == got ? "nothing" : got);
}

static size_t patternentries(const omni_json *val) {
  size_t count = 0;
  size_t index;

  if (omni_ismap(val)) {
    const char *fn = omni_strval(omni_map_get(val, "fn"));
    count += NULL != fn && (0 == strcmp(fn, "matchval") || 0 == strcmp(fn, "checkpattern"));
    for (index = 0; index < val->maplen; index++) {
      count += patternentries(val->vals[index]);
    }
  } else if (omni_islist(val)) {
    for (index = 0; index < val->listlen; index++) {
      count += patternentries(val->list[index]);
    }
  }

  return count;
}

/* Every group of the section, as the spec names them, with no default subject. */
static void patternsection(omni_runner *runner, const char *path) {
  const char *label = "ext pattern";
  char *err = NULL;
  omni_runpack *pack;
  omni_json *groups;
  size_t entries;
  size_t index;

  if (!wanted(label)) {
    return;
  }

  pack = omni_runner_run(runner, "pattern", NULL, &err);
  groups = NULL == pack ? NULL : omni_spec(pack);
  if (!omni_ismap(groups)) {
    report(label, 1, NULL == err ? "omni: the pattern section is no map" : err);
    return;
  }

  PATTERNCALLS = 0;
  for (index = 0; index < groups->maplen; index++) {
    if (0 != omni_runsetflags(pack, groups->vals[index], omni_flags_default(), NULL, &err)) {
      report(label, 1, pooled("group ", groups->keys[index], ": ", NULL == err ? "" : err));
      return;
    }
  }

  entries = patternentries(omni_loadspec(POOL, path, &err));
  if (0 == entries || entries != PATTERNCALLS) {
    char counts[96];
    snprintf(counts, sizeof(counts), "omni: %lu pattern entries, %lu subject calls",
             (unsigned long)entries, (unsigned long)PATTERNCALLS);
    report(label, 1, pooled(counts, "", "", ""));
    return;
  }
  report(label, 0, NULL);
}

static void patternrefusal(void) {
  const char *nolabel = "pattern: matchval answers no for a pattern outside the subset";
  const char *formlabel = "pattern: equality and the form of a want come before the gate";
  const char *gatelabel = "pattern: checkpattern answers with nothing or one sentence";
  const char *bad = NULL;

  if (wanted(nolabel)) {
    bad = NULL;
    if (found("/a+?/", "aa")) {
      bad = "omni: /a+?/ was found in aa";
    } else if (found("/a{,3}/", "a{,3}")) {
      bad = "omni: /a{,3}/ was found in a{,3}";
    } else if (omni_regex_find("a+?", "aa") || omni_regex_find("a{,3}", "a{,3}")) {
      bad = "omni: omni_regex_find found a source outside the subset";
    }
    if (NULL == bad) {
      bad = gatesays("a+?", OUTSIDE LAZY " at 2: /a+?/");
    }
    if (NULL == bad) {
      bad = gatesays("a{,3}", OUTSIDE NOCOUNT " at 1: /a{,3}/");
    }
    report(nolabel, NULL != bad, bad);
  }

  if (wanted(formlabel)) {
    bad = NULL;
    if (!found("/a+?/", "/a+?/")) {
      bad = "omni: a want equal to the value must be found";
    } else if (!found("a+?", "xA+?x")) {
      bad = "omni: a want with no slashes is a text";
    } else if (!found("/a\n+?/", "x/A\n+?/x")) {
      bad = "omni: a want with a line feed between its slashes is a text";
    } else if (!found("/a\r+?/", "x/A\r+?/x")) {
      bad = "omni: a want with a carriage return between its slashes is a text";
    } else if (!found("/a\xE2\x80\xA8+?/", "x/A\xE2\x80\xA8+?/x")) {
      bad = "omni: a want with U+2028 between its slashes is a text";
    } else if (!found("/a\xE2\x80\xA9+?/", "x/A\xE2\x80\xA9+?/x")) {
      bad = "omni: a want with U+2029 between its slashes is a text";
    } else if (!found("//", "a//b")) {
      bad = "omni: two slashes are a text";
    }
    report(formlabel, NULL != bad, bad);
  }

  if (wanted(gatelabel)) {
    bad = gatesays("a+", NULL);
    if (NULL == bad) {
      bad = gatesays("", OUTSIDE "an empty pattern at 0: //");
    }
    if (NULL == bad && !omni_regex_find("a+", "caab")) {
      bad = "omni: a+ was not found in caab";
    }
    report(gatelabel, NULL != bad, bad);
  }
}

/* The runner fails such an entry with the sentence as its reason, and no
 * line of what was expected. */
static void patternentryfails(omni_subject *fibsubject) {
  const char *label =
      "an entry whose want is a pattern outside the subset fails with the gate's sentence";
  const char *spectext = "{\"OMNI\":{\"version\":1},\"fib\":{\"g\":{\"set\":["
                         "{\"in\":-3,\"err\":\"/index+?/\"},"
                         "{\"in\":5,\"out\":5,\"match\":{\"out\":\"/5{,2}/\"}},"
                         "{\"in\":6,\"out\":8}]}}}";
  const char *lazy = "omni: fib[0]: " OUTSIDE LAZY " at 6: /index+?/\n"
                     "  entry:    {\"err\":\"/index+?/\",\"in\":-3,\"out\":\"__NULL__\"}";
  const char *count = "omni: fib[1]: " OUTSIDE NOCOUNT " at 1: /5{,2}/\n"
                      "  entry:    {\"in\":5,\"match\":{\"out\":\"/5{,2}/\"},\"out\":5}";
  omni_flags flags = omni_flags_default();
  char *err = NULL;

  if (!wanted(label)) {
    return;
  }

  flags.all = 1;
  if (0 == extrun(fibprovider(0), spectext, flags, fibsubject, &err) || NULL == err) {
    report(label, 1, "omni: expected a failure, got none");
    return;
  }
  if (0 != strcmp(err, pooled("omni: fib: 2 of 3 entries failed\n", lazy, "\n", count))) {
    report(label, 1, err);
    return;
  }

  err = NULL;
  if (0 == extrun(fibprovider(0), spectext, omni_flags_default(), fibsubject, &err) ||
      NULL == err) {
    report(label, 1, "omni: expected a failure, got none");
    return;
  }
  report(label, 0 != strcmp(err, lazy), err);
}

/* Each text is its bytes, and each pattern says what units it is read as: an
 * ill-formed run is one U+FFFD, and the byte that ended it is read again. A
 * want that is a text is searched for by its bytes. */
static void patternbytes(void) {
  const char *label = "pattern: a text held as bytes is read as UTF-16 units";
  static const struct {
    const char *text;
    const char *want;
    int found;
  } rows[] = {
      {"\x41", "/^\\u0041$/", 1},
      {"\x7F", "/^\\u007f$/", 1},
      {"\xC2\x80", "/^\\u0080$/", 1},
      {"\xC3\xA9", "/^\\u00e9$/", 1},
      {"\xDF\xBF", "/^\\u07ff$/", 1},
      {"\xE0\xA0\x80", "/^\\u0800$/", 1},
      {"\xE4\xB8\xAD", "/^\\u4e2d$/", 1},
      {"\xED\x9F\xBF", "/^\\ud7ff$/", 1},
      {"\xEE\x80\x80", "/^\\ue000$/", 1},
      {"\xEF\xBF\xBD", "/^\\ufffd$/", 1},
      {"\xEF\xBF\xBF", "/^\\uffff$/", 1},
      {"\xF0\x90\x80\x80", "/^\xF0\x90\x80\x80$/", 1},
      {"\xF0\x9F\x98\x80", "/^\xF0\x9F\x98\x80$/", 1},
      {"\xF4\x8F\xBF\xBF", "/^\xF4\x8F\xBF\xBF$/", 1},
      {"\xEF\xBB\xBF\x41", "/^\\ufeff\\u0041$/", 1},
      {"\x80", "/^\\ufffd$/", 1},
      {"\xBF", "/^\\ufffd$/", 1},
      {"\xC3", "/^\\ufffd$/", 1},
      {"\xC3\x41", "/^\\ufffd\\u0041$/", 1},
      {"\xE2\x82", "/^\\ufffd$/", 1},
      {"\xE2\x82\x41", "/^\\ufffd\\u0041$/", 1},
      {"\xF0\x9F\x98", "/^\\ufffd$/", 1},
      {"\xF0\x9F\x41", "/^\\ufffd\\u0041$/", 1},
      {"\xC0\x80", "/^\\ufffd\\ufffd$/", 1},
      {"\xC1\xBF", "/^\\ufffd\\ufffd$/", 1},
      {"\xE0\x80\x80", "/^\\ufffd\\ufffd\\ufffd$/", 1},
      {"\xE0\x9F\xBF", "/^\\ufffd\\ufffd\\ufffd$/", 1},
      {"\xF0\x80\x80\x80", "/^\\ufffd\\ufffd\\ufffd\\ufffd$/", 1},
      {"\xF0\x8F\xBF\xBF", "/^\\ufffd\\ufffd\\ufffd\\ufffd$/", 1},
      {"\xED\xA0\x80", "/^\\ufffd\\ufffd\\ufffd$/", 1},
      {"\xED\xBF\xBF", "/^\\ufffd\\ufffd\\ufffd$/", 1},
      {"\xED\xA0\xBD\xED\xB8\x80", "/^\\ufffd\\ufffd\\ufffd\\ufffd\\ufffd\\ufffd$/", 1},
      {"\xF4\x90\x80\x80", "/^\\ufffd\\ufffd\\ufffd\\ufffd$/", 1},
      {"\xF5\x80\x80\x80", "/^\\ufffd\\ufffd\\ufffd\\ufffd$/", 1},
      {"\xF8\x88\x80\x80\x80", "/^\\ufffd\\ufffd\\ufffd\\ufffd\\ufffd$/", 1},
      {"\xFE", "/^\\ufffd$/", 1},
      {"\xFF", "/^\\ufffd$/", 1},
      {"\x41\xFF\x42", "/^\\u0041\\ufffd\\u0042$/", 1},
      {"\x61\xF1\x80\x80\xE1\x80\xC2\x62\x80\x63\x80\xBF\x64",
       "/^\\u0061\\ufffd\\ufffd\\ufffd\\u0062\\ufffd\\u0063\\ufffd\\ufffd\\u0064$/", 1},
      {"\xC3", "/^\\u00c3$/", 0},
      {"\xC3", "/^$/", 0},
      {"\xC3", "/^\\ufffd\\ufffd$/", 0},
      {"\xE2\x82", "/^\\ufffd\\ufffd$/", 0},
      {"\xF0\x9F\x98", "/^\\ufffd\\ufffd\\ufffd$/", 0},
      {"\xED\xA0\x80", "/^\\ufffd$/", 0},
      {"\xED\xA0\x80", "/^.$/", 0},
      {"\xF0\x9F\x98\x80", "/^.$/", 0},
      {"\xEF\xBB\xBF\x41", "/^A$/", 0},
      {"\x41\xFF\x42", "/^AB$/", 0},
      {"\x41\xFF\x42", "b", 1},
      {"\xC3", "a", 0},
      {"\xF0\x9F\x98", "x", 0},
      {"\xC3\x41", "a", 1},
      {"\x41\xFF\x42", "\xFF" "b", 1},
      {"\xE2\x82", "\xEF\xBF\xBD", 0},
      {"\xFF", "\xFE", 0},
  };
  const char *bad = NULL;
  size_t index;

  if (!wanted(label)) {
    return;
  }

  for (index = 0; NULL == bad && index < sizeof(rows) / sizeof(rows[0]); index++) {
    if (rows[index].found != found(rows[index].want, rows[index].text)) {
      bad = pooled("omni: ", rows[index].want,
                   rows[index].found ? " must match " : " must not match ",
                   omni_jsonstr(POOL, omni_str(POOL, rows[index].text)));
    }
  }

  report(label, NULL != bad, bad);
}

/* A matcher that recurses on the text, or tries each way in turn, does not
 * end here: the text is read once, whatever the pattern. */
static void patternlongtext(void) {
  const char *label = "pattern: a long text is read in one pass";
  static const struct {
    const char *want;
    int found;
  } rows[] = {
      {"/^a.*b$/", 1},     {"/(a|x)*b/", 1}, {"/^[^b]*b$/", 1},     {"/^(ax*)+b$/", 1},
      {"/^a(x|y)*b$/", 1}, {"/\\d/", 0},     {"/^a[\\s\\S]*b$/", 1}, {"/^a.*c$/", 0},
  };
  const double bound = 30.0;
  const char *bad = NULL;
  omni_json *text;
  clock_t started;
  double took;
  size_t index;

  if (!wanted(label)) {
    return;
  }

  text = omni_str(POOL, pooled("a", repeated("x", 1000000, "b"), "", ""));
  started = clock();
  for (index = 0; NULL == bad && index < sizeof(rows) / sizeof(rows[0]); index++) {
    if (rows[index].found != omni_matchval(POOL, omni_str(POOL, rows[index].want), text)) {
      bad = pooled("omni: ", rows[index].want,
                   rows[index].found ? " must match" : " must not match", " the long text");
    }
  }
  took = (double)(clock() - started) / CLOCKS_PER_SEC;

  if (NULL == bad && bound < took) {
    bad = "omni: the long text took longer than its bound";
  }
  report(label, NULL != bad, bad);
}

static void patternedges(void) {
  const char *label = "pattern: a count and a nesting are held at their bounds whatever the digits";
  static const char *const taken[] = {
      "a{0999}",      "a{1000}",      "a{0,1000}",  "a{1000,}",   "((a{10}){10}){10}",
      "(a{0}){1000}", "(a{1000}){0}", "(a?){1000}", "(a{1000})*", "\\xff",
      "\\uffff",      "\\u0000",      "[\\x00-\\uffff]", "\\ud7ff\\ue000",
  };
  static const struct {
    const char *source;
    const char *what;
  } refused[] = {
      {"a{1001}", "a count past 1000 at 1"},
      {"a{01000}", "a count past 1000 at 1"},
      {"a{1000,1001}", "a count past 1000 at 1"},
      {"a{4294967297}", "a count past 1000 at 1"},
      {"a{18446744073709551617}", "a count past 1000 at 1"},
      {"a{99999999999999999999}", "a count past 1000 at 1"},
      {"a{2,1}", "a count out of order at 1"},
      {"((a{10}){10}){11}", "counts that multiply past 1000 at 0"},
      {"(a{2}){501}", "counts that multiply past 1000 at 0"},
  };
  const char *bad = NULL;
  char *deep;
  char *many;
  char *text;
  size_t index;

  if (!wanted(label)) {
    return;
  }

  deep = pooled(repeated("(", 51, "a"), repeated(")", 51, ""), "", "");
  many = repeated("a", 70000, "+?");
  text = pooled("a", repeated("x", 1000, "b"), "", "");

  for (index = 0; NULL == bad && index < sizeof(taken) / sizeof(taken[0]); index++) {
    bad = gatesays(taken[index], NULL);
  }
  for (index = 0; NULL == bad && index < sizeof(refused) / sizeof(refused[0]); index++) {
    const char *source = refused[index].source;
    bad = gatesays(source, pooled(OUTSIDE, refused[index].what, ": /", pooled(source, "/", "", "")));
  }

  if (NULL == bad) {
    bad = gatesays(pooled(repeated("(", 50, "a"), repeated(")", 50, ""), "", ""), NULL);
  }
  if (NULL == bad) {
    bad = gatesays(pooled(repeated("(?:", 50, "a"), repeated(")", 50, ""), "", ""), NULL);
  }
  if (NULL == bad) {
    bad = gatesays(deep, pooled(OUTSIDE "groups nested past 50 at 50: /", deep, "/", ""));
  }
  if (NULL == bad) {
    bad = gatesays(repeated("a", 70000, "b"), NULL);
  }
  if (NULL == bad) {
    bad = gatesays(many, pooled(OUTSIDE LAZY " at 70001: /", many, "/", ""));
  }

  if (NULL == bad && !found("/^a[^b]{1000}b$/", text)) {
    bad = "omni: /^a[^b]{1000}b$/ must match a, a thousand x, b";
  }
  if (NULL == bad && found("/^a[^b]{999}b$/", text)) {
    bad = "omni: /^a[^b]{999}b$/ must not match a, a thousand x, b";
  }
  if (NULL == bad && !found("/^(?:ax*)+b$/", text)) {
    bad = "omni: /^(?:ax*)+b$/ must match a, a thousand x, b";
  }

  report(label, NULL != bad, bad);
}

/* A map built here, since the corpus reaches the reader with its keys
 * already in order. */
static void keyorder(void) {
  const char *label = "jsonstr: the keys of a map are written in the order of their code units";
  static const char *const keys[] = {
      "b", "a", "\xEF\xBF\xAE", "\xF0\x9F\x98\x80", "10", "9", "\xC3\xA9", "e\xCC\x81", "Z",
  };
  const char *want = "{\"10\":1,\"9\":1,\"Z\":1,\"a\":1,\"b\":1,\"e\xCC\x81\":1,\"\xC3\xA9\":1,"
                     "\"\xF0\x9F\x98\x80\":1,\"\xEF\xBF\xAE\":1}";
  omni_json *map = omni_map(POOL);
  char *got;
  size_t index;

  if (!wanted(label)) {
    return;
  }

  for (index = 0; index < sizeof(keys) / sizeof(keys[0]); index++) {
    omni_map_set(map, keys[index], omni_num(POOL, 1));
  }
  got = omni_jsonstr(POOL, map);
  report(label, 0 != strcmp(got, want), got);
}

static omni_subject *fibxsubject(omni_provider *self, const char *name) {
  (void)self;
  return 0 == strcmp(name, "fibx") ? makesubject(subject_fib, NULL) : NULL;
}

/* Run each spec with no explicit subject, through a provider that knows
 * only fibx, so group "fib" has no default subject. */
static void fnnodefault(void) {
  const char *label = "fn needs no default subject, but an entry without fn does";
  const char *want = "omni: no test subject for: fib";
  const char *const refused[] = {
      "{\"OMNI\":{\"version\":1,\"requires\":[\"fn\"]},\"fib\":{\"g\":{\"set\":["
      "{\"fn\":\"fibx\",\"in\":6,\"out\":8},{\"in\":6,\"out\":8}]}}}",
      "{\"OMNI\":{\"version\":1},\"fib\":{\"g\":{\"set\":[{\"in\":6,\"out\":8}]}}}",
  };
  omni_provider *provider = fibprovider(0);
  char *err = NULL;
  size_t at;

  if (!wanted(label)) {
    return;
  }
  provider->subject = fibxsubject;

  if (0 != extrun(provider,
                  "{\"OMNI\":{\"version\":1,\"requires\":[\"fn\"]},\"fib\":{\"g\":{\"set\":["
                  "{\"fn\":\"fibx\",\"in\":6,\"out\":8}]}}}",
                  omni_flags_default(), NULL, &err)) {
    report(label, 1, err);
    return;
  }
  for (at = 0; at < sizeof(refused) / sizeof(refused[0]); at++) {
    if (0 == extrun(provider, refused[at], omni_flags_default(), NULL, &err)) {
      report(label, 1, "omni: expected a failure, got none");
      return;
    }
    if (NULL == err || 0 != strcmp(err, want)) {
      report(label, 1, err);
      return;
    }
  }
  report(label, 0, NULL);
}

static void ownwaitid(omni_subject *fibsubject) {
  const char *label = "a wait is found by an id the entry owns, never an inherited one";
  const char *spectext = "{\"OMNI\":{\"version\":1},\"fib\":{\"g\":{\"set\":["
                         "{\"id\":\"constructor\",\"in\":6,\"out\":8},"
                         "{\"id\":\"toString\",\"in\":7,\"out\":13}]}}}";
  omni_flags flags = omni_flags_default();
  char *err = NULL;

  if (!wanted(label)) {
    return;
  }
  if (0 != extrun(fibprovider(0), spectext, flags, fibsubject, &err)) {
    report(label, 1, err);
    return;
  }
  flags.wait = jsonof("{}");
  report(label, extrun(fibprovider(0), spectext, flags, fibsubject, &err), err);
}

static void extsuite(void) {
  char *err = NULL;
  char *path = specfile("ext.json");
  omni_runner *runner;
  omni_runpack *pack;
  omni_flags flags;
  omni_subject *fibsubject = makesubject(subject_fib, NULL);
  omni_subject *shifted = makesubject(subject_fibshifted, NULL);
  int caps = 0;
  size_t at;

  for (at = 0; NULL != OMNI_CAPABILITIES[at]; at++) {
    caps += 0 == strcmp(OMNI_CAPABILITIES[at], "ctxargs") || 0 == strcmp(OMNI_CAPABILITIES[at], "fn") ||
            0 == strcmp(OMNI_CAPABILITIES[at], "wait");
  }
  if (wanted("ext capabilities")) {
    report("ext capabilities", 3 != caps, "omni: ctxargs, fn and wait are not all listed");
  }

  runner = NULL == path ? NULL : omni_make_runner(POOL, path, NULL, fibprovider(0), &err);
  if (NULL == runner) {
    report("ext", 1, NULL == err ? "omni: spec not found: ext.json" : err);
    return;
  }
  pack = omni_runner_run(runner, "fib", NULL, &err);
  rungroup(pack, "ctxargs", shifted, omni_flags_default());
  rungroup(pack, "fn", fibsubject, omni_flags_default());
  rungroup(pack, "wait", fibsubject, omni_flags_default());
  patternsection(runner, path);

  extexpect("a waiting entry that passes fails the set",
            "{\"OMNI\":{\"version\":1,\"requires\":[\"wait\"]},\"fib\":{\"g\":{\"set\":["
            "{\"in\":5,\"out\":5,\"wait\":{\"cause\":\"gone#1\"}}]}}}",
            omni_flags_default(), fibsubject, "[0]: stale wait: gone#1", NULL);

  flags = omni_flags_default();
  flags.wait = jsonof("{\"a\":{\"cause\":\"flag#1\"}}");
  extexpect("the wait flag holds an entry by id",
            "{\"OMNI\":{\"version\":1},\"fib\":{\"g\":{\"set\":["
            "{\"id\":\"a\",\"in\":6,\"out\":9},{\"in\":7,\"out\":13}]}}}",
            flags, fibsubject, NULL, NULL);
  extexpect("the wait flag fails when its entry passes",
            "{\"OMNI\":{\"version\":1},\"fib\":{\"g\":{\"set\":[{\"id\":\"a\",\"in\":6,\"out\":8}]}}}",
            flags, fibsubject, "stale wait: flag#1", NULL);

  flags.wait = jsonof("{\"zz\":{\"cause\":\"c\"}}");
  extexpect("the wait flag must name an entry",
            "{\"OMNI\":{\"version\":1},\"fib\":{\"g\":{\"set\":[{\"id\":\"a\",\"in\":6,\"out\":8}]}}}",
            flags, fibsubject, "wait names no entry: zz", NULL);

  extexpect("a wait needs a cause",
            "{\"OMNI\":{\"version\":1,\"requires\":[\"wait\"]},\"fib\":{\"g\":{\"set\":["
            "{\"in\":6,\"out\":9,\"wait\":{}}]}}}",
            omni_flags_default(), fibsubject, "entry wait has no cause", NULL);
  extexpect("wait is an unknown field unless required",
            "{\"OMNI\":{\"version\":1},\"fib\":{\"g\":{\"set\":["
            "{\"in\":6,\"out\":9,\"wait\":{\"cause\":\"c\"}}]}}}",
            omni_flags_default(), fibsubject, "unknown entry field: wait", NULL);
  extexpect("fn is an unknown field unless required",
            "{\"OMNI\":{\"version\":1},\"fib\":{\"g\":{\"set\":[{\"fn\":\"fib\",\"in\":6,\"out\":8}]}}}",
            omni_flags_default(), fibsubject, "unknown entry field: fn", NULL);
  extexpect("an unknown fn is a spec error",
            "{\"OMNI\":{\"version\":1,\"requires\":[\"fn\"]},\"fib\":{\"g\":{\"set\":["
            "{\"fn\":\"nope\",\"in\":6,\"out\":8}]}}}",
            omni_flags_default(), fibsubject, "unknown fn: nope", NULL);
  extexpect("ctx with args needs ctxargs",
            "{\"OMNI\":{\"version\":1},\"fib\":{\"g\":{\"set\":["
            "{\"ctx\":{\"shift\":0},\"args\":[0,1],\"out\":[0,1]}]}}}",
            omni_flags_default(), shifted, "more than one of in, args, ctx", NULL);
  extexpect("ctxargs never takes in",
            "{\"OMNI\":{\"version\":1,\"requires\":[\"ctxargs\"]},\"fib\":{\"g\":{\"set\":["
            "{\"in\":1,\"ctx\":{\"shift\":0},\"out\":[0]}]}}}",
            omni_flags_default(), shifted, "entry has in beside args or ctx", NULL);
  extexpect("a legacy spec ignores fn and wait",
            "{\"fib\":{\"g\":{\"set\":[{\"in\":6,\"out\":8,\"fn\":\"nope\",\"wait\":{\"cause\":\"c\"}}]}}}",
            omni_flags_default(), fibsubject, NULL, NULL);

  fnnodefault();
  ownwaitid(fibsubject);

  flags = omni_flags_default();
  flags.all = 1;
  extexpect("all reports every failure at once",
            "{\"OMNI\":{\"version\":1},\"fib\":{\"g\":{\"set\":["
            "{\"in\":5,\"out\":6},{\"in\":6,\"out\":8},{\"in\":7,\"out\":14}]}}}",
            flags, fibsubject, "omni: fib: 2 of 3 entries failed\nomni: fib[0]: result mismatch",
            "fib[2]: result mismatch");

  patternentryfails(fibsubject);
  patternrefusal();
  patternbytes();
  patternlongtext();
  patternedges();
  keyorder();
}

/* ---- live-object safety ------------------------------------------- */

/* A parent that reaches a child, and a child that reaches the parent
 * again. A JSON spec cannot carry a cycle, so it is pinned here. */
static omni_json *cyclic(omni_json *ctx) {
  omni_json *client = omni_map(POOL);
  omni_map_set(client, "name", omni_str(POOL, "client"));
  omni_map_set(client, "rootctx", ctx);
  omni_map_set(ctx, "client", client);
  omni_map_set(ctx, "opname", omni_str(POOL, "load"));
  return ctx;
}

static omni_json *provider_cyclic(omni_provider *self, omni_json *val) {
  (void)self;
  return cyclic(val);
}

static omni_result subject_one(omni_subject *self, omni_json **args, size_t nargs) {
  omni_result result;
  (void)self;
  (void)args;
  (void)nargs;
  result.val = omni_num(POOL, 1);
  result.err = NULL;
  return result;
}

static int liverun(const char *opname, char **errout) {
  omni_provider *provider = (omni_provider *)omni_pool_alloc(POOL, sizeof(omni_provider));
  char spec[256];

  provider->subject = NULL;
  provider->client = NULL;
  provider->contextify = provider_cyclic;
  provider->data = NULL;
  provider->errify = NULL;

  snprintf(spec, sizeof(spec),
           "{\"OMNI\":{\"version\":1},\"fib\":{\"g\":{\"set\":[{\"ctx\":{},\"out\":1,"
           "\"match\":{\"ctx\":{\"opname\":\"%s\"}}}]}}}",
           opname);
  return extrun(provider, spec, omni_flags_default(), makesubject(subject_one, NULL), errout);
}

static void livesuite(void) {
  char *err = NULL;

  if (wanted("live match reads a cyclic base")) {
    report("live match reads a cyclic base", 0 != liverun("load", &err), err);
  }

  if (wanted("live match still fails a mismatch on a cyclic base")) {
    err = NULL;
    report("live match still fails a mismatch on a cyclic base", 0 == liverun("save", &err),
           "omni: a mismatch passed");
  }

  if (wanted("live jsonstr renders a cycle")) {
    char *out = omni_jsonstr(POOL, cyclic(omni_map(POOL)));
    report("live jsonstr renders a cycle",
           NULL == strstr(out, "[Circular]") || NULL == strstr(out, "\"opname\":\"load\""), out);
  }

  if (wanted("live jsonstr renders a shared value in full")) {
    omni_json *shared = omni_map(POOL);
    omni_json *pair = omni_map(POOL);
    omni_json *list = omni_list(POOL);
    char *pairstr;
    char *liststr;

    omni_map_set(shared, "a", omni_num(POOL, 1));
    omni_map_set(pair, "x", shared);
    omni_map_set(pair, "y", shared);
    omni_list_push(list, shared);
    omni_list_push(list, shared);
    pairstr = omni_jsonstr(POOL, pair);
    liststr = omni_jsonstr(POOL, list);
    report("live jsonstr renders a shared value in full",
           0 != strcmp(pairstr, "{\"x\":{\"a\":1},\"y\":{\"a\":1}}") ||
               0 != strcmp(liststr, "[{\"a\":1},{\"a\":1}]"),
           pairstr);
  }
}

int main(int argc, char **argv) {
  char *path;
  char *err = NULL;
  omni_runner *runner;
  omni_runpack *pack;

  /* tools/comma_locale.sh runs the suite a second time, in the locale it sets. */
  if (NULL != getenv("OMNI_DECIMAL_POINT")) {
    setlocale(LC_ALL, "");
  }

  POOL = omni_pool_new();

  if (1 < argc) {
    ONLY = argv[1];
  }

  path = specfile("fib.json");
  if (NULL == path) {
    printf("omni: spec not found: fib.json\n");
    omni_pool_free(POOL);
    return 1;
  }

  runner = omni_make_runner(POOL, path, NULL, fibprovider(0), &err);
  if (NULL == runner) {
    printf("%s\n", err);
    omni_pool_free(POOL);
    return 1;
  }

  pack = omni_runner_run(runner, "fib", NULL, &err);

  rungroup(pack, "basic", makesubject(subject_fib, NULL), omni_flags_default());
  rungroup(pack, "seq", makesubject(subject_fibseq, NULL), omni_flags_default());
  rungroup(pack, "range", makesubject(subject_fibrange, NULL), omni_flags_default());
  rungroup(pack, "info", makesubject(subject_fibinfo, NULL), omni_flags_default());
  rungroup(pack, "nulls", makesubject(subject_fibinfo, NULL), omni_flags_nonull());
  rungroup(pack, "error", makesubject(subject_fib, NULL), omni_flags_default());

  {
    omni_runner *codedrunner =
        omni_make_runner(POOL, path, NULL, fibcodedprovider(), &err);
    omni_runpack *codedpack = NULL;
    if (NULL != codedrunner) {
      codedpack = omni_runner_run(codedrunner, "fib", NULL, &err);
    }
    if (NULL == codedpack) {
      report("errcode", 1, err);
    } else {
      rungroup(codedpack, "errcode", makesubject(subject_fib, NULL),
               omni_flags_default());
    }
  }
  rungroup(pack, "match", makesubject(subject_fib, NULL), omni_flags_default());
  rungroup(pack, "matchinfo", makesubject(subject_fibinfo, NULL), omni_flags_default());
  rungroup(pack, "client", makesubject(subject_fib, NULL), omni_flags_default());
  rungroup(pack, "context", makesubject(subject_fibctx, NULL), omni_flags_default());

  expectfail("detects wrong result", "wrongout", makesubject(subject_fib, NULL));
  expectfail("detects missing error", "wrongerr", makesubject(subject_fib, NULL));
  expectfail("detects failed match", "wrongmatch", makesubject(subject_fib, NULL));
  expectfail("detects absent key", "missing", makesubject(subject_fibinfo, NULL));
  expectfail("a concrete match leaf does not match a missing key", "matchabsent",
             makesubject(subject_fibinfo, NULL));
  expectfail("__UNDEF__ does not match its own literal", "wrongundef",
             makesubject(subject_undefliteral, NULL));
  expectfail("__UNDEF__ does not match a present null", "undefonnull",
             makesubject(subject_fibinfo, NULL));
  expectfail("__NULL__ does not match an absent key", "nullonabsent",
             makesubject(subject_fibinfo, NULL));
  expectfail("an empty-string match leaf is not a wildcard", "emptystr",
             makesubject(subject_fibinfo, NULL));

  versionnegatives();
  nullomninegative();
  strictnegatives();
  emptysetnegative();
  legacylenient();
  checkmessage();
  nanequality();
  unicodeescapes();
  numbertext();
  patternlocale();
  numbergrammar();
  extsuite();
  livesuite();

  printf("\n%d passed, %d failed\n", PASSCOUNT, FAILCOUNT);

  omni_pool_free(POOL);

  return 0 == FAILCOUNT ? 0 : 1;
}
