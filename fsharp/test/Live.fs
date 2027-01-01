/// A runner driven with live values rather than pure JSON meets cyclic
/// values, error-shaped maps and F#'s own collections, which no JSON spec can
/// carry, so these are pinned here rather than in the shared corpus.
module Voxgig.Omni.Test.Live

open System
open System.Globalization
open System.Threading
open Voxgig.Omni
open Voxgig.Omni.Util
open Voxgig.Omni.Test.Suite

/// A parent that reaches a child, and a child that reaches the parent again.
let private cyclic () : obj =
    let client = amap [ "name", "client" ]
    let ctx = amap [ "client", client; "opname", "load" ]

    match client with
    | JMap map -> map["rootctx"] <- ctx
    | _ -> ()

    ctx

/// Run `body` where a number is written and read with other signs, as it is
/// in German and Swedish.
let private elsewhere (body: unit -> unit) : unit =
    let here = Thread.CurrentThread.CurrentCulture
    let there = CultureInfo.InvariantCulture.Clone() :?> CultureInfo
    there.NumberFormat.NumberDecimalSeparator <- ","
    there.NumberFormat.NumberGroupSeparator <- "."
    there.NumberFormat.NegativeSign <- "\u2212"
    Thread.CurrentThread.CurrentCulture <- there

    try
        body ()
    finally
        Thread.CurrentThread.CurrentCulture <- here

/// A number's text is JavaScript's String(val), which the canonical writes.
let private numstrtext () : unit =
    for value, want in
        [ 0.1, "0.1"
          1.5, "1.5"
          -2.25, "-2.25"
          0.30000000000000004, "0.30000000000000004"
          123456.789, "123456.789"
          12345678.9, "12345678.9"
          0.05, "0.05"
          0.000001, "0.000001"
          1e-7, "1e-7"
          -1.5e-10, "-1.5e-10"
          1e21, "1e+21"
          1e23, "1e+23"
          -1e30, "-1e+30"
          123456789012345680000.0, "123456789012345680000"
          999999999999999900000.0, "999999999999999900000"
          9007199254740992.0, "9007199254740992"
          9007199254740994.0, "9007199254740994"
          5e-324, "5e-324"
          1e-323, "1e-323"
          1.7976931348623157e308, "1.7976931348623157e+308"
          7.120236347223045e-307, "7.120236347223045e-307"
          // A tie between the nearest texts: the even one.
          2.9802322387695312e-8, "2.9802322387695312e-8"
          1000000000000000.25, "1000000000000000.2"
          5.0, "5"
          -7.0, "-7"
          -0.0, "0"
          Double.PositiveInfinity, "null"
          Double.NegativeInfinity, "null"
          Double.NaN, "null" ] do
        same want (numstr value)

    same "[0.1,1e-7,1e+21,-1.5e+300]" (jsonstr (alist [ 0.1; 1e-7; 1e21; -1.5e300 ]))

/// JSON has no NaN literal, so spec/fib.json cannot pin that two are equal.
/// The two come from different expressions and are boxed apart, so neither
/// the reference fast path nor one shared constant can make the answer true.
let private equality () : unit =
    let zero = 0.0
    let huge = Double.PositiveInfinity
    let nan1, nan2 = box (zero / zero), box (huge - huge)

    check (not (Object.ReferenceEquals(nan1, nan2))) "the two boxed NaNs are one object"
    check (deepequal nan1 nan2) "deepequal(NaN, NaN)"
    check (deepequal (alist [ nan1 ]) (alist [ nan2 ])) "deepequal([NaN], [NaN])"
    check (deepequal (amap [ "x", nan1 ]) (amap [ "x", nan2 ])) "deepequal({x:NaN}, {x:NaN})"
    check (deepequal 1 1.0) "deepequal(1, 1.0)"
    check (deepequal 0.1f 0.1) "deepequal(0.1f, 0.1)"
    check (deepequal 9223372036854776833UL 9223372036854777856.0) "deepequal(uint64, the double nearest it)"
    check (deepequal -997136168279649383.6509016755M -9.971361682796494e17) "deepequal(decimal, the double nearest it)"
    check (not (deepequal nan1 1.0)) "not deepequal(NaN, 1.0)"
    check (not (deepequal true 1)) "not deepequal(true, 1)"
    check (not (deepequal 1 2)) "not deepequal(1, 2)"
    check (not (deepequal null Absent.Mark)) "not deepequal(null, absent)"
    check (not (deepequal (alist [ 1 ]) 1)) "not deepequal([1], 1)"
    check (not (deepequal (alist []) (amap []))) "not deepequal([], {})"
    check (not (deepequal (amap [ "x", 1 ]) "{\"x\":1}")) "not deepequal({x:1}, its text)"

