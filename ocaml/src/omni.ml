(* Omni: the shared multi-language test runner (OCaml port).

   A test spec is plain JSON. The same spec file drives the same tests in
   every language that ships an omni port.

   Port of the canonical TypeScript implementation
   (typescript/src/Runner.ts). Behaviour must match, case for case.

   Self-contained by design: the runner carries its own JSON value model,
   parser and regex engine, so that it can test *any* library - including
   one that provides those same operations - and adds no dependencies. *)

(* ---- the JSON value model ------------------------------------------ *)

(* `Absent` is the marker for "no value at all", as distinct from `Null`. *)
type json =
  | Absent
  | Null
  | Bool of bool
  | Num of float
  | Str of string
  | JList of json list
  | JMap of (string * json) list

let nullmark = "__NULL__" (* Value is JSON null. *)
let undefmark = "__UNDEF__" (* Value is not present. *)
let existsmark = "__EXISTS__" (* Value exists (not undefined). *)

let ismap = function JMap _ -> true | _ -> false
let islist = function JList _ -> true | _ -> false
let isnode val_ = ismap val_ || islist val_
let isabsent = function Absent -> true | _ -> false
let isnull = function Null -> true | _ -> false
let isnone val_ = isabsent val_ || isnull val_
let isnum = function Num _ -> true | _ -> false
let isstr = function Str _ -> true | _ -> false

let asnum = function Num v -> Some v | _ -> None
let asstr = function Str v -> Some v | _ -> None
let aslist = function JList v -> Some v | _ -> None
let asmap = function JMap v -> Some v | _ -> None

(* Read a map entry. Returns Absent when missing. *)
let jget val_ key =
  match val_ with
  | JMap entries -> (try List.assoc key entries with Not_found -> Absent)
  | _ -> Absent

(* Is a map key present at all (even with a null value)? *)
let jhas val_ key =
  match val_ with JMap entries -> List.mem_assoc key entries | _ -> false

(* A copy of a map with one entry set (no-op for non-maps). *)
let jset val_ key entry =
  match val_ with
  | JMap entries ->
    if List.mem_assoc key entries then
      JMap (List.map (fun (k, e) -> if k = key then (k, entry) else (k, e)) entries)
    else JMap (entries @ [ (key, entry) ])
  | other -> other

(* ---- errors -------------------------------------------------------- *)

(* A test failure (or a malformed spec). Distinct from an exception raised
   by the subject under test, which is a candidate for an `err`
   expectation. *)
exception Omni_error of string

let omni_error message = Omni_error message

(* ---- number and string rendering ----------------------------------- *)

(* mant * 10^scale as float_of_string reads it. The text has no decimal
   point, so the locale has no say in it. *)
let numread mant scale = float_of_string (Printf.sprintf "%Lde%d" mant scale)

(* The fewest digits that read back as value, laid out as JavaScript's
   String(value) lays them out, with '.' for the point whatever the locale. *)
let shortest value =
  let mag = Float.abs value in
  let rec find prec =
    let text = Printf.sprintf "%.*e" prec mag in
    let cut = String.index text 'e' in
    let head = Buffer.create 17 in
    String.iteri
      (fun at ch -> if at < cut && ch >= '0' && ch <= '9' then Buffer.add_char head ch)
      text;
    let mant = Int64.of_string (Buffer.contents head) in
    let sign = if text.[cut + 1] = '-' then -1 else 1 in
    let scale = (sign * int_of_string (String.sub text (cut + 2) (String.length text - cut - 2))) - prec in
    let read = numread mant scale in
    if read = mag || prec >= 16 then (mant, scale)
    else
      (* The nearest text of this length is not always one that reads back:
         the doubles below a power of two lie closer than those above it, so
         the text one step the other way may, where the nearest does not. *)
      let near = if read < mag then Int64.succ mant else Int64.pred mant in
      if numread near scale = mag then (near, scale) else find (prec + 1)
  in
  let mant, scale = find 0 in
  let all = Int64.to_string mant in
  let point = scale + String.length all in
  let count = ref (String.length all) in
  while !count > 1 && all.[!count - 1] = '0' do
    decr count
  done;
  let count = !count in
  let digits = String.sub all 0 count in
  let body =
    if count <= point && point <= 21 then digits ^ String.make (point - count) '0'
    else if 0 < point && point <= 21 then
      String.sub digits 0 point ^ "." ^ String.sub digits point (count - point)
    else if -6 < point && point <= 0 then "0." ^ String.make (-point) '0' ^ digits
    else
      String.sub digits 0 1
      ^ (if 1 < count then "." ^ String.sub digits 1 (count - 1) else "")
      ^ (if point < 1 then "e-" else "e+")
      ^ string_of_int (abs (point - 1))
  in
  if value < 0. then "-" ^ body else body

(* Render a number the same way in every port: 5.0 prints as 5. *)
let numstr value =
  if Float.is_nan value || value = Float.infinity || value = Float.neg_infinity then "null"
  else if value = 0. then "0"
  else if Float.is_integer value && Float.abs value < 9007199254740992.0 then
    Printf.sprintf "%.0f" value
  else shortest value

(* Render a string as a JSON string literal. *)
let quote value =
  let buf = Buffer.create (String.length value + 2) in
  Buffer.add_char buf '"';
  String.iter
    (fun ch ->
      match ch with
      | '"' -> Buffer.add_string buf "\\\""
      | '\\' -> Buffer.add_string buf "\\\\"
      | '\n' -> Buffer.add_string buf "\\n"
      | '\r' -> Buffer.add_string buf "\\r"
      | '\t' -> Buffer.add_string buf "\\t"
      | _ ->
        if Char.code ch < 0x20 then Buffer.add_string buf (Printf.sprintf "\\u%04x" (Char.code ch))
        else Buffer.add_char buf ch)
    value;
  Buffer.add_char buf '"';
  Buffer.contents buf

(* EE and EF lead U+E000 to U+FFFF, which UTF-16 puts after every character
   past the BMP. Every other byte of UTF-8 orders as its units do. *)
let unitrank byte = if byte = 0xEE || byte = 0xEF then byte + 0x100 else byte

(* Order two strings by UTF-16 unit, as JavaScript does, reading their bytes. *)
let unitcompare a b =
  let alen = String.length a and blen = String.length b in
  let rec scan at =
    if alen <= at || blen <= at then compare alen blen
    else if a.[at] <> b.[at] then compare (unitrank (Char.code a.[at])) (unitrank (Char.code b.[at]))
    else scan (at + 1)
  in
  scan 0

(* Compact JSON text with map keys sorted, identical in every port.

   A recursive value definition can build a cyclic [json], so [seen] holds
   the ancestors by physical identity: a cycle renders as "[Circular]",
   while a value shared by two siblings renders in full. *)
let jsonstr value =
  let rec render seen value =
    match value with
    | Absent -> "undefined"
    | Null -> "null"
    | Bool flag -> if flag then "true" else "false"
    | Num entry -> numstr entry
    | Str text -> quote text
    | (JList _ | JMap _) when List.memq value seen -> quote "[Circular]"
    | JList entries -> "[" ^ String.concat "," (List.map (render (value :: seen)) entries) ^ "]"
    | JMap entries ->
      let sorted = List.sort (fun (a, _) (b, _) -> unitcompare a b) entries in
      "{"
      ^ String.concat "," (List.map (fun (key, e) -> quote key ^ ":" ^ render (value :: seen) e) sorted)
      ^ "}"
  in
  render [] value

(* Strings verbatim, everything else as compact JSON. *)
let stringify value = match value with Str text -> text | other -> jsonstr other

(* Render a path as a dotted string. *)
let pathify path = String.concat "." path

