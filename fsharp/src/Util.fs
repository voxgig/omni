// Omni internal JSON utilities.
//
// Self-contained by design: the omni runner must be able to test *any*
// library, including libraries that provide these same operations.

namespace Voxgig.Omni

open System
open System.Collections.Generic
open System.Globalization
open System.Text
open System.Text.Json
open System.Text.RegularExpressions

/// Absence, as distinct from a JSON null.
[<Sealed>]
type Absent private () =
    static member val Mark = Absent()
    override _.ToString() = "ABSENT"

module Util =

    /// Value is JSON null.
    [<Literal>]
    let NULLMARK = "__NULL__"

    /// Value is not present.
    [<Literal>]
    let UNDEFMARK = "__UNDEF__"

    /// Value exists.
    [<Literal>]
    let EXISTSMARK = "__EXISTS__"

    let (|JMap|_|) (value: obj) =
        match value with
        | :? IDictionary<string, obj> as map -> Some map
        | _ -> None

    let (|JList|_|) (value: obj) =
        match value with
        | :? IList<obj> as list -> Some list
        | _ -> None

    /// A JSON number? Booleans are not numbers.
    let (|JNum|_|) (value: obj) =
        match value with
        | :? double
        | :? int64
        | :? int
        | :? int16
        | :? sbyte
        | :? uint32
        | :? uint16
        | :? byte -> Some(Convert.ToDouble(value, CultureInfo.InvariantCulture))
        // By its own digits: 0.1f is 0.1, not 0.10000000149011612, and a
        // conversion of the other two can miss the nearest double.
        | :? single
        | :? decimal
        | :? uint64 ->
            let digits = (value :?> IFormattable).ToString(null, CultureInfo.InvariantCulture)
            Some(Double.Parse(digits, CultureInfo.InvariantCulture))
        | _ -> None

    /// A map (JSON object)?
    let ismap (value: obj) = (|JMap|_|) value |> Option.isSome

    /// A list (JSON array)?
    let islist (value: obj) = (|JList|_|) value |> Option.isSome

    /// A container (map or list)?
    let isnode (value: obj) = ismap value || islist value

    /// Absent (no value at all)?
    let isabsent (value: obj) = value :? Absent

    let isnum (value: obj) = (|JNum|_|) value |> Option.isSome

    /// Deep copy a JSON value.
    let rec clone (value: obj) : obj =
        match value with
        | JList list -> List<obj>(Seq.map clone list)
        | JMap map ->
            let out = Dictionary<string, obj>()

            for entry in map do
                out[entry.Key] <- clone entry.Value

            out
        | _ -> value

    /// Read a value by path. Returns Absent when a step is missing.
    let rec getpath (value: obj) (path: string list) : obj =
        match path, value with
        | [], _ -> value
        | part :: rest, JList list ->
            match Int32.TryParse(part, NumberStyles.Integer, CultureInfo.InvariantCulture) with
            | true, index when 0 <= index && index < list.Count -> getpath list[index] rest
            | _ -> Absent.Mark
        | part :: rest, JMap map ->
            match map.TryGetValue part with
            | true, child -> getpath child rest
            | _ -> Absent.Mark
        | _ -> Absent.Mark

    /// Depth-first walk: children first, then the containing node.
    let walk (value: obj) (apply: obj -> string list -> obj) : obj =
        let rec down (value: obj) (path: string list) : obj =
            match value with
            | JList list ->
                for index in 0 .. list.Count - 1 do
                    list[index] <- down list[index] (path @ [ string index ])
            | JMap map ->
                for key in List.ofSeq map.Keys do
                    map[key] <- down map[key] (path @ [ key ])
            | _ -> ()

            apply value path

        down value []

    /// Deep structural equality: numbers by value, bools never numbers.
    let rec deepequal (a: obj) (b: obj) : bool =
        match a, b with
        | _ when Object.ReferenceEquals(a, b) -> true
        | JNum anum, JNum bnum -> anum = bnum || (Double.IsNaN anum && Double.IsNaN bnum)
        | JList alist, JList blist -> alist.Count = blist.Count && Seq.forall2 deepequal alist blist
        | JMap amap, JMap bmap ->
            amap.Count = bmap.Count
            && amap
               |> Seq.forall (fun entry ->
                   match bmap.TryGetValue entry.Key with
                   | true, value -> deepequal entry.Value value
                   | _ -> false)
        | _ -> Object.Equals(a, b)

    // "R" gives the fewest digits that read back, laid out as 1E-07 and
    // 1E+21: JavaScript's String(val) lays the same digits out its own way.
    let private jsnum (value: double) : string =
        let text = Math.Abs(value).ToString("R", CultureInfo.InvariantCulture)
        let mark = text.IndexOf 'E'
        let mantissa = if 0 > mark then text else text.Substring(0, mark)

        let exp =
            if 0 > mark then
                0
            else
                Int32.Parse(text.Substring(mark + 1), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture)

        let dot = mantissa.IndexOf '.'
        let whole = if 0 > dot then mantissa.Length else dot
        let all = mantissa.Replace(".", "")
        let digits = all.TrimStart '0'
        let point = whole + exp - (all.Length - digits.Length)
        let digits = digits.TrimEnd '0'
        let count = digits.Length
        let sign = if value < 0.0 then "-" else ""

        if count <= point && point <= 21 then
            sign + digits + String('0', point - count)
        elif 0 < point && point <= 21 then
            sign + digits.Substring(0, point) + "." + digits.Substring point
        elif -6 < point && point <= 0 then
            sign + "0." + String('0', -point) + digits
        else
            let fraction = if 1 < count then "." + digits.Substring 1 else ""
            let power = if point < 1 then "e-" else "e+"
            sign + digits.Substring(0, 1) + fraction + power + string (abs (point - 1))

    /// Render a number the same way in every port: 5.0 prints as 5.
    let numstr (value: double) : string =
        if Double.IsNaN value || Double.IsInfinity value then
            "null"
        elif value = Math.Truncate value && Math.Abs value < 9007199254740992.0 then
            (int64 value).ToString CultureInfo.InvariantCulture
        else
            jsnum value

    /// Render a string as a JSON string literal.
    let quote (text: string) : string =
        let out = StringBuilder("\"")

        let paired index =
            (Char.IsHighSurrogate text[index]
             && index + 1 < text.Length
             && Char.IsLowSurrogate text[index + 1])
            || (Char.IsLowSurrogate text[index]
                && 0 < index
                && Char.IsHighSurrogate text[index - 1])

        for index in 0 .. text.Length - 1 do
            match text[index] with
            | '"' -> out.Append "\\\""
            | '\\' -> out.Append "\\\\"
            | '\b' -> out.Append "\\b"
            | '\f' -> out.Append "\\f"
            | '\n' -> out.Append "\\n"
            | '\r' -> out.Append "\\r"
            | '\t' -> out.Append "\\t"
            | ch when ' ' > ch || (Char.IsSurrogate ch && not (paired index)) ->
                out.Append("\\u").Append((int ch).ToString("x4", CultureInfo.InvariantCulture))
            | ch -> out.Append ch
            |> ignore

        out.Append('"').ToString()

    /// Compact JSON text with map keys sorted, identical in every port.
    let jsonstr (value: obj) : string =
        // `seen` holds the ancestors of a value by reference, so a cycle
        // renders as "[Circular]" while a value shared by two siblings
        // renders in full.
        let seen = HashSet<obj>(HashIdentity.Reference)

        let rec text (value: obj) : string =
            match value with
            | null -> "null"
            | :? Absent -> "undefined"
            | :? bool as flag -> if flag then "true" else "false"
            | :? string as text -> quote text
            | JNum number -> numstr number
            | JList list -> guard value (fun () -> "[" + String.Join(",", Seq.map text list) + "]")
            | JMap map ->
                guard value (fun () ->
                    let keys = Array.ofSeq map.Keys
                    Array.Sort(keys, StringComparer.Ordinal)
                    let fields = keys |> Array.map (fun key -> quote key + ":" + text map[key])
                    "{" + String.Join(",", fields) + "}")
            | _ -> quote (string value)

        and guard (node: obj) (render: unit -> string) : string =
            if seen.Add node then
                let out = render ()
                seen.Remove node |> ignore
                out
            else
                quote "[Circular]"

        text value

    /// Strings verbatim, everything else as compact JSON.
    let stringify (value: obj) : string =
        match value with
        | :? string as text -> text
        | _ -> jsonstr value

    /// Render a path as a dotted string.
    let pathify (path: string list) : string = String.Join(".", path)

    // The reader refuses an escaped lone surrogate, which a .NET string can
    // hold and the canonical keeps.
    let private unescape (raw: string) : string =
        Regex.Replace(
            raw,
            @"\\(u[0-9a-fA-F]{4}|.)",
            fun (found: Match) ->
                match found.Value[1] with
                | 'b' -> "\b"
                | 'f' -> "\f"
                | 'n' -> "\n"
                | 'r' -> "\r"
                | 't' -> "\t"
                | 'u' -> string (char (Convert.ToInt32(found.Value.Substring 2, 16)))
                | ch -> string ch
        )

    let private readtext (reader: byref<Utf8JsonReader>) : string =
        try
            reader.GetString()
        with :? InvalidOperationException ->
            unescape (Encoding.UTF8.GetString reader.ValueSpan)

    // GetDouble rounds some ties of many digits up, and Double.Parse takes an
    // exponent written far out for zero or for infinite. It reads every number
    // right once the point stands before the first digit that counts.
    let private nearest (text: string) : double =
        let parts = text.TrimStart('-').Split('e', 'E')
        let whole = (parts[0] + ".").IndexOf '.'
        let all = parts[0].Replace(".", "")
        let digits = all.TrimStart '0'
        let written = if 1 < parts.Length then bigint.Parse(parts[1], CultureInfo.InvariantCulture) else 0I
        let exp = written + bigint (whole - all.Length + digits.Length)
        let size = Double.Parse("0." + digits + "e" + string exp, CultureInfo.InvariantCulture)
        if text.StartsWith '-' then -size else size

    let rec private read (reader: byref<Utf8JsonReader>) : obj =
        match reader.TokenType with
        | JsonTokenType.StartObject ->
            let map = Dictionary<string, obj>()

            while reader.Read() && JsonTokenType.EndObject <> reader.TokenType do
                let key = readtext &reader
                reader.Read() |> ignore
                map[key] <- read &reader

            map
        | JsonTokenType.StartArray ->
            let list = List<obj>()

            while reader.Read() && JsonTokenType.EndArray <> reader.TokenType do
                list.Add(read &reader)

            list
        | JsonTokenType.String -> readtext &reader
        | JsonTokenType.Number -> nearest (Encoding.UTF8.GetString reader.ValueSpan)
        | JsonTokenType.True -> true
        | JsonTokenType.False -> false
        | _ -> null

    /// Parse JSON text into the omni value model.
    let parse (source: string) : obj =
        // The reader's own limit is 64 levels, and JSON has none.
        let options = JsonReaderOptions(MaxDepth = Int32.MaxValue)
        let mutable reader = Utf8JsonReader(ReadOnlySpan(Encoding.UTF8.GetBytes source), options)
        reader.Read() |> ignore
        let value = read &reader

        // A second read refuses whatever follows the value.
        reader.Read() |> ignore
        value
