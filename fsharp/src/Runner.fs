// Omni: the shared multi-language test runner (F# port).
//
// Port of the canonical TypeScript implementation
// (typescript/src/Runner.ts). Behaviour must match, case for case.

namespace Voxgig.Omni

open System
open System.Collections.Generic
open System.IO
open System.Text.RegularExpressions
open Voxgig.Omni.Util

/// The function under test. Arguments arrive as JSON values.
type Subject = obj[] -> obj

/// A test failure, or a malformed spec.
type OmniError(message: string, entry: obj) =
    inherit Exception(message)
    new(message: string) = OmniError(message, null)
    member _.Entry = entry

/// Run-time options for a set of test entries.
type Flags =
    {
        /// Convert JSON nulls to the NULLMARK sentinel.
        Null: bool
        Name: string option
        /// Run every entry, then fail once, listing every failure.
        All: bool
        /// A map from entry id to `{cause}`, holding those entries.
        Wait: obj
    }

    static member Default =
        { Null = true
          Name = None
          All = false
          Wait = null }

    static member NoNull = { Flags.Default with Null = false }

/// The host of the system under test. Every hook is optional: start from
/// `Provider.Empty` and set the ones the library needs.
[<NoEquality; NoComparison>]
type Provider =
    {
        /// Resolve a test subject by name.
        Subject: string -> Subject option
        /// Build a sub-provider from a DEF.client entry's options.
        Client: (obj -> Provider) option
        /// Wrap a map argument as a call context.
        Contextify: (obj -> obj) option
        /// Resolve references in client options against the store, in place.
        Inject: (obj -> obj -> unit) option
        /// Build the `match.err` base from the raised error, REPLACING
        /// `Runner.errify`. A library whose errors carry a code can then
        /// assert on it with `match: {err: {code: "x"}}`.
        Errify: (exn -> obj) option
    }

    static member Empty =
        { Subject = fun _ -> None
          Client = None
          Contextify = None
          Inject = None
          Errify = None }

    override _.ToString() = "Provider"

