// RUN: cargo test --test number

use voxgig_omni::{jsonstr, numstr, parse, Json};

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

// A number's text is JavaScript's String(val), which the canonical writes.
#[test]
fn number_text_is_javascripts() {
    let cases = [
        (0.1, "0.1"),
        (1.5, "1.5"),
        (-2.25, "-2.25"),
        (0.1 + 0.2, "0.30000000000000004"),
        (123456.789, "123456.789"),
        (12345678.9, "12345678.9"),
        (0.05, "0.05"),
        (0.000001, "0.000001"),
        (1e-7, "1e-7"),
        (-1.5e-10, "-1.5e-10"),
        (1e21, "1e+21"),
        (1e23, "1e+23"),
        (-1e30, "-1e+30"),
        (123456789012345680000.0, "123456789012345680000"),
        (999999999999999900000.0, "999999999999999900000"),
        (9007199254740992.0, "9007199254740992"),
        (9007199254740994.0, "9007199254740994"),
        (5e-324, "5e-324"),
        (1e-323, "1e-323"),
        (1.7976931348623157e308, "1.7976931348623157e+308"),
        (7.120236347223045e-307, "7.120236347223045e-307"),
        // A tie between the nearest texts: the even one.
        (2.9802322387695312e-8, "2.9802322387695312e-8"),
        (1000000000000000.25, "1000000000000000.2"),
        (5.0, "5"),
        (-0.0, "0"),
        (f64::INFINITY, "null"),
        (f64::NEG_INFINITY, "null"),
        (f64::NAN, "null"),
    ];

    for (val, want) in cases {
        assert_eq!(want, numstr(val));
    }

    let list = Json::List(vec![Json::Num(0.1), Json::Num(1e-7), Json::Num(1e21), Json::Num(-1.5e300)]);
    assert_eq!("[0.1,1e-7,1e+21,-1.5e+300]", jsonstr(&list));
}
