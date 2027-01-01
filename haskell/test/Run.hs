-- RUN: make test
-- RUN-SOME: ./build/omnitest basic
--
-- The Fibonacci conformance suite: every omni port runs this same set of
-- groups, from the same spec/fib.json, against the same fib library.
--
-- No third-party test framework: a failing omni check throws OmniError, so
-- hspec or tasty reports it as a failure. This harness keeps `make test`
-- dependency-free.

module Main (main) where

import Control.Exception (SomeException, finally, fromException, throw, throwIO, try)
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List (isInfixOf)
import Data.Maybe (fromMaybe)
import Fib
import GHC.Float (castDoubleToWord64, castWord64ToDouble)
import GHC.IO.Encoding (getLocaleEncoding, mkTextEncoding, setLocaleEncoding)
import Omni
import System.CPUTime (getCPUTime)
import System.Environment (getArgs)
import System.Exit (exitFailure, exitSuccess)
import System.IO (IOMode (ReadMode), hFlush, hGetEncoding, hSetEncoding, stderr, stdout, utf8, withFile)

-- Find the shared spec directory by walking up from the working directory.
specfile :: String -> IO String
specfile name = search "." (0 :: Int)
  where
    search dir step
      | step >= 8 = throwIO (OmniError ("omni: spec not found: " ++ name))
      | otherwise = do
          let cand = dir ++ "/spec/" ++ name
          found <- try (withFile cand ReadMode (const (pure ()))) :: IO (Either SomeException ())
          case found of
            Right _ -> pure cand
            Left _ -> search (dir ++ "/..") (step + 1)

fibsub :: Subject
fibsub args = fib (head args)

fibseqsub :: Subject
fibseqsub args = fibseq (head args)

fibrangesub :: Subject
fibrangesub args = fibrange (head args) (args !! 1)

fibinfosub :: Subject
fibinfosub args = fibinfo (head args)

-- A subject that returns the literal string "__UNDEF__" as ordinary data.
-- The sentinel must not accept its own literal: this result is a present
-- key, so a `__UNDEF__` (absent) assertion against it has to fail.
fibundeflitsub :: Subject
fibundeflitsub _ = pure (JMap [("a", Str "__UNDEF__")])

-- The context-group subject: reports what the runner delivered - the
-- contextify mark and the attached client - as plain data, so the spec
-- can pin both with an ordinary `out` comparison.
fibctxsub :: Subject
fibctxsub args = do
  let ctx = head args
  val <- fib (jget ctx "n")
  pure
    ( JMap
        [ ("n", jget ctx "n"),
          ("val", val),
          ("mark", jget ctx "mark"),
          ("hasclient", Bool (not (isnone (jget ctx "client"))))
        ]
    )

-- The provider hosts the system under test. `shift` offsets the Fibonacci
-- index, so that a client-specific subject is observably different.
-- `contextify` marks the map, so the context group can prove the hook ran.
fibprovider :: Double -> Provider
fibprovider shift =
  emptyProvider
    { providerSubject = Just resolve,
      providerClient = Just client,
      providerContextify = Just (\val -> jset val "mark" (Str "CTX"))
    }
  where
    resolve name = case name of
      "fib" -> Just shifted
      "fibseq" -> Just fibseqsub
      "fibrange" -> Just fibrangesub
      "fibinfo" -> Just fibinfosub
      _ -> Nothing

    shifted args = case asnum (head args) of
      Just num -> fib (Num (num + shift))
      Nothing -> fib (head args)

    client options = fibprovider (maybe 0 id (asnum (jget options "shift")))

-- | Derive fib's error code from its message.
fiberrcode :: String -> String
fiberrcode message
  | has "negative index" = "fib_negative"
  | has "non-integer" = "fib_noninteger"
  | has "not a number" = "fib_notanumber"
  | otherwise = "fib_unknown"
  where
    has needle = needle `isInfixOf` message

-- | The same provider, plus the errify hook: fib's errors gain a CODE.
--
-- A SECOND runner rather than a hook on 'fibprovider', so that the
-- @error@ group keeps exercising the DEFAULT errify.
fibcodedprovider :: Provider
fibcodedprovider =
  (fibprovider 0)
    { providerErrify =
        Just
          ( \message ->
              JMap
                [ ("name", Str "Error"),
                  ("message", Str message),
                  ("code", Str (fiberrcode message))
                ]
          )
    }

testcase :: IORef Int -> IORef Int -> Maybe String -> String -> IO () -> IO ()
testcase passcount failcount only name body =
  case only of
    Just wanted | wanted /= name -> pure ()
    _ -> do
      outcome <- try body :: IO (Either SomeException ())
      case outcome of
        Right () -> do
          modifyIORef' passcount (+ 1)
          putStrLn ("ok   - " ++ name)
        Left err -> do
          modifyIORef' failcount (+ 1)
          putStrLn ("FAIL - " ++ name)
          putStrLn (errmessage err)
      hFlush stdout

-- The runner must fail when the subject is wrong - otherwise a green suite
-- means nothing.
badspec :: Json
badspec =
  JMap
    [ ( "fib",
        JMap
          [ ( "wrongout",
              JMap
                [ ( "set",
                    JList
                      [ JMap [("in", Num 5), ("out", Num 5)],
                        JMap [("in", Num 6), ("out", Num 999)]
                      ]
                  )
                ]
            ),
            ( "wrongerr",
              JMap [("set", JList [JMap [("in", Num 1), ("err", Str "never happens")]])]
            ),
            ( "wrongmatch",
              JMap
                [("set", JList [JMap [("in", Num 6), ("match", JMap [("out", Num 999)])]])]
            ),
            ( "missing",
              JMap
                [ ( "set",
                    JList
                      [ JMap
                          [ ("in", Num 6),
                            ("match", JMap [("out", JMap [("nope", Str "__EXISTS__")])])
                          ]
                      ]
                  )
                ]
            ),
            -- A concrete match leaf against a missing key must fail, not
            -- substring-match the text "undefined".
            ( "matchabsent",
              JMap
                [ ( "set",
                    JList
                      [ JMap
                          [ ("in", Num 6),
                            ("match", JMap [("out", JMap [("nope", Str "fine")])])
                          ]
                      ]
                  )
                ]
            ),
            -- __UNDEF__ (absent) must not be satisfied by the literal
            -- string "__UNDEF__" returned as ordinary data.
            ( "wrongundef",
              JMap
                [ ( "set",
                    JList
                      [ JMap
                          [ ("in", Num 6),
                            ("match", JMap [("out", JMap [("a", Str "__UNDEF__")])])
                          ]
                      ]
                  )
                ]
            ),
            -- __UNDEF__ (absent) must not be satisfied by a present null.
            ( "undefonnull",
              JMap
                [ ( "set",
                    JList
                      [ JMap
                          [ ("in", Num 0),
                            ("match", JMap [("out", JMap [("prev", Str "__UNDEF__")])])
                          ]
                      ]
                  )
                ]
            ),
            -- __NULL__ (present null) must not be satisfied by an absent key.
            ( "nullonabsent",
              JMap
                [ ( "set",
                    JList
                      [ JMap
                          [ ("in", Num 6),
                            ("match", JMap [("out", JMap [("nope", Str "__NULL__")])])
                          ]
                      ]
                  )
                ]
            ),
            -- An empty-string match leaf is not a wildcard.
            ( "emptystr",
              JMap
                [ ( "set",
                    JList
                      [ JMap
                          [ ("in", Num 6),
                            ("match", JMap [("out", JMap [("label", Str "")])])
                          ]
                      ]
                  )
                ]
            )
          ]
      )
    ]

