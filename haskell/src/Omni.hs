-- | Omni: the shared multi-language test runner (Haskell port).
--
-- A test spec is plain JSON. The same spec file drives the same tests in
-- every language that ships an omni port.
--
-- Port of the canonical TypeScript implementation
-- (typescript/src/Runner.ts). Behaviour must match, case for case.
--
-- Self-contained by design: the runner carries its own JSON value model,
-- parser and regex engine, so that it can test *any* library - including
-- one that provides those same operations - and adds no dependencies
-- beyond base.

module Omni
  ( Json (..),
    Flags (..),
    RunFlags (..),
    Provider (..),
    RunPack (..),
    Subject,
    SubjectArgs,
    OmniError (..),
    nullmark,
    undefmark,
    existsmark,
    specversion,
    capabilities,
    defaultFlags,
    nonullFlags,
    defaultRunFlags,
    emptyProvider,
    ismap,
    islist,
    isnode,
    isabsent,
    isnull,
    isnone,
    isnum,
    isstr,
    asnum,
    asstr,
    aslist,
    asmap,
    jget,
    jhas,
    jset,
    parse,
    loadspec,
    resolvespec,
    clone,
    deepequal,
    getpath,
    walk,
    jsonstr,
    stringify,
    numstr,
    pathify,
    fixjson,
    errify,
    providerErrify,
    errmessage,
    matchval,
    checkpattern,
    nullmodifier,
    regexFind,
    makeRunner,
    makeRunnerSpec,
  )
where