(* ---- json parser --------------------------------------------------- *)

(* Whether span is a number as JSON spells one: an optional '-', a whole part
   with no leading zero, an optional fraction, an optional exponent.
   float_of_string also reads "+1", "01", "1." and ".5", so it is not asked. *)
let isjsonnumber span =
  let len = String.length span in
  let rec digits at =
    if at < len && span.[at] >= '0' && span.[at] <= '9' then digits (at + 1) else at
  in
  let start = if len > 0 && span.[0] = '-' then 1 else 0 in
  let whole = digits start in
  if whole = start || (span.[start] = '0' && whole - start > 1) then false
  else
    let fraction =
      if whole < len && span.[whole] = '.' then
        let stop = digits (whole + 1) in
        if stop = whole + 1 then -1 else stop
      else whole
    in
    if fraction < 0 then false
    else if fraction < len && (span.[fraction] = 'e' || span.[fraction] = 'E') then
      let from =
        if fraction + 1 < len && (span.[fraction + 1] = '-' || span.[fraction + 1] = '+') then
          fraction + 2
        else fraction + 1
      in
      let stop = digits from in
      stop > from && stop = len
    else fraction = len

let parse text =
  let len = String.length text in
  let pos = ref 0 in

  let fail reason = raise (Omni_error (Printf.sprintf "omni: %s at %d" reason !pos)) in

  let skipws () =
    while
      !pos < len
      && (match text.[!pos] with ' ' | '\t' | '\n' | '\r' -> true | _ -> false)
    do
      incr pos
    done
  in

  let word want value =
    let wlen = String.length want in
    if !pos + wlen <= len && String.sub text !pos wlen = want then (
      pos := !pos + wlen;
      value)
    else fail "bad JSON literal"
  in

  let hex4 () =
    if !pos + 4 > len then fail "bad JSON unicode escape";
    (* Exactly four hex digits: int_of_string would accept '_'
       separators and raise Failure on other junk. *)
    let hexdigit ch =
      match ch with
      | '0' .. '9' -> Char.code ch - Char.code '0'
      | 'a' .. 'f' -> Char.code ch - Char.code 'a' + 10
      | 'A' .. 'F' -> Char.code ch - Char.code 'A' + 10
      | _ -> fail "bad JSON unicode escape"
    in
    let code = ref 0 in
    for step = 0 to 3 do
      code := (!code * 16) + hexdigit text.[!pos + step]
    done;
    pos := !pos + 4;
    !code
  in

  let parsestring () =
    if !pos >= len || text.[!pos] <> '"' then fail "expected string";
    incr pos;
    let buf = Buffer.create 16 in
    let result = ref None in
    while !result = None do
      if !pos >= len then fail "unterminated JSON string";
      let ch = text.[!pos] in
      incr pos;
      if ch = '"' then result := Some (Buffer.contents buf)
      else if ch <> '\\' then Buffer.add_char buf ch
      else begin
        if !pos >= len then fail "unterminated JSON string";
        let escape = text.[!pos] in
        incr pos;
        match escape with
        | '"' -> Buffer.add_char buf '"'
        | '\\' -> Buffer.add_char buf '\\'
        | '/' -> Buffer.add_char buf '/'
        | 'b' -> Buffer.add_char buf '\b'
        | 'f' -> Buffer.add_char buf '\012'
        | 'n' -> Buffer.add_char buf '\n'
        | 'r' -> Buffer.add_char buf '\r'
        | 't' -> Buffer.add_char buf '\t'
        | 'u' ->
          let lone = "bad JSON unicode escape (lone surrogate)" in
          let code = hex4 () in
          let code =
            if code >= 0xD800 && code <= 0xDBFF then begin
              if !pos + 2 > len || text.[!pos] <> '\\' || text.[!pos + 1] <> 'u' then fail lone;
              pos := !pos + 2;
              let low = hex4 () in
              if low < 0xDC00 || low > 0xDFFF then fail lone;
              0x10000 + ((code - 0xD800) lsl 10) + (low - 0xDC00)
            end
            else if code >= 0xDC00 && code <= 0xDFFF then fail lone
            else code
          in
          Buffer.add_utf_8_uchar buf (Uchar.of_int code)
        | _ -> fail "bad JSON escape"
      end
    done;
    match !result with Some text -> text | None -> fail "unterminated JSON string"
  in

  let parsenumber () =
    let start = !pos in
    while
      !pos < len
      && (match text.[!pos] with
         | '0' .. '9' | '.' | 'e' | 'E' | '-' | '+' -> true
         | _ -> false)
    do
      incr pos
    done;
    (* The number must be the whole of the scanned run: `1-2` scans as one
       token, and reading only its head would accept malformed JSON. *)
    let span = String.sub text start (!pos - start) in
    if not (isjsonnumber span) then fail ("bad JSON number [" ^ span ^ "]")
    else
      match float_of_string_opt span with
      | Some value -> Num value
      | None -> fail ("bad JSON number [" ^ span ^ "]")
  in

  let rec parsevalue () =
    if !pos >= len then fail "unexpected end of JSON";
    match text.[!pos] with
    | '{' -> parsemap ()
    | '[' -> parselist ()
    | '"' -> Str (parsestring ())
    | 't' -> word "true" (Bool true)
    | 'f' -> word "false" (Bool false)
    | 'n' -> word "null" Null
    | _ -> parsenumber ()
  and parsemap () =
    incr pos;
    skipws ();
    if !pos < len && text.[!pos] = '}' then begin
      incr pos;
      JMap []
    end
    else begin
      let entries = ref [] in
      let running = ref true in
      while !running do
        skipws ();
        let key = parsestring () in
        skipws ();
        if !pos >= len || text.[!pos] <> ':' then fail "expected ':'";
        incr pos;
        skipws ();
        let value = parsevalue () in
        (* A duplicate key overrides the earlier value (last wins), as in
           the canonical implementation. *)
        if List.mem_assoc key !entries then
          entries := List.map (fun (k, e) -> if k = key then (k, value) else (k, e)) !entries
        else entries := !entries @ [ (key, value) ];
        skipws ();
        if !pos >= len then fail "unterminated JSON object";
        if text.[!pos] = ',' then incr pos
        else if text.[!pos] = '}' then begin
          incr pos;
          running := false
        end
        else fail "expected ',' or '}'"
      done;
      JMap !entries
    end
  and parselist () =
    incr pos;
    skipws ();
    if !pos < len && text.[!pos] = ']' then begin
      incr pos;
      JList []
    end
    else begin
      let entries = ref [] in
      let running = ref true in
      while !running do
        skipws ();
        entries := !entries @ [ parsevalue () ];
        skipws ();
        if !pos >= len then fail "unterminated JSON array";
        if text.[!pos] = ',' then incr pos
        else if text.[!pos] = ']' then begin
          incr pos;
          running := false
        end
        else fail "expected ',' or ']'"
      done;
      JList !entries
    end
  in

  skipws ();
  let value = parsevalue () in
  skipws ();
  if !pos < len then fail "trailing JSON content";
  value

(* ---- util ---------------------------------------------------------- *)

(* Deep copy a JSON value (the value model is immutable). *)
let clone value = value

(* Read a value by path. Returns Absent when any step is missing. *)
let rec getpath value path =
  match path with
  | [] -> value
  | part :: rest ->
    let next =
      match value with
      | JList entries -> (
        match int_of_string_opt part with
        | Some index when index >= 0 && index < List.length entries -> List.nth entries index
        | _ -> Absent)
      | JMap _ -> jget value part
      | _ -> Absent
    in
    if isabsent next then Absent else getpath next rest

