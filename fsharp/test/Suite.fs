/// The harness and the provider that every part of the suite uses.
///
/// No third-party test framework: a failing omni check throws OmniError, so
/// any host framework (xUnit, NUnit, Expecto) reports it as a failure. This
/// harness keeps `make test` dependency-free.
module Voxgig.Omni.Test.Suite

open System
open System.Collections.Generic
open System.IO
open System.Text.RegularExpressions
open Voxgig.Omni
open Voxgig.Omni.Util
open Voxgig.Omni.Test.Fib

let mutable only: string option = None
let mutable passcount = 0
let mutable failcount = 0

let testcase (name: string) (body: unit -> unit) : unit =
    if only |> Option.forall ((=) name) then
        try
            body ()
            passcount <- passcount + 1
            printfn "ok   - %s" name
        with err ->
            failcount <- failcount + 1
            printfn "FAIL - %s\n%s" name err.Message

let check (holds: bool) (what: string) : unit =
    if not holds then
        failwith ("omni: " + what)

let same (want: obj) (got: obj) : unit =
    check (Object.Equals(want, got)) ("expected " + stringify want + ", got " + stringify got)

/// Find the shared spec directory by walking up from the working dir.
let specfile (name: string) : string =
    let rec up (dir: DirectoryInfo) =
        if isNull dir then
            raise (OmniError("omni: spec not found: " + name))

        let found = Path.Combine(dir.FullName, "spec", name)
        if File.Exists found then found else up dir.Parent

    up (DirectoryInfo(Directory.GetCurrentDirectory()))

let amap (pairs: (string * obj) list) : obj =
    let out = Dictionary<string, obj>()

    for key, value in pairs do
        out[key] <- value

    out

let alist (items: obj list) : obj = List<obj>(items)

let entries (items: (string * obj) list list) : obj = amap [ "set", alist (List.map amap items) ]

let FIB: Subject = fun args -> fib args[0]
let FIBSEQ: Subject = fun args -> fibseq args[0]
let FIBRANGE: Subject = fun args -> fibrange args[0] args[1]
let FIBINFO: Subject = fun args -> fibinfo args[0]

/// How often a pattern subject was called, so that the suite can tell a skipped
/// entry of the corpus's `pattern` section.
let mutable patterncalls = 0

let private MATCHVAL: Subject =
    fun args ->
        patterncalls <- patterncalls + 1
        Runner.matchval args[0] args[1]

let private CHECKPATTERN: Subject =
    fun args ->
        patterncalls <- patterncalls + 1
        box (defaultArg (Runner.checkpattern (string args[0])) "")

/// Returns the literal string "__UNDEF__" as ordinary data, to prove the
/// sentinel is not satisfied by its own literal.
let FIBUNDEFLITERAL: Subject = fun args -> amap [ "n", args[0]; "a", UNDEFMARK ]

let orelse (fallback: obj) (value: obj) : obj = if isabsent value then fallback else value

/// The context-group subject: reports what the runner delivered (the
/// contextify mark and the attached client) as plain data, so the spec can
/// pin both with an ordinary `out` comparison in every port.
let FIBCTX: Subject =
    fun args ->
        let at key = getpath args[0] [ key ] |> orelse null

        amap
            [ "n", at "n"
              "val", fib (at "n")
              "mark", at "mark"
              "hasclient", not (isNull (at "client")) ]

/// The provider hosts the system under test. `shift` offsets the Fibonacci
/// index, so that a client-specific subject is observably different.
/// `contextify` marks the map, so the context group can prove it ran.
let rec fibprovider (shift: double) : Provider =
    let shifted: Subject =
        fun args ->
            match args[0] with
            | JNum n -> fib (n + shift)
            | other -> fib other

    let subjects =
        Map
            [ "fib", shifted
              "fibseq", FIBSEQ
              "fibrange", FIBRANGE
              "fibinfo", FIBINFO
              "matchval", MATCHVAL
              "checkpattern", CHECKPATTERN ]

    { Provider.Empty with
        Subject = fun name -> Map.tryFind name subjects
        Client =
            Some(fun options ->
                match getpath options [ "shift" ] with
                | JNum clientshift -> fibprovider clientshift
                | _ -> fibprovider 0.0)
        Contextify =
            Some(fun value ->
                match value with
                | JMap map -> map["mark"] <- "CTX"
                | _ -> ()

                value) }

/// The same provider, plus the errify hook: fib's errors gain a CODE, read
/// off the message. A second runner, so that the `error` group keeps
/// exercising the default errify.
let fibcodedprovider: Provider =
    let code (message: string) =
        [ "negative index", "fib_negative"
          "non-integer", "fib_noninteger"
          "not a number", "fib_notanumber" ]
        |> List.tryPick (fun (text, code) -> if message.Contains text then Some code else None)
        |> Option.defaultValue "fib_unknown"

    { fibprovider 0.0 with
        Errify = Some(fun err -> amap [ "name", "Error"; "message", err.Message; "code", code err.Message ]) }

let fibrunner (spec: obj) : Runner.RunPack = (Runner.makeRunner spec (fibprovider 0.0)).Run "fib"

let private refused (want: string) (body: unit -> unit) : string =
    let message =
        try
            body ()
            None
        with :? OmniError as err ->
            Some err.Message

    message |> Option.defaultWith (fun () -> failwith ("omni: expected OmniError: " + want))

/// Run `body`, and require an OmniError whose message matches `pattern`.
let refuses (pattern: string) (body: unit -> unit) : unit =
    let text = refused pattern body
    check (Regex.IsMatch(text, pattern, RegexOptions.Singleline)) ("message does not match [" + pattern + "]: " + text)

/// Run `body`, and require an OmniError with this message.
let refusesWith (message: string) (body: unit -> unit) : unit =
    let text = refused message body
    check (message = text) ("message is not [" + message + "]: " + text)
