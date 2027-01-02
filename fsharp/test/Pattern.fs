/// What the corpus cannot hold about a /pattern/ want: how matchval raises for a
/// source outside the subset, half of a character past the BMP, the edges of a
/// count, a time limit of the process, and a text that is not ASCII's.
module Voxgig.Omni.Test.Pattern

open System
open System.Diagnostics
open System.IO
open Voxgig.Omni
open Voxgig.Omni.Util
open Voxgig.Omni.Test.Suite

let OUTSIDE = "pattern outside the subset: "
let private LAZY = OUTSIDE + "a lazy quantifier (the greedy one matches the same texts) at 2: /a+?/"
let private HALF = OUTSIDE + "half of a character past the BMP at "

let private HIGH = String('\ud83d', 1)
let private LOW = String('\ude00', 1)

let private shown (text: string) : string = if text.Length <= 80 then text else text.Substring(0, 80) + "..."

let private gate (source: string) (want: string option) : unit =
    let got = Runner.checkpattern source
    check (want = got) ("checkpattern " + shown source + " gave: " + shown (defaultArg got "nothing"))

let private finds (want: string) (text: string) (found: bool) : unit =
    check (found = Runner.matchval want text) $"matchval {shown (jsonstr want)} {shown (jsonstr text)} is not {found}"

/// A pattern, the texts it matches, and the texts it does not.
let private classes () : unit =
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
          @"^[-\w.]+$", [ "a-b.c" ], [ "a+b" ]
          @"^[\sa-]$", [ " "; "-"; "a" ], [ "b" ]
          @"t\b", [ "été" ], [ "ta" ]
          @"\Bt", [ "at" ], [ "été" ]
          @"^.$", [ "é"; "\u0085" ], [ "\n"; "\r"; "\u2028" ]
          @"^[.$]$", [ "."; "$" ], [ "a" ]
          @"^[\].]$", [ "]"; "." ], [ "a" ]
          @"e\.$", [ "e." ], [ "e.\n"; "ee" ]
          @"^[\b\]]$", [ "\b"; "]" ], [ "b" ]
          @"^a\\\$b$", [ @"a\$b" ], [ @"a\$b" + "\n" ] ] do
        matched |> List.iter (fun text -> finds ("/" + pattern + "/") text true)
        unmatched |> List.iter (fun text -> finds ("/" + pattern + "/") text false)

/// The argument that has this program run `timelimited`, and nothing else.
let TIMELIMIT = "--timelimit"

let timelimited () : unit =
    AppDomain.CurrentDomain.SetData("REGEX_DEFAULT_MATCH_TIMEOUT", TimeSpan.FromMilliseconds 10.0)
    let text = String('a', 40) + "b"
    let want = "/^(a|aa)+$/"
    let refused = "pattern the engine refuses: " + want

    let subject: Subject =
        fun args ->
            match args[0] :?> float with
            | n when n < 0.0 -> failwith text
            | 0.0 -> text
            | n -> n

    refusesWith ("omni: " + refused) (fun () -> Runner.matchval want text |> ignore)

    let set =
        entries
            [ [ "in", -1.0; "err", want ]
              [ "in", -1.0; "err", true; "match", amap [ "err", amap [ "message", want ] ] ]
              [ "in", 0.0; "match", amap [ "out", want ] ]
              [ "in", -1.0; "err", want; "wait", amap [ "cause", "engine#1" ] ]
              [ "in", 1.0; "out", 1.0 ] ]

    let meta = amap [ "version", 1.0; "requires", alist [ "wait" ] ]
    let pack = (Runner.makeRunner (amap [ "OMNI", meta; "fib", amap [ "g", set ] ]) Provider.Empty).Run "fib"
    let entry (index: int) (shown: string) : string = $"omni: fib[{index}]: {refused}\n  entry:    {shown}"
    let first = entry 0 $"""{{"err":"{want}","in":-1,"out":"__NULL__"}}"""
    let second = entry 1 $"""{{"err":true,"in":-1,"match":{{"err":{{"message":"{want}"}}}},"out":"__NULL__"}}"""
    let third = entry 2 $"""{{"in":0,"match":{{"out":"{want}"}},"out":"__NULL__"}}"""

    refusesWith
        (String.concat "\n" [ "omni: fib: 3 of 5 entries failed"; first; second; third ])
        (fun () -> pack.RunSetFlags(pack.Set "g", { Flags.Default with All = true }, subject))

    refusesWith first (fun () -> pack.RunSet(pack.Set "g", subject))

