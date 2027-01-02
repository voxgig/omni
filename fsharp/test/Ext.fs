/// The capability suite: spec/ext.json requires ctxargs, fn and wait, and
/// every port that carries them runs it, beside the runner flag `all`.
module Voxgig.Omni.Test.Ext

open Voxgig.Omni
open Voxgig.Omni.Util
open Voxgig.Omni.Test.Fib
open Voxgig.Omni.Test.Suite

/// The ctxargs subject: the context comes first, and must arrive
/// contextified with its client attached.
let private FIBSHIFTED: Subject =
    fun args ->
        let at key = getpath args[0] [ key ] |> orelse null

        match at "mark", at "client", at "shift", args[1], args[2] with
        | (:? string as mark), client, JNum shift, JNum first, JNum last when "CTX" = mark && not (isNull client) ->
            fibrange (first + shift) (last + shift)
        | _ -> raise (FibError "fib: context not delivered")

let private v1 (requires: string list) (set: (string * obj) list list) : obj =
    amap
        [ "OMNI", amap [ "version", 1.0; "requires", alist (List.map box requires) ]
          "fib", amap [ "g", entries set ] ]

let private waits (id: string) (cause: string) : Flags =
    { Flags.Default with Wait = amap [ id, amap [ "cause", cause ] ] }

let private only (name: string) (subject: Subject) : Provider =
    { Provider.Empty with Subject = fun asked -> if name = asked then Some subject else None }

/// The entries of a spec that name a pattern subject.
let rec private patternentries (value: obj) : int =
    match value with
    | JMap map ->
        let own =
            match getpath value [ "fn" ] with
            | :? string as fn when "matchval" = fn || "checkpattern" = fn -> 1
            | _ -> 0

        own + Seq.sumBy patternentries map.Values
    | JList list -> Seq.sumBy patternentries list
    | _ -> 0

