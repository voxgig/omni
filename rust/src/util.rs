
use crate::json::Json;

pub const NULLMARK: &str = "__NULL__"; // Value is JSON null.
pub const UNDEFMARK: &str = "__UNDEF__"; // Value is not present.
pub const EXISTSMARK: &str = "__EXISTS__"; // Value exists (not undefined).

/// Deep copy a JSON value.
pub fn clone(val: &Json) -> Json {
    val.clone()
}

/// Read a value by path. Returns `Json::Absent` when any step is missing.
pub fn getpath(val: &Json, path: &[String]) -> Json {
    let mut current = val.clone();

    for part in path {
        current = match &current {
            Json::List(list) => match part.parse::<usize>() {
                Ok(index) if index < list.len() => list[index].clone(),
                _ => return Json::Absent,
            },
            Json::Map(map) => match map.get(part) {
                Some(entry) => entry.clone(),
                None => return Json::Absent,
            },
            _ => return Json::Absent,
        };
    }

    current
}

/// Depth-first walk: children first, then the containing node. `apply` may
/// replace the value.
pub fn walk(val: &Json, apply: &dyn Fn(&Json, &[String]) -> Json) -> Json {
    walkdown(val, apply, &[])
}

fn walkdown(val: &Json, apply: &dyn Fn(&Json, &[String]) -> Json, path: &[String]) -> Json {
    let next = match val {
        Json::List(list) => {
            let mut out = Vec::with_capacity(list.len());
            for (index, entry) in list.iter().enumerate() {
                let mut childpath = path.to_vec();
                childpath.push(index.to_string());
                out.push(walkdown(entry, apply, &childpath));
            }
            Json::List(out)
        }
        Json::Map(map) => {
            let mut out = std::collections::BTreeMap::new();
            for (key, entry) in map.iter() {
                let mut childpath = path.to_vec();
                childpath.push(key.clone());
                out.insert(key.clone(), walkdown(entry, apply, &childpath));
            }
            Json::Map(out)
        }
        other => other.clone(),
    };

    apply(&next, path)
}

/// Deep structural equality: numbers by value, bools never numbers.
pub fn deepequal(a: &Json, b: &Json) -> bool {
    match (a, b) {
        (Json::Absent, Json::Absent) => true,
        (Json::Null, Json::Null) => true,
        (Json::Bool(x), Json::Bool(y)) => x == y,
        (Json::Num(x), Json::Num(y)) => x == y || (x.is_nan() && y.is_nan()),
        (Json::Str(x), Json::Str(y)) => x == y,
        (Json::List(x), Json::List(y)) => {
            x.len() == y.len() && x.iter().zip(y.iter()).all(|(xe, ye)| deepequal(xe, ye))
        }
        (Json::Map(x), Json::Map(y)) => {
            x.len() == y.len()
                && x.iter()
                    .all(|(key, val)| y.get(key).map(|other| deepequal(val, other)).unwrap_or(false))
        }
        _ => false,
    }
}

pub fn numstr(val: f64) -> String {
    if val.is_nan() || val.is_infinite() {
        return "null".to_string();
    }
    if val == val.trunc() && val.abs() < 9007199254740992.0 {
        return format!("{}", val as i64);
    }
    jsnum(val)
}

/// The fewest digits that read back as `mag`, and where the point falls among
/// them. Rust's own shortest text takes the larger of two that are equally
/// near, where JavaScript takes the even one, and `{:.N e}` rounds to even.
fn shortest(mag: f64) -> (String, i32) {
    let read = |mant: u64, scale: i32| format!("{}e{}", mant, scale).parse::<f64>().unwrap_or(f64::NAN);
    let mut mant = 0u64;
    let mut scale = 0i32;

    for prec in 0..17usize {
        let text = format!("{:.*e}", prec, mag);
        let (mantissa, exp) = text.split_once('e').unwrap_or((&text, "0"));
        mant = mantissa
            .bytes()
            .filter(u8::is_ascii_digit)
            .fold(0, |sum, digit| sum * 10 + u64::from(digit - b'0'));
        scale = exp.parse::<i32>().unwrap_or(0) - prec as i32;

        let got = read(mant, scale);
        if got == mag {
            break;
        }
        // The doubles below a power of two lie closer than those above it, so
        // the text one step the other way may read back where the nearest does not.
        let other = if got < mag { mant + 1 } else { mant - 1 };
        if read(other, scale) == mag {
            mant = other;
            break;
        }
    }

    let digits = mant.to_string();
    let point = scale + digits.len() as i32;
    (digits.trim_end_matches('0').to_string(), point)
}

/// Lay a number out as JavaScript's `String(val)` does.
fn jsnum(val: f64) -> String {
    let (digits, point) = shortest(val.abs());
    let count = digits.len() as i32;
    let sign = if val < 0.0 { "-" } else { "" };

    if count <= point && point <= 21 {
        return format!("{}{}{}", sign, digits, "0".repeat((point - count) as usize));
    }
    if 0 < point && point <= 21 {
        let (whole, frac) = digits.split_at(point as usize);
        return format!("{}{}.{}", sign, whole, frac);
    }
    if -6 < point && point <= 0 {
        return format!("{}0.{}{}", sign, "0".repeat(-point as usize), digits);
    }

    let (head, rest) = digits.split_at(1);
    let mark = if point < 1 { "e-" } else { "e+" };
    if rest.is_empty() {
        return format!("{}{}{}{}", sign, head, mark, (point - 1).abs());
    }
    format!("{}{}.{}{}{}", sign, head, rest, mark, (point - 1).abs())
}

/// Render a string as a JSON string literal.
pub fn quote(val: &str) -> String {
    let mut out = String::from("\"");
    for char in val.chars() {
        match char {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            _ => {
                if (char as u32) < 0x20 {
                    out.push_str(&format!("\\u{:04x}", char as u32));
                } else {
                    out.push(char);
                }
            }
        }
    }
    out.push('"');
    out
}

/// Compact JSON text with map keys sorted, identical in every port.
pub fn jsonstr(val: &Json) -> String {
    match val {
        Json::Absent => "undefined".to_string(),
        Json::Null => "null".to_string(),
        Json::Bool(flag) => (if *flag { "true" } else { "false" }).to_string(),
        Json::Num(num) => numstr(*num),
        Json::Str(text) => quote(text),
        Json::List(list) => {
            let parts: Vec<String> = list.iter().map(jsonstr).collect();
            format!("[{}]", parts.join(","))
        }
        Json::Map(map) => {
            // BTreeMap orders keys by code point, which puts a key past the
            // BMP after every other; JavaScript orders them by UTF-16 unit.
            let mut entries: Vec<(&String, &Json)> = map.iter().collect();
            entries.sort_by(|(a, _), (b, _)| a.encode_utf16().cmp(b.encode_utf16()));
            let parts: Vec<String> = entries
                .iter()
                .map(|(key, entry)| format!("{}:{}", quote(key), jsonstr(entry)))
                .collect();
            format!("{{{}}}", parts.join(","))
        }
    }
}

/// Strings verbatim, everything else as compact JSON.
pub fn stringify(val: &Json) -> String {
    match val {
        Json::Str(text) => text.clone(),
        other => jsonstr(other),
    }
}

/// Render a path as a dotted string.
pub fn pathify(path: &[String]) -> String {
    path.join(".")
}
