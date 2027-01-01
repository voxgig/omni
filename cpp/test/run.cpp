// RUN: make test
// RUN-SOME: ./build/omnitest basic
//
// The Fibonacci conformance suite: every omni port runs this same set of
// groups, from the same spec/fib.json, against the same fib library.
//
// No third-party test framework: a failing omni check throws OmniError, so
// any host framework (Catch2, GoogleTest) reports it as a failure. This
// harness keeps `make test` dependency-free.

#include <algorithm>
#include <clocale>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <functional>
#include <iostream>
#include <limits>
#include <locale>
#include <memory>
#include <regex>
#include <stdexcept>
#include <string>
#include <tuple>
#include <vector>

#include "../src/omni.hpp"
#include "fib.hpp"

namespace {

std::string ONLY;
int PASSCOUNT = 0;
int FAILCOUNT = 0;

// Find the shared spec directory by walking up from the working directory.
std::string specfile(const std::string& name) {
  std::filesystem::path dir = std::filesystem::current_path();

  for (int step = 0; step < 8; step++) {
    std::filesystem::path cand = dir / "spec" / name;
    if (std::filesystem::exists(cand)) {
      return cand.string();
    }
    if (!dir.has_parent_path() || dir == dir.parent_path()) {
      break;
    }
    dir = dir.parent_path();
  }

  throw omni::OmniError("omni: spec not found: " + name);
}

const omni::Subject FIB = [](const std::vector<omni::Json>& args) { return fib::fib(args[0]); };
const omni::Subject FIBSEQ = [](const std::vector<omni::Json>& args) {
  return fib::fibseq(args[0]);
};
const omni::Subject FIBRANGE = [](const std::vector<omni::Json>& args) {
  return fib::fibrange(args[0], args[1]);
};
const omni::Subject FIBINFO = [](const std::vector<omni::Json>& args) {
  return fib::fibinfo(args[0]);
};

// A subject that returns the literal string "__UNDEF__" as ordinary data.
// The sentinel must not accept its own literal: `match:{out:{a:"__UNDEF__"}}`
// asserts the key is ABSENT, so this present value has to fail.
const omni::Subject UNDEFDATA = [](const std::vector<omni::Json>&) {
  omni::Json out = omni::Json::map();
  out.set("a", omni::Json::str("__UNDEF__"));
  return out;
};

// The context-group subject: reports what the runner delivered - the
// contextify mark and the attached client - as plain data, so the spec can
// pin both with an ordinary `out` comparison.
const omni::Subject FIBCTX = [](const std::vector<omni::Json>& args) {
  const omni::Json& ctx = args[0];
  omni::Json out = omni::Json::map();
  out.set("n", ctx.get("n"));
  out.set("val", fib::fib(ctx.get("n")));
  out.set("mark", ctx.get("mark"));
  out.set("hasclient", omni::Json::boolean(!ctx.get("client").isnone()));
  return out;
};

// The provider hosts the system under test. `shift` offsets the Fibonacci
// index, so that a client-specific subject is observably different.
// `contextify` marks the map, so the context group can prove the hook ran.
std::shared_ptr<omni::Provider> fibprovider(double shift) {
  auto provider = std::make_shared<omni::Provider>();

  provider->subject = [shift](const std::string& name) -> omni::Subject {
    if ("fib" == name) {
      return [shift](const std::vector<omni::Json>& args) {
        if (args[0].isnum()) {
          return fib::fib(omni::Json::num(args[0].numval + shift));
        }
        return fib::fib(args[0]);
      };
    }
    if ("fibseq" == name) {
      return FIBSEQ;
    }
    if ("fibrange" == name) {
      return FIBRANGE;
    }
    if ("fibinfo" == name) {
      return FIBINFO;
    }
    return nullptr;
  };

  provider->client = [](const omni::Json& options) {
    omni::Json shiftval = options.get("shift");
    return fibprovider(shiftval.isnum() ? shiftval.numval : 0);
  };

  provider->contextify = [](const omni::Json& val) {
    omni::Json out = val;
    out.set("mark", omni::Json::str("CTX"));
    return out;
  };

  return provider;
}

// Derive fib's error code from its message.
std::string fiberrcode(const std::string& message) {
  if (std::string::npos != message.find("negative index")) {
    return "fib_negative";
  }
  if (std::string::npos != message.find("non-integer")) {
    return "fib_noninteger";
  }
  if (std::string::npos != message.find("not a number")) {
    return "fib_notanumber";
  }
  return "fib_unknown";
}

// The same provider, plus the errify hook: fib's errors gain a CODE.
//
// A SECOND runner rather than a hook on fibprovider, so that the `error`
// group keeps exercising the DEFAULT errify.
std::shared_ptr<omni::Provider> fibcodedprovider() {
  auto provider = fibprovider(0);
  provider->errify = [](const std::string& message) {
    omni::Json out = omni::Json::map();
    out.set("name", omni::Json::str("Error"));
    out.set("message", omni::Json::str(message));
    out.set("code", omni::Json::str(fiberrcode(message)));
    return out;
  };
  return provider;
}

void testcase(const std::string& name, const std::function<void()>& body) {
  if (!ONLY.empty() && name != ONLY) {
    return;
  }

  try {
    body();
    PASSCOUNT++;
    std::cout << "ok   - " << name << "\n";
  } catch (const std::exception& err) {
    FAILCOUNT++;
    std::cout << "FAIL - " << name << "\n" << err.what() << "\n";
  }
}

// The runner must fail when the subject is wrong - otherwise a green suite
// means nothing.
omni::Json badspec() {
  using omni::Json;

  return Json::map({
      {"fib",
       Json::map({
           {"wrongout", Json::map({{"set", Json::list({
                                               Json::map({{"in", Json::num(5)},
                                                          {"out", Json::num(5)}}),
                                               Json::map({{"in", Json::num(6)},
                                                          {"out", Json::num(999)}}),
                                           })}})},
           {"wrongerr", Json::map({{"set", Json::list({Json::map(
                                               {{"in", Json::num(1)},
                                                {"err", Json::str("never happens")}})})}})},
           {"wrongmatch",
            Json::map({{"set", Json::list({Json::map(
                                   {{"in", Json::num(6)},
                                    {"match", Json::map({{"out", Json::num(999)}})}})})}})},
           {"missing",
            Json::map({{"set",
                        Json::list({Json::map(
                            {{"in", Json::num(6)},
                             {"match", Json::map({{"out", Json::map({{"nope",
                                                                      Json::str("__EXISTS__")}})}})}})})}})},
           // A concrete match leaf against a missing key must fail, not
           // substring-match the text "undefined".
           {"matchabsent",
            Json::map({{"set",
                        Json::list({Json::map(
                            {{"in", Json::num(6)},
                             {"match", Json::map({{"out", Json::map({{"nope",
                                                                      Json::str("fine")}})}})}})})}})},
           // __UNDEF__ (absent) must not be satisfied by a present null.
           {"undefonnull",
            Json::map({{"set",
                        Json::list({Json::map(
                            {{"in", Json::num(0)},
                             {"match", Json::map({{"out", Json::map({{"prev",
                                                                      Json::str("__UNDEF__")}})}})}})})}})},
           // __NULL__ (present null) must not be satisfied by an absent key.
           {"nullonabsent",
            Json::map({{"set",
                        Json::list({Json::map(
                            {{"in", Json::num(6)},
                             {"match", Json::map({{"out", Json::map({{"nope",
                                                                      Json::str("__NULL__")}})}})}})})}})},
           // __UNDEF__ (absent) must not be satisfied by a subject returning
           // the literal string "__UNDEF__" as data.
           {"wrongundef",
            Json::map({{"set",
                        Json::list({Json::map(
                            {{"in", Json::num(6)},
                             {"match", Json::map({{"out", Json::map({{"a",
                                                                      Json::str("__UNDEF__")}})}})}})})}})},
           // An empty-string want is a substring of everything, not a wildcard.
           {"emptystr",
            Json::map({{"set",
                        Json::list({Json::map(
                            {{"in", Json::num(6)},
                             {"match", Json::map({{"out", Json::map({{"label",
                                                                      Json::str("")}})}})}})})}})},
       })},
  });
}

void expectfail(const std::string& setname, const omni::Subject& subject) {
  omni::RunPack pack = omni::makeRunner(badspec()).runner("fib");

  try {
    pack.runset(pack.set(setname), subject);
  } catch (const omni::OmniError&) {
    return;
  }

  throw std::runtime_error("omni: expected OmniError for set: " + setname);
}

void checkmessage() {
  using omni::Json;

  Json spec = Json::map({
      {"fib", Json::map({{"g", Json::map({{"set", Json::list({
                                              Json::map({{"in", Json::num(1)},
                                                         {"out", Json::num(1)}}),
                                              Json::map({{"id", Json::str("x#2")},
                                                         {"in", Json::num(2)},
                                                         {"out", Json::num(42)}}),
                                          })}})}})},
  });

  omni::RunPack pack = omni::makeRunner(spec).runner("fib");

  try {
    pack.runset(pack.set("g"), FIB);
  } catch (const omni::OmniError& err) {
    std::string msg = err.what();
    for (const std::string want : {"fib[1] (x#2)", "expected: 42", "actual:   1"}) {
      if (std::string::npos == msg.find(want)) {
        throw std::runtime_error("omni: message missing [" + want + "]: " + msg);
      }
    }
    return;
  }

  throw std::runtime_error("omni: expected OmniError");
}

// Run `body`, and require it to throw an OmniError whose message contains
// `want`.
void expectmessage(const std::function<void()>& body, const std::string& want) {
  try {
    body();
  } catch (const omni::OmniError& err) {
    std::string msg = err.what();
    if (std::string::npos == msg.find(want)) {
      throw std::runtime_error("omni: message missing [" + want + "]: " + msg);
    }
    return;
  }

  throw std::runtime_error("omni: expected OmniError containing [" + want + "]");
}

void rejectsunsupportedversion() {
  using omni::Json;

  Json spec = Json::map({
      {"OMNI", Json::map({{"version", Json::num(99)}})},
      {"fib", Json::map({{"g", Json::map({{"set", Json::list({})}})}})},
  });

  expectmessage([&] { omni::makeRunner(spec); }, "unsupported spec version");
}

void rejectsunknowncapability() {
  using omni::Json;

  Json spec = Json::map({
      {"OMNI", Json::map({{"version", Json::num(1)},
                          {"requires", Json::list({Json::str("nosuchfeature")})}})},
      {"fib", Json::map({{"g", Json::map({{"set", Json::list({})}})}})},
  });

  expectmessage([&] { omni::makeRunner(spec); }, "unsupported capability");
}

void rejectsmalformedversion() {
  using omni::Json;

  Json spec = Json::map({
      {"OMNI", Json::map({{"version", Json::str("one")}})},
      {"fib", Json::map({{"g", Json::map({{"set", Json::list({})}})}})},
  });

  expectmessage([&] { omni::makeRunner(spec); }, "malformed OMNI");
}

// A present-but-null block is malformed; only a genuinely absent OMNI key
// is legacy. Ports that test definedness rather than presence silently
// skip strict mode here, so both cases are pinned.
void rejectsnullomni() {
  using omni::Json;

  Json specnull = Json::map({
      {"OMNI", Json::null()},
      {"fib", Json::map({{"g", Json::map({{"set", Json::list({
                                  Json::map({{"in", Json::num(1)}, {"out", Json::num(1)}}),
                              })}})}})},
  });
  expectmessage([&] { omni::makeRunner(specnull); }, "malformed OMNI");

  Json specnullreq = Json::map({
      {"OMNI", Json::map({{"version", Json::num(1)}, {"requires", Json::null()}})},
      {"fib", Json::map({{"g", Json::map({{"set", Json::list({
                                  Json::map({{"in", Json::num(1)}, {"out", Json::num(1)}}),
                              })}})}})},
  });
  expectmessage([&] { omni::makeRunner(specnullreq); }, "malformed OMNI requires list");

  Json specabsent = Json::map({
      {"fib", Json::map({{"g", Json::map({{"set", Json::list({
                                  Json::map({{"in", Json::num(1)}, {"out", Json::num(1)}}),
                              })}})}})},
  });
  omni::makeRunner(specabsent);
}

void strictunknownfield() {
  using omni::Json;

  Json spec = Json::map({
      {"OMNI", Json::map({{"version", Json::num(1)}})},
      {"fib", Json::map({{"g", Json::map({{"set", Json::list({
                                  Json::map({{"in", Json::num(6)},
                                             {"matches", Json::map({{"out", Json::num(999)}})}}),
                              })}})}})},
  });

  omni::RunPack pack = omni::makeRunner(spec).runner("fib");
  expectmessage([&] { pack.runset(pack.set("g"), FIBINFO); }, "unknown entry field: matches");
}

void strictmultiplesources() {
  using omni::Json;

  Json spec = Json::map({
      {"OMNI", Json::map({{"version", Json::num(1)}})},
      {"fib", Json::map({{"g", Json::map({{"set", Json::list({
                                  Json::map({{"in", Json::num(5)},
                                             {"args", Json::list({Json::num(5)})},
                                             {"out", Json::num(5)}}),
                              })}})}})},
  });

  omni::RunPack pack = omni::makeRunner(spec).runner("fib");
  expectmessage([&] { pack.runset(pack.set("g"), FIB); }, "more than one of in, args, ctx");
}

void stricterrandout() {
  using omni::Json;

  Json spec = Json::map({
      {"OMNI", Json::map({{"version", Json::num(1)}})},
      {"fib", Json::map({{"g", Json::map({{"set", Json::list({
                                  Json::map({{"in", Json::num(-1)},
                                             {"err", Json::boolean(true)},
                                             {"out", Json::num(5)}}),
                              })}})}})},
  });

  omni::RunPack pack = omni::makeRunner(spec).runner("fib");
  expectmessage([&] { pack.runset(pack.set("g"), FIB); }, "both err and out");
}

// This catches Fix 1 (checkset must validate the AUTHORED entries) and the
// id half of Fix 2 (presence, not null-normalisation) together: under
// default flags an authored `id: null` becomes "__NULL__", so a check that
// runs after normalisation, or on typed-null-only, never fires.
void strictnullid() {
  using omni::Json;

  Json spec = Json::map({
      {"OMNI", Json::map({{"version", Json::num(1)}})},
      {"fib", Json::map({{"g", Json::map({{"set", Json::list({
                                  Json::map({{"in", Json::num(1)},
                                             {"out", Json::num(1)},
                                             {"id", Json::null()}}),
                              })}})}})},
  });

  omni::RunPack pack = omni::makeRunner(spec).runner("fib");
  expectmessage([&] { pack.runset(pack.set("g"), FIB); }, "entry id is not a string");
}

void strictemptyset() {
  using omni::Json;

  Json spec = Json::map({
      {"OMNI", Json::map({{"version", Json::num(1)}})},
      {"fib", Json::map({
                  {"g", Json::map({{"set", Json::list({})}})},
                  {"h", Json::map({{"set", Json::list({})}, {"empty", Json::boolean(true)}})},
              })},
  });

  omni::RunPack pack = omni::makeRunner(spec).runner("fib");
  expectmessage([&] { pack.runset(pack.set("g"), FIB); }, "empty test set");
  pack.runset(pack.set("h"), FIB);
}

void legacystayslenient() {
  using omni::Json;

  Json spec = Json::map({
      {"fib", Json::map({{"g", Json::map({{"set", Json::list({
                                  Json::map({{"in", Json::num(6)},
                                             {"matches", Json::map({{"out", Json::num(999)}})},
                                             {"out", Json::num(8)}}),
                              })}})}})},
  });

  omni::RunPack pack = omni::makeRunner(spec).runner("fib");
  pack.runset(pack.set("g"), FIB);
}

// deepequal is structural, not IEEE: NaN equals NaN, at the top level and
// nested inside containers. spec/fib.json cannot pin this - JSON has no NaN
// literal - so it is pinned here instead.
//
// The two NaNs come from two DIFFERENT expressions, and the guard below
// requires them to be genuine NaNs that are not IEEE-equal to each other.
// Json is a value type, so there is no object identity to defeat, but a
// single shared NaN constant used twice would still prove nothing: the
// point is that deepequal answers true for values that `==` calls unequal.
// The `volatile` reads keep the compiler from folding the two expressions
// into one constant.
void nanequality() {
  auto check = [](bool got, bool want, const std::string& what) {
    if (got != want) {
      throw std::runtime_error("omni: expected " + what + " to be " +
                               (want ? "true" : "false"));
    }
  };

  volatile double zero = 0.0;
  volatile double huge = std::numeric_limits<double>::infinity();
  const double nan1 = zero / zero;  // 0.0 / 0.0
  const double nan2 = huge - huge;  // INFINITY - INFINITY

  check(std::isnan(nan1) && std::isnan(nan2), true, "two NaN values");
  check(nan1 == nan2, false, "the two NaNs IEEE-equal");

  const omni::Json n1 = omni::Json::num(nan1);
  const omni::Json n2 = omni::Json::num(nan2);

  check(omni::deepequal(n1, n2), true, "deepequal(NaN, NaN)");
  check(omni::deepequal(omni::Json::list({n1}), omni::Json::list({n2})), true,
        "deepequal([NaN], [NaN])");
  check(omni::deepequal(omni::Json::map({{"x", n1}}), omni::Json::map({{"x", n2}})), true,
        "deepequal({x:NaN}, {x:NaN})");

  check(omni::deepequal(omni::Json::num(1), omni::Json::num(1.0)), true, "deepequal(1, 1.0)");
  check(omni::deepequal(n1, omni::Json::num(1.0)), false, "deepequal(NaN, 1.0)");
  check(omni::deepequal(omni::Json::boolean(true), omni::Json::num(1)), false,
        "deepequal(true, 1)");
  check(omni::deepequal(omni::Json::num(1), omni::Json::num(2)), false, "deepequal(1, 2)");
}

// ---- capabilities (spec/ext.json) ----------------------------------

// The ctxargs subject: the context comes first, and must arrive
// contextified with its client attached.
const omni::Subject FIBSHIFTED = [](const std::vector<omni::Json>& args) {
  omni::Json mark = 0 < args.size() ? args[0].get("mark") : omni::Json::absent();
  if (3 > args.size() || !mark.isstr() || "CTX" != mark.strval || args[0].get("client").isnone()) {
    throw std::runtime_error("fib: context not delivered");
  }
  double shift = args[0].get("shift").numval;
  return fib::fibrange(omni::Json::num(args[1].numval + shift),
                       omni::Json::num(args[2].numval + shift));
};

omni::RunPack extrunner(const omni::Json& spec) {
  return omni::makeRunner(spec, fibprovider(0)).runner("fib");
}

omni::Json v1(const std::vector<std::string>& required, const std::string& set) {
  omni::Json reqlist = omni::Json::list();
  for (const auto& cap : required) {
    reqlist.push(omni::Json::str(cap));
  }
  return omni::Json::map({
      {"OMNI", omni::Json::map({{"version", omni::Json::num(1)}, {"requires", reqlist}})},
      {"fib", omni::Json::map({{"g", omni::Json::map({{"set", omni::Json::parse(set)}})}})},
  });
}

omni::Flags flagswait(const std::string& wait) {
  omni::Flags flags;
  flags.wait = omni::Json::parse(wait);
  return flags;
}

// Run `body`, and require it to throw an OmniError whose message the
// ECMAScript `pattern` finds.
void refuses(const std::function<void()>& body, const std::string& pattern) {
  try {
    body();
  } catch (const omni::OmniError& err) {
    std::string msg = err.what();
    if (!std::regex_search(msg, std::regex(pattern, std::regex::ECMAScript))) {
      throw std::runtime_error("omni: message does not match /" + pattern + "/: " + msg);
    }
    return;
  }

  throw std::runtime_error("omni: expected OmniError matching /" + pattern + "/");
}

void extcapabilities() {
  for (const std::string cap : {"ctxargs", "fn", "wait"}) {
    if (omni::CAPABILITIES.end() ==
        std::find(omni::CAPABILITIES.begin(), omni::CAPABILITIES.end(), cap)) {
      throw std::runtime_error("omni: missing capability: " + cap);
    }
  }
}

void extstalewait() {
  omni::RunPack R = extrunner(v1({"wait"}, R"([{"in":5,"out":5,"wait":{"cause":"gone#1"}}])"));
  refuses([&R] { R.runset(R.set("g"), FIB); }, R"(\[0\]: stale wait: gone#1)");
}

void extwaitflagholds() {
  omni::RunPack R = extrunner(v1({}, R"([{"id":"a","in":6,"out":9},{"in":7,"out":13}])"));
  R.runsetflags(R.set("g"), flagswait(R"({"a":{"cause":"flag#1"}})"), FIB);
}

void extwaitflagstale() {
  omni::RunPack R = extrunner(v1({}, R"([{"id":"a","in":6,"out":8}])"));
  refuses([&R] { R.runsetflags(R.set("g"), flagswait(R"({"a":{"cause":"flag#1"}})"), FIB); },
          R"(stale wait: flag#1)");
}

void extwaitflagnames() {
  omni::RunPack R = extrunner(v1({}, R"([{"id":"a","in":6,"out":8}])"));
  refuses([&R] { R.runsetflags(R.set("g"), flagswait(R"({"zz":{"cause":"c"}})"), FIB); },
          R"(wait names no entry: zz)");
}

void extwaitcause() {
  omni::RunPack R = extrunner(v1({"wait"}, R"([{"in":6,"out":9,"wait":{}}])"));
  refuses([&R] { R.runset(R.set("g"), FIB); }, R"(entry wait has no cause)");
}

void extunrequired() {
  omni::RunPack W = extrunner(v1({}, R"([{"in":6,"out":9,"wait":{"cause":"c"}}])"));
  refuses([&W] { W.runset(W.set("g"), FIB); }, R"(unknown entry field: wait)");
  omni::RunPack F = extrunner(v1({}, R"([{"fn":"fib","in":6,"out":8}])"));
  refuses([&F] { F.runset(F.set("g"), FIB); }, R"(unknown entry field: fn)");
}

void extunknownfn() {
  omni::RunPack R = extrunner(v1({"fn"}, R"([{"fn":"nope","in":6,"out":8}])"));
  refuses([&R] { R.runset(R.set("g"), FIB); }, R"(unknown fn: nope)");
}

void extctxargs() {
  omni::RunPack N = extrunner(v1({}, R"([{"ctx":{"shift":0},"args":[0,1],"out":[0,1]}])"));
  refuses([&N] { N.runset(N.set("g"), FIBSHIFTED); }, R"(more than one of in, args, ctx)");
  omni::RunPack I = extrunner(v1({"ctxargs"}, R"([{"in":1,"ctx":{"shift":0},"out":[0]}])"));
  refuses([&I] { I.runset(I.set("g"), FIBSHIFTED); }, R"(entry has in beside args or ctx)");
}

void extlegacy() {
  omni::RunPack R = extrunner(omni::Json::parse(
      R"({"fib":{"g":{"set":[{"in":6,"out":8,"fn":"nope","wait":{"cause":"c"}}]}}})"));
  R.runset(R.set("g"), FIB);
}

void exthook() {
  auto provider = std::make_shared<omni::Provider>();
  provider->subject = [](const std::string&) { return FIB; };
  provider->contextify = [](const omni::Json&) -> omni::Json {
    throw std::runtime_error("contextify boom");
  };
  auto run = [&provider](const omni::Json& spec) {
    return omni::makeRunner(spec, provider).runner("fib");
  };

  omni::RunPack E = run(v1({}, R"([{"ctx":{"n":6},"err":"contextify boom"}])"));
  E.runset(E.set("g"), FIB);
  omni::RunPack U = run(v1({}, R"([{"ctx":{"n":6},"out":8}])"));
  refuses([&U] { U.runset(U.set("g"), FIB); },
          R"(\[0\]: unexpected error\n\s+actual:\s+contextify boom)");
  omni::RunPack W = run(v1({"wait"}, R"([{"ctx":{"n":6},"out":8,"wait":{"cause":"hook#1"}}])"));
  W.runset(W.set("g"), FIB);

  auto raising = std::make_shared<omni::Provider>();
  raising->subject = [](const std::string& name) -> omni::Subject {
    if ("boom" == name) {
      throw std::runtime_error("subject boom");
    }
    return FIB;
  };
  omni::RunPack F = omni::makeRunner(v1({"fn"}, R"([{"fn":"boom","in":6,"err":"subject boom"}])"),
                                     raising)
                        .runner("fib");
  F.runset(F.set("g"), FIB);
}

void extprestartwait() {
  auto provider = std::make_shared<omni::Provider>();
  provider->subject = [](const std::string& name) -> omni::Subject {
    if ("boom" == name) {
      throw std::runtime_error("subject boom");
    }
    return "fib" == name ? FIB : nullptr;
  };
  auto run = [&provider](const omni::Json& spec) {
    return omni::makeRunner(spec, provider).runner("fib");
  };

  omni::RunPack H = run(v1({"fn", "wait"},
                           R"([{"fn":"boom","in":6,"out":8,"wait":{"cause":"hook#2"}}])"));
  H.runset(H.set("g"), FIB);
  omni::RunPack S = run(v1(
      {"fn", "wait"}, R"([{"fn":"boom","in":6,"err":"subject boom","wait":{"cause":"hook#3"}}])"));
  refuses([&S] { S.runset(S.set("g"), FIB); }, R"(\[0\]: stale wait: hook#3)");
}

void extfnnodefault() {
  auto provider = std::make_shared<omni::Provider>();
  provider->subject = [](const std::string& name) -> omni::Subject {
    return "fibx" == name ? FIB : nullptr;
  };
  auto run = [&provider](const omni::Json& spec) {
    return omni::makeRunner(spec, provider).runner("fib");
  };

  omni::RunPack R = run(v1({"fn"}, R"([{"fn":"fibx","in":6,"out":8}])"));
  R.runset(R.set("g"));
  omni::RunPack N = run(v1({"fn"}, R"([{"fn":"fibx","in":6,"out":8},{"in":6,"out":8}])"));
  refuses([&N] { N.runset(N.set("g")); }, R"(^omni: no test subject for: fib$)");
  omni::RunPack L = run(v1({}, R"([{"in":6,"out":8}])"));
  refuses([&L] { L.runset(L.set("g")); }, R"(^omni: no test subject for: fib$)");
}

void extownid() {
  omni::RunPack R =
      extrunner(v1({}, R"([{"id":"constructor","in":6,"out":8},{"id":"toString","in":7,"out":13}])"));
  R.runset(R.set("g"), FIB);
  R.runsetflags(R.set("g"), flagswait("{}"), FIB);
}

void extall() {
  omni::RunPack R =
      extrunner(v1({}, R"([{"in":5,"out":6},{"in":6,"out":8},{"in":7,"out":14}])"));
  omni::Flags flags;
  flags.all = true;
  refuses([&R, &flags] { R.runsetflags(R.set("g"), flags, FIB); },
          R"(^omni: fib: 2 of 3 entries failed\n[\s\S]*fib\[0\]: result mismatch)"
          R"([\s\S]*fib\[2\]: result mismatch)");
  refuses([&R] { R.runset(R.set("g"), FIB); }, R"(^omni: fib\[0\]: result mismatch)");
}

}  // namespace

void unicodepair() {
  omni::Json spec = omni::Json::parsefile("test/unicode.json");
  omni::Json literal = spec.get("literal");
  if (!literal.isstr() || "\xf0\x9f\x98\x80" != literal.strval) {
    throw std::runtime_error("omni: the literal must be the 4-byte UTF-8 of U+1F600");
  }
  if (!omni::deepequal(spec.get("escaped"), literal) ||
      !omni::deepequal(spec.get("upper"), literal)) {
    throw std::runtime_error("omni: an escaped pair must deep-equal the literal");
  }
  if ("A\xc3\xa9\xe2\x82\xac" != omni::Json::parse("\"\\u0041\\u00e9\\u20ac\"").strval) {
    throw std::runtime_error("omni: a BMP escape must still encode as itself");
  }
  if (std::string("a\0b", 3) != omni::Json::parse("\"a\\u0000b\"").strval) {
    throw std::runtime_error("omni: a \\u0000 escape must be kept");
  }
}

void unicodelone() {
  for (const char* text : {"\"\\ud800\"", "\"\\ude00\"", "\"\\ude00\\ud83d\"", "\"\\ud83dx\"",
                           "\"\\ud83d\\u0041\"", "\"\\ud83d\\ud83d\""}) {
    try {
      omni::Json::parse(text);
    } catch (const std::runtime_error& err) {
      if (std::string::npos != std::string(err.what()).find("lone surrogate")) {
        continue;
      }
      throw;
    }
    throw std::runtime_error(std::string("omni: expected a parse error for ") + text);
  }
}

// A number is read and written as JSON spells it, whatever decimal point the
// process's locale has.
const std::vector<std::pair<double, std::string>> NUMBERS = {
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

// tools/comma_locale.sh names the decimal point of the locale it set, so a
// locale that did not load is a failure here.
void localepoint() {
  std::string have = std::localeconv()->decimal_point;
  if (std::getenv("OMNI_DECIMAL_POINT") != have) {
    throw std::runtime_error("omni: the locale's is " + have);
  }
}

// A std::regex is made with the global C++ locale, which setlocale leaves as
// it is. tools/comma_locale.sh names one of one byte a character.
void patternlocale() {
  // Setting the global locale sets the C one too, which this run has adopted.
  std::string adopted = std::setlocale(LC_ALL, nullptr);
  std::locale was = std::locale::global(std::locale(std::getenv("OMNI_BYTE_LOCALE")));
  std::string failed;
  for (const auto& entry : std::vector<std::tuple<std::string, std::string, bool>>{
           {"/^\\w$/", "\xe9", false},       {"/^\\W$/", "\xe9", true},
           {"/^[\\w]$/", "\xdd", false},     {"/a\\b/", "a\xe9", true},
           {"/^[[:alpha:]]$/", "\xe9", false}, {"/^[a-z]+: -3$/", "negative index: -3", false},
           {"/^[a-z ]+: -3$/", "negative index: -3", true}}) {
    if (std::get<2>(entry) != omni::matchval(omni::Json::str(std::get<0>(entry)),
                                             omni::Json::str(std::get<1>(entry)))) {
      failed += " " + std::get<0>(entry);
    }
  }
  std::locale::global(was);
  if (nullptr == std::setlocale(LC_ALL, adopted.c_str())) {
    throw std::runtime_error("omni: the run's locale was not put back: " + adopted);
  }
  if (!failed.empty()) {
    throw std::runtime_error("omni: in " + std::string(std::getenv("OMNI_BYTE_LOCALE")) +
                             " a pattern answered otherwise:" + failed);
  }
}

void numberwritten() {
  for (const auto& entry : NUMBERS) {
    std::string got = omni::numstr(entry.first);
    if (entry.second != got) {
      throw std::runtime_error("omni: expected " + entry.second + " but got " + got);
    }
  }
}

void numberread() {
  for (const auto& entry : NUMBERS) {
    omni::Json list = omni::Json::parse("[" + entry.second + "]");
    if (1 != list.listval.size() || !list.listval[0].isnum() ||
        list.listval[0].numval != entry.first) {
      throw std::runtime_error("omni: [" + entry.second + "] was read as " +
                               omni::jsonstr(list));
    }
  }

  for (const char* text : {"[1-2]", "[1.2.3]", "[1e]", "[--1]"}) {
    try {
      omni::Json::parse(text);
    } catch (const std::runtime_error&) {
      continue;
    }
    throw std::runtime_error(std::string("omni: expected a parse error for ") + text);
  }
}

// JSON spells a number one way: an optional '-', a whole part with no leading
// zero, an optional fraction, an optional exponent. strtod reads more than
// that, so the texts it would take are named here.
void numbergrammar() {
  std::string taken;
  for (const char* text :
       {"+1",  "01",  "-01", "1.",   ".5",    "-.5",   "+.5",      "1.e5",      "00",
        "-00", "0.",  "1e",  "1e+",  "-",     "+",     ".",        "--1",       "0x10",
        "1_0", "1-2", "1.2.3", "1e1.5", "1.5.", "Infinity", "-Infinity", "NaN", "\xd9\xa3"}) {
    try {
      omni::Json::parse(std::string("[") + text + "]");
    } catch (const std::runtime_error&) {
      continue;
    }
    taken += std::string(" ") + text;
  }
  if (!taken.empty()) {
    throw std::runtime_error("omni: read as a number:" + taken);
  }

  const std::vector<std::pair<std::string, std::string>> read = {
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
      {"1." + std::string(70, '0'), "1"},
      {"0." + std::string(69, '0') + "1", "1e-70"},
  };
  for (const auto& entry : read) {
    std::string got = omni::jsonstr(omni::Json::parse("[" + entry.first + "]"));
    if ("[" + entry.second + "]" != got) {
      throw std::runtime_error("omni: [" + entry.first + "] was read as " + got);
    }
  }
}

void numbernotfinite() {
  const std::vector<std::pair<std::string, std::string>> huge = {
      {"[1e999]", "[null]"}, {"[-1e999]", "[null]"}, {"[1e999,2]", "[null,2]"}};
  for (const auto& entry : huge) {
    std::string got = omni::jsonstr(omni::Json::parse(entry.first));
    if (entry.second != got) {
      throw std::runtime_error("omni: " + entry.first + " was written as " + got);
    }
  }
  if ("null" != omni::numstr(std::nan(""))) {
    throw std::runtime_error("omni: a number that is not a number was not written as null");
  }
}

int main(int argc, char** argv) {
  // tools/comma_locale.sh runs the suite a second time, in the locale it sets.
  if (nullptr != std::getenv("OMNI_DECIMAL_POINT")) {
    std::setlocale(LC_ALL, "");
  }

  if (1 < argc) {
    ONLY = argv[1];
  }

  omni::RunPack R = omni::makeRunner(specfile("fib.json"), fibprovider(0)).runner("fib");
  omni::RunPack RC =
      omni::makeRunner(specfile("fib.json"), fibcodedprovider()).runner("fib");
  omni::RunPack E = omni::makeRunner(specfile("ext.json"), fibprovider(0)).runner("fib");

  testcase("basic", [&R] { R.runset(R.set("basic"), FIB); });
  testcase("seq", [&R] { R.runset(R.set("seq"), FIBSEQ); });
  testcase("range", [&R] { R.runset(R.set("range"), FIBRANGE); });
  testcase("info", [&R] { R.runset(R.set("info"), FIBINFO); });
  testcase("nulls",
           [&R] { R.runsetflags(R.set("nulls"), omni::Flags::nonull(), FIBINFO); });
  testcase("error", [&R] { R.runset(R.set("error"), FIB); });
  testcase("errcode", [&RC] { RC.runset(RC.set("errcode"), FIB); });
  testcase("match", [&R] { R.runset(R.set("match"), FIB); });
  testcase("matchinfo", [&R] { R.runset(R.set("matchinfo"), FIBINFO); });
  testcase("client", [&R] { R.runset(R.set("client"), FIB); });
  testcase("context", [&R] { R.runset(R.set("context"), FIBCTX); });

  testcase("detects wrong result", [] { expectfail("wrongout", FIB); });
  testcase("detects missing error", [] { expectfail("wrongerr", FIB); });
  testcase("detects failed match", [] { expectfail("wrongmatch", FIB); });
  testcase("detects absent key", [] { expectfail("missing", FIBINFO); });
  testcase("a concrete match leaf does not match a missing key",
           [] { expectfail("matchabsent", FIBINFO); });
  testcase("__UNDEF__ does not match a present null",
           [] { expectfail("undefonnull", FIBINFO); });
  testcase("__NULL__ does not match an absent key",
           [] { expectfail("nullonabsent", FIBINFO); });
  testcase("__UNDEF__ does not match the literal string \"__UNDEF__\"",
           [] { expectfail("wrongundef", UNDEFDATA); });
  testcase("an empty-string match leaf is not a wildcard",
           [] { expectfail("emptystr", FIBINFO); });

  testcase("rejects an unsupported spec version", rejectsunsupportedversion);
  testcase("rejects an unknown required capability", rejectsunknowncapability);
  testcase("rejects a malformed version block", rejectsmalformedversion);
  testcase("rejects a null OMNI block, but accepts an absent one", rejectsnullomni);
  testcase("strict: an unknown entry field fails instead of passing vacuously",
           strictunknownfield);
  testcase("strict: more than one of in, args, ctx fails", strictmultiplesources);
  testcase("strict: err together with out fails", stricterrandout);
  testcase("strict: a null id fails even under null-normalisation", strictnullid);
  testcase("strict: an empty set fails unless marked empty", strictemptyset);
  testcase("a legacy spec (no OMNI block) stays lenient", legacystayslenient);

  testcase("reports entry index and id", checkmessage);

  testcase("deepequal: two distinct NaNs are structurally equal", nanequality);
  testcase("parse: an escaped surrogate pair is the literal character", unicodepair);
  testcase("parse: a lone surrogate escape is refused", unicodelone);
  if (nullptr != std::getenv("OMNI_DECIMAL_POINT")) {
    testcase("locale: the decimal point is the one this run asks for", localepoint);
  }
  const char* bytelocale = std::getenv("OMNI_BYTE_LOCALE");
  if (nullptr != bytelocale && '\0' != *bytelocale) {
    testcase("locale: a pattern's classes are the same in every locale", patternlocale);
  }
  testcase("numstr: a number's text is JavaScript's, in any locale", numberwritten);
  testcase("parse: a number is read with '.', in any locale", numberread);
  testcase("parse: a number is spelled as JSON spells it", numbergrammar);
  testcase("numstr: a number that is not finite is null", numbernotfinite);

  testcase("ext capabilities", extcapabilities);
  testcase("ext ctxargs", [&E] { E.runset(E.set("ctxargs"), FIBSHIFTED); });
  testcase("ext fn", [&E] { E.runset(E.set("fn"), FIB); });
  testcase("ext wait", [&E] { E.runset(E.set("wait"), FIB); });

  testcase("a waiting entry that passes fails the set", extstalewait);
  testcase("the wait flag holds an entry by id", extwaitflagholds);
  testcase("the wait flag fails when its entry passes", extwaitflagstale);
  testcase("the wait flag must name an entry", extwaitflagnames);
  testcase("a wait needs a cause", extwaitcause);
  testcase("wait and fn are unknown fields unless required", extunrequired);
  testcase("an unknown fn is a spec error", extunknownfn);
  testcase("ctx with args needs ctxargs, and never takes in", extctxargs);
  testcase("a legacy spec ignores fn and wait", extlegacy);
  testcase("a raising hook is the entry's error, not the set's", exthook);
  testcase("a waiting entry holds a hook's error raised before the subject starts",
           extprestartwait);
  testcase("fn needs no default subject, but an entry without fn does", extfnnodefault);
  testcase("a wait is found by an id the entry owns, never an inherited one", extownid);
  testcase("all reports every failure at once", extall);

  std::cout << "\n" << PASSCOUNT << " passed, " << FAILCOUNT << " failed\n";

  return 0 == FAILCOUNT ? 0 : 1;
}
