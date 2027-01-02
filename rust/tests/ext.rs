// RUN: cargo test --test ext
//
// The capability suite: spec/ext.json requires ctxargs, fn and wait, and
// every port that carries them runs it, beside the runner flag `all`.

mod common;

use std::cell::Cell;
use std::path::PathBuf;
use std::rc::Rc;
use std::time::{Duration, Instant};

use common::{fib, fibinfo, fibrange, fibseq};
use voxgig_omni::{
    checkpattern, jsonstr, loadspec, make_runner, matchval, parse, Flags, Json, OmniError,
    Provider, Regex, RunPack, SpecRef, Subject, CAPABILITIES,
};

fn specfile(name: &str) -> String {
    let mut dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"));

    for _step in 0..8 {
        let cand = dir.join("spec").join(name);
        if cand.exists() {
            return cand.to_string_lossy().to_string();
        }
        dir = match dir.parent() {
            Some(parent) => parent.to_path_buf(),
            None => break,
        };
    }

    panic!("omni: spec not found: {}", name);
}

// The pattern pins reach matchval and checkpattern through these subjects,
// which count their calls so that the suite can tell a skipped entry.
thread_local! {
    static PATTERNCALLS: Cell<usize> = const { Cell::new(0) };
}

fn matchvalsubject(args: &[Json]) -> Result<Json, String> {
    PATTERNCALLS.with(|calls| calls.set(calls.get() + 1));
    match args {
        [want, base] => Ok(Json::Bool(matchval(want, base))),
        _ => Err("matchval: not a want and a value".to_string()),
    }
}

fn checkpatternsubject(args: &[Json]) -> Result<Json, String> {
    PATTERNCALLS.with(|calls| calls.set(calls.get() + 1));
    match args {
        [Json::Str(source)] => Ok(Json::Str(checkpattern(source).unwrap_or_default())),
        _ => Err("checkpattern: not a source".to_string()),
    }
}

fn patternentries(val: &Json) -> usize {
    match val {
        Json::Map(map) => {
            let named = matches!(map.get("fn"), Some(Json::Str(name)) if "matchval" == name || "checkpattern" == name);
            usize::from(named) + map.values().map(patternentries).sum::<usize>()
        }
        Json::List(list) => list.iter().map(patternentries).sum(),
        _ => 0,
    }
}

fn fibprovider() -> Provider {
    Provider {
        subject: Some(Rc::new(|name: &str| -> Option<Subject> {
            match name {
                "fib" => Some(Rc::new(|args: &[Json]| fib(&args[0]))),
                "fibseq" => Some(Rc::new(|args: &[Json]| fibseq(&args[0]))),
                "fibrange" => Some(Rc::new(|args: &[Json]| fibrange(&args[0], &args[1]))),
                "fibinfo" => Some(Rc::new(|args: &[Json]| fibinfo(&args[0]))),
                "matchval" => Some(Rc::new(matchvalsubject)),
                "checkpattern" => Some(Rc::new(checkpatternsubject)),
                _ => None,
            }
        })),
        contextify: Some(Rc::new(|val: Json| match val {
            Json::Map(mut map) => {
                map.insert("mark".to_string(), Json::str("CTX"));
                Json::Map(map)
            }
            other => other,
        })),
        ..Provider::default()
    }
}

fn fibsubject() -> Subject {
    Rc::new(|args: &[Json]| fib(&args[0]))
}

// The ctxargs subject: the context comes first, and must arrive
// contextified with its client attached.
fn fibshifted() -> Subject {
    Rc::new(|args: &[Json]| {
        let arg = |at: usize| args.get(at).cloned().unwrap_or(Json::Absent);
        let ctx = arg(0);
        if Some("CTX") != ctx.get("mark").asstr() || ctx.get("client").isnone() {
            return Err("fib: context not delivered".to_string());
        }
        let shift = ctx.get("shift").asnum().unwrap_or(0.0);
        let shifted = |val: Json| match val.asnum() {
            Some(num) => Json::Num(num + shift),
            None => val,
        };
        fibrange(&shifted(arg(1)), &shifted(arg(2)))
    })
}

fn runner<S: Into<SpecRef>>(spec: S) -> RunPack {
    let runner = make_runner(spec, fibprovider()).expect("runner");
    runner.runner("fib", None).expect("spec")
}

