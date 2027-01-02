/// The pattern subset (F# port): the gate of typescript/src/Pattern.ts, which
/// also spells every pattern it takes for Regex. DOCS.md gives the grammar; a
/// source is read by code unit, as a RegExp with no flag reads it.
module internal Voxgig.Omni.Pattern

open System
open System.Text

[<Literal>]
let private MAXCOUNT = 1000

[<Literal>]
let private MAXDEPTH = 50

let private SYNTAX = @"^$\.*+?()[]{}|/"
let private CONTROL = Map [ 't', '\t'; 'n', '\n'; 'v', '\v'; 'f', '\f'; 'r', '\r' ]

// The members of each set. Regex's own take what the canonical's do not: every
// letter Unicode has, for example.
let private SETS =
    Map
        [ 'd', "0-9"
          'D', @"\x00-\x2f\x3a-\uffff"
          'w', "0-9A-Z_a-z"
          'W', @"\x00-\x2f\x3a-\x40\x5b-\x5e\x60\x7b-\uffff"
          's', @"\x09-\x0d\x20\xa0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff"
          'S',
          @"\x00-\x08\x0e-\x1f\x21-\x9f\xa1-\u167f\u1681-\u1fff\u200b-\u2027\u202a-\u202e"
          + @"\u2030-\u205e\u2060-\u2fff\u3001-\ufefe\uff00-\uffff" ]

let private ANY = @"[^\x0a\x0d\u2028\u2029]"

// A boundary is where a \w unit stands on one side and none on the other.
let private BOUNDARIES =
    let word = "[" + SETS['w'] + "]"

    Map
        [ 'b', $"(?:(?<={word})(?!{word})|(?<!{word})(?={word}))"
          'B', $"(?:(?<={word})(?={word})|(?<!{word})(?!{word}))" ]

let private HALF = "half of a character past the BMP"
let private ENDLESS = "a class that does not end"
let private NOCOUNT = @"a { that opens no count (write \{)"
let private PASTCOUNT = $"a count past {MAXCOUNT}"

exception private Refusal of what: string * at: int

/// What was read, spelled for Regex, and the largest product of counts nested
/// in it, which has a ceiling of its own.
type private Atom =
    { Text: string
      Weight: int
      IsAssertion: bool }

/// A member of a class: one unit, or the members of a set.
type private Member =
    | One of char
    | Many of string

let private plain (text: string) : Atom =
    { Text = text
      Weight = 1
      IsAssertion = false }

let private assertion (text: string) : Atom = { plain text with IsAssertion = true }

// Any other unit goes by its number, so that none has a meaning to Regex.
let private spelled (unit: char) : string =
    if Char.IsAsciiLetterOrDigit unit then string unit else $"\\u{int unit:x4}"

