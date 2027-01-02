// Omni: the shared multi-language test runner (C++ port).
//
// A test spec is plain JSON. The same spec file drives the same tests in
// every language that ships an omni port.
//
// Port of the canonical TypeScript implementation
// (typescript/src/Runner.ts). Behaviour must match, case for case.
//
// Header-only, C++17, standard library only.

#ifndef VOXGIG_OMNI_HPP
#define VOXGIG_OMNI_HPP

#include <algorithm>
#include <cmath>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

#include "json.hpp"
#include "pattern.hpp"
#include "util.hpp"

namespace omni {

// The function under test. Arguments arrive as JSON values; failure is
// reported by throwing.
using Subject = std::function<Json(const std::vector<Json>&)>;

// A subject that may MUTATE its arguments, which `match.args` can then assert
// on. `minor/setpath` is the case in point: eight of its nine entries assert
// that the store was rewritten in place, and `merge/integrity` all six.
//
// Separate from `Subject` rather than replacing it, because a signature change
// would break every consumer for a capability most subjects do not need. A
// subject that only reads its arguments keeps using `Subject`.
//
// Dynamic-language ports have no equivalent: their shims write the mutation
// back into omni's own object after the call, because the value is shared. A
// C++ consumer holds a converted COPY and cannot - `Json` is a value type.
using SubjectArgs = std::function<Json(std::vector<Json>&)>;

// A test failure (or a malformed spec). Distinct from an exception thrown
// by the subject under test, which is a candidate for an `err` expectation.
class OmniError : public std::runtime_error {
 public:
  explicit OmniError(const std::string& message) : std::runtime_error(message) {}
};

// Run-time options for a set of test entries.
struct Flags {
  bool null = true;            // Convert JSON nulls to NULLMARK.
  std::string name;            // Label used in failure messages.
  bool all = false;            // Run every entry, then fail once listing each failure.
  Json wait = Json::absent();  // Entry id to {cause}, holding those entries.