expectfail :: String -> Subject -> IO ()
expectfail setname subject = do
  pack <- makeRunnerSpec badspec emptyProvider "fib"
  outcome <- try (runset pack (packSet pack setname) (Just subject)) :: IO (Either SomeException ())
  case outcome of
    Left err -> case fromException err :: Maybe OmniError of
      Just _ -> pure ()
      Nothing -> throwIO err
    Right () -> throwIO (OmniError ("omni: expected a failure for set: " ++ setname))

checkmessage :: IO ()
checkmessage = do
  let spec =
        JMap
          [ ( "fib",
              JMap
                [ ( "g",
                    JMap
                      [ ( "set",
                          JList
                            [ JMap [("in", Num 1), ("out", Num 1)],
                              JMap [("id", Str "x#2"), ("in", Num 2), ("out", Num 42)]
                            ]
                        )
                      ]
                  )
                ]
            )
          ]

  pack <- makeRunnerSpec spec emptyProvider "fib"
  outcome <- try (runset pack (packSet pack "g") (Just fibsub)) :: IO (Either SomeException ())

  case outcome of
    Right () -> throwIO (OmniError "omni: expected a failure")
    Left err -> do
      let message = errmessage err
      mapM_
        ( \want ->
            if want `isInfixOf` message
              then pure ()
              else throwIO (OmniError ("omni: message missing [" ++ want ++ "]: " ++ message))
        )
        ["fib[1] (x#2)", "expected: 42", "actual:   1"]

-- ---- version-1 validation (negative tests) ----------------------------
--
-- Version-1 validation raises either at load time (resolveversion, before
-- any group runs) or before any subject runs (checkset/checkentry) - both
-- paths raise an OmniError whose message names the reason.

requiretext :: String -> String -> IO ()
requiretext want message =
  if want `isInfixOf` message
    then pure ()
    else throwIO (OmniError ("omni: message missing [" ++ want ++ "]: " ++ message))

-- Expect makeRunnerSpec itself to refuse a malformed spec.
expectloadfail :: String -> Json -> IO ()
expectloadfail want spec = do
  outcome <- try (makeRunnerSpec spec emptyProvider "fib") :: IO (Either SomeException RunPack)
  case outcome of
    Right _ -> throwIO (OmniError ("omni: expected makeRunnerSpec to reject: " ++ want))
    Left err -> requiretext want (errmessage err)

-- Expect running group `setname` of `spec` to fail with a message
-- containing `want`.
expectrunfail :: String -> Json -> String -> Subject -> IO ()
expectrunfail want spec setname subject = do
  pack <- makeRunnerSpec spec emptyProvider "fib"
  outcome <- try (runset pack (packSet pack setname) (Just subject)) :: IO (Either SomeException ())
  case outcome of
    Right () -> throwIO (OmniError ("omni: expected a failure for set: " ++ setname))
    Left err -> requiretext want (errmessage err)

-- A version-1 spec whose fib.g group is the given entry set - the shape
-- every strict-validation negative test shares.
strictspec :: [Json] -> Json
strictspec entries =
  JMap
    [ ("OMNI", JMap [("version", Num 1)]),
      ("fib", JMap [("g", JMap [("set", JList entries)])])
    ]

rejectsUnsupportedVersion :: IO ()
rejectsUnsupportedVersion =
  expectloadfail
    "unsupported spec version"
    (JMap [("OMNI", JMap [("version", Num 99)]), ("fib", JMap [("g", JMap [("set", JList [])])])])

rejectsUnknownCapability :: IO ()
rejectsUnknownCapability =
  expectloadfail
    "unsupported capability"
    ( JMap
        [ ("OMNI", JMap [("version", Num 1), ("requires", JList [Str "nosuchfeature"])]),
          ("fib", JMap [("g", JMap [("set", JList [])])])
        ]
    )

-- A C locale decodes files as ASCII; the spec is UTF-8 regardless.
loadspecReadsUtf8 :: IO ()
loadspecReadsUtf8 = do
  saved <- getLocaleEncoding
  ascii <- mkTextEncoding "ASCII"
  setLocaleEncoding ascii
  spec <- loadspec "test/utf8.json" `finally` setLocaleEncoding saved
  case asstr (jget spec "name") of
    Just "caf\233" -> pure ()
    other -> throwIO (OmniError ("expected caf\\233, got " ++ show other))

expect :: Bool -> String -> IO ()
expect ok what = if ok then pure () else throwIO (OmniError ("omni: " ++ what))

-- A pattern, a text it matches and a text it does not. The texts are
-- Strings, spelled with Haskell's escapes: a character past ASCII is one
-- Char here, as it is however a spec file spells it.
wordIsAscii :: IO ()
wordIsAscii =
  mapM_
    row
    [ ("\\w", "e", "\xE9"),
      ("^\\W$", "\xE9", "e"),
      ("[\\w]", "e", "\xE9"),
      ("^[^\\w]$", "\xE9", "e"),
      ("^[\\w.-]+$", "a.b-c", "\xE9"),
      ("^[\\w]+$", "a1_", "\x663")
    ]
  where
    row (source, matched, unmatched) = do
      let pattern = Str ("/" ++ source ++ "/")
      expect (matchval pattern (Str matched)) ("/" ++ source ++ "/ did not match its text")
      expect (not (matchval pattern (Str unmatched))) ("/" ++ source ++ "/ matched the other text")