(* Depth-first walk: children first, then the containing node. *)
let rec walk value apply path =
  let next =
    match value with
    | JList entries ->
      JList (List.mapi (fun index entry -> walk entry apply (path @ [ string_of_int index ])) entries)
    | JMap entries -> JMap (List.map (fun (key, entry) -> (key, walk entry apply (path @ [ key ]))) entries)
    | other -> other
  in
  apply next path

(* Deep structural equality: numbers by value, bools never numbers. *)
let rec deepequal a b =
  match (a, b) with
  | Absent, Absent -> true
  | Null, Null -> true
  | Bool x, Bool y -> x = y
  | Num x, Num y -> x = y || (Float.is_nan x && Float.is_nan y)
  | Str x, Str y -> x = y
  | JList x, JList y -> List.length x = List.length y && List.for_all2 deepequal x y
  | JMap x, JMap y ->
    List.length x = List.length y
    && List.for_all
         (fun (key, entry) -> List.mem_assoc key y && deepequal entry (List.assoc key y))
         x
  | _ -> false

(* ---- the pattern subset --------------------------------------------- *)

(* A `/pattern/` want is held to one subset of regular expressions: a gate
   says whether a source is inside it, and a step engine finds a source in a
   text. Both read UTF-16 units, as a RegExp with no flag does. DOCS.md
   gives the grammar. *)

let maxcount = 1000
let maxdepth = 50

(* The UTF-16 units of a text held as bytes. An ill-formed run is one
   U+FFFD, and the byte that ended it is read again. *)
let units text =
  let size = String.length text in
  let out = Array.make size 0 in
  let count = ref 0 in
  let at = ref 0 in
  while !at < size do
    let lead = Char.code text.[!at] in
    incr at;
    if lead < 0x80 then begin
      out.(!count) <- lead;
      incr count
    end
    else begin
      let more, low, high, start =
        if 0xC2 <= lead && lead <= 0xDF then (1, 0x80, 0xBF, lead land 0x1F)
        else if 0xE0 <= lead && lead <= 0xEF then
          (2, (if lead = 0xE0 then 0xA0 else 0x80), (if lead = 0xED then 0x9F else 0xBF), lead land 0x0F)
        else if 0xF0 <= lead && lead <= 0xF4 then
          (3, (if lead = 0xF0 then 0x90 else 0x80), (if lead = 0xF4 then 0x8F else 0xBF), lead land 0x07)
        else (0, 0x80, 0xBF, 0xFFFD)
      in
      let point = ref start in
      let low = ref low in
      let high = ref high in
      let left = ref more in
      while !left > 0 do
        let next = if !at < size then Char.code text.[!at] else -1 in
        if next < !low || !high < next then begin
          point := 0xFFFD;
          left := 0
        end
        else begin
          point := (!point lsl 6) lor (next land 0x3F);
          low := 0x80;
          high := 0xBF;
          incr at;
          decr left
        end
      done;
      if !point < 0x10000 then begin
        out.(!count) <- !point;
        incr count
      end
      else begin
        out.(!count) <- 0xD800 + ((!point - 0x10000) lsr 10);
        out.(!count + 1) <- 0xDC00 + ((!point - 0x10000) land 0x3FF);
        count := !count + 2
      end
    end
  done;
  Array.sub out 0 !count

(* A set of units is a flat array of ranges: lo, hi, lo, hi. *)
let digitset = [| 0x30; 0x39 |]
let wordset = [| 0x30; 0x39; 0x41; 0x5A; 0x5F; 0x5F; 0x61; 0x7A |]

let spaceset =
  [| 0x09; 0x0D; 0x20; 0x20; 0xA0; 0xA0; 0x1680; 0x1680; 0x2000; 0x200A; 0x2028; 0x2029; 0x202F;
     0x202F; 0x205F; 0x205F; 0x3000; 0x3000; 0xFEFF; 0xFEFF |]

let lineends = [| 0x0A; 0x0A; 0x0D; 0x0D; 0x2028; 0x2029 |]

let inranges ranges unit =
  let count = Array.length ranges in
  let rec scan at = at < count && ((ranges.(at) <= unit && unit <= ranges.(at + 1)) || scan (at + 2)) in
  scan 0

let complement ranges =
  let out = ref [] in
  let from = ref 0 in
  for index = 0 to (Array.length ranges / 2) - 1 do
    let lo = ranges.(2 * index) and hi = ranges.((2 * index) + 1) in
    if !from < lo then out := (lo - 1) :: !from :: !out;
    from := hi + 1
  done;
  if !from <= 0xFFFF then out := 0xFFFF :: !from :: !out;
  Array.of_list (List.rev !out)

(* The ranges a set escape names; `name` is the unit of its letter. *)
let setranges name =
  let lower = name lor 0x20 in
  let set =
    if lower = Char.code 'd' then digitset else if lower = Char.code 'w' then wordset else spaceset
  in
  if name = lower then set else complement set

let isunitof chars unit = 0 <= unit && unit < 0x80 && String.contains chars (Char.chr unit)
let ishigh unit = 0xD800 <= unit && unit <= 0xDBFF

(* What a backslash may stand before to mean the character itself. *)
let syntaxchars = "^$\\.*+?()[]{}|/"

type patnode =
  | PChar of int
  | PClass of int array * bool
  | PStart
  | PEnd
  | PBoundary of bool
  | PGroup of patnode
  | PSeq of patnode list
  | PAlt of patnode list
  | PRepeat of patnode * int * int option

(* What is outside the subset, and the index of the unit it is at. *)
exception Refused of string * int

(* Counts multiply through nesting, and the product has a ceiling of its own. *)
let rec weigh node room =
  match node with
  | PRepeat (inner, min, max) ->
    let most = match max with Some value -> value | None -> min in
    if most > room then raise (Refused ("counts that multiply past " ^ string_of_int maxcount, 0));
    weigh inner (if 0 < most then room / most else room)
  | PGroup inner -> weigh inner room
  | PSeq nodes | PAlt nodes -> List.iter (fun kid -> weigh kid room) nodes
  | PChar _ | PClass _ | PStart | PEnd | PBoundary _ -> ()