  static Flags nonull() {
    Flags flags;
    flags.null = false;
    return flags;
  }
};

// The host of the system under test. Every hook is optional.
struct Provider {
  // Resolve a test subject by name.
  std::function<Subject(const std::string&)> subject;
  // Build a sub-provider from a DEF.client entry's options.
  std::function<std::shared_ptr<Provider>(const Json&)> client;
  // Wrap a map argument as a call context.
  std::function<Json(const Json&)> contextify;
  // Resolve references in client options against the store.
  std::function<Json(const Json&, const Json&)> inject;
  // Build the `match.err` base from the failure, REPLACING `errify`.
  //
  // C++ reports a subject failure as its message and nothing else, so a
  // library whose errors carry a code has no other way to put one in the
  // base. The hook receives that message and returns the base, letting a
  // spec assert `match: {err: {code: "x"}}` instead of pattern-matching
  // prose. Empty for the default.
  std::function<Json(const std::string&)> errify;
};

// The newest spec format version this runner understands. A spec with no
// OMNI block is version 0: the original, lenient format, frozen forever.
// Version 1 turns on strict entry validation (see checkentry).
inline const int SPECVERSION = 1;

// Capability strings this runner supports beyond the version baseline. A
// spec's OMNI.requires list is checked against this: an unknown capability
// refuses the spec loudly at load time, instead of a lagging port silently
// mis-running it. A spec turns each on only by requiring it.
inline const std::vector<std::string> CAPABILITIES = {"ctxargs", "fn", "wait"};

// The complete set of fields an entry may carry. Under version 1 anything
// else is an error: an unrecognised key is almost always a typo'd
// assertion, and a typo'd assertion is a test that silently stopped
// testing.
inline const std::vector<std::string> ENTRYFIELDS = {
    "in", "args", "ctx", "out", "err", "match", "client", "id", "doc"};

// Entry fields a capability adds, permitted only in a spec that requires it.
inline const std::map<std::string, std::string> CAPFIELDS = {{"fn", "fn"}, {"wait", "wait"}};

// Read the spec's format version from its optional top-level OMNI block,
// and refuse a spec this runner cannot faithfully run: a version newer
// than SPECVERSION, or a required capability not in CAPABILITIES.
inline int resolveversion(const Json& alltests) {
  Json meta = alltests.ismap() ? alltests.get("OMNI") : Json::absent();

  if (meta.isabsent()) {
    return 0;
  }

  Json version = meta.get("version");
  if (!meta.ismap() || !version.isnum() || version.numval != std::floor(version.numval)) {
    throw OmniError("omni: malformed OMNI version block");
  }

  if (version.numval < 0 || SPECVERSION < version.numval) {
    throw OmniError("omni: unsupported spec version: " + numstr(version.numval));
  }

  Json reqlist = meta.get("requires");
  if (!reqlist.isabsent()) {
    if (!reqlist.islist()) {
      throw OmniError("omni: malformed OMNI requires list");
    }
    for (const auto& cap : reqlist.listval) {
      bool known = cap.isstr() &&
                  CAPABILITIES.end() != std::find(CAPABILITIES.begin(), CAPABILITIES.end(), cap.strval);
      if (!known) {
        throw OmniError("omni: spec requires unsupported capability: " + stringify(cap));
      }
    }
  }

  return static_cast<int>(version.numval);
}

// The capabilities a spec requires, which resolveversion has already
// checked against CAPABILITIES.
inline std::vector<std::string> resolverequires(const Json& alltests) {
  Json reqlist = alltests.ismap() ? alltests.get("OMNI").get("requires") : Json::absent();
  std::vector<std::string> required;
  if (reqlist.islist()) {
    for (const auto& cap : reqlist.listval) {
      if (cap.isstr()) {
        required.push_back(cap.strval);
      }
    }
  }
  return required;
}

// ---- internals -------------------------------------------------------

// Nulls (and absent values) become NULLMARK. Always a fresh copy.
inline Json fixjson(const Json& val, bool donull) {
  if (val.isnone()) {
    // Canonical returns the value UNCHANGED when donull is false
    // (typescript/src/Runner.ts): absent stays absent and null stays null.
    // Answering null for both collapsed two states the corpus distinguishes,
    // so a subject that correctly returned nothing was compared against null
    // and marked wrong. Same defect the other ports carried (voxgig/omni#17,
    // #23); this one was missed because no consumer had exercised it.
    return donull ? Json::str(NULLMARK) : val;
  }

  if (val.islist()) {
    Json out = Json::list();
    for (const auto& entry : val.listval) {
      out.push(fixjson(entry, donull));
    }
    return out;
  }

  if (val.ismap()) {
    Json out = Json::map();
    for (const auto& entry : val.mapval) {
      out.set(entry.first, fixjson(entry.second, donull));
    }
    return out;
  }

  return val;
}

// The JSON form of an error: always at least {name,message}.
inline Json errify(const std::string& message) {
  Json out = Json::map();
  out.set("name", Json::str("Error"));
  out.set("message", Json::str(message));
  return out;
}

// The spec-defined part of an entry (drop runner bookkeeping).
inline Json entrysummary(const Json& entry) {
  if (!entry.ismap()) {
    return entry;
  }

  Json out = Json::map();
  for (const auto& field : entry.mapval) {
    if ("res" != field.first && "thrown" != field.first && "ctx" != field.first) {
      out.set(field.first, field.second);
    }
  }
  return out;
}

// The label of one entry, for failure messages.
inline std::string entryref(const Flags& flags, size_t index, const Json& entry) {
  std::string label = flags.name.empty() ? "set" : flags.name;
  Json id = entry.get("id");
  std::string idpart = id.isabsent() ? "" : " (" + stringify(id) + ")";
  return label + "[" + std::to_string(index) + "]" + idpart;
}

inline OmniError fail(const Flags& flags, size_t index, const Json& entry,
                      const std::string& reason, const std::string* expected = nullptr,
                      const std::string* actual = nullptr) {
  std::string message = "omni: " + entryref(flags, index, entry) + ": " + reason;

  if (nullptr != expected) {
    message += "\n  expected: " + *expected;
  }
  if (nullptr != actual) {
    message += "\n  actual:   " + *actual;
  }
  message += "\n  entry:    " + stringify(entrysummary(entry));

  return OmniError(message);
}

inline bool iswait(const Json& wait) {
  Json cause = wait.get("cause");
  return wait.ismap() && cause.isstr() && !cause.strval.empty();
}

// Strict entry validation, applied when the spec declares version 1 or
// later. The lenient format converts each of these mistakes into a silent
// pass or a dead field; here they fail with the entry named.
inline void checkentry(const Flags& flags, size_t index, const Json& entry,
                       const std::vector<std::string>& required = {}) {
  auto requiring = [&required](const std::string& cap) {
    return required.end() != std::find(required.begin(), required.end(), cap);
  };

  if (!entry.ismap()) {
    throw fail(flags, index, entry, "entry is not a map");
  }

  for (const auto& field : entry.mapval) {
    auto capfield = CAPFIELDS.find(field.first);
    bool capped = CAPFIELDS.end() != capfield && requiring(capfield->second);
    if (ENTRYFIELDS.end() == std::find(ENTRYFIELDS.begin(), ENTRYFIELDS.end(), field.first) &&
        !capped) {
      throw fail(flags, index, entry, "unknown entry field: " + field.first);
    }
  }

  if (requiring("ctxargs")) {
    if (entry.has("in") && (entry.has("args") || entry.has("ctx"))) {
      throw fail(flags, index, entry, "entry has in beside args or ctx");
    }
  } else {
    int argsources = 0;
    for (const char* key : {"in", "args", "ctx"}) {
      if (entry.has(key)) {
        argsources++;
      }
    }
    if (1 < argsources) {
      throw fail(flags, index, entry, "entry has more than one of in, args, ctx");
    }
  }

  Json fn = entry.get("fn");
  if (!fn.isabsent() && (!fn.isstr() || fn.strval.empty())) {
    throw fail(flags, index, entry, "entry fn is not a name");
  }

  if (entry.has("wait") && !iswait(entry.get("wait"))) {
    throw fail(flags, index, entry, "entry wait has no cause");
  }

  if (!entry.get("err").isnone() && entry.has("out")) {
    throw fail(flags, index, entry, "entry has both err and out");
  }

  // Presence, not definedness: a present `id: null` is malformed, not a
  // sentinel to skip. Test against genuine absence, never `isnone()`.
  Json id = entry.get("id");
  if (!id.isabsent() && !id.isstr()) {
    throw fail(flags, index, entry, "entry id is not a string");
  }
}

// Validate a version-1 group up front, against the AUTHORED entries -
// null-normalisation would otherwise rewrite an authored null (e.g.
// id: null) into a sentinel string and hide it from validation. A
// malformed spec is a spec error, not a test result, so it fails before
// any subject runs. Absorbs the empty-set check too.
inline void checkset(const Flags& flags, const Json& testspec, const Json& normalset,
                     const std::vector<std::string>& required = {}) {
  Json rawset = testspec.ismap() ? testspec.get("set") : Json::absent();
  Json origset = rawset.islist() ? rawset : normalset;

  Json emptyflag = testspec.ismap() ? testspec.get("empty") : Json::absent();
  bool marked = emptyflag.isbool() && emptyflag.boolval;

  if (origset.listval.empty() && !marked) {
    throw OmniError("omni: empty test set: " + flags.name);
  }

  for (size_t index = 0; index < origset.listval.size(); index++) {
    checkentry(flags, index, origset.listval[index], required);
  }
}

// An entry with no `out` expects a null (or absent) result.
inline void resolveentry(Json& entry, const Flags& flags) {
  if (flags.null && entry.get("out").isnone()) {
    entry.set("out", Json::str(NULLMARK));
  }
}

inline Subject resolvesubject(const std::string& name, const std::shared_ptr<Provider>& provider) {
  if (!provider || !provider->subject) {
    return nullptr;
  }
  return provider->subject(name);
}

// The runner-side waits: entry id to its declaration. Each must name an
// entry of the set, so a declaration cannot outlive the entry it held.
inline Json resolvewaits(const Flags& flags, const Json& origset) {
  const Json& waits = flags.wait;
  if (waits.isnone()) {
    return Json::map();
  }
  if (!waits.ismap()) {
    throw OmniError("omni: " + flags.name + ": wait flag is not a map");
  }

  for (const auto& wait : waits.mapval) {
    const std::string& id = wait.first;
    bool named = std::any_of(origset.listval.begin(), origset.listval.end(),
                             [&id](const Json& entry) {
                               Json entryid = entry.get("id");
                               return entryid.isstr() && id == entryid.strval;
                             });
    if (!named) {
      throw OmniError("omni: " + flags.name + ": wait names no entry: " + id);
    }
    if (!iswait(wait.second)) {
      throw OmniError("omni: " + flags.name + ": wait for " + id + " has no cause");
    }
  }

  return waits;
}

// Is the want a pattern: a slash at both ends, and between them at least one
// unit and no line end? Each of those is the same bytes wherever it stands in
// a text, so the bytes answer for the units.
inline bool ispattern(const std::string& want) {
  if (3 > want.size() || '/' != want.front() || '/' != want.back()) {
    return false;
  }
  for (size_t at = 1; at + 1 < want.size(); at++) {
    if ('\n' == want[at] || '\r' == want[at]) {
      return false;
    }
    if (at + 3 < want.size() && '\xE2' == want[at] && '\x80' == want[at + 1] &&
        ('\xA8' == want[at + 2] || '\xA9' == want[at + 2])) {
      return false;
    }
  }
  return true;
}

// Whether the want is found in the value. For a pattern outside the subset
// the answer is no, and `said` is the gate's sentence.
inline bool matchleaf(const Json& check, const Json& base, std::optional<std::string>& said) {
  if (deepequal(check, base)) {
    return true;
  }

  Json want = check;
  if (want.isstr() && (UNDEFMARK == want.strval || NULLMARK == want.strval)) {
    want = Json::null();
  }

  if (want.isnone()) {
    return base.isnone() || (base.isstr() && NULLMARK == base.strval);
  }

  if (want.isstr()) {
    std::string basestr = stringify(base);
    const std::string& text = want.strval;

    // An empty want is a substring of everything, so it would match any
    // value. Require the base to be the empty string too.
    if (text.empty()) {
      return base.isstr() && base.strval.empty();
    }

    if (ispattern(text)) {
      const std::string source = text.substr(1, text.size() - 2);
      said = checkpattern(source);
      return !said && subset::Program(source).find(subset::units(basestr));
    }

    // ASCII's lower case: tolower follows the locale, and in Turkish leaves 'I' as it is.
    auto lowerascii = [](char ch) {
      return ('A' <= ch && 'Z' >= ch) ? static_cast<char>(ch + ('a' - 'A')) : ch;
    };
    std::string lowbase = basestr;
    std::string lowwant = text;
    std::transform(lowbase.begin(), lowbase.end(), lowbase.begin(), lowerascii);
    std::transform(lowwant.begin(), lowwant.end(), lowwant.begin(), lowerascii);

    return std::string::npos != lowbase.find(lowwant);
  }

  return deepequal(want, base);
}

// Match one leaf: for a string, a /pattern/, or a substring that ignores the
// case of A to Z. A pattern outside the subset is an OmniError that holds the
// gate's sentence.
inline bool matchval(const Json& check, const Json& base) {
  std::optional<std::string> said;
  const bool verdict = matchleaf(check, base, said);
  if (said) {
    throw OmniError("omni: " + *said);
  }
  return verdict;
}

// The runner's own use of a want: a pattern the gate refuses fails the entry.
inline bool found(const Flags& flags, size_t index, const Json& entry, const Json& check,
                  const Json& base) {
  std::optional<std::string> said;
  const bool verdict = matchleaf(check, base, said);
  if (said) {
    throw fail(flags, index, entry, *said);
  }
  return verdict;
}

// Check that every leaf of `check` is present, and matches, in `base`.
inline void matchcheck(const Flags& flags, size_t index, const Json& entry, const Json& check,
                       const Json& base, std::vector<std::string> path = {}) {
  if (check.islist()) {
    for (size_t at = 0; at < check.listval.size(); at++) {
      std::vector<std::string> childpath = path;
      childpath.push_back(std::to_string(at));
      matchcheck(flags, index, entry, check.listval[at], base, childpath);
    }
    return;
  }

  if (check.ismap()) {
    for (const auto& field : check.mapval) {
      std::vector<std::string> childpath = path;
      childpath.push_back(field.first);
      matchcheck(flags, index, entry, field.second, base, childpath);
    }
    return;
  }

  Json baseval = getpath(base, path);
  std::string where = path.empty() ? "<root>" : pathify(path);


  // The sentinels are tested BEFORE the identity check below. Otherwise
  // a subject returning the literal string "__UNDEF__" satisfies an
  // assertion that the key is absent - two mutually exclusive states
  // passing one check. A sentinel that accepts its own literal is not a
  // sentinel. (NULLMARK still accepts NULLMARK: under the default null
  // flag a real null has already been normalised to it, so the two are
  // genuinely indistinguishable here - that one needs a raw-value
  // escape, not an ordering change.)

  // Explicitly absent: satisfied only by a genuinely missing key, never
  // by a present null (the distinction the sentinels exist to keep).
  if (check.isstr() && UNDEFMARK == check.strval) {
    if (baseval.isabsent()) {
      return;
    }
    std::string expected = "absent";
    std::string actual = stringify(baseval);
    throw fail(flags, index, entry, "expected absent at " + where, &expected, &actual);
  }

  // Explicitly null: satisfied only by a present null.
  if (check.isstr() && NULLMARK == check.strval) {
    if (baseval.isnull() || (baseval.isstr() && NULLMARK == baseval.strval)) {
      return;
    }
    std::string expected = "null";
    std::string actual = stringify(baseval);
    throw fail(flags, index, entry, "expected null at " + where, &expected, &actual);
  }

  // Explicitly present: any present value, including null.
  if (check.isstr() && EXISTSMARK == check.strval) {
    if (!baseval.isabsent()) {
      return;
    }
    std::string expected = "present";
    std::string actual = "absent";
    throw fail(flags, index, entry, "expected present at " + where, &expected, &actual);
  }

  // Identical values match. This sits below the sentinel branches on
  // purpose - see the note above.
  if (deepequal(check, baseval)) {
    return;
  }

  // A concrete expectation never matches a missing key - a match leaf
  // against an absent value must fail, not substring-match "undefined".
  if (baseval.isabsent()) {
    std::string expected = stringify(check);
    std::string actual = "absent";
    throw fail(flags, index, entry, "match failed at " + where, &expected, &actual);
  }

  if (found(flags, index, entry, check, baseval)) {
    return;
  }

  std::string expected = stringify(check);
  std::string actual = stringify(baseval);

  throw fail(flags, index, entry, "match failed at " + where, &expected, &actual);
}

// ---- runner ----------------------------------------------------------

class RunPack {
 public:
  Json spec;
  Subject subject;
  std::shared_ptr<Provider> client;