let run () : unit =
    let outside what at source = Some $"{OUTSIDE}{what} at {at}: /{source}/"

    testcase "pattern: a class and a boundary read a text as the canonical's RegExp does" classes

    testcase "pattern: matchval raises on a pattern outside the subset" (fun () ->
        refusesWith ("omni: " + LAZY) (fun () -> Runner.matchval "/a+?/" "aa" |> ignore)

        refusesWith
            ("omni: " + OUTSIDE + @"a { that opens no count (write \{) at 1: /a{,3}/")
            (fun () -> Runner.matchval "/a{,3}/" "a{,3}" |> ignore))

    testcase "pattern: equality and the form of a want come before the gate" (fun () ->
        finds "/a+?/" "/a+?/" true
        finds "a+?" "xA+?x" true
        finds "//" "a//b" true
        finds "/" "a/b" true
        finds "a+?/" "xA+?/x" true
        finds "/a+?" "x/A+?" true

        for line in [ "\n"; "\r"; "\u2028"; "\u2029" ] do
            finds ("/a" + line + "+?/") ("x/A" + line + "+?/x") true)

    // Regex reads the limit once, before the first pattern of a process.
    testcase "pattern: a text that Regex gives up on fails its entry, and the run goes on" (fun () ->
        let host = Environment.ProcessPath
        let own = if "dotnet" = Path.GetFileNameWithoutExtension host then [ Reflection.Assembly.GetEntryAssembly().Location ] else []
        use run = Process.Start(ProcessStartInfo(host, own @ [ TIMELIMIT ], RedirectStandardError = true))
        let said = run.StandardError.ReadToEnd()
        run.WaitForExit()
        check (0 = run.ExitCode) ("under a time limit: " + said))

    testcase "pattern: a want that is a mark stands for null, and is no text" (fun () ->
        let wants: obj list = [ "__NULL__"; "__UNDEF__"; null; Absent.Mark ]
        let nulls: obj list = [ null; Absent.Mark; "__NULL__" ]
        let others: obj list = [ ""; "null"; "a __null__ b"; "a __undef__ b"; 0.0; false ]

        for want in wants do
            for value in nulls do
                check (Runner.matchval want value) $"{stringify want} is not found in {stringify value}"

            for value in others do
                check (not (Runner.matchval want value)) $"{stringify want} is found in {stringify value}"

        check (not (Runner.matchval null "__UNDEF__")) "null is found in the text __UNDEF__")

    testcase "pattern: checkpattern answers with nothing or one sentence" (fun () ->
        gate "a+" None
        gate "a+?" (Some LAZY)
        gate "" (outside "an empty pattern" 0 ""))

    testcase "pattern: half of a character past the BMP is outside, wherever it stands" (fun () ->
        for source, at in
            [ HIGH, 0
              LOW, 0
              "a" + LOW, 1
              LOW + HIGH, 0
              "\\" + HIGH, 1
              "[" + HIGH + "]", 1
              "a" + HIGH + "+", 1
              @"\ud83d", 0
              @"\ud83d\ude00", 0 ] do
            gate source (Some $"{HALF}{at}: /{source}/")

        let pair = HIGH + LOW
        gate ("(?:" + pair + ")+") None
        gate (pair + "+") (outside "a quantifier on a character past the BMP (group it)" 2 (pair + "+"))
        gate ("[" + pair + "]") (outside "a character past the BMP in a class" 1 ("[" + pair + "]"))
        gate (@"a\" + pair) (outside (@"the escape \" + pair) 1 (@"a\" + pair)))

    testcase "pattern: half of a character past the BMP in a text is a unit like any other" (fun () ->
        for want, text, found in
            [ "/^.$/", HIGH, true
              "/^.$/", LOW, true
              "/^..$/", HIGH + LOW, true
              "/^.$/", HIGH + LOW, false
              "/^..$/", LOW + HIGH, true
              "/^[^a]$/", HIGH, true
              @"/^\W$/", LOW, true
              @"/^\w$/", LOW, false
              @"/^\S$/", HIGH, true
              "/a.b/", "a" + HIGH + "b", true
              "/^a.b$/", "a" + HIGH + LOW + "b", false
              @"/\bx/", HIGH + "x", true
              @"/^\D\D$/", LOW + LOW, true
              "x", HIGH + "X" + LOW, true
              HIGH, HIGH, true
              HIGH, "a" + HIGH + "b", true ] do
            finds want text found

        refusesWith ("omni: " + HALF + "0: /" + HIGH + "/") (fun () ->
            Runner.matchval ("/" + HIGH + "/") ("a" + HIGH) |> ignore))

    testcase "pattern: a count and a nesting are held at their bounds, whatever the digits" (fun () ->
        for source in
            [ "a{0999}"
              "a{1000}"
              "a{0,1000}"
              "a{1000,}"
              "((a{10}){10}){10}"
              "(a{100,}){10}"
              "(a{0}){1000}"
              "(a{1000}){0}"
              "(a?){1000}"
              "(a{1000})*"
              @"\xff"
              @"\uffff"
              @"\u0000"
              @"[\x00-\uffff]"
              @"\ud7ff\ue000" ] do
            gate source None

        for source in
            [ "a{1001}"
              "a{1001,}"
              "a{01000}"
              "a{1000,1001}"
              "a{4294967297}"
              "a{18446744073709551617}"
              "a{99999999999999999999}" ] do
            gate source (outside "a count past 1000" 1 source)

        gate "a{2,1}" (outside "a count out of order" 1 "a{2,1}")

        for source in
            [ "((a{10}){10}){11}"
              "(a{2}){501}"
              "(a{100,}){11}"
              "(a{2}){501}b{2}"
              "((((a{1000}){1000}){1000}){1000}){1000}" ] do
            gate source (outside "counts that multiply past 1000" 0 source)

        let nest (opened: string) (depth: int) = String.replicate depth opened + "a" + String(')', depth)
        gate (nest "(" 50) None
        gate (nest "(?:" 50) None
        gate (nest "(" 51) (outside "groups nested past 50" 50 (nest "(" 51))

        let many = String('a', 70000)
        gate (many + "b") None
        gate (many + "+?") (outside "a lazy quantifier (the greedy one matches the same texts)" 70001 (many + "+?"))
        gate (String('|', 70000)) None)

    testcase "pattern: a text of a thousand units, the empty text and a count at its bound are matched" (fun () ->
        let text = "a" + String('x', 1000) + "b"
        finds "/^a[^b]{1000}b$/" text true
        finds "/^a[^b]{999}b$/" text false
        finds "/^(?:ax*)+b$/" text true
        finds "/^(?:x{10}){100}$/" (String('x', 1000)) true
        finds "/^(?:x{10}){100}$/" (String('x', 999)) false
        finds "/^(a*)+$/" "" true
        finds "/^$/" "" true
        finds "/a/" "" false
        finds @"/^\x00\uffff$/" "\000\uffff" true)