import Control.Exception (Exception, SomeException, displayException, evaluate, fromException, throwIO, try)
import Control.Monad.ST (ST, runST)
import Data.Char (isDigit, isSpace)
import Data.List (foldl', isInfixOf, isPrefixOf, sortBy)
import Data.Maybe (fromMaybe, isJust)
import GHC.Arr (Array, STArray, bounds, listArray, newSTArray, readSTArray, writeSTArray, (!))
import Numeric (showHex)
import System.IO (IOMode (ReadMode), hGetContents', hSetEncoding, utf8, withFile)

-- ---- the JSON value model -------------------------------------------

-- | A JSON value. 'Absent' is the marker for "no value at all", as
-- distinct from 'Null'.
data Json
  = Absent
  | Null
  | Bool Bool
  | Num Double
  | Str String
  | JList [Json]
  | JMap [(String, Json)]
  deriving (Show)

nullmark :: String
nullmark = "__NULL__" -- Value is JSON null.

undefmark :: String
undefmark = "__UNDEF__" -- Value is not present.

existsmark :: String
existsmark = "__EXISTS__" -- Value exists (not undefined).

ismap :: Json -> Bool
ismap (JMap _) = True
ismap _ = False

islist :: Json -> Bool
islist (JList _) = True
islist _ = False

isnode :: Json -> Bool
isnode value = ismap value || islist value

isabsent :: Json -> Bool
isabsent Absent = True
isabsent _ = False

isnull :: Json -> Bool
isnull Null = True
isnull _ = False

isnone :: Json -> Bool
isnone value = isabsent value || isnull value

isnum :: Json -> Bool
isnum (Num _) = True
isnum _ = False

isstr :: Json -> Bool
isstr (Str _) = True
isstr _ = False

asnum :: Json -> Maybe Double
asnum (Num value) = Just value
asnum _ = Nothing

asstr :: Json -> Maybe String
asstr (Str value) = Just value
asstr _ = Nothing

aslist :: Json -> Maybe [Json]
aslist (JList value) = Just value
aslist _ = Nothing

asmap :: Json -> Maybe [(String, Json)]
asmap (JMap value) = Just value
asmap _ = Nothing

-- | Read a map entry. Returns 'Absent' when missing.
jget :: Json -> String -> Json
jget (JMap entries) key = fromMaybe Absent (lookup key entries)
jget _ _ = Absent

-- | Is a map key present at all (even with a null value)?
jhas :: Json -> String -> Bool
jhas (JMap entries) key = isJust (lookup key entries)
jhas _ _ = False

-- | A copy of a map with one entry set (no-op for non-maps).
jset :: Json -> String -> Json -> Json
jset (JMap entries) key entry =
  if isJust (lookup key entries)
    then JMap (map (\(k, e) -> if k == key then (k, entry) else (k, e)) entries)
    else JMap (entries ++ [(key, entry)])
jset other _ _ = other

-- ---- errors ----------------------------------------------------------

-- | A test failure (or a malformed spec). Distinct from an exception
-- thrown by the subject under test, which is a candidate for an @err@
-- expectation.
newtype OmniError = OmniError String

instance Show OmniError where
  show (OmniError message) = message

instance Exception OmniError

-- ---- number and string rendering ------------------------------------

-- | The fewest digits that read back as a positive number, and where the
-- point falls among them. Exact arithmetic throughout, so no text is
-- formatted or read on the way.
shortest :: Double -> (String, Int)
shortest mag = pick [1 .. 17]
  where
    exact = toRational mag
    high = decade (floor (logBase 10 mag :: Double))

    -- logBase can be one out either way.
    decade :: Int -> Int
    decade guess
      | 10 ^^ (guess + 1) <= exact = decade (guess + 1)
      | 10 ^^ guess > exact = decade (guess - 1)
      | otherwise = guess

    pick (count : more) =
      case filter (readsback scale) [near, other] of
        mant : _ -> place mant scale
        [] -> pick more
      where
        scale = high + 1 - count
        near = round (exact / 10 ^^ scale) :: Integer
        -- The nearest text of this length is not always one that reads
        -- back: the doubles below a power of two lie closer than those
        -- above it, so the text one step the other way may.
        other = if fromInteger near * 10 ^^ scale < exact then near + 1 else near - 1
    pick [] = place (round (exact / 10 ^^ (high - 16))) (high - 16)

    readsback scale mant = fromRational (fromInteger mant * 10 ^^ scale) == mag

    place :: Integer -> Int -> (String, Int)
    place mant scale =
      let digits = show mant
       in (reverse (dropWhile (== '0') (reverse digits)), scale + length digits)

-- | Render a number the same way in every port: 5.0 prints as 5. Anything
-- else is laid out as JavaScript's String lays it out.
numstr :: Double -> String
numstr value
  | isNaN value || isInfinite value = "null"
  | value == fromIntegral rounded && abs value < 9007199254740992.0 = show rounded
  | otherwise = (if value < 0 then "-" else "") ++ laidout
  where
    rounded = truncate value :: Integer
    (digits, point) = shortest (abs value)
    count = length digits

    laidout
      | count <= point && point <= 21 = digits ++ replicate (point - count) '0'
      | 0 < point && point <= 21 = take point digits ++ "." ++ drop point digits
      | -6 < point && point <= 0 = "0." ++ replicate (negate point) '0' ++ digits
      | otherwise =
          take 1 digits
            ++ (if 1 < count then "." ++ drop 1 digits else "")
            ++ (if point < 1 then "e-" else "e+")
            ++ show (abs (point - 1))

-- | Render a string as a JSON string literal.
quote :: String -> String
quote value = "\"" ++ concatMap escape value ++ "\""
  where
    escape ch = case ch of
      '"' -> "\\\""
      '\\' -> "\\\\"
      '\n' -> "\\n"
      '\r' -> "\\r"
      '\t' -> "\\t"
      _ ->
        if fromEnum ch < 0x20
          then "\\u" ++ pad (showHex (fromEnum ch) "")
          else [ch]

    pad text = replicate (4 - length text) '0' ++ text

-- | Compact JSON text with map keys sorted, identical in every port.
jsonstr :: Json -> String
jsonstr Absent = "undefined"
jsonstr Null = "null"
jsonstr (Bool flag) = if flag then "true" else "false"
jsonstr (Num value) = numstr value
jsonstr (Str text) = quote text
jsonstr (JList entries) = "[" ++ joinwith "," (map jsonstr entries) ++ "]"
jsonstr (JMap entries) =
  "{" ++ joinwith "," (map render sorted) ++ "}"
  where
    -- By UTF-16 unit, as JavaScript sorts: a character past the BMP goes
    -- before U+E000.
    sorted = sortBy (\(a, _) (b, _) -> compare (units a) (units b)) entries
    render (key, entry) = quote key ++ ":" ++ jsonstr entry

-- | Strings verbatim, everything else as compact JSON.
stringify :: Json -> String
stringify (Str text) = text
stringify other = jsonstr other

joinwith :: String -> [String] -> String
joinwith _ [] = ""
joinwith _ [single] = single
joinwith sep (head' : rest) = head' ++ sep ++ joinwith sep rest

-- | Render a path as a dotted string.
pathify :: [String] -> String
pathify = joinwith "."

-- ---- json parser -----------------------------------------------------

-- | Parse JSON text into the omni value model.
parse :: String -> Either String Json
parse text = case parseValue (skipws text) of
  Left message -> Left message
  Right (value, rest) ->
    if null (skipws rest)
      then Right value
      else Left "omni: trailing JSON content"

skipws :: String -> String
skipws = dropWhile isSpace

parseValue :: String -> Either String (Json, String)
parseValue [] = Left "omni: unexpected end of JSON"
parseValue text@(ch : rest)
  | '{' == ch = parseMap (skipws rest) []
  | '[' == ch = parseList (skipws rest) []
  | '"' == ch = fmap (\(value, more) -> (Str value, more)) (parseString rest "")
  | "true" `isPrefixOf` text = Right (Bool True, drop 4 text)
  | "false" `isPrefixOf` text = Right (Bool False, drop 5 text)
  | "null" `isPrefixOf` text = Right (Null, drop 4 text)
  | otherwise = parseNumber text

parseMap :: String -> [(String, Json)] -> Either String (Json, String)
parseMap ('}' : rest) entries = Right (JMap (reverse entries), rest)
parseMap text entries = parseMapPair text entries

-- A comma must be followed by another pair: no trailing commas.
parseMapPair :: String -> [(String, Json)] -> Either String (Json, String)
parseMapPair text entries = do
  (key, afterkey) <- case skipws text of
    '"' : more -> parseString more ""
    _ -> Left "omni: expected string key"

  aftercolon <- case skipws afterkey of
    ':' : more -> Right more
    _ -> Left "omni: expected ':'"

  (value, aftervalue) <- parseValue (skipws aftercolon)

  -- A duplicate key overrides the earlier value (last wins), as in the
  -- canonical implementation.
  let entries' =
        if isJust (lookup key entries)
          then map (\(k, e) -> if k == key then (k, value) else (k, e)) entries
          else (key, value) : entries

  case skipws aftervalue of
    ',' : more -> parseMapPair (skipws more) entries'
    '}' : more -> Right (JMap (reverse entries'), more)
    _ -> Left "omni: expected ',' or '}'"

parseList :: String -> [Json] -> Either String (Json, String)
parseList (']' : rest) entries = Right (JList (reverse entries), rest)
parseList text entries = parseListItem text entries

-- A comma must be followed by another element: no trailing commas.
parseListItem :: String -> [Json] -> Either String (Json, String)
parseListItem text entries = do
  (value, aftervalue) <- parseValue (skipws text)

  case skipws aftervalue of
    ',' : more -> parseListItem (skipws more) (value : entries)
    ']' : more -> Right (JList (reverse (value : entries)), more)
    _ -> Left "omni: expected ',' or ']'"

parseString :: String -> String -> Either String (String, String)
parseString [] _ = Left "omni: unterminated JSON string"
parseString ('"' : rest) out = Right (reverse out, rest)
parseString ('\\' : escape : rest) out = case escape of
  '"' -> parseString rest ('"' : out)
  '\\' -> parseString rest ('\\' : out)
  '/' -> parseString rest ('/' : out)
  'b' -> parseString rest ('\b' : out)
  'f' -> parseString rest ('\f' : out)
  'n' -> parseString rest ('\n' : out)
  'r' -> parseString rest ('\r' : out)
  't' -> parseString rest ('\t' : out)
  'u' -> case hex4 rest of
    Nothing -> Left badunicode
    Just (code, more)
      | code >= 0xD800 && code <= 0xDBFF -> case more of
          '\\' : 'u' : lowtext -> case hex4 lowtext of
            Nothing -> Left badunicode
            Just (low, after)
              | low >= 0xDC00 && low <= 0xDFFF ->
                  parseString after (toEnum (0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)) : out)
              | otherwise -> Left lonesurrogate
          _ -> Left lonesurrogate
      | code >= 0xDC00 && code <= 0xDFFF -> Left lonesurrogate
      | otherwise -> parseString more (toEnum code : out)
  _ -> Left "omni: bad JSON escape"
  where
    badunicode = "omni: bad JSON unicode escape"
    lonesurrogate = "omni: bad JSON unicode escape (lone surrogate)"
    -- Exactly four hex digits: anything else is a parse error, not
    -- garbage arithmetic on arbitrary characters.
    hex4 text =
      let (hex, more) = splitAt 4 text
       in if 4 == length hex && all ishex hex then Just (readhex hex, more) else Nothing
    ishex ch = isDigit ch || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F')
    readhex = foldl (\acc ch -> acc * 16 + digit ch) 0
    digit ch
      | isDigit ch = fromEnum ch - fromEnum '0'
      | ch >= 'a' && ch <= 'f' = fromEnum ch - fromEnum 'a' + 10
      | otherwise = fromEnum ch - fromEnum 'A' + 10
parseString (ch : rest) out = parseString rest (ch : out)

-- | Whether a text is a number as JSON spells one: an optional '-', a whole
-- part with no leading zero, an optional fraction, an optional exponent.
-- 'reads' also takes "01", so it is not asked.
isJsonNumber :: String -> Bool
isJsonNumber text = whole (skipOne (== '-') text)
  where
    skipOne want (ch : more) | want ch = more
    skipOne _ other = other

    whole chars = case span isDigit chars of
      ("", _) -> False
      ('0' : _ : _, _) -> False
      (_, more) -> fraction more

    fraction ('.' : more) = case span isDigit more of
      ("", _) -> False
      (_, rest) -> power rest
    fraction more = power more

    power (mark : more)
      | 'e' == mark || 'E' == mark =
          case span isDigit (skipOne (\ch -> '-' == ch || '+' == ch) more) of
            ("", _) -> False
            (_, rest) -> null rest
    power more = null more

parseNumber :: String -> Either String (Json, String)
parseNumber text =
  -- The number must be the whole of the scanned run: `1-2` scans as one
  -- token, and reading only its head would accept malformed JSON.
  let (run, rest) = span (\ch -> isDigit ch || '.' == ch || 'e' == ch || 'E' == ch || '-' == ch || '+' == ch) text
   in if not (isJsonNumber run)
        then Left ("omni: bad JSON number [" ++ run ++ "]")
        else case (farOut run, reads run :: [(Double, String)]) of
          (Just value, _) -> Right (Num value, rest)
          (_, [(value, "")]) -> Right (Num value, rest)
          _ -> Left ("omni: bad JSON number [" ++ run ++ "]")

-- | A number whose exponent does not fit a machine Int. 'reads' takes every
-- one of those for infinity; it is zero where the exponent is negative or
-- the digits before it are all zero.
farOut :: String -> Maybe Double
farOut run = case break (\ch -> 'e' == ch || 'E' == ch) run of
  (mantissa, _ : power)
    | 18 < length (dropWhile ('0' ==) (dropWhile (not . isDigit) power)) ->
        let sign = if take 1 mantissa == "-" then -1 else 1
            nothing = take 1 power == "-" || all (not . (`elem` "123456789")) mantissa
         in Just (if nothing then sign * 0 else sign / 0)
  _ -> Nothing

-- | Load a spec: a path to a JSON file.
loadspec :: String -> IO Json
loadspec path = do
  text <- withFile path ReadMode (\h -> hSetEncoding h utf8 >> hGetContents' h)
  case parse text of
    Right value -> pure value
    Left message -> throwIO (OmniError ("omni: cannot parse spec: " ++ path ++ ": " ++ message))

-- ---- util ------------------------------------------------------------

-- | Deep copy a JSON value (the value model is immutable).
clone :: Json -> Json
clone = id

-- | Read a value by path. Returns 'Absent' when any step is missing.
getpath :: Json -> [String] -> Json
getpath value [] = value
getpath value (part : rest) =
  let next = case value of
        JList entries -> case readIndex part of
          Just index | index >= 0 && index < length entries -> entries !! index
          _ -> Absent
        JMap _ -> jget value part
        _ -> Absent
   in if isabsent next then Absent else getpath next rest
  where
    readIndex text = case reads text :: [(Int, String)] of
      [(index, "")] -> Just index
      _ -> Nothing

-- | Depth-first walk: children first, then the containing node.
walk :: Json -> (Json -> [String] -> Json) -> [String] -> Json
walk value apply path = apply next path
  where
    next = case value of
      JList entries ->
        JList (zipWith (\index entry -> walk entry apply (path ++ [show index])) [0 :: Int ..] entries)
      JMap entries -> JMap (map (\(key, entry) -> (key, walk entry apply (path ++ [key]))) entries)
      other -> other

-- | Deep structural equality: numbers by value, bools never numbers.
deepequal :: Json -> Json -> Bool
deepequal Absent Absent = True
deepequal Null Null = True
deepequal (Bool x) (Bool y) = x == y
deepequal (Num x) (Num y) = x == y || (isNaN x && isNaN y)
deepequal (Str x) (Str y) = x == y
deepequal (JList x) (JList y) = length x == length y && and (zipWith deepequal x y)
deepequal (JMap x) (JMap y) =
  length x == length y
    && all (\(key, entry) -> maybe False (deepequal entry) (lookup key y)) x
deepequal _ _ = False

-- ---- the pattern subset ----------------------------------------------

-- A @/pattern/@ want is held to one subset of regular expressions: a gate
-- says whether a source is inside it, and a step engine finds a source in
-- a text. Both read UTF-16 units, as a RegExp with no flag does. DOCS.md
-- gives the grammar.

maxcount, maxdepth :: Int
maxcount = 1000
maxdepth = 50

-- | The UTF-16 units of a text. A character past the BMP is two of them,
-- and half of one, which a String can hold, is one.
units :: String -> [Int]
units [] = []
units (ch : rest)
  | point < 0x10000 = point : units rest
  | otherwise = (0xD800 + past `div` 0x400) : (0xDC00 + past `mod` 0x400) : units rest
  where
    point = fromEnum ch
    past = point - 0x10000

ishigh, islow :: Int -> Bool
ishigh unit = 0xD800 <= unit && unit <= 0xDBFF
islow unit = 0xDC00 <= unit && unit <= 0xDFFF

-- A set of units is a list of ranges, both ends of each in it.
type Ranges = [(Int, Int)]

digitset, wordset, spaceset, lineends :: Ranges
digitset = [(0x30, 0x39)]
wordset = [(0x30, 0x39), (0x41, 0x5A), (0x5F, 0x5F), (0x61, 0x7A)]
spaceset =
  [ (0x09, 0x0D),
    (0x20, 0x20),
    (0xA0, 0xA0),
    (0x1680, 0x1680),
    (0x2000, 0x200A),
    (0x2028, 0x2029),
    (0x202F, 0x202F),
    (0x205F, 0x205F),
    (0x3000, 0x3000),
    (0xFEFF, 0xFEFF)
  ]
lineends = [(0x0A, 0x0A), (0x0D, 0x0D), (0x2028, 0x2029)]

inranges :: Ranges -> Int -> Bool
inranges [] _ = False
inranges ((low, high) : rest) unit = (low <= unit && unit <= high) || inranges rest unit

complement :: Ranges -> Ranges
complement = gaps 0
  where
    gaps from [] = [(from, 0xFFFF) | from <= 0xFFFF]
    gaps from ((low, high) : rest) = [(from, low - 1) | from < low] ++ gaps (high + 1) rest

-- The set a set escape names, by the unit of its letter, and whether the
-- escape takes what is outside it.
setof :: Int -> (Ranges, Bool)
setof name
  | name == fromEnum 'd' = (digitset, False)
  | name == fromEnum 'D' = (digitset, True)
  | name == fromEnum 'w' = (wordset, False)
  | name == fromEnum 'W' = (wordset, True)
  | name == fromEnum 's' = (spaceset, False)
  | otherwise = (spaceset, True)

isunitof :: String -> Int -> Bool
isunitof chars unit = 0 <= unit && unit < 0x80 && toEnum unit `elem` chars

-- What a backslash may stand before to mean the character itself.
syntaxchars :: String
syntaxchars = "^$\\.*+?()[]{}|/"

data Pat
  = PChar Int
  | PClass Ranges Bool
  | PStart
  | PEnd
  | PBoundary Bool
  | PGroup Pat
  | PSeq [Pat]
  | PAlt [Pat]
  | PRepeat Pat Int (Maybe Int)

-- What is outside the subset, and the index of the unit it is at.
type Refused = (String, Int)

refused :: String -> Int -> Either Refused a
refused what at = Left (what, at)

-- The index of the first half that is not in a pair.
lonehalf :: Int -> [Int] -> Maybe Int
lonehalf at (high : low : rest) | ishigh high && islow low = at `seq` lonehalf (at + 2) rest
lonehalf at (unit : rest)
  | ishigh unit || islow unit = Just at
  | otherwise = at `seq` lonehalf (at + 1) rest
lonehalf _ [] = Nothing

-- Counts multiply through nesting, and the product has a ceiling of its own.
weigh :: Int -> Pat -> Either Refused ()
weigh room node = case node of
  PRepeat inner low high
    | room < most -> refused ("counts that multiply past " ++ show maxcount) 0
    | otherwise -> weigh (if 0 < most then room `div` most else room) inner
    where
      most = fromMaybe low high
  PGroup inner -> weigh room inner
  PSeq nodes -> mapM_ (weigh room) nodes
  PAlt nodes -> mapM_ (weigh room) nodes
  _ -> Right ()

-- The tree of a source given as units, or what is outside the subset.
readunits :: [Int] -> Either Refused Pat
readunits unitlist = case lonehalf 0 unitlist of
  Just at -> refused "half of a character past the BMP" at
  Nothing
    | null unitlist -> refused "an empty pattern" 0
    | otherwise -> parsealt 0 0 >>= whole
  where
    size = length unitlist
    src = listArray (0, size - 1) unitlist :: Array Int Int

    whole (root, pos)
      | pos < size = refused "a ) that closes nothing" pos
      | otherwise = weigh maxcount root >> Right root

    unit :: Int -> Int
    unit at = if at < size then src ! at else -1

    is :: Int -> Char -> Bool
    is at ch = unit at == fromEnum ch

    -- The character at `at` as a sentence names it: both halves of one past the BMP.
    named :: Int -> String
    named at
      | ishigh (unit at) = [toEnum (0x10000 + (unit at - 0xD800) * 0x400 + (unit (at + 1) - 0xDC00))]
      | otherwise = [toEnum (unit at)]

    -- The value of `count` hex digits at `at`, or -1.
    hexval :: Int -> Int -> Int
    hexval at count = digits 0 0
      where
        digits step value
          | step == count = value
          | 0x30 <= code && code <= 0x39 = digits (step + 1) (value * 16 + code - 0x30)
          | 0x41 <= code && code <= 0x46 = digits (step + 1) (value * 16 + code - 0x37)
          | 0x61 <= code && code <= 0x66 = digits (step + 1) (value * 16 + code - 0x57)
          | otherwise = -1
          where
            code = unit (at + step)

    -- One escaped character, read from just past its backslash: its unit and
    -- the index after it. The unit is -1 where the escape names a set or an
    -- assertion, and the index is then that of its letter.
    escaped :: Bool -> Int -> Either Refused (Int, Int)
    escaped inclass pos
      | size <= pos = refused "a backslash at the end" at
      | is pos 't' = Right (0x09, pos + 1)
      | is pos 'n' = Right (0x0A, pos + 1)
      | is pos 'v' = Right (0x0B, pos + 1)
      | is pos 'f' = Right (0x0C, pos + 1)
      | is pos 'r' = Right (0x0D, pos + 1)
      | is pos 'x' && hex2 < 0 = refused "\\x without two hex digits" at
      | is pos 'x' = Right (hex2, pos + 3)
      | is pos 'u' && hex4 < 0 = refused "\\u without four hex digits" at
      | is pos 'u' && (ishigh hex4 || islow hex4) = refused "half of a character past the BMP" at
      | is pos 'u' = Right (hex4, pos + 5)
      | isunitof syntaxchars name || (inclass && is pos '-') = Right (name, pos + 1)
      | isunitof "dDwWsS" name = Right (-1, pos)
      | not inclass && (is pos 'b' || is pos 'B') = Right (-1, pos)
      | inclass && is pos 'b' = Right (0x08, pos + 1)
      | otherwise = refused ("the escape \\" ++ named pos) at
      where
        at = pos - 1
        name = unit pos
        hex2 = hexval (pos + 1) 2
        hex4 = hexval (pos + 1) 4

    -- A class, whose [ is at `opened`.
    parseclass :: Int -> Either Refused (Pat, Int)
    parseclass opened
      | is start ']' = refused "a class with no member, or with ] as its first" opened
      | otherwise = members True start []
      where
        negated = is (opened + 1) '^'
        start = if negated then opened + 2 else opened + 1

        unended :: Either Refused a
        unended = refused "a class that does not end" opened

        -- One member: its unit and no ranges, or -1 and the ranges of a set,
        -- with the index after it.
        member :: Int -> Either Refused (Int, Ranges, Int)
        member at
          | size <= at = unended
          | is at '[' = refused "a [ in a class (write \\[)" at
          | ishigh (unit at) = refused "a character past the BMP in a class" at
          | not (is at '\\') = Right (unit at, [], at + 1)
          | otherwise = escaped True (at + 1) >>= \(value, next) ->
              if 0 <= value
                then Right (value, [], next)
                else Right (-1, ranged (setof (unit next)), next + 1)

        ranged (set, outside) = if outside then complement set else set

        members :: Bool -> Int -> Ranges -> Either Refused (Pat, Int)
        members first pos ranges
          | is pos ']' = Right (PClass (reverse ranges) negated, pos + 1)
          | size <= pos = unended
          -- A hyphen stands for itself only as the first member or the last.
          | is pos '-' && (first || is (pos + 1) ']') = members False (pos + 1) ((0x2D, 0x2D) : ranges)
          | is pos '-' =
              refused "a hyphen in a class that is neither first, last nor between two characters" pos
          | otherwise = member pos >>= \(from, set, next) ->
              if is next '-' && not (is (next + 1) ']')
                then range pos from (next + 1) ranges
                else members False next (if 0 <= from then (from, from) : ranges else reverse set ++ ranges)

        -- A range that began at `at` with `from`, and whose other end is at `toat`.
        range :: Int -> Int -> Int -> Ranges -> Either Refused (Pat, Int)
        range at from toat ranges
          | from < 0 = refused "a range from a class escape" at
          | size <= toat = unended
          | is toat '-' = refused "a range to an unescaped hyphen" toat
          | otherwise = member toat >>= ended
          where
            ended (upto, _, next)
              | upto < 0 = refused "a range to a class escape" toat
              | upto < from = refused "a range out of order" at
              -- The next character starts a new member, so a hyphen there would be a third end.
              | is next '-' && not (is (next + 1) ']') = refused "a hyphen after a range" next
              | otherwise = members False next ((from, upto) : ranges)

    -- A count, whose { is at `at`: {m}, {m,} or {m,n}, digits only.
    parsecount :: Int -> Either Refused ((Int, Maybe Int), Int)
    parsecount at = number (at + 1) >>= lower
      where
        past, nocount :: Either Refused a
        past = refused ("a count past " ++ show maxcount) at
        nocount = refused "a { that opens no count (write \\{)" at

        -- No more than four digits are read, so the value fits any Int.
        number :: Int -> Either Refused (Int, Int)
        number start = digits start 0
          where
            digits scan value
              | code < 0x30 || 0x39 < code = Right (if scan == start then -1 else value, scan)
              | 4 <= scan - start = past
              | otherwise = digits (scan + 1) (value * 10 + code - 0x30)
              where
                code = unit scan

        lower (low, scan)
          | low < 0 = nocount
          | not (is scan ',') = closed low (Just low) scan
          | is (scan + 1) '}' = closed low Nothing (scan + 1)
          | otherwise = number (scan + 1) >>= upper low

        upper low (high, scan)
          | high < 0 = nocount
          | otherwise = closed low (Just high) scan

        closed low high scan
          | not (is scan '}') = nocount
          | most < low = refused "a count out of order" at
          | maxcount < low || maxcount < most = past
          | otherwise = Right ((low, high), scan + 1)
          where
            most = fromMaybe low high

    -- `depth` is how many groups are open.
    parsealt :: Int -> Int -> Either Refused (Pat, Int)
    parsealt depth start = parseseq depth start >>= branches []
      where
        branches sofar (branch, pos)
          | is pos '|' = parseseq depth (pos + 1) >>= branches (branch : sofar)
          | null sofar = Right (branch, pos)
          | otherwise = Right (PAlt (reverse (branch : sofar)), pos)

    parseseq :: Int -> Int -> Either Refused (Pat, Int)
    parseseq depth = terms []
      where
        terms sofar pos
          | pos < size && not (is pos '|') && not (is pos ')') =
              parseterm depth pos >>= \(term, next) -> terms (term : sofar) next
          | otherwise = Right (PSeq (reverse sofar), pos)

    parseterm :: Int -> Int -> Either Refused (Pat, Int)
    parseterm depth start = parseatom depth start >>= quantified
      where
        quantified (atom, at)
          | is at '*' = repeated atom at ((0, Nothing), at + 1)
          | is at '+' = repeated atom at ((1, Nothing), at + 1)
          | is at '?' = repeated atom at ((0, Just 1), at + 1)
          | is at '{' = parsecount at >>= repeated atom at
          | otherwise = Right (atom, at)

        repeated atom at ((low, high), next)
          | isassertion atom = refused "a quantifier on an assertion" at
          | is next '?' = refused "a lazy quantifier (the greedy one matches the same texts)" next
          | is next '*' || is next '+' || is next '{' = refused "a quantifier on a quantifier" next
          | otherwise = Right (PRepeat atom low high, next)

        isassertion atom = case atom of
          PStart -> True
          PEnd -> True
          PBoundary _ -> True
          _ -> False

    parseatom :: Int -> Int -> Either Refused (Pat, Int)
    parseatom depth at
      | is at '(' && is (at + 1) '?' && not (is (at + 2) ':') =
          refused "a group that opens with (? and is not (?:" at
      | is at '(' && maxdepth <= depth = refused ("groups nested past " ++ show maxdepth) at
      | is at '(' = parsealt (depth + 1) (if is (at + 1) '?' then at + 3 else at + 1) >>= closed
      | is at '[' = parseclass at
      | is at '.' = Right (PClass lineends True, at + 1)
      | is at '^' = Right (PStart, at + 1)
      | is at '$' = Right (PEnd, at + 1)
      | is at '\\' = escaped False (at + 1) >>= escape
      | is at '*' || is at '+' || is at '?' = refused "a quantifier with nothing to repeat" at
      | is at '{' = refused "a { with nothing to repeat (write \\{)" at
      | is at '}' || is at ']' =
          refused ("a " ++ named at ++ " that closes nothing (write it with a backslash)") at
      | not (ishigh (unit at)) = Right (PChar (unit at), at + 1)
      -- Its two units, in order. A quantifier here would repeat the second alone.
      | isunitof "*+?{" (unit (at + 2)) =
          refused "a quantifier on a character past the BMP (group it)" (at + 2)
      | otherwise = Right (PSeq [PChar (unit at), PChar (unit (at + 1))], at + 2)
      where
        closed (inner, pos)
          | is pos ')' = Right (PGroup inner, pos + 1)
          | otherwise = refused "a group that does not close" at

        escape (value, pos)
          | 0 <= value = Right (PChar value, pos)
          | is pos 'b' || is pos 'B' = Right (PBoundary (is pos 'B'), pos + 1)
          | otherwise = Right (uncurry PClass (setof (unit pos)), pos + 1)

-- The tree of a source, or the sentence that says why it is outside the subset.
readpattern :: String -> Either String Pat
readpattern source = case readunits (units source) of
  Right root -> Right root
  Left (what, at) ->
    Left ("pattern outside the subset: " ++ what ++ " at " ++ show at ++ ": /" ++ source ++ "/")

-- | Nothing when the source is in the pattern subset, otherwise one
-- sentence that says why not.
checkpattern :: String -> Maybe String
checkpattern source = either Just (const Nothing) (readpattern source)

data Step
  = SChar Int
  | SClass Ranges Bool
  | SStart
  | SEnd
  | SBoundary Bool
  | SSplit Int Int
  | SJump Int
  | SMatch

-- | The tree as a flat array of steps. A count is written out turn by turn.
compile :: Pat -> Array Int Step
compile root = listArray (0, count) (reverse (SMatch : written))
  where
    (count, written) = build root 0 []

    -- The steps of a node go before `sofar`, which is in reverse, and are
    -- numbered from `at`: the answer starts with the number after them. A
    -- split or a jump names a step that is not written yet, so its target is
    -- bound lazily, and no step is read before all of them are written.
    build :: Pat -> Int -> [Step] -> (Int, [Step])
    build node at sofar = at `seq` case node of
      PChar unit -> (at + 1, SChar unit : sofar)
      PClass ranges negated -> (at + 1, SClass ranges negated : sofar)
      PStart -> (at + 1, SStart : sofar)
      PEnd -> (at + 1, SEnd : sofar)
      PBoundary negated -> (at + 1, SBoundary negated : sofar)
      PGroup inner -> build inner at sofar
      PSeq nodes -> buildall nodes at sofar
      PAlt branches ->
        let (end, out) = choose branches at sofar
            choose [] next steps = (next, steps)
            choose [final] next steps = build final next steps
            choose (branch : rest) next steps =
              let (jump, inner) = build branch (next + 1) (SSplit (next + 1) (jump + 1) : steps)
               in choose rest (jump + 1) (SJump end : inner)
         in (end, out)
      PRepeat inner low Nothing ->
        let (split, must) = buildall (replicate low inner) at sofar
            (jump, body) = build inner (split + 1) (SSplit (split + 1) (jump + 1) : must)
         in (jump + 1, SJump split : body)
      PRepeat inner low (Just most) ->
        let (end, out) = uncurry (may (most - low)) (buildall (replicate low inner) at sofar)
            may :: Int -> Int -> [Step] -> (Int, [Step])
            may left next steps
              | left <= 0 = (next, steps)
              | otherwise = uncurry (may (left - 1)) (build inner (next + 1) (SSplit (next + 1) end : steps))
         in (end, out)

    buildall :: [Pat] -> Int -> [Step] -> (Int, [Step])
    buildall nodes at sofar = foldl' (\(next, steps) node -> build node next steps) (at, sofar) nodes

-- | Is the compiled pattern found anywhere in the units of a text? They
-- are read once, left to right, holding the steps that are live.
runsteps :: Array Int Step -> [Int] -> Bool
runsteps prog subject = runST (newSTArray (bounds prog) (-1) >>= \mark -> scan mark 0 (-1) subject [])
  where
    -- One position of a text: `before` is the unit before it and `rest` the
    -- units from it on. The steps on `stack` become live there, with those
    -- they lead to that take no character: Nothing once the match step is
    -- one of them. A step is marked with the position it was last added at.
    add :: STArray s Int Int -> Int -> Int -> [Int] -> [Int] -> [Int] -> ST s (Maybe [Int])
    add mark pos before rest = follow
      where
        atend = null rest
        wordafter = case rest of
          unit : _ -> inranges wordset unit
          [] -> False
        atedge = inranges wordset before /= wordafter

        follow stack live = case stack of
          [] -> pure (Just live)
          pc : more ->
            readSTArray mark pc >>= \seen ->
              if seen == pos
                then follow more live
                else
                  writeSTArray mark pc pos >> case prog ! pc of
                    SJump target -> follow (target : more) live
                    SSplit next other -> follow (next : other : more) live
                    SStart -> follow (if pos == 0 then pc + 1 : more else more) live
                    SEnd -> follow (if atend then pc + 1 : more else more) live
                    SBoundary negated -> follow (if atedge /= negated then pc + 1 : more else more) live
                    SMatch -> pure Nothing
                    _ -> follow more (pc : live)

    -- A new thread at every position: the pattern may be found anywhere.
    scan :: STArray s Int Int -> Int -> Int -> [Int] -> [Int] -> ST s Bool
    scan mark pos before rest live =
      add mark pos before rest [0] live >>= \started -> case (started, rest) of
        (Nothing, _) -> pure True
        (Just _, []) -> pure False
        (Just now, unit : more) ->
          advance (add mark (pos + 1) unit more) unit now [] >>= \moved -> case moved of
            Nothing -> pure True
            Just next -> scan mark (pos + 1) unit more next

    -- Each live step that takes the unit makes the step after it live at the next position.
    advance :: ([Int] -> [Int] -> ST s (Maybe [Int])) -> Int -> [Int] -> [Int] -> ST s (Maybe [Int])
    advance addnext unit live next = case live of
      [] -> pure (Just next)
      pc : more
        | takes (prog ! pc) unit ->
            addnext [pc + 1] next >>= maybe (pure Nothing) (advance addnext unit more)
        | otherwise -> advance addnext unit more next

    takes :: Step -> Int -> Bool
    takes step unit = case step of
      SChar want -> unit == want
      SClass ranges negated -> inranges ranges unit /= negated
      _ -> False

-- | Is the pattern found anywhere in the text? No for a source outside the subset.
regexFind :: String -> String -> Bool
regexFind pattern text = case readpattern pattern of
  Right root -> runsteps (compile root) (units text)
  Left _ -> False

-- ---- runner ----------------------------------------------------------

-- | The function under test. Arguments arrive as JSON values; failure is
-- reported by throwing.
type Subject = [Json] -> IO Json

-- | A subject that may REPLACE its arguments, which @match.args@ can then
-- assert on. @minor/setpath@ is the case in point: eight of its nine entries
-- assert that the store was rewritten in place, and @merge/integrity@ all six.
--
-- Haskell's 'Json' is immutable, so a consumer holding a converted copy has no
-- way to write through the argument list even when its own nodes are mutable
-- (struct/haskell keeps them in 'IORef' cells). Returning the arguments
-- alongside the result is the only channel there is.
--
-- Separate from 'Subject' rather than replacing it: a signature change would
-- break every consumer for a capability most subjects do not need. omni-rust,
-- omni-cpp, omni-ocaml and omni-elixir carry the same pair, for the same
-- reason.
type SubjectArgs = [Json] -> IO ([Json], Json)

-- | Run-time options for a set of test entries.
data Flags = Flags {flagNull :: Bool, flagName :: Maybe String}

defaultFlags :: Flags
defaultFlags = Flags {flagNull = True, flagName = Nothing}

nonullFlags :: Flags
nonullFlags = Flags {flagNull = False, flagName = Nothing}

-- | The flags beyond 'Flags': @all@ runs every entry, then fails once
-- listing each failure; @wait@ maps an entry id to its @{cause}@. A record
-- of its own, so that a 'Flags' built with record syntax stays complete.
data RunFlags = RunFlags {flagAll :: Bool, flagWait :: Json}

defaultRunFlags :: RunFlags
defaultRunFlags = RunFlags {flagAll = False, flagWait = Absent}

-- | The host of the system under test. Every hook is optional.
data Provider = Provider
  { providerSubject :: Maybe (String -> Maybe Subject),
    providerClient :: Maybe (Json -> Provider),
    providerContextify :: Maybe (Json -> Json),
    providerInject :: Maybe (Json -> Json -> Json),
    -- | Build the @match.err@ base from the failure, REPLACING 'errify'.
    --
    -- Haskell reaches this point with a message and nothing else, so a
    -- library whose errors carry a code has no other way to put one in
    -- the base. The hook receives that message and returns the base,
    -- letting a spec assert @match: {err: {code: "x"}}@ instead of
    -- pattern-matching prose.
    providerErrify :: Maybe (String -> Json)
  }

emptyProvider :: Provider
emptyProvider =
  Provider
    { providerSubject = Nothing,
      providerClient = Nothing,
      providerContextify = Nothing,
      providerInject = Nothing,
      providerErrify = Nothing
    }

-- | What a runner returns for one named spec section.
data RunPack = RunPack
  { packSpec :: Json,
    packSet :: String -> Json,
    runset :: Json -> Maybe Subject -> IO (),
    runsetFlags :: Json -> Flags -> Maybe Subject -> IO (),
    -- | Everything 'runsetFlags' does, for a subject that may replace its
    -- arguments. See 'SubjectArgs'.
    runsetFlagsArgs :: Json -> Flags -> SubjectArgs -> IO (),
    -- | 'runsetFlags' with 'RunFlags' as well.
    runsetWith :: Json -> Flags -> RunFlags -> Maybe Subject -> IO (),
    -- | 'runsetFlagsArgs' with 'RunFlags' as well.
    runsetWithArgs :: Json -> Flags -> RunFlags -> SubjectArgs -> IO (),
    packSubject :: Maybe Subject,
    packClient :: Provider
  }

-- | The newest spec format version this runner understands. A spec with
-- no OMNI block is version 0: the original, lenient format, frozen
-- forever. Version 1 turns on strict entry validation (see checkentry).
specversion :: Int
specversion = 1

-- | Capability strings this runner supports beyond the version baseline.
-- A spec's OMNI.requires list is checked against this: an unknown
-- capability refuses the spec loudly at load time, instead of a lagging
-- port silently mis-running it. A spec turns each on only by requiring it.
capabilities :: [String]
capabilities = ["ctxargs", "fn", "wait"]

-- | The complete set of fields an entry may carry. Under version 1
-- anything else is an error: an unrecognised key is almost always a
-- typo'd assertion, and a typo'd assertion is a test that silently
-- stopped testing.
entryfields :: [String]
entryfields = ["in", "args", "ctx", "out", "err", "match", "client", "id", "doc"]

-- Entry fields a capability adds, permitted only in a spec that requires it.
capfields :: [(String, String)]
capfields = [("fn", "fn"), ("wait", "wait")]

-- | Read the spec's format version from its optional top-level OMNI
-- block, and refuse a spec this runner cannot faithfully run: a version
-- newer than specversion, or a required capability not in capabilities.
resolveversion :: Json -> IO Int
resolveversion alltests
  -- A present-but-null (or otherwise non-map) OMNI block is malformed;
  -- only a genuinely absent key is legacy version 0 - presence, not
  -- definedness, is the test.
  | not (jhas alltests "OMNI") = pure 0
  | otherwise = do
      let meta = jget alltests "OMNI"

      version <- case (asmap meta, asnum (jget meta "version")) of
        (Just _, Just num)
          | num == fromIntegral (truncate num :: Integer) -> pure (round num :: Int)
        _ -> throwIO (OmniError "omni: malformed OMNI version block")

      if version < 0 || specversion < version
        then throwIO (OmniError ("omni: unsupported spec version: " ++ show version))
        else pure ()

      -- `requires` present but null (or otherwise not a list) is
      -- malformed; a genuinely absent key skips the check.
      if jhas meta "requires"
        then case aslist (jget meta "requires") of
          Nothing -> throwIO (OmniError "omni: malformed OMNI requires list")
          Just caps -> mapM_ checkcap caps
        else pure ()

      pure version
  where
    checkcap cap = case asstr cap of
      Just text | text `elem` capabilities -> pure ()
      _ -> throwIO (OmniError ("omni: spec requires unsupported capability: " ++ stringify cap))

-- The capabilities a spec requires, which resolveversion has already
-- checked against capabilities.
resolverequires :: Json -> [String]
resolverequires alltests =
  [cap | Str cap <- fromMaybe [] (aslist (jget (jget alltests "OMNI") "requires"))]

-- | Strict entry validation, applied when the spec declares version 1 or
-- later. The lenient format converts each of these mistakes into a
-- silent pass or a dead field; here they fail with the entry named.
checkentry :: String -> Int -> Json -> [String] -> IO ()
checkentry label index entry requires
  | not (ismap entry) = throwIO (failure label index entry "entry is not a map" Nothing Nothing)
  | otherwise = do
      mapM_ checkfield (map fst (fromMaybe [] (asmap entry)))

      if "ctxargs" `elem` requires
        then refuse (has "in" && (has "args" || has "ctx")) "entry has in beside args or ctx"
        else
          refuse
            (1 < length (filter has ["in", "args", "ctx"]))
            "entry has more than one of in, args, ctx"

      refuse (has "fn" && maybe True null (asstr (jget entry "fn"))) "entry fn is not a name"

      refuse (has "wait" && not (iswait (jget entry "wait"))) "entry wait has no cause"

      if not (isnone (jget entry "err")) && jhas entry "out"
        then throwIO (failure label index entry "entry has both err and out" Nothing Nothing)
        else pure ()

      -- Presence, not definedness: an authored `id: null` must fail here,
      -- before null-normalisation can rewrite it into a sentinel string.
      let entryid = jget entry "id"
      if not (isabsent entryid) && not (isJust (asstr entryid))
        then throwIO (failure label index entry "entry id is not a string" Nothing Nothing)
        else pure ()
  where
    has key = not (isabsent (jget entry key))

    refuse broken reason =
      if broken
        then throwIO (failure label index entry reason Nothing Nothing)
        else pure ()

    checkfield key =
      refuse
        (key `notElem` entryfields && not (maybe False (`elem` requires) (lookup key capfields)))
        ("unknown entry field: " ++ key)

-- | Validate a version-1 group up front, against the AUTHORED entries -
-- null-normalisation would otherwise rewrite an authored null (e.g.
-- id: null) into a sentinel string and hide it from validation. A
-- malformed spec is a spec error, not a test result, so it fails before
-- any subject runs.
checkset :: String -> Json -> [Json] -> [String] -> IO ()
checkset label testspec normalset requires = do
  let origset = case (asmap testspec, aslist (jget testspec "set")) of
        (Just _, Just list) -> list
        _ -> normalset

      isemptymarked = case jget testspec "empty" of
        Bool True -> True
        _ -> False

  if null origset && not isemptymarked
    then throwIO (OmniError ("omni: empty test set: " ++ label))
    else pure ()

  mapM_ (\(index, entry) -> checkentry label index entry requires) (zip [0 :: Int ..] origset)

-- | Find @primary.\<name\>@, then @\<name\>@, then the whole spec.
resolvespec :: String -> Json -> Json
resolvespec name alltests
  | null name = alltests
  | not (isabsent primary) = primary
  | not (isabsent section) = section
  | otherwise = alltests
  where
    primary = jget (jget alltests "primary") name
    section = jget alltests name

-- | Nulls (and absent values) become NULLMARK. Always a fresh copy.
fixjson :: Json -> Bool -> Json
fixjson value donull
  -- Canonical returns the value UNCHANGED when donull is false
  -- (typescript/src/Runner.ts): absent stays absent and null stays null.
  -- Answering Null for both collapsed two states the corpus distinguishes,
  -- so a subject that correctly returned nothing was compared against null
  -- and marked wrong. Same defect the other ports carried (#17, #23, #25,
  -- #26, #27); this one was missed because no consumer had exercised it.
  | isnone value = if donull then Str nullmark else value
  | otherwise = case value of
      JList entries -> JList (map (`fixjson` donull) entries)
      JMap entries -> JMap (map (\(key, entry) -> (key, fixjson entry donull)) entries)
      other -> other

-- | The JSON form of an error: always at least {name,message}.
errify :: String -> Json
errify message = JMap [("name", Str "Error"), ("message", Str message)]

-- | The message an @err@ expectation matches.
errmessage :: SomeException -> String
errmessage = displayException

-- The source of a want that has the form of a pattern: a slash at each
-- end, a character or more between them, and no line end among those.
sourceof :: String -> Maybe String
sourceof ('/' : rest@(_ : _ : _))
  | '/' == last rest && not (any (`elem` "\n\r\x2028\x2029") source) = Just source
  where
    source = init rest
sourceof _ = Nothing

-- A to Z in lower case, and every other letter as it stands.
fold :: String -> String
fold = map (\ch -> if 'A' <= ch && ch <= 'Z' then toEnum (fromEnum ch + 32) else ch)

-- Whether the want is found in the value, or the gate's sentence for a
-- pattern outside the subset.
matchleaf :: Json -> Json -> Either String Bool
matchleaf check base
  | deepequal check base = Right True
  | isnone want = Right (isnone base || asstr base == Just nullmark)
  | otherwise = case asstr want of
      -- An empty want is not a wildcard: the empty string is a substring of
      -- everything, so `match:{out:""}` (or `err:""`) would accept any value.
      Just "" -> Right (asstr base == Just "")
      Just text -> case sourceof text of
        Just source -> fmap (\root -> runsteps (compile root) (units basestr)) (readpattern source)
        Nothing -> Right (fold text `isInfixOf` fold basestr)
      Nothing -> Right (deepequal want base)
  where
    basestr = stringify base
    want = case asstr check of
      Just text | text == undefmark || text == nullmark -> Null
      _ -> check

-- | Match one leaf: for a string, a \/pattern\/, or a substring that ignores
-- the case of A to Z. A pattern outside the subset is found in nothing:
-- 'checkpattern' says why.
matchval :: Json -> Json -> Bool
matchval check base = either (const False) id (matchleaf check base)

-- | Convert NULLMARK sentinels back into real nulls.
nullmodifier :: Json -> Json
nullmodifier value = case asstr value of
  Just text | text == nullmark -> Null
  Just text -> Str (replace nullmark "null" text)
  Nothing -> value
  where
    replace _ _ [] = []
    replace from to text@(ch : rest)
      | from `isPrefixOf` text = to ++ replace from to (drop (length from) text)
      | otherwise = ch : replace from to rest

-- The spec-defined part of an entry (drop runner bookkeeping).
entrysummary :: Json -> Json
entrysummary (JMap entries) =
  JMap (filter (\(key, _) -> key /= "res" && key /= "thrown" && key /= "ctx") entries)
entrysummary other = other

-- The label of one entry, for failure messages.
entryref :: String -> Int -> Json -> String
entryref label index entry = label ++ "[" ++ show index ++ "]" ++ idpart
  where
    entryid = jget entry "id"
    idpart = if isabsent entryid then "" else " (" ++ stringify entryid ++ ")"

failure :: String -> Int -> Json -> String -> Maybe String -> Maybe String -> OmniError
failure label index entry reason expected actual =
  OmniError
    ( "omni: "
        ++ entryref label index entry
        ++ ": "
        ++ reason
        ++ maybe "" ("\n  expected: " ++) expected
        ++ maybe "" ("\n  actual:   " ++) actual
        ++ "\n  entry:    "
        ++ stringify (entrysummary entry)
    )

-- The runner's own use of a want: a pattern the gate refuses fails the entry.
wantfound :: String -> Int -> Json -> Json -> Json -> IO Bool
wantfound label index entry check base = case matchleaf check base of
  Left sentence -> throwIO (failure label index entry sentence Nothing Nothing)
  Right verdict -> pure verdict

-- Check that every leaf of `check` is present, and matches, in `base`.
matchcheck :: String -> Int -> Json -> Json -> Json -> [String] -> IO ()
matchcheck label index entry check base path = case check of
  JList entries ->
    mapM_
      (\(at, subcheck) -> matchcheck label index entry subcheck base (path ++ [show at]))
      (zip [0 :: Int ..] entries)
  JMap entries ->
    mapM_
      (\(key, subcheck) -> matchcheck label index entry subcheck base (path ++ [key]))
      entries
  leaf -> checkleaf leaf
  where
    place = if null path then "<root>" else pathify path
    baseval = getpath base path

    bad reason expected actual =
      throwIO (failure label index entry (reason ++ place) (Just expected) (Just actual))

    -- The sentinels are tested BEFORE the identity check below.
    -- Otherwise a subject returning the literal string "__UNDEF__"
    -- satisfies an assertion that the key is absent - two mutually
    -- exclusive states passing one check. A sentinel that accepts its own
    -- literal is not a sentinel. (NULLMARK still accepts NULLMARK: under
    -- the default null flag a real null has already been normalised to
    -- it, so the two are genuinely indistinguishable here - that one
    -- needs a raw-value escape, not an ordering change.)
    checkleaf leaf
      -- Explicitly absent: satisfied only by a genuinely missing key,
      -- never by a present null (the distinction the sentinels keep).
      | asstr leaf == Just undefmark =
          if isabsent baseval
            then pure ()
            else bad "expected absent at " "absent" (stringify baseval)
      -- Explicitly null: satisfied only by a present null.
      | asstr leaf == Just nullmark =
          if isnull baseval || asstr baseval == Just nullmark
            then pure ()
            else bad "expected null at " "null" (stringify baseval)
      -- Explicitly present: any present value, including null.
      | asstr leaf == Just existsmark =
          if not (isabsent baseval)
            then pure ()
            else bad "expected present at " "present" "absent"
      -- Identical values match. This sits below the sentinel branches on
      -- purpose - see the note above.
      | deepequal leaf baseval = pure ()
      -- A concrete expectation never matches a missing key - a match
      -- leaf against an absent value must fail, not substring-match
      -- "undefined".
      | isabsent baseval = bad "match failed at " (stringify leaf) "absent"
      | otherwise = do
          matched <- wantfound label index entry leaf baseval
          if matched then pure () else bad "match failed at " (stringify leaf) (stringify baseval)

checkresult :: String -> Int -> Json -> [Json] -> Json -> IO ()
checkresult label index entry args res = do
  let entryerr = jget entry "err"

  if not (isnone entryerr)
    then
      throwIO
        ( failure
            label
            index
            entry
            "expected error did not occur"
            (Just (stringify entryerr))
            (Just (stringify res))
        )
    else pure ()

  let check = jget entry "match"
      matched = not (isnone check)

  if matched
    then
      matchcheck
        label
        index
        entry
        check
        ( JMap
            [ ("in", jget entry "in"),
              ("args", JList args),
              ("out", jget entry "res"),
              ("ctx", jget entry "ctx")
            ]
        )
        []
    else pure ()

  let out = jget entry "out"

  if deepequal res out
    then pure ()
    else
      -- NOTE: a match with no explicit out is a complete check on its own.
      if matched && (isnone out || asstr out == Just nullmark)
        then pure ()
        else
          throwIO
            (failure label index entry "result mismatch" (Just (stringify out)) (Just (stringify res)))

-- | The error base a @match.err@ sees: the provider's own, when it has one.
errbase :: String -> Provider -> Json
errbase message provider = case providerErrify provider of
  Just hook -> hook message
  Nothing -> errify message

handleerror :: String -> Int -> Json -> String -> Provider -> IO ()
handleerror label index entry message provider = do
  let entryerr = jget entry "err"

  if isnone entryerr
    then throwIO (failure label index entry "unexpected error" Nothing (Just message))
    else do
      let istrue = case entryerr of
            Bool True -> True
            _ -> False

      matched <- if istrue then pure True else wantfound label index entry entryerr (Str message)

      if matched
        then do
          let check = jget entry "match"
          if not (isnone check)
            then
              matchcheck
                label
                index
                entry
                check
                ( JMap
                    [ ("in", jget entry "in"),
                      ("out", jget entry "res"),
                      ("ctx", jget entry "ctx"),
                      ("err", errbase message provider)
                    ]
                )
                []
            else pure ()
        else
          throwIO
            ( failure
                label
                index
                entry
                "error mismatch"
                (Just (stringify entryerr))
                (Just message)
            )

iswait :: Json -> Bool
iswait wait = ismap wait && maybe False (not . null) (asstr (jget wait "cause"))

-- The runner-side waits: entry id to its declaration. Each must name an
-- entry of the set, so a declaration cannot outlive the entry it held.
resolvewaits :: String -> Json -> [Json] -> IO [(String, Json)]
resolvewaits label waits origset
  | isnone waits = pure []
  | otherwise = case asmap waits of
      Nothing -> throwIO (OmniError ("omni: " ++ label ++ ": wait flag is not a map"))
      Just declared -> mapM_ checkwait declared >> pure declared
  where
    ids = [entryid | entry <- origset, Just entryid <- [asstr (jget entry "id")]]

    checkwait (entryid, wait)
      | entryid `notElem` ids =
          throwIO (OmniError ("omni: " ++ label ++ ": wait names no entry: " ++ entryid))
      | not (iswait wait) =
          throwIO (OmniError ("omni: " ++ label ++ ": wait for " ++ entryid ++ " has no cause"))
      | otherwise = pure ()

resolvesubject :: String -> Provider -> Maybe Subject
resolvesubject name provider = providerSubject provider >>= \resolve -> resolve name

-- The subject one entry runs, if any: `client` picks the provider, and
-- `fn` a subject of that provider. An args-subject stays unless `fn`
-- replaces it.
resolvetestpack ::
  String ->
  Json ->
  Either SubjectArgs (Maybe Subject) ->
  Provider ->
  [(String, Provider)] ->
  Bool ->
  IO (Either SubjectArgs (Maybe Subject))
resolvetestpack name entry subject provider clients fnon = do
  (client, picked) <- case asstr (jget entry "client") of
    Nothing -> pure (provider, subject)
    Just clientname -> case lookup clientname clients of
      Nothing -> throwIO (OmniError ("omni: unknown client: " ++ clientname))
      Just client -> case (resolvesubject name client, subject) of
        (Just found, Right _) -> pure (client, Right (Just found))
        _ -> pure (client, subject)

  case asstr (jget entry "fn") of
    Just fnname | fnon -> case resolvesubject fnname client of
      Nothing -> throwIO (OmniError ("omni: unknown fn: " ++ fnname))
      Just found -> pure (Right (Just found))
    _ -> pure picked

-- | Build the argument list: `ctx`, `args`, or `in`. Under `ctxargs` an
-- entry with both passes the context first, then each argument.
resolveargs :: Json -> Provider -> Bool -> ([Json], Json)
resolveargs entry provider ctxargs =
  if (hasctx || hasargs) && not (null args0) && ismap (head args0)
    then
      let contextified = case providerContextify provider of
            Just contextify -> contextify (head args0)
            Nothing -> head args0
          -- The resolved client is a live Provider, and Json has no variant
          -- to hold one, so canonical's `first.client = testpack.client`
          -- becomes presence, not identity: enough for a subject to prove
          -- the runner attached a client.
          first = jset contextified "client" (Bool True)
       in (first : tail args0, jset entry "ctx" first)
    else (args0, entry)
  where
    hasctx = jhas entry "ctx"
    hasargs = jhas entry "args"
    arglist = fromMaybe [jget entry "args"] (aslist (jget entry "args"))

    args0
      | ctxargs && hasctx && hasargs = jget entry "ctx" : arglist
      | hasctx = [jget entry "ctx"]
      | hasargs = arglist
      | otherwise = [clone (jget entry "in")]

-- Evaluate a value in full, so that a hook which built it raises here.
settle :: Json -> ()
settle value = case value of
  Bool flag -> flag `seq` ()
  Num num -> num `seq` ()
  Str text -> foldr seq () text
  JList entries -> foldr (seq . settle) () entries
  JMap entries -> foldr (\(key, entry) rest -> foldr seq () key `seq` settle entry `seq` rest) () entries
  _ -> ()

runentry :: Flags -> String -> Int -> Json -> Either SubjectArgs Subject -> Provider -> Bool -> IO ()
runentry flags label index entry subject provider ctxargs = do
  resolved <- try (do
    let (args, argentry) = resolveargs entry provider ctxargs
    _ <- evaluate (foldr (seq . settle) () args)
    pure (args, argentry))

  case resolved of
    Left err -> raised entry err
    Right (args, argentry) -> do
      -- An args-subject returns its arguments alongside the result, so
      -- `match.args` sees what the subject actually did with them.
      outcome <- try (either ($ args) (\call -> (,) args <$> call args) subject)

      case outcome of
        Right (callargs, rawres) -> do
          let res = fixjson rawres (flagNull flags)
          checkresult label index (jset argentry "res" res) callargs res
        Left err -> raised argentry err
  where
    raised at err = case fromOmni err of
      Just omnierr -> throwIO omnierr
      Nothing -> handleerror label index at (errmessage err) provider

-- | Make a runner for a spec value and a provider.
makeRunnerSpec :: Json -> Provider -> String -> IO RunPack
makeRunnerSpec alltests provider name = do
  -- Resolved once, immediately after the spec is available - fail fast on
  -- an unsupported version rather than mid-run.
  specver <- resolveversion alltests

  let requires = resolverequires alltests
      ctxargs = "ctxargs" `elem` requires
      fnon = "fn" `elem` requires
      waiton = "wait" `elem` requires

      spec = resolvespec name alltests

      clients = case (asmap (jget (jget spec "DEF") "client"), providerClient provider) of
        (Just entries, Just clientmaker) ->
          map
            ( \(clientname, cdef) ->
                let copts = jget (jget cdef "test") "options"
                 in (clientname, clientmaker (if isabsent copts then JMap [] else copts))
            )
            entries
        _ -> []

      defsubject = case providerSubject provider of
        Just resolve | not (null name) -> resolve name
        _ -> Nothing

      drive testspec flags runflags testsubject argsubject = do
        let label = fromMaybe (if null name then "set" else name) (flagName flags)

        subject <- case (argsubject, testsubject, defsubject) of
          (Just call, _, _) -> pure (Left call)
          (Nothing, Just found, _) -> pure (Right (Just found))
          (Nothing, Nothing, Just found) -> pure (Right (Just found))
          _ | fnon -> pure (Right Nothing)
          _ -> throwIO (OmniError ("omni: no test subject for: " ++ label))

        let testspecmap = fixjson testspec (flagNull flags)

        testset <- case aslist (jget testspecmap "set") of
          Just entries -> pure entries
          Nothing -> throwIO (OmniError ("omni: test spec has no set: " ++ label))

        if 1 <= specver
          then checkset label testspec testset requires
          else pure ()

        waits <- resolvewaits label (flagWait runflags) (fromMaybe testset (aslist (jget testspec "set")))

        let loop [] failures = pure (reverse failures)
            loop (item : rest) failures = do
              outcome <- try (runone label subject waits flags item)
              case outcome of
                Right () -> loop rest failures
                Left (OmniError message)
                  | flagAll runflags -> loop rest (message : failures)
                  | otherwise -> throwIO (OmniError message)

        failures <- loop (zip [0 ..] testset) []

        if null failures
          then pure ()
          else
            throwIO
              ( OmniError
                  ( "omni: "
                      ++ label
                      ++ ": "
                      ++ show (length failures)
                      ++ " of "
                      ++ show (length testset)
                      ++ " entries failed\n"
                      ++ joinwith "\n" failures
                  )
              )

      runone label subject waits flags (index, rawentry) = do
        if not (ismap rawentry)
          then throwIO (OmniError ("omni: " ++ label ++ "[" ++ show index ++ "]: entry is not a map"))
          else pure ()

        -- An entry with no `out` expects a null (or absent) result.
        let resolved =
              if flagNull flags && isnone (jget rawentry "out")
                then jset rawentry "out" (Str nullmark)
                else rawentry

        prepared <- try (resolvetestpack name resolved subject provider clients fnon)

        -- A hook's raw error before the subject starts is still the entry's.
        run <- case prepared of
          Left err -> case fromOmni err of
            Just omnierr -> throwIO omnierr
            Nothing -> pure (handleerror label index resolved (errmessage err) provider)
          Right (Left call) -> pure (runentry flags label index resolved (Left call) provider ctxargs)
          Right (Right (Just found)) -> pure (runentry flags label index resolved (Right found) provider ctxargs)
          Right (Right Nothing) -> throwIO (OmniError ("omni: no test subject for: " ++ label))

        let wait = case jget resolved "wait" of
              declared | waiton && not (isabsent declared) -> Just declared
              _ -> asstr (jget resolved "id") >>= (`lookup` waits)

        case wait of
          Nothing -> run
          Just declared -> do
            outcome <- try run
            case outcome of
              Left (OmniError _) -> pure ()
              Right () ->
                throwIO
                  (failure label index resolved ("stale wait: " ++ stringify (jget declared "cause")) Nothing Nothing)

  pure
    RunPack
      { packSpec = spec,
        packSet = jget spec,
        runset = \testspec testsubject -> drive testspec defaultFlags defaultRunFlags testsubject Nothing,
        runsetFlags = \testspec flags testsubject -> drive testspec flags defaultRunFlags testsubject Nothing,
        runsetFlagsArgs = \testspec flags argsubject ->
          drive testspec flags defaultRunFlags Nothing (Just argsubject),
        runsetWith = \testspec flags runflags testsubject -> drive testspec flags runflags testsubject Nothing,
        runsetWithArgs = \testspec flags runflags argsubject ->
          drive testspec flags runflags Nothing (Just argsubject),
        packSubject = defsubject,
        packClient = provider
      }

-- An OmniError raised inside a subject is a runner failure, not a
-- candidate for an `err` expectation.
fromOmni :: SomeException -> Maybe OmniError
fromOmni = fromException

-- | Make a runner for a spec file path and a provider.
makeRunner :: String -> Provider -> String -> IO RunPack
makeRunner path provider name = do
  alltests <- loadspec path
  makeRunnerSpec alltests provider name