  RunPack(const Json& spec, const Subject& subject, const std::shared_ptr<Provider>& provider,
          const std::map<std::string, std::shared_ptr<Provider>>& clients,
          const std::string& name, int specversion,
          const std::vector<std::string>& required = {})
      : spec(spec), subject(subject), client(provider), provider_(provider), clients_(clients),
        name_(name), specversion_(specversion), required_(required),
        ctxargs_(requiring("ctxargs")), fnon_(requiring("fn")), waiton_(requiring("wait")) {}

  // A named group of the resolved spec.
  Json set(const std::string& name) const { return spec.get(name); }

  // Run one set of test entries.
  void runset(const Json& testspec, const Subject& testsubject = nullptr) const {
    runsetflags(testspec, Flags(), testsubject);
  }

  // Run one set of test entries with flags.
  void runsetflags(const Json& testspec, Flags flags,
                   const Subject& testsubject = nullptr) const {
    const Subject& usesubject = testsubject ? testsubject : subject;
    SubjectArgs wrapped;
    if (usesubject) {
      wrapped = [&usesubject](std::vector<Json>& args) { return usesubject(args); };
    }
    drive(testspec, flags, wrapped);
  }

  // Run one set of test entries whose subject may mutate its arguments.
  // Everything else is identical to `runsetflags`.
  void runsetflags_args(const Json& testspec, Flags flags, const SubjectArgs& testsubject) const {
    drive(testspec, flags, testsubject);
  }