(* The tree of a source given as units, or Refused. *)
let readunits src =
  let size = Array.length src in
  let pos = ref 0 in
  let depth = ref 0 in

  let refuse what at = raise (Refused (what, at)) in
  let unit at = if at < size then src.(at) else -1 in
  let is ch = unit !pos = Char.code ch in
  let isnext ch = unit (!pos + 1) = Char.code ch in

  (* The character at `at` as a sentence names it: both halves of one past the BMP. *)
  let named at =
    let point =
      if ishigh src.(at) then 0x10000 + ((src.(at) - 0xD800) lsl 10) + (src.(at + 1) - 0xDC00)
      else src.(at)
    in
    let buf = Buffer.create 4 in
    Buffer.add_utf_8_uchar buf (Uchar.of_int point);
    Buffer.contents buf
  in

  (* The value of `count` hex digits at `at`, or -1. *)
  let hexval at count =
    let rec read step value =
      if step = count then value
      else
        let digit = unit (at + step) in
        let digit =
          if 0x30 <= digit && digit <= 0x39 then digit - 0x30
          else if 0x41 <= digit && digit <= 0x46 then digit - 0x37
          else if 0x61 <= digit && digit <= 0x66 then digit - 0x57
          else -1
        in
        if digit < 0 then -1 else read (step + 1) ((value * 16) + digit)
    in
    read 0 0
  in

  (* One escaped character: its unit, or -1 when the escape names a set or an assertion. *)
  let escapedchar inclass =
    let at = !pos - 1 in
    if !pos >= size then refuse "a backslash at the end" at;
    let name = src.(!pos) in
    if isunitof "tnvfr" name then begin
      incr pos;
      match Char.chr name with 't' -> 0x09 | 'n' -> 0x0A | 'v' -> 0x0B | 'f' -> 0x0C | _ -> 0x0D
    end
    else if is 'x' then begin
      let value = hexval (!pos + 1) 2 in
      if value < 0 then refuse "\\x without two hex digits" at;
      pos := !pos + 3;
      value
    end
    else if is 'u' then begin
      let value = hexval (!pos + 1) 4 in
      if value < 0 then refuse "\\u without four hex digits" at;
      if 0xD800 <= value && value <= 0xDFFF then refuse "half of a character past the BMP" at;
      pos := !pos + 5;
      value
    end
    else if isunitof syntaxchars name || (inclass && is '-') then begin
      incr pos;
      name
    end
    else if isunitof "dDwWsS" name then -1
    else if (not inclass) && (is 'b' || is 'B') then -1
    else if inclass && is 'b' then begin
      incr pos;
      0x08
    end
    else refuse ("the escape \\" ^ named !pos) at
  in

  let parseclass () =
    let opened = !pos in
    incr pos;
    let negated = is '^' in
    if negated then incr pos;
    if is ']' then refuse "a class with no member, or with ] as its first" opened;
    let ranges = ref [] in
    let add lo hi = ranges := hi :: lo :: !ranges in

    (* One member: a unit, or -1 and the ranges of a set. *)
    let member () =
      let at = !pos in
      if at >= size then refuse "a class that does not end" opened;
      if is '[' then refuse "a [ in a class (write \\[)" at;
      if ishigh src.(at) then refuse "a character past the BMP in a class" at;
      incr pos;
      if src.(at) <> Char.code '\\' then (src.(at), [||])
      else
        let escaped = escapedchar true in
        if 0 <= escaped then (escaped, [||])
        else begin
          incr pos;
          (-1, setranges src.(!pos - 1))
        end
    in

    let first = ref true in
    while not (is ']') do
      if !pos >= size then refuse "a class that does not end" opened;
      if is '-' then begin
        (* A hyphen stands for itself only as the first member or the last. *)
        if (not !first) && not (isnext ']') then
          refuse "a hyphen in a class that is neither first, last nor between two characters" !pos;
        incr pos;
        add 0x2D 0x2D;
        first := false
      end
      else begin
        first := false;
        let at = !pos in
        let from, set = member () in
        if is '-' && not (isnext ']') then begin
          if from < 0 then refuse "a range from a class escape" at;
          incr pos;
          if !pos >= size then refuse "a class that does not end" opened;
          if is '-' then refuse "a range to an unescaped hyphen" !pos;
          let toat = !pos in
          let upto, _ = member () in
          if upto < 0 then refuse "a range to a class escape" toat;
          if upto < from then refuse "a range out of order" at;
          add from upto;
          (* The next character starts a new member, so a hyphen there would be a third end. *)
          if is '-' && not (isnext ']') then refuse "a hyphen after a range" !pos
        end
        else if 0 <= from then add from from
        else Array.iteri (fun index lo -> if index land 1 = 0 then add lo set.(index + 1)) set
      end
    done;
    incr pos;
    PClass (Array.of_list (List.rev !ranges), negated)
  in

  (* pos is at '{'. A count is {m}, {m,} or {m,n}, digits only. *)
  let parsecount () =
    let at = !pos in
    let scan = ref (!pos + 1) in
    let past = "a count past " ^ string_of_int maxcount in
    let nocount = "a { that opens no count (write \\{)" in

    (* No more than four digits are read, so the value fits any int. *)
    let number () =
      let start = !scan in
      let value = ref 0 in
      while 0x30 <= unit !scan && unit !scan <= 0x39 do
        if 4 <= !scan - start then refuse past at;
        value := (!value * 10) + (unit !scan - 0x30);
        incr scan
      done;
      if start = !scan then -1 else !value
    in

    let min = number () in
    if min < 0 then refuse nocount at;
    let max =
      if unit !scan <> Char.code ',' then Some min
      else begin
        incr scan;
        if unit !scan = Char.code '}' then None
        else
          let value = number () in
          if value < 0 then refuse nocount at;
          Some value
      end
    in
    if unit !scan <> Char.code '}' then refuse nocount at;
    let most = match max with Some value -> value | None -> min in
    if most < min then refuse "a count out of order" at;
    if maxcount < min || maxcount < most then refuse past at;
    pos := !scan + 1;
    (min, max)
  in

  let rec parsealt () =
    let first = parseseq () in
    let rest = ref [] in
    while is '|' do
      incr pos;
      rest := parseseq () :: !rest
    done;
    match !rest with [] -> first | rest -> PAlt (first :: List.rev rest)
  and parseseq () =
    let nodes = ref [] in
    while !pos < size && (not (is '|')) && not (is ')') do
      nodes := parseterm () :: !nodes
    done;
    PSeq (List.rev !nodes)
  and parseterm () =
    let atom = parseatom () in
    let at = !pos in
    let bounds =
      if is '*' then begin
        incr pos;
        Some (0, None)
      end
      else if is '+' then begin
        incr pos;
        Some (1, None)
      end
      else if is '?' then begin
        incr pos;
        Some (0, Some 1)
      end
      else if is '{' then Some (parsecount ())
      else None
    in
    match bounds with
    | None -> atom
    | Some (min, max) ->
      (match atom with
      | PStart | PEnd | PBoundary _ -> refuse "a quantifier on an assertion" at
      | _ -> ());
      if is '?' then refuse "a lazy quantifier (the greedy one matches the same texts)" !pos;
      if is '*' || is '+' || is '{' then refuse "a quantifier on a quantifier" !pos;
      PRepeat (atom, min, max)
  and parseatom () =
    let at = !pos in
    if is '(' then begin
      incr pos;
      if is '?' then begin
        if not (isnext ':') then refuse "a group that opens with (? and is not (?:" at;
        pos := !pos + 2
      end;
      incr depth;
      if maxdepth < !depth then refuse ("groups nested past " ^ string_of_int maxdepth) at;
      let inner = parsealt () in
      decr depth;
      if not (is ')') then refuse "a group that does not close" at;
      incr pos;
      PGroup inner
    end
    else if is '[' then parseclass ()
    else if is '.' then begin
      incr pos;
      PClass (lineends, true)
    end
    else if is '^' then begin
      incr pos;
      PStart
    end
    else if is '$' then begin
      incr pos;
      PEnd
    end
    else if is '\\' then begin
      incr pos;
      let escaped = escapedchar false in
      if 0 <= escaped then PChar escaped
      else begin
        let name = src.(!pos) in
        incr pos;
        if name = Char.code 'b' || name = Char.code 'B' then PBoundary (name = Char.code 'B')
        else PClass (setranges (name lor 0x20), name <> (name lor 0x20))
      end
    end
    else if is '*' || is '+' || is '?' then refuse "a quantifier with nothing to repeat" at
    else if is '{' then refuse "a { with nothing to repeat (write \\{)" at
    else if is '}' || is ']' then
      refuse ("a " ^ named at ^ " that closes nothing (write it with a backslash)") at
    else begin
      incr pos;
      if ishigh src.(at) then begin
        (* Its two units, in order. A quantifier here would repeat the second alone. *)
        incr pos;
        if is '*' || is '+' || is '?' || is '{' then
          refuse "a quantifier on a character past the BMP (group it)" !pos;
        PSeq [ PChar src.(at); PChar src.(at + 1) ]
      end
      else PChar src.(at)
    end
  in

  if size = 0 then refuse "an empty pattern" 0;
  let root = parsealt () in
  if !pos < size then refuse "a ) that closes nothing" !pos;
  weigh root maxcount;
  root