type private Reader(source: string) =
    let mutable pos = 0
    let mutable depth = 0
    let mutable heavy = false

    let refuse (what: string) (at: int) = raise (Refusal(what, at))
    let isended () : bool = source.Length <= pos
    let isat (unit: char) (offset: int) : bool = pos + offset < source.Length && unit = source[pos + offset]
    let isone (units: string) : bool = not (isended ()) && units.Contains source[pos]
    let step (size: int) : unit = pos <- pos + size

    // The character at `at` as a sentence names it: both halves of one past the BMP.
    let named (at: int) : string = source.Substring(at, (if Char.IsHighSurrogate source[at] then 2 else 1))

    let hexval (at: int) (count: int) : char option =
        let digits = if at + count <= source.Length then source.Substring(at, count) else "none"
        if Seq.forall Char.IsAsciiHexDigit digits then Some(char (Convert.ToInt32(digits, 16))) else None

    // The unit an escape stands for, or none for a set or a boundary, left unread.
    let escaped (inclass: bool) : char option =
        let at = pos - 1

        if isended () then
            refuse "a backslash at the end" at

        let unit (size: int) (unit: char) : char option =
            step size
            Some unit

        let hex (count: int) (what: string) : char option =
            match hexval (pos + 1) count with
            | None -> refuse what at
            | Some value when Char.IsSurrogate value -> refuse HALF at
            | Some value -> unit (1 + count) value

        match source[pos] with
        | 'x' -> hex 2 @"\x without two hex digits"
        | 'u' -> hex 4 @"\u without four hex digits"
        | name when CONTROL.ContainsKey name -> unit 1 CONTROL[name]
        | name when SYNTAX.Contains name || (inclass && '-' = name) -> unit 1 name
        | name when SETS.ContainsKey name || (not inclass && BOUNDARIES.ContainsKey name) -> None
        | 'b' -> unit 1 '\b'
        | _ -> refuse (@"the escape \" + named pos) at

    let readmember (opened: int) : Member =
        if isended () then
            refuse ENDLESS opened

        let unit = source[pos]

        if '[' = unit then
            refuse @"a [ in a class (write \[)" pos

        if Char.IsHighSurrogate unit then
            refuse "a character past the BMP in a class" pos

        step 1

        match (if '\\' = unit then escaped true else Some unit) with
        | Some unit -> One unit
        | None ->
            step 1
            Many SETS[source[pos - 1]]

    // One member, or a range of them.
    let readrange (opened: int) : string =
        let at = pos
        let first = readmember opened
        let isrange = isat '-' 0 && not (isat ']' 1)

        match first with
        | One unit when not isrange -> spelled unit
        | Many set when not isrange -> set
        | Many _ -> refuse "a range from a class escape" at
        | One first ->
            step 1

            if isat '-' 0 then
                refuse "a range to an unescaped hyphen" pos

            let lastat = pos

            match readmember opened with
            | Many _ -> refuse "a range to a class escape" lastat
            | One last when last < first -> refuse "a range out of order" at
            | One _ when isat '-' 0 && not (isat ']' 1) -> refuse "a hyphen after a range" pos
            | One last -> spelled first + "-" + spelled last

    let readclass () : string =
        let opened = pos
        let text = StringBuilder "["
        step 1

        if isat '^' 0 then
            text.Append '^' |> ignore
            step 1

        if isat ']' 0 then
            refuse "a class with no member, or with ] as its first" opened

        let mutable isfirst = true

        while not (isat ']' 0) do
            if not (isat '-' 0) then
                text.Append(readrange opened) |> ignore
            elif isfirst || isat ']' 1 then
                text.Append(spelled '-') |> ignore
                step 1
            else
                refuse "a hyphen in a class that is neither first, last nor between two characters" pos

            isfirst <- false

        step 1
        text.Append(']').ToString()

    // A count, {m}, {m,} or {m,n}, and the most it asks for.
    let readcount () : string * int =
        let at = pos

        let number () : int =
            let from = pos

            while isone "0123456789" do
                step 1

            match pos - from with
            | 0 -> refuse NOCOUNT at
            | digits when 4 < digits -> refuse PASTCOUNT at
            | digits -> int (source.Substring(from, digits))

        step 1
        let least = number ()

        let most =
            if isat ',' 0 then
                step 1
                if isat '}' 0 then None else Some(number ())
            else
                Some least

        if not (isat '}' 0) then
            refuse NOCOUNT at

        step 1

        match most with
        | Some most when most < least -> refuse "a count out of order" at
        | _ when MAXCOUNT < least || MAXCOUNT < defaultArg most 0 -> refuse PASTCOUNT at
        | Some most -> $"{{{least},{most}}}", most
        | None -> $"{{{least},}}", least

    let rec readatom () : Atom =
        let at = pos
        let unit = source[at]

        match unit with
        | '(' ->
            step 1

            if isat '?' 0 then
                if not (isat ':' 1) then
                    refuse "a group that opens with (? and is not (?:" at

                step 2

            depth <- depth + 1

            if MAXDEPTH < depth then
                refuse $"groups nested past {MAXDEPTH}" at

            let inner = readalt ()
            depth <- depth - 1

            if not (isat ')' 0) then
                refuse "a group that does not close" at

            step 1
            { inner with Text = "(?:" + inner.Text + ")" }
        | '[' -> plain (readclass ())
        | '*'
        | '+'
        | '?' -> refuse "a quantifier with nothing to repeat" at
        | '{' -> refuse @"a { with nothing to repeat (write \{)" at
        | '}'
        | ']' -> refuse $"a {unit} that closes nothing (write it with a backslash)" at
        | '\\' ->
            step 1

            match escaped false with
            | Some unit -> plain (spelled unit)
            | None ->
                let name = source[pos]
                step 1

                match BOUNDARIES.TryFind name with
                | Some boundary -> assertion boundary
                | None -> plain ("[" + SETS[name] + "]")
        | _ when Char.IsHighSurrogate unit ->
            step 2

            // A quantifier here would repeat the second half alone.
            if isone "*+?{" then
                refuse "a quantifier on a character past the BMP (group it)" pos

            plain (spelled unit + spelled source[at + 1])
        | _ ->
            step 1

            match unit with
            | '^' -> assertion @"\A"
            | '$' -> assertion @"\z"
            | '.' -> plain ANY
            | _ -> plain (spelled unit)

    and readterm () : Atom =
        let atom = readatom ()
        let at = pos

        let count =
            if isat '{' 0 then
                Some(readcount ())
            elif isone "*+?" then
                step 1
                Some(string source[at], 1)
            else
                None

        match count with
        | None -> atom
        | Some _ when atom.IsAssertion -> refuse "a quantifier on an assertion" at
        | Some _ when isat '?' 0 -> refuse "a lazy quantifier (the greedy one matches the same texts)" pos
        | Some _ when isone "*+{" -> refuse "a quantifier on a quantifier" pos
        | Some(text, most) ->
            let weight = max 1 most * atom.Weight
            heavy <- heavy || MAXCOUNT < weight

            { atom with
                Text = atom.Text + text
                Weight = weight }

    // Every branch, up to the end of the source or of the group.
    and readalt () : Atom =
        let text = StringBuilder()
        let mutable weight = 1

        while not (isended () || isat ')' 0) do
            if isat '|' 0 then
                text.Append '|' |> ignore
                step 1
            else
                let term = readterm ()
                text.Append term.Text |> ignore
                weight <- max weight term.Weight

        { plain (text.ToString()) with Weight = weight }

    member _.Read() : string =
        let mutable at = 0

        while at < source.Length do
            if Char.IsSurrogatePair(source, at) then at <- at + 2
            elif Char.IsSurrogate source[at] then refuse HALF at
            else at <- at + 1

        if "" = source then
            refuse "an empty pattern" 0

        let pattern = readalt ()

        if not (isended ()) then
            refuse "a ) that closes nothing" pos

        // Reported last, so that any other refusal of the source comes first.
        if heavy then
            refuse $"counts that multiply past {MAXCOUNT}" 0

        pattern.Text

/// The pattern of a source as Regex reads it, or one sentence that says why the
/// source is outside the subset.
let spell (source: string) : Result<string, string> =
    try
        Ok(Reader(source).Read())
    with Refusal(what, at) ->
        Error $"pattern outside the subset: {what} at {at}: /{source}/"