 private:
  void drive(const Json& testspec, Flags flags, const SubjectArgs& usesubject) const {
    if (flags.name.empty()) {
      flags.name = name_.empty() ? "set" : name_;
    }

    if (!usesubject && !fnon_) {
      throw OmniError("omni: no test subject for: " + flags.name);
    }

    Json testspecmap = fixjson(testspec, flags.null);
    Json testset = testspecmap.get("set");

    if (!testset.islist()) {
      throw OmniError("omni: test spec has no set: " + flags.name);
    }

    // Validated against the AUTHORED (pre-fixjson) group - see checkset.
    if (1 <= specversion_) {
      checkset(flags, testspec, testset, required_);
    }

    Json rawset = testspec.ismap() ? testspec.get("set") : Json::absent();
    Json waits = resolvewaits(flags, rawset.islist() ? rawset : testset);
    std::vector<std::string> failures;

    for (size_t index = 0; index < testset.listval.size(); index++) {
      Json entry = testset.listval[index];

      try {
        TestPack testpack;
        std::optional<std::string> prestart;

        // A hook's raw error before the subject starts is still the entry's.
        try {
          resolveentry(entry, flags);
          testpack = resolvetestpack(entry, usesubject);
        } catch (const OmniError&) {
          throw;
        } catch (const std::exception& err) {
          prestart = err.what();
        }

        if (!prestart && !testpack.subject) {
          throw OmniError("omni: no test subject for: " + flags.name);
        }

        Json id = entry.get("id");
        Json wait = Json::absent();
        if (waiton_ && entry.has("wait")) {
          wait = entry.get("wait");
        } else if (id.isstr() && waits.has(id.strval)) {
          wait = waits.get(id.strval);
        }

        auto run = [&]() {
          if (prestart) {
            handleerror(flags, index, entry, *prestart);
          } else {
            runentry(flags, index, entry, testpack, ctxargs_);
          }
        };

        if (wait.isabsent()) {
          run();
        } else {
          bool held = false;
          try {
            run();
          } catch (const OmniError&) {
            held = true;
          }
          if (!held) {
            throw fail(flags, index, entry, "stale wait: " + stringify(wait.get("cause")));
          }
        }
      } catch (const OmniError& err) {
        if (flags.all) {
          failures.push_back(err.what());
          continue;
        }
        throw;
      }
    }

    if (!failures.empty()) {
      std::string message = "omni: " + flags.name + ": " + std::to_string(failures.size()) +
                            " of " + std::to_string(testset.listval.size()) + " entries failed";
      for (const auto& failure : failures) {
        message += "\n" + failure;
      }
      throw OmniError(message);
    }
  }