(* The tree of a source, or the sentence that says why it is outside the subset. *)
let readpattern source =
  match readunits (units source) with
  | root -> Ok root
  | exception Refused (what, at) ->
    Error (Printf.sprintf "pattern outside the subset: %s at %d: /%s/" what at source)

(* Nothing when the source is in the pattern subset, otherwise one sentence
   that says why not. *)
let checkpattern source = match readpattern source with Ok _ -> None | Error sentence -> Some sentence

type step =
  | SChar of int
  | SClass of int array * bool
  | SStart
  | SEnd
  | SBoundary of bool
  | SSplit of int * int
  | SJump of int
  | SMatch

(* The tree as a flat array of steps. A count is written out turn by turn. *)
let steps root =
  let prog = ref (Array.make 64 SMatch) in
  let count = ref 0 in

  let emit step =
    if !count = Array.length !prog then begin
      let wider = Array.make (2 * !count) SMatch in
      Array.blit !prog 0 wider 0 !count;
      prog := wider
    end;
    !prog.(!count) <- step;
    incr count;
    !count - 1
  in

  (* A split is emitted before the step it jumps past is known. *)
  let splitto split = !prog.(split) <- SSplit (split + 1, !count) in

  let rec build node =
    match node with
    | PChar unit -> ignore (emit (SChar unit))
    | PClass (ranges, negated) -> ignore (emit (SClass (ranges, negated)))
    | PStart -> ignore (emit SStart)
    | PEnd -> ignore (emit SEnd)
    | PBoundary negated -> ignore (emit (SBoundary negated))
    | PGroup inner -> build inner
    | PSeq nodes -> List.iter build nodes
    | PAlt branches ->
      let jumps = ref [] in
      let rec each branches =
        match branches with
        | [] -> ()
        | [ last ] -> build last
        | branch :: rest ->
          let split = emit SMatch in
          build branch;
          jumps := emit SMatch :: !jumps;
          splitto split;
          each rest
      in
      each branches;
      List.iter (fun jump -> !prog.(jump) <- SJump !count) !jumps
    | PRepeat (inner, min, max) -> (
      for _turn = 1 to min do
        build inner
      done;
      match max with
      | None ->
        let split = emit SMatch in
        build inner;
        ignore (emit (SJump split));
        splitto split
      | Some most ->
        let splits = ref [] in
        for _turn = min + 1 to most do
          splits := emit SMatch :: !splits;
          build inner
        done;
        List.iter splitto !splits)
  in

  build root;
  ignore (emit SMatch);
  Array.sub !prog 0 !count

(* Is the compiled pattern found anywhere in the units of a text? They are
   read once, left to right, holding the set of steps that are live. *)
let run prog subject =
  let size = Array.length subject in
  let count = Array.length prog in
  let mark = Array.make count (-1) in
  let stack = Array.make ((2 * count) + 1) 0 in
  let found = ref false in
  let isword at = 0 <= at && at < size && inranges wordset subject.(at) in

  (* Add a step at a position, following the steps that take no character. *)
  let add list filled first pos =
    let filled = ref filled in
    let top = ref 1 in
    stack.(0) <- first;
    while 0 < !top do
      decr top;
      let pc = stack.(!top) in
      if mark.(pc) <> pos then begin
        mark.(pc) <- pos;
        let follow =
          match prog.(pc) with
          | SJump target -> target
          | SSplit (next, other) ->
            stack.(!top) <- other;
            incr top;
            next
          | SStart -> if pos = 0 then pc + 1 else -1
          | SEnd -> if pos = size then pc + 1 else -1
          | SBoundary negated ->
            if (isword (pos - 1) <> isword pos) <> negated then pc + 1 else -1
          | SMatch ->
            found := true;
            -1
          | SChar _ | SClass _ ->
            list.(!filled) <- pc;
            incr filled;
            -1
        in
        if 0 <= follow then begin
          stack.(!top) <- follow;
          incr top
        end
      end
    done;
    !filled
  in

  let live = ref (Array.make count 0) in
  let next = ref (Array.make count 0) in
  let nlive = ref 0 in
  let pos = ref 0 in
  let running = ref true in
  while !running do
    (* A new thread at every position: the pattern may be found anywhere. *)
    nlive := add !live !nlive 0 !pos;
    if !found || size <= !pos then running := false
    else begin
      let unit = subject.(!pos) in
      let nnext = ref 0 in
      (* The steps added for pos + 1 are marked with pos + 1, so one mark serves both lists. *)
      for index = 0 to !nlive - 1 do
        let pc = !live.(index) in
        let takes =
          match prog.(pc) with
          | SChar want -> unit = want
          | SClass (ranges, negated) -> inranges ranges unit <> negated
          | _ -> false
        in
        if takes then nnext := add !next !nnext (pc + 1) (!pos + 1)
      done;
      if !found then running := false
      else begin
        let spare = !live in
        live := !next;
        next := spare;
        nlive := !nnext;
        incr pos
      end
    end
  done;
  !found

(* Is the pattern found anywhere in the text? No for a source outside the subset. *)
let regex_find pattern text =
  match readpattern pattern with Ok root -> run (steps root) (units text) | Error _ -> false

(* ---- runner -------------------------------------------------------- *)

(* The function under test. Arguments arrive as JSON values; failure is
   reported by raising. *)
type subject = json list -> json

(* A subject that may MUTATE its arguments, which `match.args` can then assert
   on. `minor/setpath` is the case in point: eight of its nine entries assert
   that the store was rewritten in place, and `merge/integrity` all six.

   OCaml's `json` is immutable, so a consumer holding a converted copy has no
   way to write through a `json list`. The arguments arrive as an ARRAY it may
   overwrite in place, and the runner reads it back after the call.

   Separate from `subject` rather than replacing it: a signature change would
   break every consumer for a capability most subjects do not need. omni-rust
   and omni-cpp carry the same pair, for the same reason. Dynamic-language
   ports need neither - their shims write the mutation back into omni's own
   object, because the value is shared. *)
type subject_args = json array -> json

type testsubject = Subject of subject | Subject_args of subject_args

(* Run-time options for a set of test entries. The canonical flags `all` and
   `wait` are optional arguments of `runsetflags` instead, so that a record
   literal of these two fields still builds. *)
type flags = { null : bool; name : string option }

let default_flags = { null = true; name = None }
let nonull_flags = { null = false; name = None }

(* The host of the system under test. Every hook is optional. *)
type provider = {
  subject : (string -> subject option) option;
  client : (json -> provider) option;
  contextify : (json -> json) option;
  inject : (json -> json -> json) option;
  (* Build the `match.err` base from the failure, REPLACING [errify].

     OCaml reports a subject failure as its message and nothing else, so a
     library whose errors carry a code has no other way to put one in the
     base. The hook receives that message and returns the base, letting a
     spec assert [match: {err: {code: "x"}}] instead of pattern-matching
     prose. *)
  errify : (string -> json) option;
}

let empty_provider =
  { subject = None; client = None; contextify = None; inject = None; errify = None }

(* The newest spec format version this runner understands. A spec with no
   OMNI block is version 0: the original, lenient format, frozen forever.
   Version 1 turns on strict entry validation (see checkentry). *)
let specversion = 1

(* Capability strings this runner supports beyond the version baseline. A
   spec's OMNI.requires list is checked against this: an unknown
   capability refuses the spec loudly at load time, instead of a lagging
   port silently mis-running it. A spec turns each on only by requiring
   it. *)
let capabilities : string list = [ "ctxargs"; "fn"; "wait" ]