/// A number of many digits is the double nearest to it, and a tie the even
/// one. An exponent can bring its digits back from any distance.
let private nearest () : unit =
    let zeros = String('0', 800)
    let half = "0." + (bigint.Pow(5I, 1075)).ToString().PadLeft(1075, '0')

    for text, want in
        [ "90071992547409930000e-4", 9007199254740992.0
          "9007199254740993.0000", 9007199254740992.0
          "9007199254740993" + zeros + "e-800", 9007199254740992.0
          "-9007199254740995" + zeros + "E-800", -9007199254740996.0
          half, 0.0
          half + "1", 5e-324
          "-" + half, -0.0
          "0." + zeros + zeros + "25e1601", 2.5
          "1e99999999999999999999", Double.PositiveInfinity
          "-1e99999999999999999999", Double.NegativeInfinity
          "-0.0e99999999999999999999", -0.0
          "0.1", 0.1
          "-1.5e+300", -1.5e300 ] do
        let got = parse text :?> double
        check (BitConverter.DoubleToInt64Bits want = BitConverter.DoubleToInt64Bits got) $"{text} was read as {got}"

/// A pattern, the texts it matches, and the texts it does not.
let private patterns () : unit =
    for pattern, matched, unmatched in
        [ @"\w", [ "e" ], [ "é" ]
          @"^\W$", [ "é" ], [ "e" ]
          @"\d", [ "3" ], [ "٣" ]
          @"^\D$", [ "٣" ], [ "3" ]
          @"^\s$", [ " "; "\u00a0"; "\ufeff" ], [ "\u0085"; "s" ]
          @"^\S$", [ "\u0085"; "s" ], [ "\ufeff" ]
          @"[\w]", [ "e" ], [ "é" ]
          @"^[^\w]$", [ "é" ], [ "e" ]
          @"^[\D\s]$", [ "٣"; " " ], [ "3" ]
          @"[^\D]", [ "3" ], [ "٣" ]
          @"^[a-\d]$", [ "a"; "-"; "3" ], [ "b" ]
          @"^[\w-.]+$", [ "a-b.c" ], [ "a+b" ]
          @"^[\s-a]$", [ " "; "-"; "a" ], [ "b" ]
          @"^[a-z-[b]$", [ "b"; "["; "-" ], [ "B" ]
          @"t\b", [ "été" ], [ "ta" ]
          @"\Bt", [ "at" ], [ "été" ]
          @"^.$", [ "é"; "\u0085" ], [ "\n"; "\r"; "\u2028" ]
          @"^[.$]$", [ "."; "$" ], [ "a" ]
          @"^[\].]$", [ "]"; "." ], [ "a" ]
          "^[\\\n\\w]$", [ "\n"; "e" ], [ "é" ]
          @"e\.$", [ "e." ], [ "e.\n"; "ee" ]
          "a|[]", [ "a" ], [ "b"; "]" ]
          "^[^]$", [ "]"; "\n" ], [ "" ]
          @"^[\b\]]$", [ "\b"; "]" ], [ "b" ]
          @"^a\\\$b$", [ @"a\$b" ], [ @"a\$b" + "\n" ] ] do
        let verdict (text: string) = Runner.matchval ("/" + pattern + "/") text
        check (List.forall verdict matched) (pattern + " matches " + jsonstr (alist (List.map box matched)))
        check (not (List.exists verdict unmatched)) (pattern + " matches none of " + jsonstr (alist (List.map box unmatched)))