  std::shared_ptr<Provider> provider_;
  std::map<std::string, std::shared_ptr<Provider>> clients_;
  std::string name_;
  int specversion_ = 0;
  std::vector<std::string> required_;
  bool ctxargs_ = false;
  bool fnon_ = false;
  bool waiton_ = false;

  // The provider an entry resolves through, and the subject it calls.
  struct TestPack {
    std::shared_ptr<Provider> client;
    SubjectArgs subject;
  };

  bool requiring(const std::string& cap) const {
    return required_.end() != std::find(required_.begin(), required_.end(), cap);
  }

  TestPack resolvetestpack(const Json& entry, const SubjectArgs& usesubject) const {
    TestPack testpack{provider_, usesubject};
    Json clientname = entry.get("client");

    if (clientname.isstr()) {
      auto found = clients_.find(clientname.strval);
      if (clients_.end() == found) {
        throw OmniError("omni: unknown client: " + clientname.strval);
      }
      testpack.client = found->second;
      Subject clientsubject = resolvesubject(name_, found->second);
      if (clientsubject) {
        testpack.subject = [clientsubject](std::vector<Json>& args) { return clientsubject(args); };
      }
    }

    Json fn = entry.get("fn");
    if (fnon_ && !fn.isnone()) {
      Subject fnsubject = resolvesubject(stringify(fn), testpack.client);
      if (!fnsubject) {
        throw OmniError("omni: unknown fn: " + stringify(fn));
      }
      testpack.subject = [fnsubject](std::vector<Json>& args) { return fnsubject(args); };
    }

    return testpack;
  }