(* The complete set of fields an entry may carry. Under version 1 anything
   else is an error: an unrecognised key is almost always a typo'd
   assertion, and a typo'd assertion is a test that silently stopped
   testing. *)
let entryfields = [ "in"; "args"; "ctx"; "out"; "err"; "match"; "client"; "id"; "doc" ]

(* Entry fields a capability adds, permitted only in a spec that requires it. *)
let capfields = [ ("fn", "fn"); ("wait", "wait") ]

(* Load a spec: a path to a JSON file. *)
let loadspec path =
  if not (Sys.file_exists path) then raise (Omni_error ("omni: cannot read spec: " ^ path));
  let channel = open_in_bin path in
  let length = in_channel_length channel in
  let text = really_input_string channel length in
  close_in channel;
  parse text

(* Read the spec's format version from its optional top-level OMNI block,
   and refuse a spec this runner cannot faithfully run: a version newer
   than specversion, or a required capability not in capabilities. Only a
   genuinely absent OMNI key is legacy - `OMNI: null` (or a malformed
   requires/version) is a spec error, checked by presence, not by a null
   test, so a present null is never mistaken for absence. *)
let resolveversion alltests =
  if not (jhas alltests "OMNI") then 0
  else
    let meta = jget alltests "OMNI" in
    if not (ismap meta) then raise (Omni_error "omni: malformed OMNI version block");

    let version =
      match jget meta "version" with
      | Num v when Float.is_integer v -> v
      | _ -> raise (Omni_error "omni: malformed OMNI version block")
    in

    if version < 0.0 || float_of_int specversion < version then
      raise (Omni_error ("omni: unsupported spec version: " ^ numstr version));

    (if jhas meta "requires" then
       match jget meta "requires" with
       | JList items ->
         List.iter
           (fun cap ->
             match cap with
             | Str text when List.mem text capabilities -> ()
             | _ -> raise (Omni_error ("omni: spec requires unsupported capability: " ^ stringify cap)))
           items
       | _ -> raise (Omni_error "omni: malformed OMNI requires list"));

    int_of_float version

(* The capabilities a spec requires, which resolveversion has already
   checked against capabilities. *)
let resolverequires alltests =
  match jget (jget alltests "OMNI") "requires" with
  | JList items -> List.filter_map asstr items
  | _ -> []

(* Find `primary.<name>`, then `<name>`, then the whole spec. *)
let resolvespec name alltests =
  if name = "" then alltests
  else
    let primary = jget (jget alltests "primary") name in
    if not (isabsent primary) then primary
    else
      let section = jget alltests name in
      if not (isabsent section) then section else alltests

