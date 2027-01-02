(* RUN: make test
   RUN-SOME: ./build/omnitest basic

   The Fibonacci conformance suite: every omni port runs this same set of
   groups, from the same spec/fib.json, against the same fib library.

   No third-party test framework: a failing omni check raises Omni_error,
   which alcotest or ounit reports as a failure. This harness keeps
   `make test` dependency-free. *)

open Omni

let only = ref None
let passcount = ref 0
let failcount = ref 0

(* Find the shared spec directory by walking up from the working dir. *)
let specfile name =
  let rec search dir step =
    if step >= 8 then raise (Omni_error ("omni: spec not found: " ^ name))
    else
      let cand = Filename.concat (Filename.concat dir "spec") name in
      if Sys.file_exists cand then cand else search (Filename.concat dir Filename.parent_dir_name) (step + 1)
  in
  search (Sys.getcwd ()) 0

let fibsub args = Fib.fib (List.nth args 0)
let fibseqsub args = Fib.fibseq (List.nth args 0)
let fibrangesub args = Fib.fibrange (List.nth args 0) (List.nth args 1)
let fibinfosub args = Fib.fibinfo (List.nth args 0)
let fibctxsub args = Fib.fibctx (List.nth args 0)

(* A subject that returns the literal string "__UNDEF__" as ordinary data -
   it must not satisfy an __UNDEF__ (absent) match assertion. *)
let undefsub _args = JMap [ ("a", Str "__UNDEF__") ]

(* The pattern pins reach matchval and checkpattern through these subjects,
   which count their calls so that the suite can tell a skipped entry. *)
let patterncalls = ref 0

let matchvalsub args =
  incr patterncalls;
  match args with
  | [ want; value ] -> Bool (matchval want value)
  | _ -> raise (Failure "omni: matchval takes a want and a value")

let checkpatternsub args =
  incr patterncalls;
  match args with
  | [ Str source ] -> Str (match checkpattern source with Some sentence -> sentence | None -> "")
  | _ -> raise (Failure "omni: checkpattern takes one text")

(* How many entries of a spec name one of the two subjects. *)
let rec patternentries value =
  match value with
  | JList entries -> List.fold_left (fun sum entry -> sum + patternentries entry) 0 entries
  | JMap entries ->
    let own =
      match List.assoc_opt "fn" entries with Some (Str ("matchval" | "checkpattern")) -> 1 | _ -> 0
    in
    List.fold_left (fun sum (_, entry) -> sum + patternentries entry) own entries
  | _ -> 0

(* The provider hosts the system under test. `shift` offsets the Fibonacci
   index, so that a client-specific subject is observably different.
   `contextify` marks the map, so the context group can prove the hook
   ran. *)
let rec fibprovider shift =
  {
    empty_provider with
    subject =
      Some
        (fun name ->
          match name with
          | "fib" ->
            Some
              (fun args ->
                match asnum (List.nth args 0) with
                | Some num -> Fib.fib (Num (num +. shift))
                | None -> Fib.fib (List.nth args 0))
          | "fibseq" -> Some fibseqsub
          | "fibrange" -> Some fibrangesub
          | "fibinfo" -> Some fibinfosub
          | "matchval" -> Some matchvalsub
          | "checkpattern" -> Some checkpatternsub
          | _ -> None);
    client =
      Some
        (fun options ->
          match asnum (jget options "shift") with
          | Some num -> fibprovider num
          | None -> fibprovider 0.0);
    contextify = Some (fun ctxval -> jset ctxval "mark" (Str "CTX"));
  }

