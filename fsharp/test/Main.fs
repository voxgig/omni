// RUN: dotnet build test && ./test/bin/Debug/net8.0/omnitest
// RUN-SOME: ./test/bin/Debug/net8.0/omnitest basic
//
// The Fibonacci conformance suite: every omni port runs this same set of
// groups, from the same spec/fib.json, against the same fib library.

module Voxgig.Omni.Test.Main

open Voxgig.Omni
open Voxgig.Omni.Util
open Voxgig.Omni.Test.Suite

/// The runner must fail when the subject is wrong, or a green suite means
/// nothing.
let private badspec: obj =
    let out (check: (string * obj) list) : obj = amap [ "out", amap check ]

    amap
        [ "fib",
          amap
              [ "wrongout", entries [ [ "in", 5.0; "out", 5.0 ]; [ "in", 6.0; "out", 999.0 ] ]
                "wrongerr", entries [ [ "in", 1.0; "err", "never happens" ] ]
                "wrongmatch", entries [ [ "in", 6.0; "match", amap [ "out", 999.0 ] ] ]
                "missing", entries [ [ "in", 6.0; "match", out [ "nope", EXISTSMARK ] ] ]
                // A concrete match leaf against a missing key must fail, not
                // substring-match the text "undefined".
                "matchabsent", entries [ [ "in", 6.0; "match", out [ "nope", "fine" ] ] ]
                "undefonnull", entries [ [ "in", 0.0; "match", out [ "prev", UNDEFMARK ] ] ]
                "nullonabsent", entries [ [ "in", 6.0; "match", out [ "nope", NULLMARK ] ] ]
                "emptystr", entries [ [ "in", 6.0; "match", out [ "label", "" ] ] ]
                "wrongundef", entries [ [ "in", 6.0; "match", out [ "a", UNDEFMARK ] ] ]
                "badregex", entries [ [ "in", 6.0; "match", out [ "label", "/(/" ] ] ] ] ]

let private detects (setname: string) (pattern: string) (subject: Subject) () : unit =
    let bad = (Runner.makeRunner badspec Provider.Empty).Run "fib"
    refuses pattern (fun () -> bad.RunSet(bad.Set setname, subject))

// A version check, so a lagging port fails loudly at load time instead of
// silently mis-running a spec whose features it does not know.
let private unloadable (meta: (string * obj) list) (pattern: string) () : unit =
    let spec = amap [ "OMNI", amap meta; "fib", amap [ "g", entries [] ] ]
    refuses pattern (fun () -> Runner.makeRunner spec Provider.Empty |> ignore)

let private strict (groups: (string * obj) list) : Runner.RunPack =
    (Runner.makeRunner (amap [ "OMNI", amap [ "version", 1.0 ]; "fib", amap groups ]) Provider.Empty).Run "fib"

let private strictly (entry: (string * obj) list) (pattern: string) () : unit =
    let pack = strict [ "g", entries [ entry ] ]
    refuses pattern (fun () -> pack.RunSet(pack.Set "g", FIB))