  void runentry(const Flags& flags, size_t index, Json& entry, const TestPack& testpack,
                bool ctxargs) const {
    std::vector<Json> args;
    Json res;
    try {
      args = resolveargs(entry, ctxargs);
      res = testpack.subject(args);
    } catch (const OmniError&) {
      throw;
    } catch (const std::exception& err) {
      handleerror(flags, index, entry, err.what());
      return;
    }

    res = fixjson(res, flags.null);
    entry.set("res", res);

    checkresult(flags, index, entry, args, res);
  }

  // Build the argument list: `ctx`, `args`, or `in`. Under `ctxargs` an
  // entry with both passes the context first, then each argument.
  std::vector<Json> resolveargs(Json& entry, bool ctxargs) const {
    std::vector<Json> args;

    bool hasctx = entry.has("ctx");
    bool hasargs = entry.has("args");
    Json rawargs = entry.get("args");
    std::vector<Json> arglist = rawargs.islist() ? rawargs.listval : std::vector<Json>{rawargs};

    if (ctxargs && hasctx && hasargs) {
      args.push_back(entry.get("ctx"));
      args.insert(args.end(), arglist.begin(), arglist.end());
    } else if (hasctx) {
      args.push_back(entry.get("ctx"));
    } else if (hasargs) {
      args = arglist;
    } else {
      args.push_back(entry.get("in"));
    }

    if ((hasctx || hasargs) && !args.empty() && args[0].ismap()) {
      Json first = args[0];
      if (provider_ && provider_->contextify) {
        first = provider_->contextify(first);
      }
      if (first.ismap()) {
        // The resolved client is a live Provider (closures over the system
        // under test), and this port's Json carries no host-object variant
        // to hold one - so canonical's `first.client = testpack.client`
        // becomes presence, not identity: enough for a subject to prove the
        // runner attached a client at all.
        first.set("client", Json::boolean(true));
      }
      args[0] = first;
      entry.set("ctx", first);
    }

    return args;
  }