unicodePair :: IO ()
unicodePair = do
  spec <- loadspec "test/unicode.json"
  let literal = jget spec "literal"
  expect (Just "\x1F600" == asstr literal) "the literal must be U+1F600"
  expect
    (deepequal (jget spec "escaped") literal && deepequal (jget spec "upper") literal)
    "an escaped pair must deep-equal the literal"
  expect
    (Right (Just "A\233\8364") == fmap asstr (parse "\"\\u0041\\u00e9\\u20ac\""))
    "a BMP escape must still decode as itself"
  expect (Right (Just "a\0b") == fmap asstr (parse "\"a\\u0000b\"")) "a \\u0000 escape must be kept"

unicodeLone :: IO ()
unicodeLone =
  mapM_
    refuse
    [ "\"\\ud800\"",
      "\"\\ude00\"",
      "\"\\ude00\\ud83d\"",
      "\"\\ud83dx\"",
      "\"\\ud83d\\u0041\"",
      "\"\\ud83d\\ud83d\""
    ]
  where
    refuse text = case parse text of
      Left message | "lone surrogate" `isInfixOf` message -> pure ()
      other -> throwIO (OmniError ("omni: expected a lone surrogate error for " ++ text ++ ", got " ++ show other))

numberWritten :: IO ()
numberWritten = do
  mapM_
    written
    [ (0.1, "0.1"),
      (1.5, "1.5"),
      (-2.25, "-2.25"),
      (0.1 + 0.2, "0.30000000000000004"),
      (123456.789, "123456.789"),
      (12345678.9, "12345678.9"),
      (0.05, "0.05"),
      (0.000001, "0.000001"),
      (1e-7, "1e-7"),
      (1.5e-10, "1.5e-10"),
      (1e21, "1e+21"),
      (1e23, "1e+23"),
      (1e30, "1e+30"),
      (123456789012345680000.0, "123456789012345680000"),
      (9007199254740993.0, "9007199254740992"),
      (5e-324, "5e-324"),
      (1.7976931348623157e308, "1.7976931348623157e+308"),
      (7.120236347223045e-307, "7.120236347223045e-307"),
      (5.0, "5"),
      (-0.0, "0"),
      (1 / 0, "null"),
      (-1 / 0, "null"),
      (0 / 0, "null")
    ]
  expect
    (Right "[0.1,1.5,1e-7,null]" == fmap jsonstr (parse "[0.1, 1.5, 1e-7, 1e999]"))
    "[0.1, 1.5, 1e-7, 1e999] must be written as [0.1,1.5,1e-7,null]"
  where
    written :: (Double, String) -> IO ()
    written (value, text) =
      expect (text == numstr value) ("expected " ++ text ++ " but got " ++ numstr value)

-- JSON spells a number one way: an optional '-', a whole part with no
-- leading zero, an optional fraction, an optional exponent. reads takes more
-- than that, so the texts it would take are named here.
numberGrammar :: IO ()
numberGrammar = do
  let taken = filter (\text -> either (const False) (const True) (parse ("[" ++ text ++ "]"))) refused
  expect (null taken) ("read as a number: " ++ unwords taken)
  mapM_ reads' wanted
  where
    refused =
      [ "+1", "01", "-01", "1.", ".5", "-.5", "+.5", "1.e5", "00", "-00", "0.", "1e", "1e+",
        "-", "+", ".", "--1", "0x10", "1_0", "1-2", "1.2.3", "1e1.5", "1.5.", "Infinity",
        "-Infinity", "NaN", "\1635", "1\1635"
      ]
    wanted =
      [ ("0", "0"),
        ("-0", "0"),
        ("10", "10"),
        ("1.5", "1.5"),
        ("-2.25", "-2.25"),
        ("0.5", "0.5"),
        ("1e5", "100000"),
        ("1E+5", "100000"),
        ("1e05", "100000"),
        ("-1.25e-3", "-0.00125"),
        ("0e0", "0"),
        ("0.0e-0", "0"),
        ("1.0", "1"),
        ("123456.789", "123456.789"),
        ("1." ++ replicate 70 '0', "1"),
        ("0." ++ replicate 69 '0' ++ "1", "1e-70"),
        ("1e999", "null"),
        ("-1e999", "null"),
        ("1e-999", "0"),
        ('1' : replicate 399 '0', "null"),
        -- An exponent past the machine integer, which 'reads' takes for infinity.
        ("1e99999999999999999999", "null"),
        ("-1e99999999999999999999", "null"),
        ("1e-99999999999999999999", "0"),
        ("-1e-99999999999999999999", "0"),
        ("0e99999999999999999999", "0"),
        ("0.000e+99999999999999999999", "0"),
        ("1e00000000000000000002", "100")
      ]
    reads' (text, written) =
      let got = either id jsonstr (parse ("[" ++ text ++ "]"))
       in expect (("[" ++ written ++ "]") == got) ("[" ++ text ++ "] was read as " ++ got)

rejectsMalformedVersionBlock :: IO ()
rejectsMalformedVersionBlock =
  expectloadfail
    "malformed OMNI"
    (JMap [("OMNI", JMap [("version", Str "one")]), ("fib", JMap [("g", JMap [("set", JList [])])])])

-- A present-but-null OMNI block is malformed; only a genuinely absent key
-- is legacy. Ports that test definedness rather than presence silently
-- skip strict mode here, so both cases are pinned.
rejectsNullOmniAcceptsAbsent :: IO ()
rejectsNullOmniAcceptsAbsent = do
  expectloadfail
    "malformed OMNI"
    ( JMap
        [ ("OMNI", Null),
          ("fib", JMap [("g", JMap [("set", JList [JMap [("in", Num 1), ("out", Num 1)]])])])
        ]
    )
  expectloadfail
    "malformed OMNI requires list"
    ( JMap
        [ ("OMNI", JMap [("version", Num 1), ("requires", Null)]),
          ("fib", JMap [("g", JMap [("set", JList [JMap [("in", Num 1), ("out", Num 1)]])])])
        ]
    )
  _ <-
    makeRunnerSpec
      (JMap [("fib", JMap [("g", JMap [("set", JList [JMap [("in", Num 1), ("out", Num 1)]])])])])
      emptyProvider
      "fib"
  pure ()