module Runner =

    /// The newest spec format version this runner understands. A spec with
    /// no OMNI block is version 0: the original, lenient format. Version 1
    /// turns on strict entry validation (see `checkentry`).
    [<Literal>]
    let SPECVERSION = 1

    /// What this runner supports beyond the version baseline. A spec's
    /// OMNI.requires list is checked against this, so an unknown capability
    /// refuses the spec at load time. A spec turns each on by requiring it.
    let CAPABILITIES = [ "ctxargs"; "fn"; "wait" ]

    // Under version 1 any other entry field is an error: an unrecognised key
    // is almost always a typo'd assertion, which silently stops testing.
    let private ENTRYFIELDS =
        [ "in"; "args"; "ctx"; "out"; "err"; "match"; "client"; "id"; "doc" ]

    // Entry fields a capability adds, permitted only in a spec that requires it.
    let private CAPFIELDS = Map [ "fn", "fn"; "wait", "wait" ]

    let private field (value: obj) (key: string) : obj = getpath value [ key ]

    let private has (value: obj) (key: string) : bool = not (isabsent (field value key))

    // Neither absent nor null, which the canonical spells `null != value`.
    let private given (value: obj) : bool = not (isNull value || isabsent value)

    /// Load a spec: either a path to a JSON file, or an already-parsed value.
    let loadspec (specref: obj) : obj =
        match specref with
        | :? string as path ->
            if not (File.Exists path) then
                raise (OmniError("omni: cannot read spec: " + path))

            parse (File.ReadAllText path)
        | _ -> specref

    // Refuse a spec this runner cannot faithfully run: a version newer than
    // SPECVERSION, or a required capability not in CAPABILITIES.
    let private resolveversion (alltests: obj) : int =
        let meta = field alltests "OMNI"

        if isabsent meta then
            0
        else
            let version =
                match field meta "version" with
                | JNum version when 0.0 = version % 1.0 -> version
                | _ -> raise (OmniError "omni: malformed OMNI version block")

            if 0.0 > version || double SPECVERSION < version then
                raise (OmniError("omni: unsupported spec version: " + numstr version))

            match field meta "requires" with
            | :? Absent -> ()
            | JList requires ->
                for cap in requires do
                    match cap with
                    | :? string as name when List.contains name CAPABILITIES -> ()
                    | _ -> raise (OmniError("omni: spec requires unsupported capability: " + stringify cap))
            | _ -> raise (OmniError "omni: malformed OMNI requires list")

            int version

    // The capabilities a spec requires, which `resolveversion` has checked.
    let private resolverequires (alltests: obj) : string list =
        match getpath alltests [ "OMNI"; "requires" ] with
        | JList requires -> requires |> Seq.cast<string> |> List.ofSeq
        | _ -> []

    let private labelof (flags: Flags) : string =
        flags.Name |> Option.filter ((<>) "") |> Option.defaultValue "set"

    // The label of one entry, for failure messages.
    let private entryref (flags: Flags) (index: int) (entry: obj) : string =
        let id = field entry "id"
        labelof flags + "[" + string index + "]" + (if given id then " (" + stringify id + ")" else "")

    // The spec-defined part of an entry (drop runner bookkeeping).
    let private entrysummary (entry: obj) : obj =
        match entry with
        | JMap map ->
            let out = Dictionary<string, obj>()

            for pair in map do
                if not (List.contains pair.Key [ "res"; "thrown"; "ctx" ]) then
                    out[pair.Key] <- pair.Value

            out
        | _ -> entry

    let private report flags index entry (reason: string) (expected: string option) (actual: string option) =
        let line label = Option.fold (fun _ text -> "\n  " + label + text) ""

        OmniError(
            "omni: "
            + entryref flags index entry
            + ": "
            + reason
            + line "expected: " expected
            + line "actual:   " actual
            + "\n  entry:    "
            + stringify (entrysummary entry),
            entry
        )

    let private fail flags index entry reason : exn = report flags index entry reason None None

    let private mismatch flags index entry reason expected actual : exn =
        report flags index entry reason (Some expected) (Some actual)

    let private iswait (wait: obj) : bool =
        match field wait "cause" with
        | :? string as cause -> "" <> cause
        | _ -> false

    // Strict entry validation, applied when the spec declares version 1 or
    // later. The lenient format turns each of these mistakes into a silent
    // pass or a dead field; here they fail with the entry named.
    let private checkentry (flags: Flags) (requires: string list) (index: int) (entry: obj) : unit =
        let refuse reason = raise (fail flags index entry reason)

        let permitted key =
            List.contains key ENTRYFIELDS
            || CAPFIELDS
               |> Map.tryFind key
               |> Option.exists (fun cap -> List.contains cap requires)

        match entry with
        | JMap map ->
            for key in map.Keys do
                if not (permitted key) then
                    refuse ("unknown entry field: " + key)
        | _ -> refuse "entry is not a map"

        if List.contains "ctxargs" requires then
            if has entry "in" && (has entry "args" || has entry "ctx") then
                refuse "entry has in beside args or ctx"
        elif 1 < ([ "in"; "args"; "ctx" ] |> List.filter (has entry) |> List.length) then
            refuse "entry has more than one of in, args, ctx"

        match field entry "fn" with
        | :? Absent -> ()
        | :? string as fn when "" <> fn -> ()
        | _ -> refuse "entry fn is not a name"

        if has entry "wait" && not (iswait (field entry "wait")) then
            refuse "entry wait has no cause"

        if given (field entry "err") && has entry "out" then
            refuse "entry has both err and out"

        match field entry "id" with
        | :? Absent
        | :? string -> ()
        | _ -> refuse "entry id is not a string"

    // Validate a version-1 group up front, against the AUTHORED entries:
    // null-normalisation would rewrite an authored `id: null` into a sentinel
    // string and hide it. A malformed spec fails before any subject runs.
    let private checkset (flags: Flags) (testspec: obj) (origset: IList<obj>) (requires: string list) : unit =
        if 0 = origset.Count && not (Object.Equals(true, field testspec "empty")) then
            raise (OmniError("omni: empty test set: " + labelof flags))

        Seq.iteri (checkentry flags requires) origset

    // The runner-side waits: entry id to its declaration. Each must name an
    // entry of the set, so a declaration cannot outlive the entry it held.
    let private resolvewaits (flags: Flags) (origset: IList<obj>) : Map<string, obj> =
        let refuse reason = raise (OmniError("omni: " + labelof flags + ": " + reason))

        match flags.Wait with
        | null -> Map.empty
        | JMap waits ->
            for wait in waits do
                if not (origset |> Seq.exists (fun entry -> Object.Equals(wait.Key, field entry "id"))) then
                    refuse ("wait names no entry: " + wait.Key)

                if not (iswait wait.Value) then
                    refuse ("wait for " + wait.Key + " has no cause")

            waits |> Seq.map (fun wait -> wait.Key, wait.Value) |> Map.ofSeq
        | _ -> refuse "wait flag is not a map"

    /// Find `primary.<name>`, then `<name>`, then the whole spec.
    let resolvespec (name: string option) (alltests: obj) : obj =
        match name with
        | None -> alltests
        | Some name ->
            [ [ "primary"; name ]; [ name ] ]
            |> List.map (getpath alltests)
            |> List.tryFind given
            |> Option.defaultValue alltests

    // The named clients declared by the spec's DEF.client block. A spec may
    // define clients that a given test run never references.
    let private resolveclients (provider: Provider) (spec: obj) (store: obj) : Map<string, Provider> =
        match provider.Client, getpath spec [ "DEF"; "client" ] with
        | Some client, JMap defclient ->
            defclient
            |> Seq.map (fun def ->
                let options =
                    match getpath def.Value [ "test"; "options" ] with
                    | options when given options -> clone options
                    | _ -> Dictionary<string, obj>()

                if ismap store then
                    provider.Inject |> Option.iter (fun inject -> inject options store)

                def.Key, client options)
            |> Map.ofSeq
        | _ -> Map.empty

    let private resolvesubject (name: string option) (provider: Provider) : Subject option =
        Option.bind provider.Subject name

    let private resolveentry (entry: IDictionary<string, obj>) (flags: Flags) : unit =
        if flags.Null && not (given (field entry "out")) then
            entry["out"] <- NULLMARK

    /// The JSON form of an error: always at least {name,message}.
    let errify (err: obj) : obj =
        let out = Dictionary<string, obj>()

        match err with
        | :? exn as error ->
            out["name"] <- error.GetType().Name
            out["message"] <- error.Message
        | JMap map ->
            out["name"] <- "Error"

            for pair in map do
                out[pair.Key] <- pair.Value
        | _ ->
            out["name"] <- "Error"
            out["message"] <- stringify err

        out

    // The error base a `match.err` sees: the provider's own, when it has one.
    let private errbase (err: exn) (provider: Provider) : obj =
        match provider.Errify with
        | Some errify -> errify err
        | None -> errify err

    /// Nulls become NULLMARK, errors become {name,message}. Always a copy.
    let rec fixjson (value: obj) (donull: bool) : obj =
        match value with
        | null
        | :? Absent -> if donull then NULLMARK else value
        | :? exn -> errify value
        | :? string -> value
        | JMap map ->
            let out = Dictionary<string, obj>()

            for pair in map do
                out[pair.Key] <- fixjson pair.Value donull

            out
        // Every sequence is a list here, so a subject may answer with an F#
        // list or an array of any type.
        | :? System.Collections.IEnumerable as items ->
            List<obj>(items |> Seq.cast<obj> |> Seq.map (fun item -> fixjson item donull))
        | _ -> value

    /// Nothing when a source is in the pattern subset, otherwise one sentence
    /// that says why not.
    let checkpattern (source: string) : string option =
        match Pattern.spell source with
        | Ok _ -> None
        | Error refusal -> Some refusal

    // The source of a want that is a pattern. Any other is a text.
    let private (|Source|_|) (want: string) : string option =
        let source = if 2 < want.Length then want[1 .. want.Length - 2] else ""
        let isslashed = want.StartsWith '/' && want.EndsWith '/'

        if isslashed && "" <> source && source.IndexOfAny [| '\n'; '\r'; '\u2028'; '\u2029' |] < 0 then
            Some source
        else
            None

    // Whether the engine finds the pattern in the text, or one sentence where it
    // gives up.
    let private search (source: string) (pattern: string) (text: string) : Result<bool, string> =
        try
            Ok(Regex.IsMatch(text, pattern, RegexOptions.CultureInvariant))
        with
        | :? RegexMatchTimeoutException
        | :? ArgumentException -> Error $"pattern the engine refuses: /{source}/"

    // A to Z in lower case, and every other letter as it stands.
    let private fold (text: string) : string =
        text |> String.map (fun unit -> if Char.IsAsciiLetterUpper unit then Char.ToLowerInvariant unit else unit)

    // Whether the want is found in the value, or one sentence for a pattern that
    // is refused.
    let private matchleaf (check: obj) (basis: obj) : Result<bool, string> =
        let isnone = not (given basis) || Object.Equals(NULLMARK, basis)

        match check with
        | _ when deepequal check basis -> Ok true
        | null
        | :? Absent -> Ok isnone
        | :? string as want when UNDEFMARK = want || NULLMARK = want -> Ok isnone
        // The empty string is a substring of everything, and no wildcard.
        | :? string as want when "" = want -> Ok false
        | :? string as want ->
            let text = stringify basis

            match want with
            | Source source ->
                Pattern.spell source
                |> Result.bind (fun pattern -> search source pattern text)
            | _ -> Ok((fold text).Contains(fold want))
        | _ -> Ok false

    /// Match one leaf: for a string, a /pattern/, or a substring that ignores the
    /// case of A to Z. A pattern that is refused raises.
    let matchval (check: obj) (basis: obj) : bool =
        match matchleaf check basis with
        | Ok verdict -> verdict
        | Error refusal -> raise (OmniError("omni: " + refusal))

    // The runner's own use of a want: a pattern that is refused fails the entry.
    let private found (flags: Flags) (index: int) (entry: obj) (check: obj) (basis: obj) : bool =
        match matchleaf check basis with
        | Ok verdict -> verdict
        | Error refusal -> raise (fail flags index entry refusal)

    /// Check that every leaf of `check` is present, and matches, in `basis`.
    let ``match`` (flags: Flags) (index: int) (entry: obj) (check: obj) (basis: obj) : unit =
        let leaf (want: obj) (path: string list) : unit =
            let value = getpath basis path
            let at = if List.isEmpty path then "<root>" else pathify path
            let refuse reason expected actual = raise (mismatch flags index entry (reason + at) expected actual)

            match want with
            // Explicitly absent: satisfied only by a missing key, never by a
            // present null or by the sentinel's own text.
            | :? string as mark when UNDEFMARK = mark ->
                if not (isabsent value) then
                    refuse "expected absent at " "absent" (stringify value)
            | :? string as mark when NULLMARK = mark ->
                if not (isNull value || Object.Equals(NULLMARK, value)) then
                    refuse "expected null at " "null" (stringify value)
            | :? string as mark when EXISTSMARK = mark ->
                if isabsent value then
                    refuse "expected present at " "present" "absent"
            // A concrete expectation never matches a missing key.
            | _ when isabsent value -> refuse "match failed at " (stringify want) "absent"
            | _ ->
                if not (found flags index entry want value) then
                    refuse "match failed at " (stringify want) (stringify value)

        // An empty container in the check has no leaves, so it matches
        // whatever is at its path.
        walk (clone check) (fun value path ->
            if not (isnode value) then
                leaf value path

            value)
        |> ignore

    /// Convert NULLMARK sentinels back into real nulls. Use as a walk callback
    /// when a spec value must reach the subject as an actual null.
    let nullmodifier (value: obj) (_path: string list) : obj =
        match value with
        | :? string as text when NULLMARK = text -> null
        | :? string as text -> text.Replace(NULLMARK, "null")
        | _ -> value

    let private bases (entry: obj) (rest: (string * obj) list) : obj =
        let out = Dictionary<string, obj>()

        for key, value in
            [ "in", field entry "in"; "out", field entry "res"; "ctx", field entry "ctx" ]
            @ rest do
            out[key] <- value

        out

    let private checkresult (flags: Flags) (index: int) (entry: obj) (args: obj[]) (res: obj) : unit =
        let err = field entry "err"

        if given err then
            raise (mismatch flags index entry "expected error did not occur" (stringify err) (stringify res))

        let check = field entry "match"
        let matched = given check

        if matched then
            ``match`` flags index entry check (bases entry [ "args", List<obj>(args) ])

        let out = field entry "out"

        // A match with no explicit out is a complete check on its own.
        let settled = matched && (not (given out) || Object.Equals(NULLMARK, out))

        if not (settled || deepequal res out) then
            raise (mismatch flags index entry "result mismatch" (stringify out) (stringify res))

    let private handleerror (flags: Flags) (index: int) (entry: obj) (err: exn) (provider: Provider) : unit =
        let want = field entry "err"

        if not (given want) then
            raise (report flags index entry "unexpected error" None (Some err.Message))

        if not (Object.Equals(true, want) || found flags index entry want err.Message) then
            raise (mismatch flags index entry "error mismatch" (stringify want) err.Message)

        let check = field entry "match"

        if given check then
            ``match`` flags index entry check (bases entry [ "err", errbase err provider ])

    type private TestPack =
        { Client: Provider
          Subject: Subject option }

    let private resolvetestpack
        (name: string option)
        (entry: obj)
        (subject: Subject option)
        (provider: Provider)
        (clients: Map<string, Provider>)
        (fnon: bool)
        : TestPack =
        let testpack =
            match field entry "client" with
            | client when given client ->
                match Map.tryFind (stringify client) clients with
                | Some found ->
                    { Client = found
                      Subject = resolvesubject name found |> Option.orElse subject }
                | None -> raise (OmniError("omni: unknown client: " + stringify client, entry))
            | _ -> { Client = provider; Subject = subject }

        match field entry "fn" with
        | fn when fnon && given fn ->
            match resolvesubject (Some(stringify fn)) testpack.Client with
            | None -> raise (OmniError("omni: unknown fn: " + stringify fn, entry))
            | found -> { testpack with Subject = found }
        | _ -> testpack

    // Build the argument list: `ctx`, `args`, or `in`. Under `ctxargs` an
    // entry with both passes the context first, then each argument. An entry
    // with none of them is called with one absent argument, never with null.
    let private resolveargs (entry: IDictionary<string, obj>) (client: Provider) (provider: Provider) ctxargs =
        let hasctx, hasargs = has entry "ctx", has entry "args"

        let listed: IList<obj> =
            match field entry "args" with
            | JList list -> list
            | single -> [| single |]

        let args: IList<obj> =
            match hasctx, hasargs with
            | true, true when ctxargs -> List<obj>(Seq.append [ field entry "ctx" ] listed)
            | true, _ -> [| field entry "ctx" |]
            | false, true -> listed
            | false, false -> [| clone (field entry "in") |]

        if (hasctx || hasargs) && 0 < args.Count && ismap args[0] then
            let first =
                match provider.Contextify with
                | Some contextify -> contextify (clone args[0])
                | None -> clone args[0]

            match first with
            | JMap map -> map["client"] <- client
            | _ -> ()

            args[0] <- first
            entry["ctx"] <- first

        Array.ofSeq args

    let private runentry flags index (entry: IDictionary<string, obj>) (subject: Subject) client provider ctxargs =
        let outcome =
            try
                let args = resolveargs entry client provider ctxargs
                Ok(args, subject args)
            with
            | :? OmniError -> reraise ()
            | err -> Error err

        match outcome with
        | Ok(args, res) ->
            let res = fixjson res flags.Null
            entry["res"] <- res
            checkresult flags index entry args res
        | Error err -> handleerror flags index entry err provider

    /// What a runner returns for one named spec section.
    type RunPack
        internal
        (
            spec: obj,
            name: string option,
            provider: Provider,
            clients: Map<string, Provider>,
            specversion: int,
            requires: string list
        ) =
        let defsubject = resolvesubject name provider
        let ctxargs = List.contains "ctxargs" requires
        let fnon = List.contains "fn" requires
        let waiton = List.contains "wait" requires

        /// The resolved spec section.
        member _.Spec = spec

        /// The subject the provider names for this section.
        member _.Subject = defsubject

        /// The provider this runner was built with.
        member _.Client = provider

        /// A named group of the resolved spec.
        member _.Set(setname: string) : obj = getpath spec [ setname ]

        /// Run one set of test entries.
        member this.RunSet(testspec: obj, ?testsubject: Subject) : unit =
            this.RunSetFlags(testspec, Flags.Default, ?testsubject = testsubject)

        /// Run one set of test entries with flags.
        member _.RunSetFlags(testspec: obj, flags: Flags, ?testsubject: Subject) : unit =
            let flags =
                { flags with
                    Name = flags.Name |> Option.filter ((<>) "") |> Option.orElse name }

            let subject = testsubject |> Option.orElse defsubject
            let unsubjected () = raise (OmniError("omni: no test subject for: " + labelof flags))

            if Option.isNone subject && not fnon then
                unsubjected ()

            let testset =
                match field (fixjson testspec flags.Null) "set" with
                | JList set -> set
                | _ -> raise (OmniError("omni: test spec has no set: " + labelof flags))

            let origset =
                match field testspec "set" with
                | JList authored -> authored
                | _ -> testset

            if 1 <= specversion then
                checkset flags testspec origset requires

            let waits = resolvewaits flags origset

            let runone (index: int) (entry: obj) : unit =
                let map =
                    match entry with
                    | JMap map -> map
                    | _ -> raise (OmniError("omni: " + entryref flags index entry + ": entry is not a map"))

                // A hook's raw error before the subject starts is still the
                // entry's.
                let testpack =
                    try
                        resolveentry map flags
                        Ok(resolvetestpack name entry subject provider clients fnon)
                    with
                    | :? OmniError -> reraise ()
                    | err -> Error err

                let run: unit -> unit =
                    match testpack with
                    | Ok { Client = client; Subject = Some subject } ->
                        fun () -> runentry flags index map subject client provider ctxargs
                    | Ok _ -> unsubjected ()
                    | Error err -> fun () -> handleerror flags index entry err provider

                let wait =
                    match field entry "wait", field entry "id" with
                    | wait, _ when waiton && not (isabsent wait) -> Some wait
                    | _, (:? string as id) -> Map.tryFind id waits
                    | _ -> None

                match wait with
                | None -> run ()
                | Some wait ->
                    let held =
                        try
                            run ()
                            false
                        with :? OmniError ->
                            true

                    if not held then
                        raise (fail flags index entry ("stale wait: " + stringify (field wait "cause")))

            let failures =
                testset
                |> Seq.mapi (fun index entry ->
                    try
                        runone index entry
                        None
                    with :? OmniError as err when flags.All ->
                        Some err.Message)
                |> Seq.choose id
                |> List.ofSeq

            if not (List.isEmpty failures) then
                let count = string failures.Length + " of " + string testset.Count
                let listed = String.Join("\n", failures)
                raise (OmniError("omni: " + labelof flags + ": " + count + " entries failed\n" + listed))

    /// A loaded spec plus its provider.
    type RunnerPack internal (alltests: obj, provider: Provider, specversion: int, requires: string list) =

        /// Resolve one named section of the spec.
        member _.Run(?name: string, ?store: obj) : RunPack =
            let spec = resolvespec name alltests
            let store = store |> Option.defaultWith (fun () -> Dictionary<string, obj>())
            let clients = resolveclients provider spec store
            RunPack(spec, name, provider, clients, specversion, requires)

    /// Make a runner for a spec, given as a file path or an already-parsed
    /// value, and a provider.
    let makeRunner (specref: obj) (provider: Provider) : RunnerPack =
        let alltests = loadspec specref
        let specversion = resolveversion alltests
        RunnerPack(alltests, provider, specversion, resolverequires alltests)