  void checkresult(const Flags& flags, size_t index, const Json& entry,
                   const std::vector<Json>& args, const Json& res) const {
    bool matched = false;

    Json entryerr = entry.get("err");
    if (!entryerr.isnone()) {
      std::string expected = stringify(entryerr);
      std::string actual = stringify(res);
      throw fail(flags, index, entry, "expected error did not occur", &expected, &actual);
    }

    Json check = entry.get("match");
    if (!check.isnone()) {
      Json base = Json::map();
      base.set("in", entry.get("in"));

      Json arglist = Json::list();
      for (const auto& arg : args) {
        arglist.push(arg);
      }
      base.set("args", arglist);
      base.set("out", entry.get("res"));
      base.set("ctx", entry.get("ctx"));

      matchcheck(flags, index, entry, check, base);
      matched = true;
    }

    Json out = entry.get("out");

    if (deepequal(res, out)) {
      return;
    }

    // NOTE: a match with no explicit out is a complete check on its own.
    if (matched && (out.isnone() || (out.isstr() && NULLMARK == out.strval))) {
      return;
    }

    std::string expected = stringify(out);
    std::string actual = stringify(res);
    throw fail(flags, index, entry, "result mismatch", &expected, &actual);
  }

  // The error base a `match.err` sees: the provider's own, when it has one.
  Json errbase(const std::string& message) const {
    if (provider_ && provider_->errify) {
      return provider_->errify(message);
    }
    return errify(message);
  }