strictUnknownEntryField :: IO ()
strictUnknownEntryField =
  expectrunfail
    "unknown entry field: matches"
    (strictspec [JMap [("in", Num 6), ("matches", JMap [("out", Num 999)])]])
    "g"
    fibinfosub

strictMultipleArgSources :: IO ()
strictMultipleArgSources =
  expectrunfail
    "more than one of in, args, ctx"
    (strictspec [JMap [("in", Num 5), ("args", JList [Num 5]), ("out", Num 5)]])
    "g"
    fibsub

strictErrWithOut :: IO ()
strictErrWithOut =
  expectrunfail
    "both err and out"
    (strictspec [JMap [("in", Num (-1)), ("err", Bool True), ("out", Num 5)]])
    "g"
    fibsub

-- Catches Fix 1 (validation on the AUTHORED group, not the
-- null-normalised copy) and the id half of Fix 2 (presence, not
-- definedness) together: under default flags, a normalised `id: null`
-- becomes the string "__NULL__" and would otherwise slip past.
strictNullId :: IO ()
strictNullId =
  expectrunfail
    "entry id is not a string"
    (strictspec [JMap [("in", Num 1), ("out", Num 1), ("id", Null)]])
    "g"
    fibsub

strictEmptySet :: IO ()
strictEmptySet = do
  let spec =
        JMap
          [ ("OMNI", JMap [("version", Num 1)]),
            ( "fib",
              JMap
                [ ("g", JMap [("set", JList [])]),
                  ("h", JMap [("set", JList []), ("empty", Bool True)])
                ]
            )
          ]
  expectrunfail "empty test set" spec "g" fibsub
  pack <- makeRunnerSpec spec emptyProvider "fib"
  runset pack (packSet pack "h") (Just fibsub)

legacySpecStaysLenient :: IO ()
legacySpecStaysLenient = do
  let spec =
        JMap
          [ ( "fib",
              JMap
                [ ( "g",
                    JMap
                      [ ( "set",
                          JList
                            [JMap [("in", Num 6), ("matches", JMap [("out", Num 999)]), ("out", Num 8)]]
                        )
                      ]
                  )
                ]
            )
          ]
  pack <- makeRunnerSpec spec emptyProvider "fib"
  runset pack (packSet pack "g") (Just fibsub)

-- ---- deepequal: NaN is structurally equal to NaN ---------------------
--
-- deepequal is structural, not IEEE: two NaNs are equal however each one
-- was made (src/Omni.hs: `isNaN x && isNaN y`). Nothing in spec/fib.json
-- can pin that - JSON has no NaN literal - so it is pinned here.
--
-- The two NaNs come from different expressions and differ bit for bit. A
-- test that used one NaN constant twice could pass on an equality fast
-- path while proving nothing, so the distinctness is asserted first:
-- collapse the pair into a single shared constant and this test fails
-- loudly instead of going quiet.

nan1 :: Double
nan1 = 0 / 0

nan2 :: Double
nan2 = castWord64ToDouble 0x7FF8000000000001

checkequal :: Bool -> Json -> Json -> String -> IO ()
checkequal want a b label =
  if deepequal a b == want
    then pure ()
    else throwIO (OmniError ("omni: deepequal " ++ label ++ ": expected " ++ show want))

deepequalNaN :: IO ()
deepequalNaN = do
  if isNaN nan1 && isNaN nan2
    then pure ()
    else throwIO (OmniError "omni: nan1 and nan2 must both be NaN")
  if castDoubleToWord64 nan1 /= castDoubleToWord64 nan2
    then pure ()
    else throwIO (OmniError "omni: nan1 and nan2 must be two distinct NaN values")

  checkequal True (Num nan1) (Num nan2) "NaN, NaN"
  checkequal True (JList [Num nan1]) (JList [Num nan2]) "[NaN], [NaN]"
  checkequal True (JMap [("x", Num nan1)]) (JMap [("x", Num nan2)]) "{x: NaN}, {x: NaN}"

  -- Regressions: the NaN branch must not loosen anything else. Haskell
  -- has a single numeric constructor, so the int/float case is one Num
  -- value reached two ways.
  checkequal True (Num 1) (Num 1.0) "1, 1.0"
  checkequal False (Num nan1) (Num 1.0) "NaN, 1.0"
  checkequal False (Bool True) (Num 1) "True, 1"
  checkequal False (Num 1) (Num 2) "1, 2"

-- ---- capabilities (spec/ext.json) ------------------------------------

-- The ctxargs subject: the context comes first, and must arrive
-- contextified with its client attached.
fibshiftedsub :: Subject
fibshiftedsub args = case args of
  (ctx : start : end : _)
    | deepequal (jget ctx "mark") (Str "CTX") && not (isnone (jget ctx "client")) ->
        fibrange (shift ctx start) (shift ctx end)
  _ -> throwIO (FibError "fib: context not delivered")
  where
    shift ctx value = case (asnum value, asnum (jget ctx "shift")) of
      (Just num, Just by) -> Num (num + by)
      _ -> value

-- Expect `action` to raise an OmniError whose message matches `pattern`.
refuses :: IO () -> String -> IO ()
refuses action pattern = do
  outcome <- try action
  case outcome of
    Right () -> throwIO (OmniError ("omni: expected a failure matching: " ++ pattern))
    Left (OmniError message) ->
      if regexFind pattern message
        then pure ()
        else throwIO (OmniError ("omni: message does not match [" ++ pattern ++ "]: " ++ message))

extpack :: Json -> IO RunPack
extpack spec = makeRunnerSpec spec (fibprovider 0) "fib"

v1 :: [String] -> [Json] -> Json
v1 requires set =
  JMap
    [ ("OMNI", JMap [("version", Num 1), ("requires", JList (map Str requires))]),
      ("fib", JMap [("g", JMap [("set", JList set)])])
    ]

rung :: RunPack -> Subject -> IO ()
rung pack subject = runset pack (packSet pack "g") (Just subject)

rungwith :: RunPack -> RunFlags -> Subject -> IO ()
rungwith pack runflags subject = runsetWith pack (packSet pack "g") defaultFlags runflags (Just subject)

waitflag :: String -> String -> RunFlags
waitflag entryid cause = defaultRunFlags {flagWait = JMap [(entryid, JMap [("cause", Str cause)])]}

extCapabilities :: IO ()
extCapabilities =
  mapM_
    ( \cap ->
        if cap `elem` capabilities
          then pure ()
          else throwIO (OmniError ("omni: missing capability: " ++ cap))
    )
    ["ctxargs", "fn", "wait"]

