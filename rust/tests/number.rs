// RUN: cargo test --test number

use voxgig_omni::{jsonstr, parse, Json};

// JSON spells a number one way: an optional '-', a whole part with no leading
// zero, an optional fraction, an optional exponent. str::parse reads more than
// that, so the texts it would take are named here.
#[test]
fn number_is_spelled_as_json_spells_it() {
    let refused = [
        "+1", "01", "-01", "1.", ".5", "-.5", "+.5", "1.e5", "00", "-00", "0.", "1e", "1e+", "-",
        "+", ".", "--1", "0x10", "1_0", "1-2", "1.2.3", "1e1.5", "1.5.", "Infinity", "-Infinity",
        "NaN", "inf", "nan", "\u{663}",
    ];
    let taken: Vec<&str> = refused
        .iter()
        .filter(|text| parse(&format!("[{}]", text)).is_ok())
        .copied()
        .collect();
    assert!(taken.is_empty(), "omni: read as a number: {}", taken.join(" "));

    let read = [
        ("0", 0.0),
        ("-0", 0.0),
        ("10", 10.0),
        ("1.5", 1.5),
        ("-2.25", -2.25),
        ("0.5", 0.5),
        ("1e5", 100000.0),
        ("1E+5", 100000.0),
        ("1e05", 100000.0),
        ("-1.25e-3", -0.00125),
        ("0e0", 0.0),
        ("0.0e-0", 0.0),
        ("1.0", 1.0),
        ("123456.789", 123456.789),
        ("1.0000000000000000000000000000000000000000000000000000000000000000000000", 1.0),
        ("0.0000000000000000000000000000000000000000000000000000000000000000000001", 1e-70),
    ];
    for (text, want) in read {
        let json = format!("[{}]", text);
        match parse(&json) {
            Ok(Json::List(list)) => match list.as_slice() {
                [Json::Num(got)] if *got == want => {}
                _ => panic!("omni: {} was read as {}", json, jsonstr(&Json::List(list))),
            },
            other => panic!("omni: {} was read as {:?}", json, other),
        }
    }

    assert_eq!("[null]", jsonstr(&parse("[1e999]").unwrap()));
}