let run () : unit =
    let entry = amap []

    testcase "live match reads a cyclic base" (fun () ->
        Runner.``match`` Flags.Default 0 entry (amap [ "opname", "load" ]) (cyclic ()))

    testcase "live match still fails a mismatch on a cyclic base" (fun () ->
        refuses "match failed at opname" (fun () ->
            Runner.``match`` Flags.Default 0 entry (amap [ "opname", "save" ]) (cyclic ())))

    testcase "live deepequal reads a cyclic value as itself" (fun () ->
        let value = cyclic ()
        check (deepequal value value) "deepequal(cyclic, itself)")

    testcase "live jsonstr renders a cycle" (fun () ->
        let text = jsonstr (cyclic ())
        check (text.Contains "[Circular]") "no cycle mark"
        check (text.Contains "\"opname\":\"load\"") "no sibling of the cycle")

    testcase "live jsonstr renders a shared value in full" (fun () ->
        let shared = amap [ "a", 1.0 ]
        same """{"x":{"a":1},"y":{"a":1}}""" (jsonstr (amap [ "x", shared; "y", shared ]))
        same """[{"a":1},{"a":1}]""" (jsonstr (alist [ shared; shared ])))

    testcase "live errify keeps an error-shaped map" (fun () ->
        let out = Runner.errify (amap [ "name", "HttpError"; "message", "not found"; "status", 404.0 ])
        same """{"message":"not found","name":"HttpError","status":404}""" (jsonstr out))

    testcase "live errify is unchanged for an exception and a bare value" (fun () ->
        let error = Runner.errify (ArgumentException "bad input")
        same """{"message":"bad input","name":"ArgumentException"}""" (jsonstr error)
        same """{"message":"plain string","name":"Error"}""" (jsonstr (Runner.errify "plain string")))

    testcase "live an F# list, array and map compare as JSON" (fun () ->
        let spec = amap [ "fib", amap [ "g", entries [ [ "in", 1.0; "out", alist [ 1.0; alist [ 2.0 ]; amap [ "a", 3.0 ] ] ] ] ] ]
        let R = (Runner.makeRunner spec Provider.Empty).Run "fib"
        R.RunSet(R.Set "g", (fun _ -> [ box 1; box [| 2 |]; box (Map [ "a", box 3 ]) ]))

        refuses "result mismatch" (fun () -> R.RunSet(R.Set "g", (fun _ -> [ 1; 2; 3 ]))))

    testcase "deepequal: two distinct NaNs are structurally equal, and no two kinds are" equality
    testcase "numstr: a number's text is JavaScript's" numstrtext
    testcase "numstr: a number's text is the same in every locale" (fun () -> elsewhere numstrtext)

    testcase "jsonstr: a string's text is JavaScript's" (fun () ->
        same @"""\b\f\n\r\t\\\""\u0001\u001f""" (jsonstr "\b\f\n\r\t\\\"\u0001\u001f")
        same "\"\u00e9\U0001f600\"" (jsonstr "\u00e9\U0001f600")
        same @"""a\ud83db\ude00""" (jsonstr ("a" + String('\ud83d', 1) + "b" + String('\ude00', 1))))

    testcase "parse: reads every number, and nesting of any depth" (fun () ->
        elsewhere (fun () -> same "[-1.5,0.25,100]" (jsonstr (parse "[-1.5, 0.25, 1e2]")))
        same Double.PositiveInfinity (parse "1e999")
        let deep = String.replicate 200 "[" + String.replicate 200 "]"
        same deep (jsonstr (parse deep)))

    testcase "parse: a number of many digits is the nearest double" nearest
    testcase "match: a pattern reads a text as the canonical's RegExp does" patterns

    testcase "parse: keeps a lone surrogate, and reads a pair as one character" (fun () ->
        let text = """{"\ud800":"\udc00\b\f\n\r\t\\\"\/\u0041"}"""
        same """{"\ud800":"\udc00\b\f\n\r\t\\\"/A"}""" (jsonstr (parse text))
        check (deepequal "\U0001f600" (parse "\"\\ud83d\\ude00\"")) "an escaped pair is its literal")

    testcase "parse: the last of two equal keys wins" (fun () ->
        same """{"a":2}""" (jsonstr (parse """{"a":1,"a":2}""")))

    testcase "parse: refuses what JSON does not spell" (fun () ->
        for text in [ ""; "{"; "[1,]"; "{'a':1}"; "NaN"; "01"; "[1] 2"; "\"\\x\""; "nul"; "{\"a\"}" ] do
            let read =
                try
                    Some(parse text)
                with :? Text.Json.JsonException ->
                    None

            check (Option.isNone read) ("parse took: " + text))

    testcase "clone, getpath and walk leave the source alone" (fun () ->
        let source = amap [ "a", alist [ 1.0; amap [ "b", null ] ] ]
        let copy = clone source
        let seen = Collections.Generic.List<string>()

        walk copy (fun value path ->
            seen.Add(pathify path)
            if isnum value then box "n" else value)
        |> ignore

        same "a.0,a.1.b,a.1,a," (String.Join(",", seen))
        same """{"a":["n",{"b":null}]}""" (jsonstr copy)
        same """{"a":[1,{"b":null}]}""" (jsonstr source)
        same null (getpath source [ "a"; "1"; "b" ])

        for path in [ [ "a"; "1"; "c" ]; [ "a"; "2" ]; [ "a"; "-1" ]; [ "a"; "0"; "x" ]; [ "z" ] ] do
            same Absent.Mark (getpath source path))

    testcase "nullmodifier turns the null mark back into null" (fun () ->
        let value = walk (amap [ "a", NULLMARK; "b", box ("x" + NULLMARK); "c", 1.0 ]) Runner.nullmodifier
        same """{"a":null,"b":"xnull","c":1}""" (jsonstr value))