(* Derive fib's error code from its message. *)
let fiberrcode message =
  let has needle =
    let nlen = String.length needle and mlen = String.length message in
    let rec scan at = at + nlen <= mlen && (String.sub message at nlen = needle || scan (at + 1)) in
    scan 0
  in
  if has "negative index" then "fib_negative"
  else if has "non-integer" then "fib_noninteger"
  else if has "not a number" then "fib_notanumber"
  else "fib_unknown"

(* The same provider, plus the `errify` hook: fib's errors gain a CODE.

   A SECOND runner rather than a hook on [fibprovider], so that the
   `error` group keeps exercising the DEFAULT errify. *)
let fibcodedprovider () =
  {
    (fibprovider 0.0) with
    errify =
      Some
        (fun message ->
          JMap
            [
              ("name", Str "Error");
              ("message", Str message);
              ("code", Str (fiberrcode message));
            ]);
  }

let testcase name body =
  match !only with
  | Some wanted when wanted <> name -> ()
  | _ -> (
    match body () with
    | () ->
      incr passcount;
      print_endline ("ok   - " ^ name)
    | exception err ->
      incr failcount;
      print_endline ("FAIL - " ^ name);
      print_endline (errmessage err))

(* The runner must fail when the subject is wrong - otherwise a green suite
   means nothing. *)
let badspec =
  JMap
    [
      ( "fib",
        JMap
          [
            ( "wrongout",
              JMap
                [
                  ( "set",
                    JList
                      [
                        JMap [ ("in", Num 5.0); ("out", Num 5.0) ];
                        JMap [ ("in", Num 6.0); ("out", Num 999.0) ];
                      ] );
                ] );
            ( "wrongerr",
              JMap [ ("set", JList [ JMap [ ("in", Num 1.0); ("err", Str "never happens") ] ]) ] );
            ( "wrongmatch",
              JMap
                [
                  ( "set",
                    JList [ JMap [ ("in", Num 6.0); ("match", JMap [ ("out", Num 999.0) ]) ] ] );
                ] );
            ( "missing",
              JMap
                [
                  ( "set",
                    JList
                      [
                        JMap
                          [
                            ("in", Num 6.0);
                            ("match", JMap [ ("out", JMap [ ("nope", Str "__EXISTS__") ]) ]);
                          ];
                      ] );
                ] );
            (* A concrete match leaf against a missing key must fail, not
               substring-match the text "undefined". *)
            ( "matchabsent",
              JMap
                [
                  ( "set",
                    JList
                      [
                        JMap
                          [
                            ("in", Num 6.0);
                            ("match", JMap [ ("out", JMap [ ("nope", Str "fine") ]) ]);
                          ];
                      ] );
                ] );
            (* __UNDEF__ (absent) must not be satisfied by a present null. *)
            ( "undefonnull",
              JMap
                [
                  ( "set",
                    JList
                      [
                        JMap
                          [
                            ("in", Num 0.0);
                            ("match", JMap [ ("out", JMap [ ("prev", Str "__UNDEF__") ]) ]);
                          ];
                      ] );
                ] );
            (* __NULL__ (present null) must not be satisfied by an absent key. *)
            ( "nullonabsent",
              JMap
                [
                  ( "set",
                    JList
                      [
                        JMap
                          [
                            ("in", Num 6.0);
                            ("match", JMap [ ("out", JMap [ ("nope", Str "__NULL__") ]) ]);
                          ];
                      ] );
                ] );
            (* A subject returning the literal string "__UNDEF__" as
               ordinary data must not satisfy an __UNDEF__ (absent)
               assertion - the sentinel never accepts its own literal. *)
            ( "wrongundef",
              JMap
                [
                  ( "set",
                    JList
                      [
                        JMap
                          [
                            ("in", Num 6.0);
                            ("match", JMap [ ("out", JMap [ ("a", Str "__UNDEF__") ]) ]);
                          ];
                      ] );
                ] );
            (* An empty-string match leaf is not a wildcard. *)
            ( "emptystr",
              JMap
                [
                  ( "set",
                    JList
                      [
                        JMap
                          [
                            ("in", Num 6.0);
                            ("match", JMap [ ("out", JMap [ ("label", Str "") ]) ]);
                          ];
                      ] );
                ] );
          ] );
    ]

let expectfail setname subject =
  let pack = (make_runner_spec badspec empty_provider) "fib" None in
  match pack.runset (pack.set setname) (Some subject) with
  | () -> raise (Failure ("omni: expected a failure for set: " ^ setname))
  | exception Omni_error _ -> ()

(* Is `needle` a substring of `haystack`? Used to pin the reason inside an
   OmniError message, the same way checkmessage below pins one message in
   full. *)
let containsstr haystack needle =
  let hlen = String.length haystack and nlen = String.length needle in
  let rec search at = (at + nlen <= hlen) && (String.sub haystack at nlen = needle || search (at + 1)) in
  search 0

(* Assert that building a runner from `spec` fails at load time - before
   any group is named - with a message containing `want`. *)
let expectloadfail spec want =
  match make_runner_spec spec empty_provider with
  | _ -> raise (Failure ("omni: expected a load failure containing [" ^ want ^ "]"))
  | exception Omni_error message ->
    if not (containsstr message want) then
      raise (Failure ("omni: message missing [" ^ want ^ "]: " ^ message))

(* Assert that running `setname` out of `spec` fails with a message
   containing `want` - the strict (version >= 1) entry-validation cases. *)
let expectentryfail spec setname subject want =
  let pack = (make_runner_spec spec empty_provider) "fib" None in
  match pack.runset (pack.set setname) (Some subject) with
  | () -> raise (Failure ("omni: expected a failure for set: " ^ setname))
  | exception Omni_error message ->
    if not (containsstr message want) then
      raise (Failure ("omni: message missing [" ^ want ^ "]: " ^ message))

(* Specs used only by the version/strict-validation negative tests below. *)
let badversion =
  JMap [ ("OMNI", JMap [ ("version", Num 99.0) ]); ("fib", JMap [ ("g", JMap [ ("set", JList []) ]) ]) ]

let badcapability =
  JMap
    [
      ("OMNI", JMap [ ("version", Num 1.0); ("requires", JList [ Str "nosuchfeature" ]) ]);
      ("fib", JMap [ ("g", JMap [ ("set", JList []) ]) ]);
    ]

let badversiontype =
  JMap [ ("OMNI", JMap [ ("version", Str "one") ]); ("fib", JMap [ ("g", JMap [ ("set", JList []) ]) ]) ]

let strictunknownfield =
  JMap
    [
      ("OMNI", JMap [ ("version", Num 1.0) ]);
      ( "fib",
        JMap
          [ ("g", JMap [ ("set", JList [ JMap [ ("in", Num 6.0); ("matches", JMap [ ("out", Num 999.0) ]) ] ]) ]) ] );
    ]

let strictmultisource =
  JMap
    [
      ("OMNI", JMap [ ("version", Num 1.0) ]);
      ( "fib",
        JMap [ ("g", JMap [ ("set", JList [ JMap [ ("in", Num 5.0); ("args", JList [ Num 5.0 ]); ("out", Num 5.0) ] ]) ]) ] );
    ]

let stricterrandout =
  JMap
    [
      ("OMNI", JMap [ ("version", Num 1.0) ]);
      ( "fib",
        JMap
          [ ("g", JMap [ ("set", JList [ JMap [ ("in", Num (-1.0)); ("err", Bool true); ("out", Num 5.0) ] ]) ]) ] );
    ]

let strictnullid =
  JMap
    [
      ("OMNI", JMap [ ("version", Num 1.0) ]);
      ( "fib",
        JMap
          [ ("g", JMap [ ("set", JList [ JMap [ ("in", Num 1.0); ("out", Num 1.0); ("id", Null) ] ]) ]) ] );
    ]

let strictemptyset =
  JMap
    [
      ("OMNI", JMap [ ("version", Num 1.0) ]);
      ( "fib",
        JMap
          [
            ("g", JMap [ ("set", JList []) ]);
            ("h", JMap [ ("set", JList []); ("empty", Bool true) ]);
          ] );
    ]

let legacylenient =
  JMap
    [
      ( "fib",
        JMap
          [
            ( "g",
              JMap
                [
                  ( "set",
                    JList
                      [ JMap [ ("in", Num 6.0); ("matches", JMap [ ("out", Num 999.0) ]); ("out", Num 8.0) ] ] );
                ] );
          ] );
    ]

(* Rejects a null OMNI block (malformed), but accepts one that is simply
   absent (legacy) - the presence-vs-null distinction from Fix 2. *)
let checknullomni () =
  let nullomni =
    JMap
      [
        ("OMNI", Null);
        ("fib", JMap [ ("g", JMap [ ("set", JList [ JMap [ ("in", Num 1.0); ("out", Num 1.0) ] ]) ]) ]);
      ]
  in
  expectloadfail nullomni "malformed OMNI";

  let nullrequires =
    JMap
      [
        ("OMNI", JMap [ ("version", Num 1.0); ("requires", Null) ]);
        ("fib", JMap [ ("g", JMap [ ("set", JList [ JMap [ ("in", Num 1.0); ("out", Num 1.0) ] ]) ]) ]);
      ]
  in
  expectloadfail nullrequires "malformed OMNI requires list";

  let legacyabsent =
    JMap [ ("fib", JMap [ ("g", JMap [ ("set", JList [ JMap [ ("in", Num 1.0); ("out", Num 1.0) ] ]) ]) ]) ]
  in
  ignore (make_runner_spec legacyabsent empty_provider)

(* Strict: an empty set fails unless marked `empty: true`. *)
let checkstrictemptyset () =
  let pack = (make_runner_spec strictemptyset empty_provider) "fib" None in
  (match pack.runset (pack.set "g") (Some fibsub) with
  | () -> raise (Failure "omni: expected empty test set failure")
  | exception Omni_error message ->
    if not (containsstr message "empty test set") then
      raise (Failure ("omni: message missing [empty test set]: " ^ message)));
  pack.runset (pack.set "h") (Some fibsub)

let checkmessage () =
  let spec =
    JMap
      [
        ( "fib",
          JMap
            [
              ( "g",
                JMap
                  [
                    ( "set",
                      JList
                        [
                          JMap [ ("in", Num 1.0); ("out", Num 1.0) ];
                          JMap [ ("id", Str "x#2"); ("in", Num 2.0); ("out", Num 42.0) ];
                        ] );
                  ] );
            ] );
      ]
  in

  let pack = (make_runner_spec spec empty_provider) "fib" None in

  match pack.runset (pack.set "g") (Some fibsub) with
  | () -> raise (Failure "omni: expected a failure")
  | exception Omni_error message ->
    List.iter
      (fun want ->
        let wlen = String.length want in
        let mlen = String.length message in
        let rec search at =
          if at + wlen > mlen then false
          else if String.sub message at wlen = want then true
          else search (at + 1)
        in
        if not (search 0) then
          raise (Failure ("omni: message missing [" ^ want ^ "]: " ^ message)))
      [ "fib[1] (x#2)"; "expected: 42"; "actual:   1" ]

(* ---- deepequal: NaN is structurally equal to NaN ---------------------

   deepequal is structural, not IEEE: two NaNs are equal however each one
   was made (src/omni.ml: `Float.is_nan x && Float.is_nan y`). Nothing in
   spec/fib.json can pin that - JSON has no NaN literal - so it is pinned
   here.

   The two NaNs come from different expressions and differ bit for bit.
   A test that used one NaN constant twice could pass on an equality or
   sharing fast path while proving nothing, so the distinctness is
   asserted first: collapse the pair into a single shared constant and
   this test fails loudly instead of going quiet. *)

let nan1 = 0.0 /. 0.0
let nan2 = Int64.float_of_bits 0x7FF8000000000001L

let checkequal want a b label =
  if deepequal a b <> want then
    raise
      (Failure ("omni: deepequal " ^ label ^ ": expected " ^ (if want then "true" else "false")))

let checkdeepequalnan () =
  if not (Float.is_nan nan1 && Float.is_nan nan2) then
    raise (Failure "omni: nan1 and nan2 must both be NaN");
  if Int64.bits_of_float nan1 = Int64.bits_of_float nan2 then
    raise (Failure "omni: nan1 and nan2 must be two distinct NaN values");

  checkequal true (Num nan1) (Num nan2) "NaN, NaN";
  checkequal true (JList [ Num nan1 ]) (JList [ Num nan2 ]) "[NaN], [NaN]";
  checkequal true (JMap [ ("x", Num nan1) ]) (JMap [ ("x", Num nan2) ]) "{x: NaN}, {x: NaN}";

  (* Regressions: the NaN branch must not loosen anything else. OCaml has
     a single numeric constructor, so the int/float case is one Num value
     reached two ways. *)
  checkequal true (Num 1.0) (Num (float_of_int 1)) "1, 1.0";
  checkequal false (Num nan1) (Num 1.0) "NaN, 1.0";
  checkequal false (Bool true) (Num 1.0) "true, 1";
  checkequal false (Num 1.0) (Num 2.0) "1, 2"

let checkunicodepair () =
  let spec = loadspec "test/unicode.json" in
  let literal = jget spec "literal" in
  if literal <> Str "\xf0\x9f\x98\x80" then
    raise (Failure "omni: the literal must be the 4-byte UTF-8 of U+1F600");
  if not (deepequal (jget spec "escaped") literal && deepequal (jget spec "upper") literal)
  then raise (Failure "omni: an escaped pair must deep-equal the literal");
  if parse "\"\\u0041\\u00e9\\u20ac\"" <> Str "A\xc3\xa9\xe2\x82\xac" then
    raise (Failure "omni: a BMP escape must still encode as itself");
  if parse "\"a\\u0000b\"" <> Str "a\000b" then
    raise (Failure "omni: a \\u0000 escape must be kept")

let checkunicodelone () =
  List.iter
    (fun text ->
      match parse text with
      | _ -> raise (Failure ("omni: expected a parse error for " ^ text))
      | exception Omni_error msg when containsstr msg "lone surrogate" -> ())
    [ "\"\\ud800\""; "\"\\ude00\""; "\"\\ude00\\ud83d\""; "\"\\ud83dx\""; "\"\\ud83d\\u0041\"";
      "\"\\ud83d\\ud83d\"" ]

let checknumberwritten () =
  List.iter
    (fun (value, text) ->
      let got = numstr value in
      if got <> text then raise (Failure ("omni: expected " ^ text ^ " but got " ^ got)))
    [ (0.1, "0.1"); (1.5, "1.5"); (-2.25, "-2.25"); (0.1 +. 0.2, "0.30000000000000004");
      (123456.789, "123456.789"); (12345678.9, "12345678.9"); (0.05, "0.05");
      (0.000001, "0.000001"); (1e-7, "1e-7"); (1.5e-10, "1.5e-10"); (1e21, "1e+21");
      (1e23, "1e+23"); (1e30, "1e+30"); (123456789012345680000.0, "123456789012345680000");
      (9007199254740993.0, "9007199254740992"); (5e-324, "5e-324");
      (1.7976931348623157e308, "1.7976931348623157e+308");
      (7.120236347223045e-307, "7.120236347223045e-307"); (5.0, "5"); (-0.0, "0");
      (infinity, "null"); (neg_infinity, "null"); (nan, "null") ];
  let got = jsonstr (parse "[0.1, 1.5, 1e-7, -0.0, 1e999]") in
  if got <> "[0.1,1.5,1e-7,0,null]" then
    raise (Failure ("omni: [0.1, 1.5, 1e-7, -0.0, 1e999] was written as " ^ got))

(* JSON spells a number one way: an optional '-', a whole part with no leading
   zero, an optional fraction, an optional exponent. float_of_string reads
   more than that, so the texts it would take are named here. *)
let checknumbergrammar () =
  let taken =
    List.filter
      (fun text ->
        match parse ("[" ^ text ^ "]") with _ -> true | exception Omni_error _ -> false)
      [ "+1"; "01"; "-01"; "1."; ".5"; "-.5"; "+.5"; "1.e5"; "00"; "-00"; "0."; "1e"; "1e+";
        "-"; "+"; "."; "--1"; "0x10"; "1_0"; "1-2"; "1.2.3"; "1e1.5"; "1.5."; "Infinity";
        "-Infinity"; "NaN"; "\xd9\xa3"; "1\xd9\xa3" ]
  in
  if taken <> [] then raise (Failure ("omni: read as a number: " ^ String.concat " " taken));
  List.iter
    (fun (text, written) ->
      let got = jsonstr (parse ("[" ^ text ^ "]")) in
      if got <> "[" ^ written ^ "]" then
        raise (Failure ("omni: [" ^ text ^ "] was read as " ^ got)))
    [ ("0", "0"); ("-0", "0"); ("10", "10"); ("1.5", "1.5"); ("-2.25", "-2.25"); ("0.5", "0.5");
      ("1e5", "100000"); ("1E+5", "100000"); ("1e05", "100000"); ("-1.25e-3", "-0.00125");
      ("0e0", "0"); ("0.0e-0", "0"); ("1.0", "1"); ("123456.789", "123456.789");
      ("1." ^ String.make 70 '0', "1"); ("0." ^ String.make 69 '0' ^ "1", "1e-70");
      ("1e999", "null") ]

(* ---- capabilities (spec/ext.json) and the `all` flag ---------------- *)

(* The ctxargs subject: the context comes first, and must arrive
   contextified with its client attached. *)
let fibshifted args =
  match args with
  | [ ctx; start; stop ] when asstr (jget ctx "mark") = Some "CTX" && not (isnone (jget ctx "client")) ->
    let shift value =
      match (asnum value, asnum (jget ctx "shift")) with
      | Some num, Some by -> Num (num +. by)
      | _ -> value
    in
    Fib.fibrange (shift start) (shift stop)
  | _ -> raise (Fib.Fib_error "fib: context not delivered")

let extrunner spec = (make_runner_spec spec (fibprovider 0.0)) "fib" None

let v1 requires set =
  parse (Printf.sprintf {|{"OMNI":{"version":1,"requires":[%s]},"fib":{"g":{"set":[%s]}}}|} requires set)

let refuses run pattern =
  match run () with
  | () -> raise (Failure ("omni: expected a failure matching /" ^ pattern ^ "/"))
  | exception Omni_error message ->
    if not (regex_find pattern message) then
      raise (Failure ("omni: message does not match /" ^ pattern ^ "/: " ^ message))

let extsuite () =
  let pack = extrunner (loadspec (specfile "ext.json")) in

  testcase "ext capabilities" (fun () ->
      List.iter
        (fun cap -> if not (List.mem cap capabilities) then raise (Failure ("omni: missing capability: " ^ cap)))
        [ "ctxargs"; "fn"; "wait" ]);
  testcase "ext ctxargs" (fun () -> pack.runset (pack.set "ctxargs") (Some fibshifted));
  testcase "ext fn" (fun () -> pack.runset (pack.set "fn") (Some fibsub));
  testcase "ext wait" (fun () -> pack.runset (pack.set "wait") (Some fibsub));

  testcase "a waiting entry that passes fails the set" (fun () ->
      let pack = extrunner (v1 {|"wait"|} {|{"in":5,"out":5,"wait":{"cause":"gone#1"}}|}) in
      refuses (fun () -> pack.runset (pack.set "g") (Some fibsub)) {|\[0\]: stale wait: gone#1|});

  testcase "the wait flag holds an entry by id" (fun () ->
      let pack = extrunner (v1 "" {|{"id":"a","in":6,"out":9},{"in":7,"out":13}|}) in
      pack.runsetflags ~wait:(parse {|{"a":{"cause":"flag#1"}}|}) (pack.set "g") default_flags (Some fibsub));

  testcase "the wait flag fails when its entry passes" (fun () ->
      let pack = extrunner (v1 "" {|{"id":"a","in":6,"out":8}|}) in
      refuses
        (fun () ->
          pack.runsetflags ~wait:(parse {|{"a":{"cause":"flag#1"}}|}) (pack.set "g") default_flags (Some fibsub))
        "stale wait: flag#1");

  testcase "the wait flag must name an entry" (fun () ->
      let pack = extrunner (v1 "" {|{"id":"a","in":6,"out":8}|}) in
      refuses
        (fun () ->
          pack.runsetflags ~wait:(parse {|{"zz":{"cause":"c"}}|}) (pack.set "g") default_flags (Some fibsub))
        "wait names no entry: zz");

  testcase "a wait needs a cause" (fun () ->
      let pack = extrunner (v1 {|"wait"|} {|{"in":6,"out":9,"wait":{}}|}) in
      refuses (fun () -> pack.runset (pack.set "g") (Some fibsub)) "entry wait has no cause");

  testcase "wait and fn are unknown fields unless required" (fun () ->
      let wpack = extrunner (v1 "" {|{"in":6,"out":9,"wait":{"cause":"c"}}|}) in
      refuses (fun () -> wpack.runset (wpack.set "g") (Some fibsub)) "unknown entry field: wait";
      let fpack = extrunner (v1 "" {|{"fn":"fib","in":6,"out":8}|}) in
      refuses (fun () -> fpack.runset (fpack.set "g") (Some fibsub)) "unknown entry field: fn");

  testcase "an unknown fn is a spec error" (fun () ->
      let pack = extrunner (v1 {|"fn"|} {|{"fn":"nope","in":6,"out":8}|}) in
      refuses (fun () -> pack.runset (pack.set "g") (Some fibsub)) "unknown fn: nope");

  testcase "ctx with args needs ctxargs, and never takes in" (fun () ->
      let npack = extrunner (v1 "" {|{"ctx":{"shift":0},"args":[0,1],"out":[0,1]}|}) in
      refuses (fun () -> npack.runset (npack.set "g") (Some fibshifted)) "more than one of in, args, ctx";
      let ipack = extrunner (v1 {|"ctxargs"|} {|{"in":1,"ctx":{"shift":0},"out":[0]}|}) in
      refuses (fun () -> ipack.runset (ipack.set "g") (Some fibshifted)) "entry has in beside args or ctx");

  testcase "a legacy spec ignores fn and wait" (fun () ->
      let pack =
        extrunner (parse {|{"fib":{"g":{"set":[{"in":6,"out":8,"fn":"nope","wait":{"cause":"c"}}]}}}|})
      in
      pack.runset (pack.set "g") (Some fibsub));

  testcase "a raising hook is the entry's error, not the set's" (fun () ->
      let provider =
        {
          empty_provider with
          subject = Some (fun _ -> Some fibsub);
          contextify = Some (fun _ -> failwith "contextify boom");
        }
      in
      let run spec = (make_runner_spec spec provider) "fib" None in
      let epack = run (v1 "" {|{"ctx":{"n":6},"err":"contextify boom"}|}) in
      epack.runset (epack.set "g") (Some fibsub);
      let upack = run (v1 "" {|{"ctx":{"n":6},"out":8}|}) in
      refuses
        (fun () -> upack.runset (upack.set "g") (Some fibsub))
        {|\[0\]: unexpected error\n\s+actual:\s+contextify boom|};
      let wpack = run (v1 {|"wait"|} {|{"ctx":{"n":6},"out":8,"wait":{"cause":"hook#1"}}|}) in
      wpack.runset (wpack.set "g") (Some fibsub);
      let boom =
        {
          empty_provider with
          subject = Some (fun name -> if name = "boom" then failwith "subject boom" else Some fibsub);
        }
      in
      let fpack = (make_runner_spec (v1 {|"fn"|} {|{"fn":"boom","in":6,"err":"subject boom"}|}) boom) "fib" None in
      fpack.runset (fpack.set "g") (Some fibsub));

  testcase "a waiting entry holds a hook's error raised before the subject starts" (fun () ->
      let provider =
        {
          empty_provider with
          subject =
            Some
              (fun name ->
                if name = "boom" then failwith "subject boom" else if name = "fib" then Some fibsub else None);
        }
      in
      let run spec = (make_runner_spec spec provider) "fib" None in
      let hpack = run (v1 {|"fn","wait"|} {|{"fn":"boom","in":6,"out":8,"wait":{"cause":"hook#2"}}|}) in
      hpack.runset (hpack.set "g") (Some fibsub);
      let spack = run (v1 {|"fn","wait"|} {|{"fn":"boom","in":6,"err":"subject boom","wait":{"cause":"hook#3"}}|}) in
      refuses (fun () -> spack.runset (spack.set "g") (Some fibsub)) {|\[0\]: stale wait: hook#3|});

  testcase "fn needs no default subject, but an entry without fn does" (fun () ->
      let provider =
        { empty_provider with subject = Some (fun name -> if name = "fibx" then Some fibsub else None) }
      in
      let run spec = (make_runner_spec spec provider) "fib" None in
      let rpack = run (v1 {|"fn"|} {|{"fn":"fibx","in":6,"out":8}|}) in
      rpack.runset (rpack.set "g") None;
      let npack = run (v1 {|"fn"|} {|{"fn":"fibx","in":6,"out":8},{"in":6,"out":8}|}) in
      refuses (fun () -> npack.runset (npack.set "g") None) {|^omni: no test subject for: fib$|};
      let lpack = run (v1 "" {|{"in":6,"out":8}|}) in
      refuses (fun () -> lpack.runset (lpack.set "g") None) {|^omni: no test subject for: fib$|});

  testcase "a wait is found by an id the entry owns, never an inherited one" (fun () ->
      let pack = extrunner (v1 "" {|{"id":"constructor","in":6,"out":8},{"id":"toString","in":7,"out":13}|}) in
      pack.runset (pack.set "g") (Some fibsub);
      pack.runsetflags ~wait:(JMap []) (pack.set "g") default_flags (Some fibsub));

  testcase "all reports every failure at once" (fun () ->
      let pack = extrunner (v1 "" {|{"in":5,"out":6},{"in":6,"out":8},{"in":7,"out":14}|}) in
      refuses
        (fun () -> pack.runsetflags ~all:true (pack.set "g") default_flags (Some fibsub))
        {|^omni: fib: 2 of 3 entries failed\n[\s\S]*fib\[0\]: result mismatch[\s\S]*fib\[2\]: result mismatch|};
      refuses (fun () -> pack.runset (pack.set "g") (Some fibsub)) {|^omni: fib\[0\]: result mismatch|})

(* ---- the pattern subset (spec/ext.json, section pattern) ------------ *)

let outside = "pattern outside the subset: "
let lazyat = outside ^ "a lazy quantifier (the greedy one matches the same texts) at "
let nocountat = outside ^ "a { that opens no count (write \\{) at "

let same want got =
  if want <> got then raise (Failure ("omni: expected " ^ String.escaped want ^ ", got " ^ String.escaped got))

let holds label flag = if not flag then raise (Failure ("omni: " ^ label))

(* The message of the Omni_error that `run` raises. *)
let omnimessage run =
  match run () with
  | _ -> raise (Failure "omni: expected a failure")
  | exception Omni_error message -> message

let said source = match checkpattern source with Some sentence -> sentence | None -> "nothing"

(* The bytes of a text, and the UTF-16 units they are read as. A run that is
   no UTF-8 is one U+FFFD, and the byte that ended it is read again. *)
let utf8units =
  [
    ([ 0x41 ], [ 0x0041 ]);
    ([ 0x7F ], [ 0x007F ]);
    ([ 0xC2; 0x80 ], [ 0x0080 ]);
    ([ 0xC3; 0xA9 ], [ 0x00E9 ]);
    ([ 0xDF; 0xBF ], [ 0x07FF ]);
    ([ 0xE0; 0xA0; 0x80 ], [ 0x0800 ]);
    ([ 0xE4; 0xB8; 0xAD ], [ 0x4E2D ]);
    ([ 0xED; 0x9F; 0xBF ], [ 0xD7FF ]);
    ([ 0xEE; 0x80; 0x80 ], [ 0xE000 ]);
    ([ 0xEF; 0xBF; 0xBD ], [ 0xFFFD ]);
    ([ 0xEF; 0xBF; 0xBF ], [ 0xFFFF ]);
    ([ 0xF0; 0x90; 0x80; 0x80 ], [ 0xD800; 0xDC00 ]);
    ([ 0xF0; 0x9F; 0x98; 0x80 ], [ 0xD83D; 0xDE00 ]);
    ([ 0xF4; 0x8F; 0xBF; 0xBF ], [ 0xDBFF; 0xDFFF ]);
    ([ 0xEF; 0xBB; 0xBF; 0x41 ], [ 0xFEFF; 0x0041 ]);
    ([ 0x80 ], [ 0xFFFD ]);
    ([ 0xBF ], [ 0xFFFD ]);
    ([ 0xC3 ], [ 0xFFFD ]);
    ([ 0xC3; 0x41 ], [ 0xFFFD; 0x0041 ]);
    ([ 0xE2; 0x82 ], [ 0xFFFD ]);
    ([ 0xE2; 0x82; 0x41 ], [ 0xFFFD; 0x0041 ]);
    ([ 0xF0; 0x9F; 0x98 ], [ 0xFFFD ]);
    ([ 0xF0; 0x9F; 0x41 ], [ 0xFFFD; 0x0041 ]);
    ([ 0xC0; 0x80 ], [ 0xFFFD; 0xFFFD ]);
    ([ 0xC1; 0xBF ], [ 0xFFFD; 0xFFFD ]);
    ([ 0xE0; 0x80; 0x80 ], [ 0xFFFD; 0xFFFD; 0xFFFD ]);
    ([ 0xE0; 0x9F; 0xBF ], [ 0xFFFD; 0xFFFD; 0xFFFD ]);
    ([ 0xF0; 0x80; 0x80; 0x80 ], [ 0xFFFD; 0xFFFD; 0xFFFD; 0xFFFD ]);
    ([ 0xF0; 0x8F; 0xBF; 0xBF ], [ 0xFFFD; 0xFFFD; 0xFFFD; 0xFFFD ]);
    ([ 0xED; 0xA0; 0x80 ], [ 0xFFFD; 0xFFFD; 0xFFFD ]);
    ([ 0xED; 0xBF; 0xBF ], [ 0xFFFD; 0xFFFD; 0xFFFD ]);
    ([ 0xED; 0xA0; 0xBD; 0xED; 0xB8; 0x80 ], [ 0xFFFD; 0xFFFD; 0xFFFD; 0xFFFD; 0xFFFD; 0xFFFD ]);
    ([ 0xF4; 0x90; 0x80; 0x80 ], [ 0xFFFD; 0xFFFD; 0xFFFD; 0xFFFD ]);
    ([ 0xF5; 0x80; 0x80; 0x80 ], [ 0xFFFD; 0xFFFD; 0xFFFD; 0xFFFD ]);
    ([ 0xF8; 0x88; 0x80; 0x80; 0x80 ], [ 0xFFFD; 0xFFFD; 0xFFFD; 0xFFFD; 0xFFFD ]);
    ([ 0xFE ], [ 0xFFFD ]);
    ([ 0xFF ], [ 0xFFFD ]);
    ([ 0x41; 0xFF; 0x42 ], [ 0x0041; 0xFFFD; 0x0042 ]);
    ([ 0x61; 0xF1; 0x80; 0x80; 0xE1; 0x80; 0xC2; 0x62; 0x80; 0x63; 0x80; 0xBF; 0x64 ],
      [ 0x0061; 0xFFFD; 0xFFFD; 0xFFFD; 0x0062; 0xFFFD; 0x0063; 0xFFFD; 0xFFFD; 0x0064 ]);
  ]

(* What another rule of reading would find, and wants that are texts, which
   are searched for by their bytes. *)
let utf8wants =
  [
    ([ 0xC3 ], "/^\\u00c3$/", false);
    ([ 0xC3 ], "/^$/", false);
    ([ 0xC3 ], "/^\\ufffd\\ufffd$/", false);
    ([ 0xE2; 0x82 ], "/^\\ufffd\\ufffd$/", false);
    ([ 0xF0; 0x9F; 0x98 ], "/^\\ufffd\\ufffd\\ufffd$/", false);
    ([ 0xED; 0xA0; 0x80 ], "/^\\ufffd$/", false);
    ([ 0xED; 0xA0; 0x80 ], "/^.$/", false);
    ([ 0xF0; 0x9F; 0x98; 0x80 ], "/^.$/", false);
    ([ 0xEF; 0xBB; 0xBF; 0x41 ], "/^A$/", false);
    ([ 0x41; 0xFF; 0x42 ], "/^AB$/", false);
    ([ 0x41; 0xFF; 0x42 ], "b", true);
    ([ 0xC3 ], "a", false);
    ([ 0xF0; 0x9F; 0x98 ], "x", false);
    ([ 0xC3; 0x41 ], "a", true);
    ([ 0x41; 0xFF; 0x42 ], "\xffb", true);
    ([ 0xE2; 0x82 ], "\xef\xbf\xbd", false);
    ([ 0xFF ], "\xfe", false);
  ]

let bytestext bytes = String.concat "" (List.map (fun byte -> String.make 1 (Char.chr byte)) bytes)
let hexlist numbers = String.concat " " (List.map (Printf.sprintf "%02X") numbers)

(* The pattern that finds these units and no others: each by its number, and
   a character past the BMP as itself, since the gate takes no half. *)
let unitswant units =
  let buf = Buffer.create 64 in
  let rec write units =
    match units with
    | high :: low :: rest when 0xD800 <= high && high <= 0xDBFF ->
      Buffer.add_utf_8_uchar buf (Uchar.of_int (0x10000 + ((high - 0xD800) * 0x400) + (low - 0xDC00)));
      write rest
    | unit :: rest ->
      Buffer.add_string buf (Printf.sprintf "\\u%04x" unit);
      write rest
    | [] -> ()
  in
  write units;
  "/^" ^ Buffer.contents buf ^ "$/"

(* A matcher that tries again from each failure, or calls itself once a
   unit, does not end on this text. One pass takes a few seconds. *)
let longbound = 60.0

let patternsuite () =
  testcase "pattern" (fun () ->
      let spec = loadspec (specfile "ext.json") in
      let pack = (make_runner_spec spec (fibprovider 0.0)) "pattern" None in
      let groups = match pack.spec with JMap entries -> List.map fst entries | _ -> [] in
      patterncalls := 0;
      List.iter (fun name -> pack.runset (pack.set name) None) groups;
      let entries = patternentries spec in
      if entries = 0 || !patterncalls <> entries then
        raise (Failure (Printf.sprintf "omni: %d of %d pattern entries ran" !patterncalls entries)));

  testcase "a want outside the subset fails its entry, with the gate's sentence" (fun () ->
      let pack =
        extrunner
          (v1 "" {|{"in":-3,"err":"/index+?/"},{"in":5,"out":5,"match":{"out":"/5{,2}/"}},{"in":6,"out":8}|})
      in
      let lazy_ =
        "omni: fib[0]: " ^ lazyat ^ "6: /index+?/\n"
        ^ {|  entry:    {"err":"/index+?/","in":-3,"out":"__NULL__"}|}
      in
      let count =
        "omni: fib[1]: " ^ nocountat ^ "1: /5{,2}/\n"
        ^ {|  entry:    {"in":5,"match":{"out":"/5{,2}/"},"out":5}|}
      in
      same
        ("omni: fib: 2 of 3 entries failed\n" ^ lazy_ ^ "\n" ^ count)
        (omnimessage (fun () -> pack.runsetflags ~all:true (pack.set "g") default_flags (Some fibsub)));
      same lazy_ (omnimessage (fun () -> pack.runset (pack.set "g") (Some fibsub))));

  testcase "matchval raises on a pattern outside the subset" (fun () ->
      same ("omni: " ^ lazyat ^ "2: /a+?/") (omnimessage (fun () -> matchval (Str "/a+?/") (Str "aa")));
      same
        ("omni: " ^ nocountat ^ "1: /a{,3}/")
        (omnimessage (fun () -> matchval (Str "/a{,3}/") (Str "a{,3}"))));

  testcase "equality and the form of a want come before the gate" (fun () ->
      List.iter
        (fun (want, text) ->
          holds (String.escaped want ^ " on " ^ String.escaped text) (matchval (Str want) (Str text)))
        [ ("/a+?/", "/a+?/"); ("a+?", "xA+?x"); ("/a\n+?/", "x/A\n+?/x"); ("/a\r+?/", "x/A\r+?/x");
          ("/a\xe2\x80\xa8+?/", "x/A\xe2\x80\xa8+?/x"); ("/a\xe2\x80\xa9+?/", "x/A\xe2\x80\xa9+?/x");
          ("//", "a//b") ]);

  testcase "checkpattern answers with nothing or one sentence" (fun () ->
      same "nothing" (said "a+");
      same (lazyat ^ "2: /a+?/") (said "a+?");
      same (outside ^ "an empty pattern at 0: //") (said ""));

  testcase "regex_find answers no for a source outside the subset" (fun () ->
      holds "a+ in caab" (regex_find "a+" "caab");
      holds "a+ in cb" (not (regex_find "a+" "cb"));
      holds "a+? in caab" (not (regex_find "a+?" "caab"));
      holds "an empty source" (not (regex_find "" "")));

  testcase "the gate holds at the edges of a count, a depth and a length" (fun () ->
      let past = outside ^ "a count past 1000 at 1: " in
      let heavy = outside ^ "counts that multiply past 1000 at 0: " in
      let times count text = String.concat "" (List.init count (fun _ -> text)) in
      let nest opening depth = times depth opening ^ "a" ^ times depth ")" in
      let long = String.make 70000 'a' in
      let pastint = Int64.to_string (Int64.succ (Int64.of_int max_int)) in
      let taken source = (source, "nothing") in
      let refused lead source = (source, lead ^ "/" ^ source ^ "/") in
      List.iter
        (fun (source, want) ->
          let got = said source in
          if want <> got then
            raise
              (Failure
                 (Printf.sprintf "omni: %s gave %s"
                    (String.sub source 0 (min 40 (String.length source)))
                    (String.sub got 0 (min 120 (String.length got))))))
        [ taken "a{0999}"; taken "a{1000}"; taken "a{0,1000}"; taken "a{1000,}"; refused past "a{1001}";
          refused past "a{01000}"; refused past "a{1000,1001}"; refused past "a{4294967297}";
          refused past ("a{" ^ string_of_int max_int ^ "}"); refused past ("a{" ^ pastint ^ "}");
          refused past "a{9223372036854775807}"; refused past "a{9223372036854775808}";
          refused past "a{18446744073709551617}"; refused past "a{99999999999999999999}";
          refused (outside ^ "a count out of order at 1: ") "a{2,1}"; taken "((a{10}){10}){10}";
          taken "(a{0}){1000}"; taken "(a{1000}){0}"; taken "(a?){1000}"; taken "(a{1000})*";
          refused heavy "((a{10}){10}){11}"; refused heavy "(a{2}){501}"; taken (nest "(" 50);
          taken (nest "(?:" 50); refused (outside ^ "groups nested past 50 at 50: ") (nest "(" 51);
          refused (lazyat ^ "70001: ") (long ^ "+?"); taken (long ^ "b"); taken "\\xff"; taken "\\uffff";
          taken "\\u0000"; taken "[\\x00-\\uffff]"; taken "\\ud7ff\\ue000" ];

      let thousand = String.make 1000 'a' in
      holds "a thousand of a" (matchval (Str "/^a{1000}$/") (Str thousand));
      holds "one short of a thousand" (not (matchval (Str "/^a{1000}$/") (Str (String.make 999 'a'))));
      holds "one past a thousand" (not (matchval (Str "/^a{1000}$/") (Str (thousand ^ "a"))));
      holds "counts that multiply to a thousand" (matchval (Str "/^((a{10}){10}){10}$/") (Str thousand)));

  testcase "a text of a million units is matched in one pass" (fun () ->
      let text = Str ("a" ^ String.make 1000000 'x' ^ "b") in
      let start = Sys.time () in
      List.iter
        (fun (want, found) -> holds (want ^ " on the long text") (matchval (Str want) text = found))
        [ ("/^a.*b$/", true); ("/(a|x)*b/", true); ("/^[^b]*b$/", true); ("/^(ax*)+b$/", true);
          ("/^a(x|y)*b$/", true); ("/\\d/", false); ("/^a[\\s\\S]*b$/", true); ("/^a.*c$/", false) ];
      let took = Sys.time () -. start in
      if longbound < took then
        raise
          (Failure (Printf.sprintf "omni: %.1f s of processor time, past the %.0f allowed" took longbound)));

  testcase "a text that is no UTF-8 is read as units, one U+FFFD a run" (fun () ->
      List.iter
        (fun (bytes, units) ->
          holds
            (hexlist bytes ^ " is not read as " ^ hexlist units)
            (matchval (Str (unitswant units)) (Str (bytestext bytes))))
        utf8units;
      List.iter
        (fun (bytes, want, found) ->
          holds (want ^ " on " ^ hexlist bytes) (matchval (Str want) (Str (bytestext bytes)) = found))
        utf8wants);

  testcase "jsonstr: the keys of a map built in code go by UTF-16 unit" (fun () ->
      let keys =
        [ "b"; "a"; "\xef\xbf\xae"; "\xf0\x9f\x98\x80"; "10"; "9"; "\xc3\xa9"; "e\xcc\x81"; "Z" ]
      in
      same
        "{\"10\":5,\"9\":6,\"Z\":9,\"a\":2,\"b\":1,\"e\xcc\x81\":8,\"\xc3\xa9\":7,\"\xf0\x9f\x98\x80\":4,\"\xef\xbf\xae\":3}"
        (jsonstr (JMap (List.mapi (fun index key -> (key, Num (float_of_int (index + 1)))) keys))))

(* Live-object safety: a recursive value definition builds a cyclic [json],
   which no JSON spec can carry, so it is pinned here. A parent reaches a
   child, and the child reaches the parent again. *)
let cyclic () =
  let rec ctx = JMap [ ("client", client); ("opname", Str "load") ]
  and client = JMap [ ("name", Str "client"); ("rootctx", ctx) ] in
  ctx

let contains text part =
  let n = String.length part in
  let rec at i = i + n <= String.length text && (String.sub text i n = part || at (i + 1)) in
  at 0

let livesuite () =
  testcase "live match reads a cyclic base" (fun () ->
      matchcheck "live" 0 (JMap []) (JMap [ ("opname", Str "load") ]) (cyclic ()) []);
  testcase "live match still fails a mismatch on a cyclic base" (fun () ->
      (match matchcheck "live" 0 (JMap []) (JMap [ ("opname", Str "save") ]) (cyclic ()) [] with
      | () -> failwith "omni: a mismatch passed"
      | exception Omni_error _ -> ()));
  testcase "live jsonstr renders a cycle" (fun () ->
      let out = jsonstr (cyclic ()) in
      if not (contains out "[Circular]" && contains out "\"opname\":\"load\"") then failwith out);
  testcase "live jsonstr renders a shared value in full" (fun () ->
      let shared = JMap [ ("a", Num 1.0) ] in
      let pair = jsonstr (JMap [ ("x", shared); ("y", shared) ]) in
      let list = jsonstr (JList [ shared; shared ]) in
      if pair <> "{\"x\":{\"a\":1},\"y\":{\"a\":1}}" then failwith pair;
      if list <> "[{\"a\":1},{\"a\":1}]" then failwith list)

let () =
  if Array.length Sys.argv > 1 then only := Some Sys.argv.(1);

  let pack = (make_runner (specfile "fib.json") (fibprovider 0.0)) "fib" None in
  let codedpack = (make_runner (specfile "fib.json") (fibcodedprovider ())) "fib" None in

  testcase "basic" (fun () -> pack.runset (pack.set "basic") (Some fibsub));
  testcase "seq" (fun () -> pack.runset (pack.set "seq") (Some fibseqsub));
  testcase "range" (fun () -> pack.runset (pack.set "range") (Some fibrangesub));
  testcase "info" (fun () -> pack.runset (pack.set "info") (Some fibinfosub));
  testcase "nulls" (fun () -> pack.runsetflags (pack.set "nulls") nonull_flags (Some fibinfosub));
  testcase "error" (fun () -> pack.runset (pack.set "error") (Some fibsub));
  testcase "errcode" (fun () -> codedpack.runset (codedpack.set "errcode") (Some fibsub));
  testcase "match" (fun () -> pack.runset (pack.set "match") (Some fibsub));
  testcase "matchinfo" (fun () -> pack.runset (pack.set "matchinfo") (Some fibinfosub));
  testcase "client" (fun () -> pack.runset (pack.set "client") (Some fibsub));
  testcase "context" (fun () -> pack.runset (pack.set "context") (Some fibctxsub));

  testcase "detects wrong result" (fun () -> expectfail "wrongout" fibsub);
  testcase "detects missing error" (fun () -> expectfail "wrongerr" fibsub);
  testcase "detects failed match" (fun () -> expectfail "wrongmatch" fibsub);
  testcase "detects absent key" (fun () -> expectfail "missing" fibinfosub);
  testcase "a concrete match leaf does not match a missing key" (fun () ->
      expectfail "matchabsent" fibinfosub);
  testcase "__UNDEF__ does not match a present null" (fun () -> expectfail "undefonnull" fibinfosub);
  testcase "__NULL__ does not match an absent key" (fun () -> expectfail "nullonabsent" fibinfosub);
  testcase "an empty-string match leaf is not a wildcard" (fun () ->
      expectfail "emptystr" fibinfosub);
  (* The literal string "__UNDEF__" returned as data does not satisfy an
     __UNDEF__ (absent) assertion. *)
  testcase "the literal __UNDEF__ as data does not match __UNDEF__" (fun () ->
      expectfail "wrongundef" undefsub);
  testcase "reports entry index and id" checkmessage;
  testcase "deepequal: NaN equals NaN, structurally" checkdeepequalnan;
  testcase "parse: an escaped surrogate pair is the literal character" checkunicodepair;
  testcase "parse: a lone surrogate escape is refused" checkunicodelone;
  testcase "numstr: a number's text is JavaScript's" checknumberwritten;
  testcase "parse: a number is spelled as JSON spells it" checknumbergrammar;

  testcase "rejects an unsupported spec version" (fun () ->
      expectloadfail badversion "unsupported spec version");
  testcase "rejects an unknown required capability" (fun () ->
      expectloadfail badcapability "unsupported capability");
  testcase "rejects a malformed version block" (fun () -> expectloadfail badversiontype "malformed OMNI");
  testcase "rejects a null OMNI block, but accepts an absent one" checknullomni;
  testcase "strict: an unknown entry field fails instead of passing vacuously" (fun () ->
      expectentryfail strictunknownfield "g" fibinfosub "unknown entry field: matches");
  testcase "strict: more than one of in, args, ctx fails" (fun () ->
      expectentryfail strictmultisource "g" fibsub "more than one of in, args, ctx");
  testcase "strict: err together with out fails" (fun () ->
      expectentryfail stricterrandout "g" fibsub "both err and out");
  testcase "strict: a null id fails even under null-normalisation" (fun () ->
      expectentryfail strictnullid "g" fibsub "entry id is not a string");
  testcase "strict: an empty set fails unless marked empty" checkstrictemptyset;
  testcase "a legacy spec (no OMNI block) stays lenient" (fun () ->
      let pack = (make_runner_spec legacylenient empty_provider) "fib" None in
      pack.runset (pack.set "g") (Some fibsub));

  extsuite ();
  patternsuite ();
  livesuite ();

  Printf.printf "\n%d passed, %d failed\n" !passcount !failcount;

  exit (if !failcount = 0 then 0 else 1)