fn jsonof(text: &str) -> Json {
    parse(text).expect("json")
}

fn v1(requires: &[&str], set: &str) -> Json {
    let caps = requires.iter().map(|cap| Json::str(cap)).collect();
    Json::map(vec![
        (
            "OMNI",
            Json::map(vec![
                ("version", Json::Num(1.0)),
                ("requires", Json::list(caps)),
            ]),
        ),
        (
            "fib",
            Json::map(vec![("g", Json::map(vec![("set", jsonof(set))]))]),
        ),
    ])
}

fn waitflag(text: &str) -> Flags {
    Flags {
        wait: Some(jsonof(text)),
        ..Flags::default()
    }
}

fn refuses(result: Result<(), OmniError>, pattern: &str) {
    match result {
        Ok(()) => panic!("omni: expected a failure matching: {}", pattern),
        Err(err) => assert!(
            Regex::new(pattern).expect("regex").is_match(&err.message),
            "omni: expected a failure matching: {}\ngot: {}",
            pattern,
            err.message
        ),
    }
}

#[test]
fn ext_capabilities() {
    for cap in ["ctxargs", "fn", "wait"] {
        assert!(CAPABILITIES.contains(&cap), "{}", cap);
    }
}

#[test]
fn ext_ctxargs() {
    let pack = runner(specfile("ext.json"));
    pack.runset(&pack.set("ctxargs"), Some(&fibshifted()))
        .expect("ctxargs");
}

#[test]
fn ext_fn() {
    let pack = runner(specfile("ext.json"));
    pack.runset(&pack.set("fn"), Some(&fibsubject())).expect("fn");
}

#[test]
fn ext_wait() {
    let pack = runner(specfile("ext.json"));
    pack.runset(&pack.set("wait"), Some(&fibsubject()))
        .expect("wait");
}

#[test]
fn ext_pattern() {
    let runner = make_runner(specfile("ext.json"), fibprovider()).expect("runner");
    let pack = runner.runner("pattern", None).expect("spec");
    let groups = match &pack.spec {
        Json::Map(groups) => groups,
        other => panic!("omni: the pattern section is no map: {}", other),
    };

    PATTERNCALLS.with(|calls| calls.set(0));
    for (name, group) in groups {
        if let Err(err) = pack.runset(group, None) {
            panic!("group {}: {}", name, err);
        }
    }

    let entries = patternentries(&loadspec(specfile("ext.json").into()).expect("spec"));
    assert!(0 < entries);
    assert_eq!(entries, PATTERNCALLS.with(Cell::get));
}

#[test]
fn ext_runner_a_waiting_entry_that_passes_fails_the_set() {
    let pack = runner(v1(
        &["wait"],
        r#"[{"in":5,"out":5,"wait":{"cause":"gone#1"}}]"#,
    ));
    refuses(
        pack.runset(&pack.set("g"), Some(&fibsubject())),
        r"\[0\]: stale wait: gone#1",
    );
}