  void handleerror(const Flags& flags, size_t index, const Json& entry,
                   const std::string& message) const {
    Json entryerr = entry.get("err");

    if (!entryerr.isnone()) {
      bool istrue = entryerr.isbool() && entryerr.boolval;

      if (istrue || found(flags, index, entry, entryerr, Json::str(message))) {
        Json check = entry.get("match");
        if (!check.isnone()) {
          Json base = Json::map();
          base.set("in", entry.get("in"));
          base.set("out", entry.get("res"));
          base.set("ctx", entry.get("ctx"));
          base.set("err", errbase(message));
          matchcheck(flags, index, entry, check, base);
        }
        return;
      }

      std::string expected = stringify(entryerr);
      throw fail(flags, index, entry, "error mismatch", &expected, &message);
    }

    throw fail(flags, index, entry, "unexpected error", nullptr, &message);
  }
};

// Load a spec: a path to a JSON file.
inline Json loadspec(const std::string& path) { return Json::parsefile(path); }

// Convert NULLMARK sentinels back into real nulls. Use as a walk callback
// when a spec value must reach the subject as an actual null.
inline Json nullmodifier(const Json& val) {
  if (!val.isstr()) {
    return val;
  }

  if (NULLMARK == val.strval) {
    return Json::null();
  }

  std::string text = val.strval;
  std::string mark = NULLMARK;
  size_t at = text.find(mark);
  while (std::string::npos != at) {
    text = text.substr(0, at) + "null" + text.substr(at + mark.size());
    at = text.find(mark, at + 4);
  }

  return Json::str(text);
}

// Find `primary.<name>`, then `<name>`, then the whole spec.
inline Json resolvespec(const std::string& name, const Json& alltests) {
  if (name.empty()) {
    return alltests;
  }

  Json section = alltests.get("primary").get(name);
  if (!section.isabsent()) {
    return section;
  }

  section = alltests.get(name);
  if (!section.isabsent()) {
    return section;
  }

  return alltests;
}

// A loaded spec plus its provider.
class Runner {
 public:
  // Fail fast: resolveversion runs immediately after the spec is loaded, so
  // a version this runner cannot faithfully run is refused before any entry
  // in it gets a chance to run.
  Runner(const Json& alltests, const std::shared_ptr<Provider>& provider)
      : alltests_(alltests),
        specversion_(resolveversion(alltests)),
        required_(resolverequires(alltests)),
        provider_(provider ? provider : std::make_shared<Provider>()) {}

  // Resolve one named section of the spec.
  RunPack runner(const std::string& name, const Json& store = Json::absent()) const {
    Json spec = resolvespec(name, alltests_);

    std::map<std::string, std::shared_ptr<Provider>> clients;

    Json defclient = spec.get("DEF").get("client");

    // A spec may define clients that a given test run never references.
    if (defclient.ismap() && provider_->client) {
      for (const auto& entry : defclient.mapval) {
        Json copts = entry.second.get("test").get("options");
        if (copts.isabsent()) {
          copts = Json::map();
        }
        if (provider_->inject && store.ismap()) {
          copts = provider_->inject(copts, store);
        }
        clients[entry.first] = provider_->client(copts);
      }
    }

    Subject subject;
    if (provider_->subject && !name.empty()) {
      subject = provider_->subject(name);
    }

    return RunPack(spec, subject, provider_, clients, name, specversion_, required_);
  }

 private:
  Json alltests_;
  int specversion_;
  std::vector<std::string> required_;
  std::shared_ptr<Provider> provider_;
};

// Make a runner for a spec file path and a provider.
inline Runner makeRunner(const std::string& path,
                         const std::shared_ptr<Provider>& provider = nullptr) {
  return Runner(Json::parsefile(path), provider);
}

// Make a runner for an in-memory spec and a provider.
inline Runner makeRunner(const Json& spec,
                         const std::shared_ptr<Provider>& provider = nullptr) {
  return Runner(spec, provider);
}

}  // namespace omni

#endif  // VOXGIG_OMNI_HPP