waitingEntryPasses :: IO ()
waitingEntryPasses = do
  pack <- extpack (v1 ["wait"] [JMap [("in", Num 5), ("out", Num 5), ("wait", JMap [("cause", Str "gone#1")])]])
  refuses (rung pack fibsub) "\\[0\\]: stale wait: gone#1"

waitFlagHolds :: IO ()
waitFlagHolds = do
  pack <- extpack (v1 [] [JMap [("id", Str "a"), ("in", Num 6), ("out", Num 9)], JMap [("in", Num 7), ("out", Num 13)]])
  rungwith pack (waitflag "a" "flag#1") fibsub

waitFlagStale :: IO ()
waitFlagStale = do
  pack <- extpack (v1 [] [JMap [("id", Str "a"), ("in", Num 6), ("out", Num 8)]])
  refuses (rungwith pack (waitflag "a" "flag#1") fibsub) "stale wait: flag#1"

waitFlagNamesEntry :: IO ()
waitFlagNamesEntry = do
  pack <- extpack (v1 [] [JMap [("id", Str "a"), ("in", Num 6), ("out", Num 8)]])
  refuses (rungwith pack (waitflag "zz" "c") fibsub) "wait names no entry: zz"

waitNeedsCause :: IO ()
waitNeedsCause = do
  pack <- extpack (v1 ["wait"] [JMap [("in", Num 6), ("out", Num 9), ("wait", JMap [])]])
  refuses (rung pack fibsub) "entry wait has no cause"

unknownUnlessRequired :: IO ()
unknownUnlessRequired = do
  waitpack <- extpack (v1 [] [JMap [("in", Num 6), ("out", Num 9), ("wait", JMap [("cause", Str "c")])]])
  refuses (rung waitpack fibsub) "unknown entry field: wait"
  fnpack <- extpack (v1 [] [JMap [("fn", Str "fib"), ("in", Num 6), ("out", Num 8)]])
  refuses (rung fnpack fibsub) "unknown entry field: fn"

unknownFn :: IO ()
unknownFn = do
  pack <- extpack (v1 ["fn"] [JMap [("fn", Str "nope"), ("in", Num 6), ("out", Num 8)]])
  refuses (rung pack fibsub) "unknown fn: nope"

ctxWithArgs :: IO ()
ctxWithArgs = do
  nopack <-
    extpack
      ( v1
          []
          [ JMap
              [ ("ctx", JMap [("shift", Num 0)]),
                ("args", JList [Num 0, Num 1]),
                ("out", JList [Num 0, Num 1])
              ]
          ]
      )
  refuses (rung nopack fibshiftedsub) "more than one of in, args, ctx"
  inpack <-
    extpack (v1 ["ctxargs"] [JMap [("in", Num 1), ("ctx", JMap [("shift", Num 0)]), ("out", JList [Num 0])]])
  refuses (rung inpack fibshiftedsub) "entry has in beside args or ctx"

legacyIgnoresFnWait :: IO ()
legacyIgnoresFnWait = do
  let entry = JMap [("in", Num 6), ("out", Num 8), ("fn", Str "nope"), ("wait", JMap [("cause", Str "c")])]
  pack <- extpack (JMap [("fib", JMap [("g", JMap [("set", JList [entry])])])])
  rung pack fibsub

-- A hook raises from pure code, with the subject's own error type.
boomprovider :: Provider
boomprovider =
  emptyProvider
    { providerSubject = Just (const (Just fibsub)),
      providerContextify = Just (\_ -> throw (FibError "contextify boom"))
    }

raisingHook :: IO ()
raisingHook = do
  let run spec = makeRunnerSpec spec boomprovider "fib"
      ctx = ("ctx", JMap [("n", Num 6)])
  expected <- run (v1 [] [JMap [ctx, ("err", Str "contextify boom")]])
  rung expected fibsub
  unexpected <- run (v1 [] [JMap [ctx, ("out", Num 8)]])
  refuses (rung unexpected fibsub) "\\[0\\]: unexpected error\n\\s+actual:\\s+contextify boom"
  held <- run (v1 ["wait"] [JMap [ctx, ("out", Num 8), ("wait", JMap [("cause", Str "hook#1")])]])
  rung held fibsub
  let boom name = if "boom" == name then throw (FibError "subject boom") else Just fibsub
  fnpack <-
    makeRunnerSpec
      (v1 ["fn"] [JMap [("fn", Str "boom"), ("in", Num 6), ("err", Str "subject boom")]])
      emptyProvider {providerSubject = Just boom}
      "fib"
  rung fnpack fibsub

-- Laziness must not let a raising hook pass unseen: the runner forces the
-- arguments, whether or not the subject reads them.
raisingHookUnread :: IO ()
raisingHookUnread = do
  pack <- makeRunnerSpec (v1 [] [JMap [("ctx", JMap [("n", Num 6)]), ("out", Num 8)]]) boomprovider "fib"
  refuses (rung pack (const (pure (Num 8)))) "\\[0\\]: unexpected error\n\\s+actual:\\s+contextify boom"

waitHoldsPrestart :: IO ()
waitHoldsPrestart = do
  let resolve name
        | "boom" == name = throw (FibError "subject boom")
        | "fib" == name = Just fibsub
        | otherwise = Nothing
      run spec = makeRunnerSpec spec emptyProvider {providerSubject = Just resolve} "fib"
  held <- run (v1 ["fn", "wait"] [JMap [("fn", Str "boom"), ("in", Num 6), ("out", Num 8), ("wait", JMap [("cause", Str "hook#2")])]])
  rung held fibsub
  stale <-
    run (v1 ["fn", "wait"] [JMap [("fn", Str "boom"), ("in", Num 6), ("err", Str "subject boom"), ("wait", JMap [("cause", Str "hook#3")])]])
  refuses (rung stale fibsub) "\\[0\\]: stale wait: hook#3"

fnNeedsNoDefault :: IO ()
fnNeedsNoDefault = do
  let provider = emptyProvider {providerSubject = Just (\name -> if "fibx" == name then Just fibsub else Nothing)}
      run spec = makeRunnerSpec spec provider "fib"
      nosubject pack = runset pack (packSet pack "g") Nothing
      fibx = JMap [("fn", Str "fibx"), ("in", Num 6), ("out", Num 8)]
      plain = JMap [("in", Num 6), ("out", Num 8)]
  resolved <- run (v1 ["fn"] [fibx])
  nosubject resolved
  unnamed <- run (v1 ["fn"] [fibx, plain])
  refuses (nosubject unnamed) "^omni: no test subject for: fib$"
  legacy <- run (v1 [] [plain])
  refuses (nosubject legacy) "^omni: no test subject for: fib$"