let private suite () : int =

    let R = (Runner.makeRunner (specfile "fib.json") (fibprovider 0.0)).Run "fib"
    let RC = (Runner.makeRunner (specfile "fib.json") fibcodedprovider).Run "fib"

    testcase "basic" (fun () -> R.RunSet(R.Set "basic", FIB))
    testcase "seq" (fun () -> R.RunSet(R.Set "seq", FIBSEQ))
    testcase "range" (fun () -> R.RunSet(R.Set "range", FIBRANGE))
    testcase "info" (fun () -> R.RunSet(R.Set "info", FIBINFO))
    testcase "nulls" (fun () -> R.RunSetFlags(R.Set "nulls", Flags.NoNull, FIBINFO))
    testcase "error" (fun () -> R.RunSet(R.Set "error", FIB))
    testcase "errcode" (fun () -> RC.RunSet(RC.Set "errcode", FIB))
    testcase "match" (fun () -> R.RunSet(R.Set "match", FIB))
    testcase "matchinfo" (fun () -> R.RunSet(R.Set "matchinfo", FIBINFO))
    testcase "client" (fun () -> R.RunSet(R.Set "client", FIB))
    testcase "context" (fun () -> R.RunSet(R.Set "context", FIBCTX))

    testcase "detects wrong result" (detects "wrongout" "result mismatch" FIB)
    testcase "detects missing error" (detects "wrongerr" "expected error did not occur" FIB)
    testcase "detects failed match" (detects "wrongmatch" "match failed at out" FIB)
    testcase "detects absent key" (detects "missing" "expected present at out.nope" FIBINFO)
    testcase "concrete leaf does not match missing key" (detects "matchabsent" "match failed at out.nope" FIBINFO)
    testcase "__UNDEF__ does not match present null" (detects "undefonnull" "expected absent at out.prev" FIBINFO)
    testcase "__NULL__ does not match absent key" (detects "nullonabsent" "expected null at out.nope" FIBINFO)
    testcase "an empty-string match leaf is not a wildcard" (detects "emptystr" "match failed at out.label" FIBINFO)

    testcase
        "__UNDEF__ does not match a literal \"__UNDEF__\" in the data"
        (detects "wrongundef" "expected absent at out.a" FIBUNDEFLITERAL)

    testcase "an unreadable pattern fails its own entry" (detects "badregex" "outside the subset: a group that does not close" FIBINFO)

    testcase "reports entry index and id" (fun () ->
        let set = entries [ [ "in", 1.0; "out", 1.0 ]; [ "id", "x#2"; "in", 2.0; "out", 42.0 ] ]
        let bad = (Runner.makeRunner (amap [ "fib", amap [ "g", set ] ]) Provider.Empty).Run "fib"

        let text =
            "omni: fib[1] (x#2): result mismatch\n"
            + "  expected: 42\n"
            + "  actual:   1\n"
            + "  entry:    {\"id\":\"x#2\",\"in\":2,\"out\":42}"

        refuses ("^" + System.Text.RegularExpressions.Regex.Escape text + "$") (fun () -> bad.RunSet(bad.Set "g", FIB)))

    testcase "rejects an unsupported spec version" (unloadable [ "version", 99.0 ] "unsupported spec version: 99")

    testcase
        "rejects an unknown required capability"
        (unloadable [ "version", 1.0; "requires", alist [ "nosuchfeature" ] ] "unsupported capability: nosuchfeature")

    testcase "rejects a malformed version block" (unloadable [ "version", "one" ] "malformed OMNI version block")

    testcase
        "rejects a malformed requires list"
        (unloadable [ "version", 1.0; "requires", "fn" ] "malformed OMNI requires list")

    testcase
        "strict: an unknown entry field fails instead of passing vacuously"
        (strictly [ "in", 6.0; "matches", amap [ "out", 999.0 ] ] "unknown entry field: matches")

    testcase
        "strict: more than one of in, args, ctx fails"
        (strictly [ "in", 5.0; "args", alist [ 5.0 ]; "out", 5.0 ] "more than one of in, args, ctx")

    testcase
        "strict: err together with out fails"
        (strictly [ "in", -1.0; "err", true; "out", 5.0 ] "both err and out")

    testcase
        "strict: err together with an authored null out fails"
        (strictly [ "in", -1.0; "err", true; "out", null ] "both err and out")

    testcase
        "strict: a null id fails even under null-normalisation"
        (strictly [ "in", 1.0; "out", 1.0; "id", null ] "entry id is not a string")

    testcase "strict: an empty set fails unless marked empty" (fun () ->
        let pack = strict [ "g", entries []; "h", amap [ "set", alist []; "empty", true ] ]
        refuses "empty test set: fib" (fun () -> pack.RunSet(pack.Set "g", FIB))
        pack.RunSet(pack.Set "h", FIB))

    let plain (provider: Provider) (set: (string * obj) list list) (rest: (string * obj) list) =
        (Runner.makeRunner (amap [ "fib", amap ([ "g", entries set ] @ rest) ]) provider).Run "fib"

    testcase "a legacy spec (no OMNI block) stays lenient" (fun () ->
        let pack = plain Provider.Empty [ [ "in", 6.0; "matches", amap [ "out", 999.0 ]; "out", 8.0 ] ] []
        pack.RunSet(pack.Set "g", FIB))

    testcase "an entry with no input is called with one absent argument" (fun () ->
        let pack = plain Provider.Empty [ [ "out", "ABSENT" ]; [ "in", null; "out", "null" ] ] []
        let kind: Subject = fun args -> if args.Length = 1 && isabsent args[0] then "ABSENT" else stringify args[0]
        pack.RunSetFlags(pack.Set "g", Flags.NoNull, kind))

    testcase "an entry with no out expects no result, or null by default" (fun () ->
        let pack = plain Provider.Empty [ [ "in", 1.0 ] ] []
        let answer (value: obj) : Subject = fun _ -> value
        pack.RunSet(pack.Set "g", answer null)
        pack.RunSetFlags(pack.Set "g", Flags.NoNull, answer Absent.Mark)

        refuses "expected: undefined\n  actual:   null" (fun () ->
            pack.RunSetFlags(pack.Set "g", Flags.NoNull, answer null)))

    testcase "a match and the failure text read the argument as delivered" (fun () ->
        let pack = plain (fibprovider 0.0) [ [ "args", alist [ amap [ "n", 6.0 ] ]; "match", amap [ "ctx", amap [ "mark", "CTX"; "client", EXISTSMARK ]; "args", alist [ amap [ "mark", "CTX" ] ] ] ] ] []
        pack.RunSet(pack.Set "g", FIBCTX)
        refuses """entry:    {"args":\[{"client":"Provider","mark":"CTX","n":6}\]""" (fun () -> pack.RunSet(pack.Set "g", (fun _ -> failwith "no"))))

    testcase "a client without a subject of its own keeps the set's" (fun () ->
        let client = { Provider.Empty with Client = Some(fun _ -> Provider.Empty) }
        let pack = plain client [ [ "in", 6.0; "out", 8.0; "client", "bare" ] ] [ "DEF", amap [ "client", amap [ "bare", amap [] ] ] ]
        pack.RunSet(pack.Set "g", FIB))

    Ext.run ()
    Pattern.run ()
    Live.run ()

    printfn "\n%d passed, %d failed" passcount failcount
    if 0 = failcount then 0 else 1

[<EntryPoint>]
let main args =
    match Array.tryHead args with
    | Some arg when Pattern.TIMELIMIT = arg ->
        Pattern.timelimited ()
        0
    | arg ->
        only <- arg
        suite ()