let run () : unit =
    testcase "ext capabilities" (fun () ->
        for cap in [ "ctxargs"; "fn"; "wait" ] do
            check (List.contains cap Runner.CAPABILITIES) ("missing capability: " + cap))

    let R = fibrunner (specfile "ext.json")

    testcase "ext ctxargs" (fun () -> R.RunSet(R.Set "ctxargs", FIBSHIFTED))
    testcase "ext fn" (fun () -> R.RunSet(R.Set "fn", FIB))
    testcase "ext wait" (fun () -> R.RunSet(R.Set "wait", FIB))

    testcase "ext pattern" (fun () ->
        let P = (Runner.makeRunner (specfile "ext.json") (fibprovider 0.0)).Run "pattern"
        patterncalls <- 0

        match P.Spec with
        | JMap groups ->
            for group in groups.Keys do
                P.RunSetFlags(P.Set group, { Flags.Default with Name = Some("pattern." + group) })
        | _ -> failwith "omni: the spec has no pattern section"

        let count = patternentries (Runner.loadspec (specfile "ext.json"))
        check (0 < count && count = patterncalls) $"the pattern subjects ran {patterncalls} times for {count} entries")

    testcase "a waiting entry that passes fails the set" (fun () ->
        let W = fibrunner (v1 [ "wait" ] [ [ "in", 5.0; "out", 5.0; "wait", amap [ "cause", "gone#1" ] ] ])
        refuses @"\[0\]: stale wait: gone#1" (fun () -> W.RunSet(W.Set "g", FIB)))

    testcase "the wait flag holds an entry by id" (fun () ->
        let W = fibrunner (v1 [] [ [ "id", "a"; "in", 6.0; "out", 9.0 ]; [ "in", 7.0; "out", 13.0 ] ])
        W.RunSetFlags(W.Set "g", waits "a" "flag#1", FIB))

    testcase "the wait flag fails when its entry passes" (fun () ->
        let W = fibrunner (v1 [] [ [ "id", "a"; "in", 6.0; "out", 8.0 ] ])
        refuses "stale wait: flag#1" (fun () -> W.RunSetFlags(W.Set "g", waits "a" "flag#1", FIB)))

    testcase "the wait flag must name an entry" (fun () ->
        let W = fibrunner (v1 [] [ [ "id", "a"; "in", 6.0; "out", 8.0 ] ])
        refuses "wait names no entry: zz" (fun () -> W.RunSetFlags(W.Set "g", waits "zz" "c", FIB)))

    testcase "a wait needs a cause" (fun () ->
        let W = fibrunner (v1 [ "wait" ] [ [ "in", 6.0; "out", 9.0; "wait", amap [] ] ])
        refuses "entry wait has no cause" (fun () -> W.RunSet(W.Set "g", FIB))
        let F = fibrunner (v1 [] [ [ "id", "a"; "in", 6.0; "out", 9.0 ] ])
        refuses "wait for a has no cause" (fun () -> F.RunSetFlags(F.Set "g", waits "a" "", FIB)))

    testcase "wait and fn are unknown fields unless required" (fun () ->
        let W = fibrunner (v1 [] [ [ "in", 6.0; "out", 9.0; "wait", amap [ "cause", "c" ] ] ])
        refuses "unknown entry field: wait" (fun () -> W.RunSet(W.Set "g", FIB))
        let F = fibrunner (v1 [] [ [ "fn", "fib"; "in", 6.0; "out", 8.0 ] ])
        refuses "unknown entry field: fn" (fun () -> F.RunSet(F.Set "g", FIB)))

    testcase "an unknown fn is a spec error" (fun () ->
        let W = fibrunner (v1 [ "fn" ] [ [ "fn", "nope"; "in", 6.0; "out", 8.0 ] ])
        refuses "unknown fn: nope" (fun () -> W.RunSet(W.Set "g", FIB)))

    testcase "ctx with args needs ctxargs, and never takes in" (fun () ->
        let ctx = amap [ "shift", 0.0 ]
        let N = fibrunner (v1 [] [ [ "ctx", ctx; "args", alist [ 0.0; 1.0 ]; "out", alist [ 0.0; 1.0 ] ] ])
        refuses "more than one of in, args, ctx" (fun () -> N.RunSet(N.Set "g", FIBSHIFTED))
        let I = fibrunner (v1 [ "ctxargs" ] [ [ "in", 1.0; "ctx", ctx; "out", alist [ 0.0 ] ] ])
        refuses "entry has in beside args or ctx" (fun () -> I.RunSet(I.Set "g", FIBSHIFTED)))

    testcase "a legacy spec ignores fn and wait" (fun () ->
        let set = entries [ [ "in", 6.0; "out", 8.0; "fn", "nope"; "wait", amap [ "cause", "c" ] ] ]
        let W = fibrunner (amap [ "fib", amap [ "g", set ] ])
        W.RunSet(W.Set "g", FIB))

    testcase "a raising hook is the entry's error, not the set's" (fun () ->
        let raising =
            { Provider.Empty with
                Subject = fun _ -> Some FIB
                Contextify = Some(fun _ -> failwith "contextify boom") }

        let pack requires entry =
            (Runner.makeRunner (v1 requires [ entry ]) raising).Run "fib"

        let E = pack [] [ "ctx", amap [ "n", 6.0 ]; "err", "contextify boom" ]
        E.RunSet(E.Set "g", FIB)
        let U = pack [] [ "ctx", amap [ "n", 6.0 ]; "out", 8.0 ]
        refuses @"\[0\]: unexpected error\n\s+actual:\s+contextify boom" (fun () -> U.RunSet(U.Set "g", FIB))
        let W = pack [ "wait" ] [ "ctx", amap [ "n", 6.0 ]; "out", 8.0; "wait", amap [ "cause", "hook#1" ] ]
        W.RunSet(W.Set "g", FIB)

        let boom = { raising with Subject = fun name -> if "boom" = name then failwith "subject boom" else Some FIB }
        let F = (Runner.makeRunner (v1 [ "fn" ] [ [ "fn", "boom"; "in", 6.0; "err", "subject boom" ] ]) boom).Run "fib"
        F.RunSet(F.Set "g", FIB))

    testcase "a waiting entry holds a hook's error raised before the subject starts" (fun () ->
        let provider =
            { Provider.Empty with
                Subject = fun name -> if "boom" = name then failwith "subject boom" else Some FIB }

        let pack entry = (Runner.makeRunner (v1 [ "fn"; "wait" ] [ entry ]) provider).Run "fib"
        let H = pack [ "fn", "boom"; "in", 6.0; "out", 8.0; "wait", amap [ "cause", "hook#2" ] ]
        H.RunSet(H.Set "g", FIB)
        let S = pack [ "fn", "boom"; "in", 6.0; "err", "subject boom"; "wait", amap [ "cause", "hook#3" ] ]
        refuses @"\[0\]: stale wait: hook#3" (fun () -> S.RunSet(S.Set "g", FIB)))

    testcase "fn needs no default subject, but an entry without fn does" (fun () ->
        let pack requires set = (Runner.makeRunner (v1 requires set) (only "fibx" FIB)).Run "fib"
        let named: (string * obj) list = [ "fn", "fibx"; "in", 6.0; "out", 8.0 ]
        let unnamed: (string * obj) list = [ "in", 6.0; "out", 8.0 ]
        let R = pack [ "fn" ] [ named ]
        R.RunSet(R.Set "g")
        let N = pack [ "fn" ] [ named; unnamed ]
        refuses "^omni: no test subject for: fib$" (fun () -> N.RunSet(N.Set "g"))
        let L = pack [] [ unnamed ]
        refuses "^omni: no test subject for: fib$" (fun () -> L.RunSet(L.Set "g")))

    testcase "a wait is found by an id the entry owns, never an inherited one" (fun () ->
        let W =
            fibrunner (
                v1 [] [ [ "id", "constructor"; "in", 6.0; "out", 8.0 ]; [ "id", "toString"; "in", 7.0; "out", 13.0 ] ]
            )

        W.RunSet(W.Set "g", FIB)
        W.RunSetFlags(W.Set "g", { Flags.Default with Wait = amap [] }, FIB))

    testcase "all reports every failure at once" (fun () ->
        let W =
            fibrunner (v1 [] [ [ "in", 5.0; "out", 6.0 ]; [ "in", 6.0; "out", 8.0 ]; [ "in", 7.0; "out", 14.0 ] ])

        refuses
            @"^omni: fib: 2 of 3 entries failed\n.*fib\[0\]: result mismatch.*fib\[2\]: result mismatch"
            (fun () -> W.RunSetFlags(W.Set "g", { Flags.Default with All = true }, FIB))

        refuses @"^omni: fib\[0\]: result mismatch" (fun () -> W.RunSet(W.Set "g", FIB)))

    testcase "an entry whose want is a pattern outside the subset fails, with the gate's sentence" (fun () ->
        let W =
            fibrunner (
                v1
                    []
                    [ [ "in", -3.0; "err", "/index+?/" ]
                      [ "in", 5.0; "out", 5.0; "match", amap [ "out", "/5{,2}/" ] ]
                      [ "in", 6.0; "out", 8.0 ] ]
            )

        let refusal (index: int) (what: string) (entry: string) =
            $"omni: fib[{index}]: {Pattern.OUTSIDE}{what}\n  entry:    {entry}"

        let first =
            refusal
                0
                "a lazy quantifier (the greedy one matches the same texts) at 6: /index+?/"
                """{"err":"/index+?/","in":-3,"out":"__NULL__"}"""

        let second =
            refusal
                1
                @"a { that opens no count (write \{) at 1: /5{,2}/"
                """{"in":5,"match":{"out":"/5{,2}/"},"out":5}"""

        refusesWith ("omni: fib: 2 of 3 entries failed\n" + first + "\n" + second) (fun () ->
            W.RunSetFlags(W.Set "g", { Flags.Default with All = true }, FIB))

        refusesWith first (fun () -> W.RunSet(W.Set "g", FIB)))