waitOwnId :: IO ()
waitOwnId = do
  pack <- extpack (v1 [] [JMap [("id", Str "constructor"), ("in", Num 6), ("out", Num 8)], JMap [("id", Str "toString"), ("in", Num 7), ("out", Num 13)]])
  rung pack fibsub
  rungwith pack defaultRunFlags {flagWait = JMap []} fibsub

allReportsEvery :: IO ()
allReportsEvery = do
  pack <-
    extpack
      ( v1
          []
          [ JMap [("in", Num 5), ("out", Num 6)],
            JMap [("in", Num 6), ("out", Num 8)],
            JMap [("in", Num 7), ("out", Num 14)]
          ]
      )
  refuses
    (rungwith pack defaultRunFlags {flagAll = True} fibsub)
    "^omni: fib: 2 of 3 entries failed\n[\\s\\S]*fib\\[0\\]: result mismatch[\\s\\S]*fib\\[2\\]: result mismatch"
  refuses (rung pack fibsub) "^omni: fib\\[0\\]: result mismatch"

-- ---- the pattern subset (spec/ext.json, section pattern) --------------

matchvalsub :: Subject
matchvalsub args = case args of
  [want, value] -> pure (Bool (matchval want value))
  _ -> throwIO (OmniError "omni: matchval takes a want and a value")

checkpatternsub :: Subject
checkpatternsub args = case args of
  [Str source] -> pure (Str (fromMaybe "" (checkpattern source)))
  _ -> throwIO (OmniError "omni: checkpattern takes one text")

-- The pattern pins reach matchval and checkpattern through these subjects,
-- which count their calls so that the suite can tell a skipped entry.
patternprovider :: IORef Int -> Provider
patternprovider calls = emptyProvider {providerSubject = Just resolve}
  where
    resolve name = case name of
      "matchval" -> Just (counted matchvalsub)
      "checkpattern" -> Just (counted checkpatternsub)
      _ -> Nothing

    counted subject args = modifyIORef' calls (+ 1) >> subject args

-- How many entries of a spec name one of the two subjects.
patternentries :: Json -> Int
patternentries value = case value of
  JList entries -> sum (map patternentries entries)
  JMap entries -> own (lookup "fn" entries) + sum (map (patternentries . snd) entries)
  _ -> 0
  where
    own fn = case fn of
      Just (Str "matchval") -> 1
      Just (Str "checkpattern") -> 1
      _ -> 0

patternPins :: IO ()
patternPins = do
  spec <- specfile "ext.json" >>= loadspec
  calls <- newIORef 0
  pack <- makeRunnerSpec spec (patternprovider calls) "pattern"
  mapM_ (\name -> runset pack (packSet pack name) Nothing) (groups (packSpec pack))
  ran <- readIORef calls
  let entries = patternentries spec
  expect (0 < entries && ran == entries) (show ran ++ " of " ++ show entries ++ " pattern entries ran")
  where
    groups section = case section of
      JMap entries -> map fst entries
      _ -> []

outside, lazyat, nocountat :: String
outside = "pattern outside the subset: "
lazyat = outside ++ "a lazy quantifier (the greedy one matches the same texts) at "
nocountat = outside ++ "a { that opens no count (write \\{) at "

-- A text is reported as Haskell writes it, so a failure holds ASCII alone.
same :: String -> String -> IO ()
same want got = expect (want == got) ("expected " ++ show want ++ ", got " ++ show got)

said :: String -> String
said source = fromMaybe "nothing" (checkpattern source)

omnimessage :: IO () -> IO String
omnimessage action = do
  outcome <- try action
  case outcome of
    Left (OmniError message) -> pure message
    Right () -> throwIO (OmniError "omni: expected a failure")

outsideFailsEntry :: IO ()
outsideFailsEntry = do
  pack <-
    extpack
      ( v1
          []
          [ JMap [("in", Num (-3)), ("err", Str "/index+?/")],
            JMap [("in", Num 5), ("out", Num 5), ("match", JMap [("out", Str "/5{,2}/")])],
            JMap [("in", Num 6), ("out", Num 8)]
          ]
      )
  let lazyone =
        "omni: fib[0]: " ++ lazyat ++ "6: /index+?/\n"
          ++ "  entry:    {\"err\":\"/index+?/\",\"in\":-3,\"out\":\"__NULL__\"}"
      nocount =
        "omni: fib[1]: " ++ nocountat ++ "1: /5{,2}/\n"
          ++ "  entry:    {\"in\":5,\"match\":{\"out\":\"/5{,2}/\"},\"out\":5}"
  omnimessage (rungwith pack defaultRunFlags {flagAll = True} fibsub)
    >>= same ("omni: fib: 2 of 3 entries failed\n" ++ lazyone ++ "\n" ++ nocount)
  omnimessage (rung pack fibsub) >>= same lazyone

matchvalOutside :: IO ()
matchvalOutside = do
  expect (not (matchval (Str "/a+?/") (Str "aa"))) "/a+?/ was found in aa"
  expect (not (matchval (Str "/a{,3}/") (Str "a{,3}"))) "/a{,3}/ was found in a{,3}"
  expect (matchval (Str "/a+/") (Str "aa")) "/a+/ was not found in aa"

formBeforeGate :: IO ()
formBeforeGate =
  mapM_
    ( \(want, text) ->
        expect (matchval (Str want) (Str text)) (show want ++ " was not found in " ++ show text)
    )
    [ ("/a+?/", "/a+?/"),
      ("a+?", "xA+?x"),
      ("/a\n+?/", "x/A\n+?/x"),
      ("/a\r+?/", "x/A\r+?/x"),
      ("/a\x2028+?/", "x/A\x2028+?/x"),
      ("/a\x2029+?/", "x/A\x2029+?/x"),
      ("//", "a//b")
    ]

checkpatternSays :: IO ()
checkpatternSays = do
  same "nothing" (said "a+")
  same (lazyat ++ "2: /a+?/") (said "a+?")
  same (outside ++ "an empty pattern at 0: //") (said "")

regexFindOutside :: IO ()
regexFindOutside = do
  expect (regexFind "a+" "caab") "a+ was not found in caab"
  expect (not (regexFind "a+" "cb")) "a+ was found in cb"
  expect (not (regexFind "a+?" "caab")) "a+? was found in caab"
  expect (not (regexFind "" "")) "an empty source was found"