(* Nulls (and absent values) become NULLMARK. Always a fresh copy. *)
let rec fixjson value donull =
  (* Canonical returns the value UNCHANGED when donull is false
     (typescript/src/Runner.ts): absent stays absent and null stays null.
     Answering Null for both collapsed two states the corpus distinguishes, so
     a subject that correctly returned nothing was compared against null and
     marked wrong - `minor/clone#13`, `minor/getprop#4`, `minor/getelem#9`.
     Same defect the other ports carried (#17, #23, #25); this one was missed
     because no consumer had exercised it. *)
  if isnone value then (if donull then Str nullmark else value)
  else
    match value with
    | JList entries -> JList (List.map (fun entry -> fixjson entry donull) entries)
    | JMap entries -> JMap (List.map (fun (key, entry) -> (key, fixjson entry donull)) entries)
    | other -> other

(* The JSON form of an error: always at least {name,message}. *)
let errify message = JMap [ ("name", Str "Error"); ("message", Str message) ]

(* The message an `err` expectation matches. *)
let errmessage err =
  match err with
  | Omni_error message -> message
  | Failure message -> message
  | other -> Printexc.to_string other

(* The source of a want that is a pattern: two slashes around one unit or
   more, none of them a line end. Any other want is a text. *)
let sourceof want =
  let len = String.length want in
  let rec lineend at =
    at < len
    && (want.[at] = '\n' || want.[at] = '\r'
       || (want.[at] = '\xe2' && at + 2 < len && want.[at + 1] = '\x80'
          && (want.[at + 2] = '\xa8' || want.[at + 2] = '\xa9'))
       || lineend (at + 1))
  in
  if len < 3 || want.[0] <> '/' || want.[len - 1] <> '/' || lineend 0 then None
  else Some (String.sub want 1 (len - 2))

(* Whether the want is found in the value, or the gate's sentence for a
   pattern outside the subset. *)
let matchleaf check base =
  if deepequal check base then Ok true
  else
    let want =
      match asstr check with
      | Some text when text = undefmark || text = nullmark -> Null
      | _ -> check
    in
    if isnone want then Ok (isnone base || asstr base = Some nullmark)
    else
      match asstr want with
      (* An empty want is not a wildcard: the empty string is a substring of
         everything, so `match:{out:""}` (or `err:""`) would accept any value. *)
      | Some "" -> Ok (asstr base = Some "")
      | Some text -> (
        let basestr = stringify base in
        match sourceof text with
        | Some source ->
          Result.map (fun root -> run (steps root) (units basestr)) (readpattern source)
        | None ->
          let lowbase = String.lowercase_ascii basestr in
          let lowwant = String.lowercase_ascii text in
          let blen = String.length lowbase in
          let wlen = String.length lowwant in
          let rec search at =
            if at + wlen > blen then false
            else if String.sub lowbase at wlen = lowwant then true
            else search (at + 1)
          in
          Ok (wlen = 0 || search 0))
      | None -> Ok (deepequal want base)

(* Match one leaf: for a string, a /pattern/, or a substring that ignores the
   case of A to Z. *)
let matchval check base =
  match matchleaf check base with
  | Ok verdict -> verdict
  | Error sentence -> raise (Omni_error ("omni: " ^ sentence))

(* Convert NULLMARK sentinels back into real nulls. *)
let nullmodifier value =
  match asstr value with
  | Some text when text = nullmark -> Null
  | Some text ->
    let buf = Buffer.create (String.length text) in
    let mlen = String.length nullmark in
    let at = ref 0 in
    while !at < String.length text do
      if !at + mlen <= String.length text && String.sub text !at mlen = nullmark then begin
        Buffer.add_string buf "null";
        at := !at + mlen
      end
      else begin
        Buffer.add_char buf text.[!at];
        incr at
      end
    done;
    Str (Buffer.contents buf)
  | None -> value

(* The spec-defined part of an entry (drop runner bookkeeping). *)
let entrysummary entry =
  match entry with
  | JMap entries ->
    JMap (List.filter (fun (key, _) -> key <> "res" && key <> "thrown" && key <> "ctx") entries)
  | other -> other

(* The label of one entry, for failure messages. *)
let entryref label index entry =
  let id = jget entry "id" in
  let idpart = if isabsent id then "" else " (" ^ stringify id ^ ")" in
  Printf.sprintf "%s[%d]%s" label index idpart

let fail label index entry reason expected actual =
  let buf = Buffer.create 128 in
  Buffer.add_string buf (Printf.sprintf "omni: %s: %s" (entryref label index entry) reason);
  (match expected with
  | Some text -> Buffer.add_string buf ("\n  expected: " ^ text)
  | None -> ());
  (match actual with Some text -> Buffer.add_string buf ("\n  actual:   " ^ text) | None -> ());
  Buffer.add_string buf ("\n  entry:    " ^ stringify (entrysummary entry));
  Omni_error (Buffer.contents buf)

(* The runner's own use of a want: a pattern the gate refuses fails the entry. *)
let found label index entry check base =
  match matchleaf check base with
  | Ok verdict -> verdict
  | Error sentence -> raise (fail label index entry sentence None None)

let iswait wait = match jget wait "cause" with Str cause -> cause <> "" | _ -> false

(* Strict entry validation, applied when the spec declares version 1 or
   later. The lenient format converts each of these mistakes into a
   silent pass or a dead field; here they fail with the entry named. *)
let checkentry label index entry requires =
  (match entry with
  | JMap fields ->
    List.iter
      (fun (key, _) ->
        let capfield =
          match List.assoc_opt key capfields with Some cap -> List.mem cap requires | None -> false
        in
        if not (List.mem key entryfields || capfield) then
          raise (fail label index entry ("unknown entry field: " ^ key) None None))
      fields
  | _ -> raise (fail label index entry "entry is not a map" None None));

  (if List.mem "ctxargs" requires then begin
     if jhas entry "in" && (jhas entry "args" || jhas entry "ctx") then
       raise (fail label index entry "entry has in beside args or ctx" None None)
   end
   else
     let argsources = List.length (List.filter (fun key -> jhas entry key) [ "in"; "args"; "ctx" ]) in
     if 1 < argsources then
       raise (fail label index entry "entry has more than one of in, args, ctx" None None));

  (match jget entry "fn" with
  | Absent -> ()
  | Str fn when fn <> "" -> ()
  | _ -> raise (fail label index entry "entry fn is not a name" None None));

  (match jget entry "wait" with
  | Absent -> ()
  | wait -> if not (iswait wait) then raise (fail label index entry "entry wait has no cause" None None));

  (* `err` here is a presence-and-non-null check (an `err: null` entry is
     not "expects an error"), but `out` is presence alone - the two
     sentinels the rest of the runner distinguishes throughout. *)
  if (not (isnone (jget entry "err"))) && jhas entry "out" then
    raise (fail label index entry "entry has both err and out" None None);

  if jhas entry "id" && not (isstr (jget entry "id")) then
    raise (fail label index entry "entry id is not a string" None None)

(* Validate a version-1 group up front, against the AUTHORED entries -
   null-normalisation would otherwise rewrite an authored null (e.g. id:
   null) into a sentinel string and hide it from validation. A malformed
   spec is a spec error, not a test result, so it fails before any
   subject runs. *)
let checkset label testspec normalset requires =
  let origset =
    if ismap testspec then
      match aslist (jget testspec "set") with Some entries -> entries | None -> normalset
    else normalset
  in

  let emptyflag = match jget testspec "empty" with Bool true -> true | _ -> false in

  if [] = origset && not emptyflag then raise (Omni_error ("omni: empty test set: " ^ label));

  List.iteri (fun index entry -> checkentry label index entry requires) origset

(* Check that every leaf of `check` is present, and matches, in `base`. *)
let rec matchcheck label index entry check base path =
  let where = if path = [] then "<root>" else pathify path in
  match check with
  | JList entries ->
    List.iteri
      (fun at subcheck -> matchcheck label index entry subcheck base (path @ [ string_of_int at ]))
      entries
  | JMap entries ->
    List.iter (fun (key, subcheck) -> matchcheck label index entry subcheck base (path @ [ key ])) entries
  | leaf ->
    let baseval = getpath base path in
    (* The sentinels are tested BEFORE the identity check below. Otherwise a
       subject returning the literal string "__UNDEF__" satisfies an
       assertion that the key is absent - two mutually exclusive states
       passing one check. A sentinel that accepts its own literal is not a
       sentinel. (NULLMARK still accepts NULLMARK: under the default null
       flag a real null has already been normalised to it, so the two are
       genuinely indistinguishable here - that one needs a raw-value escape,
       not an ordering change.) *)

    (* Explicitly absent: satisfied only by a genuinely missing key, never
       by a present null (the distinction the sentinels exist to keep). *)
    if asstr leaf = Some undefmark then begin
      if not (isabsent baseval) then
        raise
          (fail label index entry ("expected absent at " ^ where) (Some "absent")
             (Some (stringify baseval)))
    end
      (* Explicitly null: satisfied only by a present null. *)
    else if asstr leaf = Some nullmark then begin
      if not (isnull baseval || asstr baseval = Some nullmark) then
        raise
          (fail label index entry ("expected null at " ^ where) (Some "null")
             (Some (stringify baseval)))
    end
      (* Explicitly present: any present value, including null. *)
    else if asstr leaf = Some existsmark then begin
      if isabsent baseval then
        raise
          (fail label index entry ("expected present at " ^ where) (Some "present") (Some "absent"))
    end
      (* Identical values match. This sits below the sentinel branches on
         purpose - see the note above. *)
    else if deepequal leaf baseval then ()
      (* A concrete expectation never matches a missing key - a match leaf
         against an absent value must fail, not substring-match "undefined". *)
    else if isabsent baseval then
      raise
        (fail label index entry ("match failed at " ^ where) (Some (stringify leaf)) (Some "absent"))
    else if not (found label index entry leaf baseval) then
      raise
        (fail label index entry ("match failed at " ^ where) (Some (stringify leaf))
           (Some (stringify baseval)))

let checkresult label index entry args res =
  let entryerr = jget entry "err" in
  if not (isnone entryerr) then
    raise
      (fail label index entry "expected error did not occur" (Some (stringify entryerr))
         (Some (stringify res)));

  let check = jget entry "match" in
  let matched = not (isnone check) in

  if matched then begin
    let base =
      JMap
        [
          ("in", jget entry "in");
          ("args", JList args);
          ("out", jget entry "res");
          ("ctx", jget entry "ctx");
        ]
    in
    matchcheck label index entry check base []
  end;

  let out = jget entry "out" in

  if deepequal res out then ()
    (* NOTE: a match with no explicit out is a complete check on its own. *)
  else if matched && (isnone out || asstr out = Some nullmark) then ()
  else raise (fail label index entry "result mismatch" (Some (stringify out)) (Some (stringify res)))

(* The error base a `match.err` sees: the provider's own, when it has one. *)
let errbase message (provider : provider) =
  match provider.errify with Some hook -> hook message | None -> errify message

let handleerror label index entry message provider =
  let entryerr = jget entry "err" in

  if isnone entryerr then
    raise (fail label index entry "unexpected error" None (Some message))
  else
    let istrue = match entryerr with Bool true -> true | _ -> false in
    if istrue || found label index entry entryerr (Str message) then begin
      let check = jget entry "match" in
      if not (isnone check) then
        let base =
          JMap
            [
              ("in", jget entry "in");
              ("out", jget entry "res");
              ("ctx", jget entry "ctx");
              ("err", errbase message provider);
            ]
        in
        matchcheck label index entry check base []
    end
    else
      raise (fail label index entry "error mismatch" (Some (stringify entryerr)) (Some message))

(* What a runner returns for one named spec section. *)
type runpack = {
  spec : json;
  set : string -> json;
  runset : json -> subject option -> unit;
  runsetflags : ?all:bool -> ?wait:json -> json -> flags -> subject option -> unit;
  (* Everything runsetflags does, for a subject that may rewrite its
     arguments. See `subject_args`. *)
  runsetflags_args : ?all:bool -> ?wait:json -> json -> flags -> subject_args -> unit;
  defsubject : subject option;
  client : provider;
}

let resolvesubject name (provider : provider) =
  if name = "" then None
  else match provider.subject with None -> None | Some resolve -> resolve name

(* An entry with no `out` expects a null (or absent) result. *)
let resolveentry entry (flags : flags) =
  if flags.null && isnone (jget entry "out") then jset entry "out" (Str nullmark) else entry

let resolvetestpack name entry subject (provider : provider) clients fnon =
  let client, subject =
    match asstr (jget entry "client") with
    | None -> (provider, subject)
    | Some clientname -> (
      match List.assoc_opt clientname clients with
      | None -> raise (Omni_error ("omni: unknown client: " ^ clientname))
      | Some client ->
        (client, match resolvesubject name client with Some found -> Some (Subject found) | None -> subject))
  in
  match asstr (jget entry "fn") with
  | Some fn when fnon -> (
    match resolvesubject fn client with
    | Some found -> Some (Subject found)
    | None -> raise (Omni_error ("omni: unknown fn: " ^ fn)))
  | _ -> subject

(* Build the argument list: `ctx`, `args`, or `in`. Under `ctxargs` an
   entry with both passes the context first, then each argument. *)
let resolveargs entry (provider : provider) ctxargs =
  let hasctx = jhas entry "ctx" in
  let hasargs = jhas entry "args" in
  let listargs () = match jget entry "args" with JList list -> list | other -> [ other ] in
  let args =
    if ctxargs && hasctx && hasargs then jget entry "ctx" :: listargs ()
    else if hasctx then [ jget entry "ctx" ]
    else if hasargs then listargs ()
    else [ clone (jget entry "in") ]
  in
  match args with
  | first :: rest when (hasctx || hasargs) && ismap first ->
    let first = match provider.contextify with Some contextify -> contextify first | None -> first in
    (* json has no variant to hold a live provider, so the canonical
       `first.client = testpack.client` becomes presence, not identity. *)
    let first = jset first "client" (Bool true) in
    (first :: rest, jset entry "ctx" first)
  | _ -> (args, entry)

(* The runner-side waits: entry id to its declaration. Each must name an
   entry of the set, so a declaration cannot outlive the entry it held. *)
let resolvewaits label wait origset =
  match wait with
  | None | Some (Absent | Null) -> []
  | Some (JMap waits) ->
    let ids = List.filter_map (fun entry -> asstr (jget entry "id")) origset in
    List.iter
      (fun (id, decl) ->
        if not (List.mem id ids) then
          raise (Omni_error ("omni: " ^ label ^ ": wait names no entry: " ^ id));
        if not (iswait decl) then
          raise (Omni_error ("omni: " ^ label ^ ": wait for " ^ id ^ " has no cause")))
      waits;
    waits
  | Some _ -> raise (Omni_error ("omni: " ^ label ^ ": wait flag is not a map"))

(* A raw error is the entry's, for an `err` expectation to meet; the
   runner's own failure passes through. *)
let entryerror label index entry (provider : provider) err =
  match err with
  | Omni_error _ -> raise err
  | _ -> handleerror label index entry (errmessage err) provider

let runentry label (flags : flags) index entry subject (provider : provider) ctxargs =
  (* An args-subject may overwrite its argument array; the runner reads it
     back so `match.args` sees what the subject actually did. *)
  let invoke args =
    match subject with
    | Subject call -> (args, call args)
    | Subject_args call ->
      let cells = Array.of_list args in
      let res = call cells in
      (Array.to_list cells, res)
  in
  match resolveargs entry provider ctxargs with
  | exception err -> entryerror label index entry provider err
  | args, entry -> (
    match invoke args with
    | args, res ->
      let fixed = fixjson res flags.null in
      checkresult label index (jset entry "res" fixed) args fixed
    | exception err -> entryerror label index entry provider err)

(* Make a runner for a spec value and a provider. Resolving the version
   here - outside the returned closure - fails fast: a spec this runner
   cannot faithfully run is refused as soon as the runner is made, before
   any group name is even chosen. *)
let make_runner_spec alltests (provider : provider) =
  let specversion = resolveversion alltests in
  let requires = resolverequires alltests in
  let ctxargs = List.mem "ctxargs" requires in
  let fnon = List.mem "fn" requires in
  let waiton = List.mem "wait" requires in
  fun name store ->
   let spec = resolvespec name alltests in

   (* A spec may define clients that a given test run never references. *)
   let clients =
     match (asmap (jget (jget spec "DEF") "client"), provider.client) with
     | Some entries, Some clientmaker ->
       List.map
         (fun (clientname, cdef) ->
           let copts = jget (jget cdef "test") "options" in
           let copts = if isabsent copts then JMap [] else copts in
           let copts =
             match (provider.inject, store) with
             | Some inject, Some storeval when ismap storeval -> inject copts storeval
             | _ -> copts
           in
           (clientname, clientmaker copts))
         entries
     | _ -> []
   in

   let defsubject = resolvesubject name provider in

   let drive all wait testspec (flags : flags) testsubject =
     let label =
       match flags.name with Some text -> text | None -> if name = "" then "set" else name
     in

     let subject =
       match testsubject with
       | Some _ -> testsubject
       | None -> Option.map (fun found -> Subject found) defsubject
     in
     if Option.is_none subject && not fnon then
       raise (Omni_error ("omni: no test subject for: " ^ label));

     let testspecmap = fixjson testspec flags.null in
     let testset =
       match aslist (jget testspecmap "set") with
       | Some entries -> entries
       | None -> raise (Omni_error ("omni: test spec has no set: " ^ label))
     in

     (* Validated against the AUTHORED `testspec`, not the null-normalised
        `testset` above - see checkset. *)
     if 1 <= specversion then checkset label testspec testset requires;

     let origset = match aslist (jget testspec "set") with Some entries -> entries | None -> testset in
     let waits = resolvewaits label wait origset in

     let runone index rawentry =
       if not (ismap rawentry) then
         raise (Omni_error (Printf.sprintf "omni: %s[%d]: entry is not a map" label index));

       let entry = resolveentry rawentry flags in

       (* A hook's raw error before the subject starts is still the entry's,
          and runs through the held path like any other failure. *)
       let resolved =
         match resolvetestpack name entry subject provider clients fnon with
         | Some entrysubject -> Ok entrysubject
         | None -> raise (Omni_error ("omni: no test subject for: " ^ label))
         | exception (Omni_error _ as err) -> raise err
         | exception prestart -> Error prestart
       in

       let held =
         if waiton && jhas entry "wait" then Some (jget entry "wait")
         else Option.bind (asstr (jget entry "id")) (fun id -> List.assoc_opt id waits)
       in

       let run () =
         match resolved with
         | Ok entrysubject -> runentry label flags index entry entrysubject provider ctxargs
         | Error prestart -> handleerror label index entry (errmessage prestart) provider
       in

       match held with
       | None -> run ()
       | Some heldwait -> (
         match run () with
         | () ->
           raise (fail label index entry ("stale wait: " ^ stringify (jget heldwait "cause")) None None)
         | exception Omni_error _ -> ())
     in

     let failures = ref [] in
     List.iteri
       (fun index rawentry ->
         match runone index rawentry with
         | () -> ()
         | exception Omni_error message when all -> failures := message :: !failures)
       testset;

     match List.rev !failures with
     | [] -> ()
     | messages ->
       raise
         (Omni_error
            (Printf.sprintf "omni: %s: %d of %d entries failed\n%s" label (List.length messages)
               (List.length testset) (String.concat "\n" messages)))
   in

   let runsetflags ?(all = false) ?wait testspec flags testsubject =
     drive all wait testspec flags (Option.map (fun found -> Subject found) testsubject)
   in
   let runsetflags_args ?(all = false) ?wait testspec flags argsubject =
     drive all wait testspec flags (Some (Subject_args argsubject))
   in

   {
     spec;
     set = (fun setname -> jget spec setname);
     runset = (fun testspec testsubject -> runsetflags testspec default_flags testsubject);
     runsetflags;
     runsetflags_args;
     defsubject;
     client = provider;
   }

(* Make a runner for a spec file path and a provider. *)
let make_runner path (provider : provider) = make_runner_spec (loadspec path) provider