#[test]
fn ext_runner_the_wait_flag_holds_an_entry_by_id() {
    let pack = runner(v1(&[], r#"[{"id":"a","in":6,"out":9},{"in":7,"out":13}]"#));
    let flags = waitflag(r#"{"a":{"cause":"flag#1"}}"#);
    pack.runsetflags(&pack.set("g"), &flags, Some(&fibsubject()))
        .expect("held");
}

#[test]
fn ext_runner_the_wait_flag_fails_when_its_entry_passes() {
    let pack = runner(v1(&[], r#"[{"id":"a","in":6,"out":8}]"#));
    let flags = waitflag(r#"{"a":{"cause":"flag#1"}}"#);
    refuses(
        pack.runsetflags(&pack.set("g"), &flags, Some(&fibsubject())),
        "stale wait: flag#1",
    );
}

#[test]
fn ext_runner_the_wait_flag_must_name_an_entry() {
    let pack = runner(v1(&[], r#"[{"id":"a","in":6,"out":8}]"#));
    let flags = waitflag(r#"{"zz":{"cause":"c"}}"#);
    refuses(
        pack.runsetflags(&pack.set("g"), &flags, Some(&fibsubject())),
        "wait names no entry: zz",
    );
}

#[test]
fn ext_runner_a_wait_needs_a_cause() {
    let pack = runner(v1(&["wait"], r#"[{"in":6,"out":9,"wait":{}}]"#));
    refuses(
        pack.runset(&pack.set("g"), Some(&fibsubject())),
        "entry wait has no cause",
    );
}

#[test]
fn ext_runner_wait_and_fn_are_unknown_fields_unless_required() {
    let waits = runner(v1(&[], r#"[{"in":6,"out":9,"wait":{"cause":"c"}}]"#));
    refuses(
        waits.runset(&waits.set("g"), Some(&fibsubject())),
        "unknown entry field: wait",
    );
    let fns = runner(v1(&[], r#"[{"fn":"fib","in":6,"out":8}]"#));
    refuses(
        fns.runset(&fns.set("g"), Some(&fibsubject())),
        "unknown entry field: fn",
    );
}

#[test]
fn ext_runner_an_unknown_fn_is_a_spec_error() {
    let pack = runner(v1(&["fn"], r#"[{"fn":"nope","in":6,"out":8}]"#));
    refuses(
        pack.runset(&pack.set("g"), Some(&fibsubject())),
        "unknown fn: nope",
    );
}

#[test]
fn ext_runner_ctx_with_args_needs_ctxargs_and_never_takes_in() {
    let noctxargs = runner(v1(
        &[],
        r#"[{"ctx":{"shift":0},"args":[0,1],"out":[0,1]}]"#,
    ));
    refuses(
        noctxargs.runset(&noctxargs.set("g"), Some(&fibshifted())),
        "more than one of in, args, ctx",
    );
    let within = runner(v1(&["ctxargs"], r#"[{"in":1,"ctx":{"shift":0},"out":[0]}]"#));
    refuses(
        within.runset(&within.set("g"), Some(&fibshifted())),
        "entry has in beside args or ctx",
    );
}

#[test]
fn ext_runner_a_legacy_spec_ignores_fn_and_wait() {
    let pack = runner(jsonof(
        r#"{"fib":{"g":{"set":[{"in":6,"out":8,"fn":"nope","wait":{"cause":"c"}}]}}}"#,
    ));
    pack.runset(&pack.set("g"), Some(&fibsubject()))
        .expect("legacy");
}

#[test]
fn ext_runner_fn_needs_no_default_subject_but_an_entry_without_fn_does() {
    let fibxonly = || Provider {
        subject: Some(Rc::new(|name: &str| -> Option<Subject> {
            if "fibx" == name {
                Some(fibsubject())
            } else {
                None
            }
        })),
        ..Provider::default()
    };
    let run = |spec: Json| {
        let runner = make_runner(spec, fibxonly()).expect("runner");
        runner.runner("fib", None).expect("spec")
    };

    let named = run(v1(&["fn"], r#"[{"fn":"fibx","in":6,"out":8}]"#));
    named.runset(&named.set("g"), None).expect("fn");

    let unnamed = run(v1(
        &["fn"],
        r#"[{"fn":"fibx","in":6,"out":8},{"in":6,"out":8}]"#,
    ));
    refuses(
        unnamed.runset(&unnamed.set("g"), None),
        r"^omni: no test subject for: fib$",
    );

    let legacy = run(v1(&[], r#"[{"in":6,"out":8}]"#));
    refuses(
        legacy.runset(&legacy.set("g"), None),
        r"^omni: no test subject for: fib$",
    );
}

#[test]
fn ext_runner_a_wait_is_found_by_an_id_the_entry_owns_never_an_inherited_one() {
    let pack = runner(v1(
        &[],
        r#"[{"id":"constructor","in":6,"out":8},{"id":"toString","in":7,"out":13}]"#,
    ));
    pack.runset(&pack.set("g"), Some(&fibsubject()))
        .expect("plain");
    pack.runsetflags(&pack.set("g"), &waitflag("{}"), Some(&fibsubject()))
        .expect("empty wait flag");
}

#[test]
fn ext_runner_all_reports_every_failure_at_once() {
    let pack = runner(v1(
        &[],
        r#"[{"in":5,"out":6},{"in":6,"out":8},{"in":7,"out":14}]"#,
    ));
    let flags = Flags {
        all: true,
        ..Flags::default()
    };
    refuses(
        pack.runsetflags(&pack.set("g"), &flags, Some(&fibsubject())),
        r"^omni: fib: 2 of 3 entries failed\n[\s\S]*fib\[0\]: result mismatch[\s\S]*fib\[2\]: result mismatch",
    );
    refuses(
        pack.runset(&pack.set("g"), Some(&fibsubject())),
        r"^omni: fib\[0\]: result mismatch",
    );
}

const OUTSIDE: &str = "pattern outside the subset: ";
const LAZY: &str = "a lazy quantifier (the greedy one matches the same texts)";
const NOCOUNT: &str = "a { that opens no count (write \\{)";

#[test]
fn ext_runner_an_entry_whose_want_is_a_pattern_outside_the_subset_fails_with_the_gates_sentence() {
    let pack = runner(v1(
        &[],
        r#"[{"in":-3,"err":"/index+?/"},{"in":5,"out":5,"match":{"out":"/5{,2}/"}},{"in":6,"out":8}]"#,
    ));
    let lazy = format!(
        "omni: fib[0]: {OUTSIDE}{LAZY} at 6: /index+?/\n  entry:    {}",
        r#"{"err":"/index+?/","in":-3,"out":"__NULL__"}"#
    );
    let count = format!(
        "omni: fib[1]: {OUTSIDE}{NOCOUNT} at 1: /5{{,2}}/\n  entry:    {}",
        r#"{"in":5,"match":{"out":"/5{,2}/"},"out":5}"#
    );

    let flags = Flags {
        all: true,
        ..Flags::default()
    };
    let every = pack
        .runsetflags(&pack.set("g"), &flags, Some(&fibsubject()))
        .expect_err("two entries fail");
    assert_eq!(
        format!("omni: fib: 2 of 3 entries failed\n{lazy}\n{count}"),
        every.message
    );

    let first = pack
        .runset(&pack.set("g"), Some(&fibsubject()))
        .expect_err("the first entry fails");
    assert_eq!(lazy, first.message);
}

fn found(want: &str, text: &str) -> bool {
    matchval(&Json::str(want), &Json::str(text))
}

#[test]
fn pattern_matchval_answers_no_for_a_pattern_outside_the_subset() {
    let lazy = format!("{OUTSIDE}{LAZY} at 2: /a+?/");
    let count = format!("{OUTSIDE}{NOCOUNT} at 1: /a{{,3}}/");

    assert!(!found("/a+?/", "aa"));
    assert!(!found("/a{,3}/", "a{,3}"));
    assert_eq!(Some(lazy.clone()), checkpattern("a+?"));
    assert_eq!(Some(count.clone()), checkpattern("a{,3}"));
    assert_eq!(Some(lazy), Regex::new("a+?").err());
    assert_eq!(Some(count), Regex::new("a{,3}").err());
}

#[test]
fn pattern_equality_and_the_form_of_a_want_come_before_the_gate() {
    assert!(found("/a+?/", "/a+?/"));
    assert!(found("a+?", "xA+?x"));
    assert!(found("/a\n+?/", "x/A\n+?/x"));
    assert!(found("/a\r+?/", "x/A\r+?/x"));
    assert!(found("/a\u{2028}+?/", "x/A\u{2028}+?/x"));
    assert!(found("/a\u{2029}+?/", "x/A\u{2029}+?/x"));
    assert!(found("//", "a//b"));
}

#[test]
fn pattern_a_want_that_is_a_mark_stands_for_null_and_is_no_text() {
    let none = [Json::Null, Json::Absent, Json::str("__NULL__")];
    let some = [
        Json::str(""),
        Json::str("null"),
        Json::str("a __null__ b"),
        Json::str("a __undef__ b"),
        Json::Num(0.0),
        Json::Bool(false),
    ];

    for want in none.iter().chain([&Json::str("__UNDEF__")]) {
        for base in &none {
            assert!(matchval(want, base), "{want:?} in {base:?}");
        }
        for base in &some {
            assert!(!matchval(want, base), "{want:?} in {base:?}");
        }
    }
    assert!(!matchval(&Json::Null, &Json::str("__UNDEF__")));
}

#[test]
fn pattern_checkpattern_answers_with_nothing_or_one_sentence() {
    assert_eq!(None, checkpattern("a+"));
    assert_eq!(
        Some(format!("{OUTSIDE}an empty pattern at 0: //")),
        checkpattern("")
    );
    assert!(Regex::new("a+").is_ok_and(|regex| regex.is_match("caab")));
}

#[test]
fn pattern_a_count_and_a_nesting_are_held_at_their_bounds_whatever_the_digits() {
    for source in [
        "a{0999}",
        "a{1000}",
        "a{0,1000}",
        "a{1000,}",
        "((a{10}){10}){10}",
        "(a{0}){1000}",
        "(a{1000}){0}",
        "(a?){1000}",
        "(a{1000})*",
        "\\xff",
        "\\uffff",
        "\\u0000",
        "[\\x00-\\uffff]",
        "\\ud7ff\\ue000",
    ] {
        assert_eq!(None, checkpattern(source), "{source}");
    }
    for source in [
        "a{1001}",
        "a{01000}",
        "a{1000,1001}",
        "a{4294967297}",
        "a{18446744073709551617}",
        "a{99999999999999999999}",
    ] {
        assert_eq!(
            Some(format!("{OUTSIDE}a count past 1000 at 1: /{source}/")),
            checkpattern(source)
        );
    }
    assert_eq!(
        Some(format!("{OUTSIDE}a count out of order at 1: /a{{2,1}}/")),
        checkpattern("a{2,1}")
    );
    for source in ["((a{10}){10}){11}", "(a{2}){501}"] {
        assert_eq!(
            Some(format!(
                "{OUTSIDE}counts that multiply past 1000 at 0: /{source}/"
            )),
            checkpattern(source)
        );
    }

    let nest = |open: &str, depth: usize| format!("{}a{}", open.repeat(depth), ")".repeat(depth));
    assert_eq!(None, checkpattern(&nest("(", 50)));
    assert_eq!(None, checkpattern(&nest("(?:", 50)));
    assert_eq!(
        Some(format!(
            "{OUTSIDE}groups nested past 50 at 50: /{}/",
            nest("(", 51)
        )),
        checkpattern(&nest("(", 51))
    );

    let long = "a".repeat(70000);
    assert_eq!(None, checkpattern(&format!("{long}b")));
    assert_eq!(
        Some(format!("{OUTSIDE}{LAZY} at 70001: /{long}+?/")),
        checkpattern(&format!("{long}+?"))
    );

    let text = format!("a{}b", "x".repeat(1000));
    assert!(found("/^a[^b]{1000}b$/", &text));
    assert!(!found("/^a[^b]{999}b$/", &text));
    assert!(found("/^(?:ax*)+b$/", &text));
}

// A matcher that recurses on the text, or tries each way in turn, does not
// end here: the text is read once, whatever the pattern.
#[test]
fn pattern_a_long_text_is_read_in_one_pass() {
    let text = format!("a{}b", "x".repeat(1_000_000));
    let started = Instant::now();

    for (want, expected) in [
        ("/^a.*b$/", true),
        ("/(a|x)*b/", true),
        ("/^[^b]*b$/", true),
        ("/^(ax*)+b$/", true),
        ("/^a(x|y)*b$/", true),
        ("/\\d/", false),
        ("/^a[\\s\\S]*b$/", true),
        ("/^a.*c$/", false),
    ] {
        assert_eq!(expected, found(want, &text), "{want}");
    }

    let took = started.elapsed();
    assert!(took < Duration::from_secs(30), "omni: took {:?}", took);
}

#[test]
fn keys_jsonstr_writes_the_keys_of_a_map_in_the_order_of_their_code_units() {
    let keys = [
        "b",
        "a",
        "\u{ffee}",
        "\u{1f600}",
        "10",
        "9",
        "\u{e9}",
        "e\u{301}",
        "Z",
    ];
    let map = Json::map(keys.iter().map(|key| (*key, Json::Num(1.0))).collect());

    assert_eq!(
        "{\"10\":1,\"9\":1,\"Z\":1,\"a\":1,\"b\":1,\"e\u{301}\":1,\"\u{e9}\":1,\"\u{1f600}\":1,\"\u{ffee}\":1}",
        jsonstr(&map)
    );
}