gateEdges :: IO ()
gateEdges = do
  mapM_
    ( \(source, want) ->
        expect (want == said source) (take 40 (show source) ++ " gave " ++ take 160 (show (said source)))
    )
    [ taken "a{0999}",
      taken "a{1000}",
      taken "a{0,1000}",
      taken "a{1000,}",
      refused past "a{1001}",
      refused past "a{01000}",
      refused past "a{1000,1001}",
      refused past "a{4294967297}",
      refused past ("a{" ++ show (maxBound :: Int) ++ "}"),
      refused past ("a{" ++ show (toInteger (maxBound :: Int) + 1) ++ "}"),
      refused past "a{9223372036854775807}",
      refused past "a{9223372036854775808}",
      refused past "a{18446744073709551617}",
      refused past "a{99999999999999999999}",
      refused (outside ++ "a count out of order at 1: ") "a{2,1}",
      taken "((a{10}){10}){10}",
      taken "(a{0}){1000}",
      taken "(a{1000}){0}",
      taken "(a?){1000}",
      taken "(a{1000})*",
      refused heavy "((a{10}){10}){11}",
      refused heavy "(a{2}){501}",
      taken (nest "(" 50),
      taken (nest "(?:" 50),
      refused (outside ++ "groups nested past 50 at 50: ") (nest "(" 51),
      refused (lazyat ++ "70001: ") (long ++ "+?"),
      taken (long ++ "b"),
      taken "\\xff",
      taken "\\uffff",
      taken "\\u0000",
      taken "[\\x00-\\uffff]",
      taken "\\ud7ff\\ue000"
    ]
  expect (matchval (Str "/^a{1000}$/") (Str thousand)) "a thousand of a"
  expect (not (matchval (Str "/^a{1000}$/") (Str (drop 1 thousand)))) "one short of a thousand"
  expect (not (matchval (Str "/^a{1000}$/") (Str ('a' : thousand)))) "one past a thousand"
  expect (matchval (Str "/^((a{10}){10}){10}$/") (Str thousand)) "counts that multiply to a thousand"
  where
    past = outside ++ "a count past 1000 at 1: "
    heavy = outside ++ "counts that multiply past 1000 at 0: "
    nest opening depth = concat (replicate depth opening) ++ "a" ++ replicate depth ')'
    long = replicate 70000 'a'
    thousand = replicate 1000 'a'
    taken source = (source, "nothing")
    refused lead source = (source, lead ++ "/" ++ source ++ "/")

-- A matcher that tries again from each failure, or calls itself once a
-- unit, does not end on this text. One pass takes a few seconds.
longbound :: Integer
longbound = 60

longText :: IO ()
longText = do
  start <- getCPUTime
  mapM_
    (\(want, found) -> expect (matchval (Str want) text == found) (want ++ " on the long text"))
    [ ("/^a.*b$/", True),
      ("/(a|x)*b/", True),
      ("/^[^b]*b$/", True),
      ("/^(ax*)+b$/", True),
      ("/^a(x|y)*b$/", True),
      ("/\\d/", False),
      ("/^a[\\s\\S]*b$/", True),
      ("/^a.*c$/", False)
    ]
  end <- getCPUTime
  let took = (end - start) `div` 1000000000
  expect
    (took <= longbound * 1000)
    (show took ++ " ms of processor time, past the " ++ show longbound ++ " s allowed")
  where
    text = Str ("a" ++ replicate 1000000 'x' ++ "b")

-- A String can hold half of a character past the BMP, and the two halves
-- of one as two Chars: both are the units a JavaScript string would hold.
halves :: IO ()
halves = do
  mapM_
    ( \(want, text, found) ->
        expect (matchval (Str want) (Str text) == found) (show want ++ " on " ++ show text)
    )
    [ ("/^.$/", [high], True),
      ("/^.$/", [low], True),
      ("/^..$/", [high, low], True),
      ("/^..$/", "\x1F600", True),
      ("/^.$/", [high, low], False),
      ("/^.$/", "\x1F600", False),
      ("/^..$/", [low, high], True),
      ("/^[^a]$/", [high], True),
      ("/^\\W$/", [low], True),
      ("/^\\w$/", [low], False),
      ("/^\\S$/", [high], True),
      ("/a.b/", ['a', high, 'b'], True),
      ("/^a.b$/", ['a', high, low, 'b'], False),
      ("/^a.b$/", "a\x1F600\&b", False),
      ("/\\bx/", [high, 'x'], True),
      ("/^\\D\\D$/", [low, low], True),
      ("/^\x1F600$/", [high, low], True),
      (['/', '^', high, low, '$', '/'], "\x1F600", True),
      ("x", [high, 'X', low], True),
      ([high], [high], True),
      ([high], ['a', high, 'b'], True),
      (['/', high, '/'], ['a', high], False)
    ]
  mapM_
    (\(source, want) -> expect (want == said source) (show source ++ " gave " ++ show (said source)))
    [ refused (half ++ "0: ") [high],
      refused (half ++ "0: ") [low],
      refused (half ++ "1: ") ['a', low],
      refused (half ++ "0: ") [low, high],
      refused (half ++ "1: ") ['\\', high],
      refused (half ++ "1: ") ['[', high, ']'],
      refused (half ++ "1: ") ['a', high, '+'],
      taken ("(?:" ++ [high, low] ++ ")+"),
      taken "(?:\x1F600)+",
      refused (outside ++ "a quantifier on a character past the BMP (group it) at 2: ") [high, low, '+'],
      refused (outside ++ "a quantifier on a character past the BMP (group it) at 2: ") "\x1F600+",
      refused (outside ++ "a character past the BMP in a class at 1: ") ['[', high, low, ']'],
      refused (outside ++ "a character past the BMP in a class at 1: ") "[\x1F600]",
      refused (outside ++ "the escape \\\x1F600 at 0: ") ['\\', high, low],
      refused (half ++ "0: ") "\\ud83d",
      refused (half ++ "0: ") "\\ud83d\\ude00"
    ]
  where
    high = '\xD83D'
    low = '\xDE00'
    half = outside ++ "half of a character past the BMP at "
    taken source = (source, "nothing")
    refused lead source = (source, lead ++ "/" ++ source ++ "/")

keyOrder :: IO ()
keyOrder =
  same
    "{\"10\":5,\"9\":6,\"Z\":9,\"a\":2,\"b\":1,\"e\x301\":8,\"\xE9\":7,\"\x1F600\":4,\"\xFFEE\":3}"
    (jsonstr (JMap (zip ["b", "a", "\xFFEE", "\x1F600", "10", "9", "\xE9", "e\x301", "Z"] (map Num [1 ..]))))

-- The report of a failed entry holds the entry's own text, which the
-- encoding of the locale may be unable to write.
reportIsUtf8 :: IO ()
reportIsUtf8 = mapM_ (\handle -> hGetEncoding handle >>= same "Just UTF-8" . show) [stdout, stderr]

main :: IO ()
main = do
  hSetEncoding stdout utf8
  hSetEncoding stderr utf8

  args <- getArgs
  let only = case args of
        (first : _) -> Just first
        _ -> Nothing

  passcount <- newIORef 0
  failcount <- newIORef 0

  let run = testcase passcount failcount only

  path <- specfile "fib.json"
  pack <- makeRunner path (fibprovider 0) "fib"
  codedpack <- makeRunner path fibcodedprovider "fib"

  run "basic" (runset pack (packSet pack "basic") (Just fibsub))
  run "seq" (runset pack (packSet pack "seq") (Just fibseqsub))
  run "range" (runset pack (packSet pack "range") (Just fibrangesub))
  run "info" (runset pack (packSet pack "info") (Just fibinfosub))
  run "nulls" (runsetFlags pack (packSet pack "nulls") nonullFlags (Just fibinfosub))
  run "error" (runset pack (packSet pack "error") (Just fibsub))
  run "errcode" (runset codedpack (packSet codedpack "errcode") (Just fibsub))
  run "match" (runset pack (packSet pack "match") (Just fibsub))
  run "matchinfo" (runset pack (packSet pack "matchinfo") (Just fibinfosub))
  run "client" (runset pack (packSet pack "client") (Just fibsub))
  run "context" (runset pack (packSet pack "context") (Just fibctxsub))

  run "detects wrong result" (expectfail "wrongout" fibsub)
  run "detects missing error" (expectfail "wrongerr" fibsub)
  run "detects failed match" (expectfail "wrongmatch" fibsub)
  run "detects absent key" (expectfail "missing" fibinfosub)
  run "a concrete match leaf does not match a missing key" (expectfail "matchabsent" fibinfosub)
  run "__UNDEF__ does not match a present null" (expectfail "undefonnull" fibinfosub)
  run
    "__UNDEF__ does not match the literal \"__UNDEF__\" as data"
    (expectfail "wrongundef" fibundeflitsub)
  run "__NULL__ does not match an absent key" (expectfail "nullonabsent" fibinfosub)
  run "an empty-string match leaf is not a wildcard" (expectfail "emptystr" fibinfosub)

  run "loadspec reads UTF-8 whatever the locale" loadspecReadsUtf8
  run "parse: an escaped surrogate pair is the literal character" unicodePair
  run "parse: a lone surrogate escape is refused" unicodeLone
  run "numstr: a number's text is JavaScript's" numberWritten
  run "parse: a number is spelled as JSON spells it" numberGrammar
  run "rejects an unsupported spec version" rejectsUnsupportedVersion
  run "rejects an unknown required capability" rejectsUnknownCapability
  run "rejects a malformed version block" rejectsMalformedVersionBlock
  run "rejects a null OMNI block, but accepts an absent one" rejectsNullOmniAcceptsAbsent
  run "strict: an unknown entry field fails instead of passing vacuously" strictUnknownEntryField
  run "strict: more than one of in, args, ctx fails" strictMultipleArgSources
  run "strict: err together with out fails" strictErrWithOut
  run "strict: a null id fails even under null-normalisation" strictNullId
  run "strict: an empty set fails unless marked empty" strictEmptySet
  run "a legacy spec (no OMNI block) stays lenient" legacySpecStaysLenient

  run "reports entry index and id" checkmessage
  run "deepequal: NaN equals NaN, structurally" deepequalNaN
  run "match: a pattern's \\w is ASCII's" wordIsAscii

  extpath <- specfile "ext.json"
  ext <- makeRunner extpath (fibprovider 0) "fib"

  run "ext capabilities" extCapabilities
  run "ext ctxargs" (runset ext (packSet ext "ctxargs") (Just fibshiftedsub))
  run "ext fn" (runset ext (packSet ext "fn") (Just fibsub))
  run "ext wait" (runset ext (packSet ext "wait") (Just fibsub))

  run "a waiting entry that passes fails the set" waitingEntryPasses
  run "the wait flag holds an entry by id" waitFlagHolds
  run "the wait flag fails when its entry passes" waitFlagStale
  run "the wait flag must name an entry" waitFlagNamesEntry
  run "a wait needs a cause" waitNeedsCause
  run "wait and fn are unknown fields unless required" unknownUnlessRequired
  run "an unknown fn is a spec error" unknownFn
  run "ctx with args needs ctxargs, and never takes in" ctxWithArgs
  run "a legacy spec ignores fn and wait" legacyIgnoresFnWait
  run "a raising hook is the entry's error, not the set's" raisingHook
  run "a raising hook fails the entry even when the subject ignores its arguments" raisingHookUnread
  run "a waiting entry holds a hook's error raised before the subject starts" waitHoldsPrestart
  run "fn needs no default subject, but an entry without fn does" fnNeedsNoDefault
  run "a wait is found by an id the entry owns, never an inherited one" waitOwnId
  run "all reports every failure at once" allReportsEvery

  run "pattern" patternPins
  run "a want outside the subset fails its entry, with the gate's sentence" outsideFailsEntry
  run "matchval answers no for a pattern outside the subset" matchvalOutside
  run "equality and the form of a want come before the gate" formBeforeGate
  run "checkpattern answers with nothing or one sentence" checkpatternSays
  run "regexFind answers no for a source outside the subset" regexFindOutside
  run "the gate holds at the edges of a count, a depth and a length" gateEdges
  run "a text of a million units is matched in one pass" longText
  run "half of a character past the BMP is a unit of a text, and refused in a pattern" halves
  run "jsonstr: the keys of a map built in code go by UTF-16 unit" keyOrder
  run "a report is written as UTF-8 whatever the locale" reportIsUtf8

  passed <- readIORef passcount
  failed <- readIORef failcount

  putStrLn ("\n" ++ show passed ++ " passed, " ++ show failed ++ " failed")

  if 0 == failed then exitSuccess else exitFailure
