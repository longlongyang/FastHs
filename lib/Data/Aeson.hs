module Data.Aeson
  ( Value(..)
  , Object
  , Array
  , Pair
  , Result(..)
  , Parser
  , ToJSON(..)
  , FromJSON(..)
  , parseEither
  , parseMaybe
  , decode
  , eitherDecode
  , decodeValue
  , encode
  , encodePretty
  , object
  , (.=)
  , (.:)
  , (.:?)
  , (.!=)
  , withObject
  , withArray
  , withText
  , withNumber
  , withBool
  ) where

import FastPrelude
import qualified Data.Char as C
import qualified Data.List as L
import qualified Data.Map as M

-- Full RFC 8259 JSON representation, parser, serializer, and aeson-style typeclasses.

type Object = M.Map String Value
type Array  = [Value]
type Pair   = (String, Value)

data Value
  = Object Object
  | Array Array
  | String String
  | Number Double
  | Bool Bool
  | Null
  deriving (Eq)

instance Show Value where
  show = encode

data Result a
  = Error String
  | Success a
  deriving (Eq, Show)

instance Functor Result where
  fmap _ (Error e)   = Error e
  fmap f (Success a) = Success (f a)

instance Applicative Result where
  pure = Success
  Error e   <*> _         = Error e
  _         <*> Error e   = Error e
  Success f <*> Success x = Success (f x)

instance Monad Result where
  Error e   >>= _ = Error e
  Success a >>= k = k a

instance MonadFail Result where
  fail = Error

type Parser a = Result a

parseEither :: (a -> Parser b) -> a -> Either String b
parseEither f x =
  case f x of
    Error e   -> Left e
    Success b -> Right b

parseMaybe :: (a -> Parser b) -> a -> Maybe b
parseMaybe f x =
  case f x of
    Error _   -> Nothing
    Success b -> Just b

infixr 8 .=
infixl 6 .:
infixl 6 .:?
infixl 5 .!=

(.=) :: ToJSON v => String -> v -> Pair
k .= v = (k, toJSON v)

object :: [Pair] -> Value
object ps = Object (M.fromList ps)

(.:) :: FromJSON a => Object -> String -> Parser a
obj .: key =
  case M.lookup key obj of
    Nothing -> Error ("JSON key not found: " ++ show key)
    Just v  -> parseJSON v

(.:?) :: FromJSON a => Object -> String -> Parser (Maybe a)
obj .:? key =
  case M.lookup key obj of
    Nothing   -> Success Nothing
    Just Null -> Success Nothing
    Just v    -> fmap Just (parseJSON v)

(.!=) :: Parser (Maybe a) -> a -> Parser a
pm .!= def = do
  m <- pm
  case m of
    Nothing -> Success def
    Just x  -> Success x

withObject :: String -> (Object -> Parser a) -> Value -> Parser a
withObject _ f (Object o) = f o
withObject nm _ v = Error ("expected Object for " ++ nm ++ ", got " ++ valKind v)

withArray :: String -> (Array -> Parser a) -> Value -> Parser a
withArray _ f (Array a) = f a
withArray nm _ v = Error ("expected Array for " ++ nm ++ ", got " ++ valKind v)

withText :: String -> (String -> Parser a) -> Value -> Parser a
withText _ f (String s) = f s
withText nm _ v = Error ("expected String for " ++ nm ++ ", got " ++ valKind v)

withNumber :: String -> (Double -> Parser a) -> Value -> Parser a
withNumber _ f (Number d) = f d
withNumber nm _ v = Error ("expected Number for " ++ nm ++ ", got " ++ valKind v)

withBool :: String -> (Bool -> Parser a) -> Value -> Parser a
withBool _ f (Bool b) = f b
withBool nm _ v = Error ("expected Bool for " ++ nm ++ ", got " ++ valKind v)

valKind :: Value -> String
valKind (Object _) = "Object"
valKind (Array _)  = "Array"
valKind (String _) = "String"
valKind (Number _) = "Number"
valKind (Bool _)   = "Bool"
valKind Null       = "Null"

-- =========================================================================
-- ToJSON & FromJSON Typeclasses
-- =========================================================================

class ToJSON a where
  toJSON     :: a -> Value
  toJSONList :: [a] -> Value
  toJSONList xs = Array (map toJSON xs)

class FromJSON a where
  parseJSON     :: Value -> Parser a
  parseJSONList :: Value -> Parser [a]
  parseJSONList = withArray "List" (mapM parseJSON)

instance ToJSON Value where
  toJSON = id

instance FromJSON Value where
  parseJSON = Success

instance ToJSON Bool where
  toJSON = Bool

instance FromJSON Bool where
  parseJSON = withBool "Bool" Success

instance ToJSON Int where
  toJSON n = Number (fromIntegral n)

instance FromJSON Int where
  parseJSON = withNumber "Int" (\d -> Success (truncate d))

instance ToJSON Integer where
  toJSON n = Number (fromIntegral n)

instance FromJSON Integer where
  parseJSON = withNumber "Integer" (\d -> Success (fromInt (truncate d)))

instance ToJSON Double where
  toJSON = Number

instance FromJSON Double where
  parseJSON = withNumber "Double" Success

instance ToJSON Float where
  toJSON f = Number (realToFrac f)

instance FromJSON Float where
  parseJSON = withNumber "Float" (\d -> Success (realToFrac d))

instance ToJSON Char where
  toJSON c = String [c]
  toJSONList s = String s

instance FromJSON Char where
  parseJSON = withText "Char" (\s ->
    case s of
      [c] -> Success c
      _   -> Error "expected single-character String for Char")
  parseJSONList = withText "String" Success

instance ToJSON a => ToJSON (Maybe a) where
  toJSON Nothing  = Null
  toJSON (Just x) = toJSON x

instance FromJSON a => FromJSON (Maybe a) where
  parseJSON Null = Success Nothing
  parseJSON v    = fmap Just (parseJSON v)

instance ToJSON a => ToJSON [a] where
  toJSON = toJSONList

instance FromJSON a => FromJSON [a] where
  parseJSON = parseJSONList

instance ToJSON Str where
  toJSON s = String (strToChars s)

instance FromJSON Str where
  parseJSON = withText "Str" (\s -> Success (strFromChars s))

instance (ToJSON a, ToJSON b) => ToJSON (a, b) where
  toJSON (a, b) = Array [toJSON a, toJSON b]

instance (FromJSON a, FromJSON b) => FromJSON (a, b) where
  parseJSON = withArray "Pair" (\xs ->
    case xs of
      [va, vb] -> do { a <- parseJSON va; b <- parseJSON vb; return (a, b) }
      _        -> Error "expected 2-element Array for tuple")

instance (ToJSON a, ToJSON b, ToJSON c) => ToJSON (a, b, c) where
  toJSON (a, b, c) = Array [toJSON a, toJSON b, toJSON c]

instance (FromJSON a, FromJSON b, FromJSON c) => FromJSON (a, b, c) where
  parseJSON = withArray "Triple" (\xs ->
    case xs of
      [va, vb, vc] -> do { a <- parseJSON va; b <- parseJSON vb; c <- parseJSON vc; return (a, b, c) }
      _            -> Error "expected 3-element Array for 3-tuple")

instance ToJSON a => ToJSON (M.Map String a) where
  toJSON m = Object (M.map toJSON m)

instance FromJSON a => FromJSON (M.Map String a) where
  parseJSON = withObject "Map" (\o -> do
    pairs <- mapM (\(k, v) -> fmap (\x -> (k, x)) (parseJSON v)) (M.toList o)
    return (M.fromList pairs))

-- =========================================================================
-- RFC 8259 JSON Serializer (Compact & Pretty)
-- =========================================================================

hex4 :: Int -> String
hex4 n =
  let d k = let v = andI (shrI n k) 15 in if v < 10 then chr (ord '0' + v) else chr (ord 'a' + (v - 10))
  in [d 12, d 8, d 4, d 0]

escapeJsonStr :: String -> String
escapeJsonStr s = '"' : go s
  where
    go [] = "\""
    go ('"'  : cs) = '\\' : '"'  : go cs
    go ('\\' : cs) = '\\' : '\\' : go cs
    go ('\b' : cs) = '\\' : 'b'  : go cs
    go ('\f' : cs) = '\\' : 'f'  : go cs
    go ('\n' : cs) = '\\' : 'n'  : go cs
    go ('\r' : cs) = '\\' : 'r'  : go cs
    go ('\t' : cs) = '\\' : 't'  : go cs
    go (c : cs) =
      let k = ord c
      in if k < 32 then "\\u" ++ hex4 k ++ go cs
         else c : go cs

formatJsonNumber :: Double -> String
formatJsonNumber d
  | isNaN d || isInfinite d = "null"
  | d >= (-9007199254740992.0) && d <= 9007199254740992.0 && fromIntegral (truncate d :: Int) == d =
      show (truncate d :: Int)
  | otherwise = show d

encode :: ToJSON a => a -> String
encode = encodeVal . toJSON

encodeVal :: Value -> String
encodeVal Null       = "null"
encodeVal (Bool True)  = "true"
encodeVal (Bool False) = "false"
encodeVal (Number d) = formatJsonNumber d
encodeVal (String s) = escapeJsonStr s
encodeVal (Array xs) = "[" ++ L.intercalate "," (map encodeVal xs) ++ "]"
encodeVal (Object m) =
  let encPair (k, v) = escapeJsonStr k ++ ":" ++ encodeVal v
  in "{" ++ L.intercalate "," (map encPair (M.toList m)) ++ "}"

encodePretty :: ToJSON a => a -> String
encodePretty = go 0 . toJSON
  where
    sp n = replicate n ' '
    go _ Null         = "null"
    go _ (Bool True)  = "true"
    go _ (Bool False) = "false"
    go _ (Number d)   = formatJsonNumber d
    go _ (String s)   = escapeJsonStr s
    go _ (Array [])   = "[]"
    go ind (Array xs) =
      let inner = ind + 2
          items = map (\v -> sp inner ++ go inner v) xs
      in "[\n" ++ L.intercalate ",\n" items ++ "\n" ++ sp ind ++ "]"
    go ind (Object m) =
      case M.toList m of
        [] -> "{}"
        ps ->
          let inner = ind + 2
              items = map (\(k, v) -> sp inner ++ escapeJsonStr k ++ ": " ++ go inner v) ps
          in "{\n" ++ L.intercalate ",\n" items ++ "\n" ++ sp ind ++ "}"

-- =========================================================================
-- RFC 8259 JSON Parser (Fast Indexed Str Scanner)
-- =========================================================================

isJsonSpace :: Char -> Bool
isJsonSpace c = c == ' ' || c == '\t' || c == '\n' || c == '\r'

hexVal :: Char -> Maybe Int
hexVal c
  | c >= '0' && c <= '9' = Just (ord c - ord '0')
  | c >= 'a' && c <= 'f' = Just (ord c - ord 'a' + 10)
  | c >= 'A' && c <= 'F' = Just (ord c - ord 'A' + 10)
  | otherwise            = Nothing

decodeValue :: String -> Either String Value
decodeValue input =
  let bs = strFromChars input
      n  = strLen bs
      skipWs i = if i < n && isJsonSpace (strAt bs i) then skipWs (i + 1) else i

      parseHex4 i =
        if i + 4 > n then Left "truncated \\uXXXX escape"
        else case (hexVal (strAt bs i), hexVal (strAt bs (i + 1)),
                   hexVal (strAt bs (i + 2)), hexVal (strAt bs (i + 3))) of
               (Just a, Just b, Just c, Just d) ->
                 Right (orI (shlI a 12) (orI (shlI b 8) (orI (shlI c 4) d)))
               _ -> Left "invalid hex digit in \\uXXXX escape"

      parseStr i0 =
        let go i acc =
              if i >= n then Left "unterminated JSON string"
              else
                let c = strAt bs i
                in if c == '"' then Right (reverse acc, i + 1)
                   else if ord c < 32 then Left "unescaped control character in JSON string"
                   else if c == '\\' then
                     if i + 1 >= n then Left "truncated escape in JSON string"
                     else
                       let e = strAt bs (i + 1)
                       in case e of
                            '"'  -> go (i + 2) ('"'  : acc)
                            '\\' -> go (i + 2) ('\\' : acc)
                            '/'  -> go (i + 2) ('/'  : acc)
                            'b'  -> go (i + 2) ('\b' : acc)
                            'f'  -> go (i + 2) ('\f' : acc)
                            'n'  -> go (i + 2) ('\n' : acc)
                            'r'  -> go (i + 2) ('\r' : acc)
                            't'  -> go (i + 2) ('\t' : acc)
                            'u'  -> do
                              u1 <- parseHex4 (i + 2)
                              if u1 >= 55296 && u1 <= 56319 && i + 12 <= n &&
                                 strAt bs (i + 6) == '\\' && strAt bs (i + 7) == 'u' then do
                                u2 <- parseHex4 (i + 8)
                                if u2 >= 56320 && u2 <= 57343 then
                                  let cp = 65536 + shlI (u1 - 55296) 10 + (u2 - 56320)
                                  in go (i + 12) (chr cp : acc)
                                else Left "invalid UTF-16 low surrogate in JSON string"
                              else go (i + 6) (chr u1 : acc)
                            _ -> Left ("invalid escape character: \\" ++ [e])
                   else go (i + 1) (c : acc)
        in go (i0 + 1) []

      parseNum i0 =
        let scanDigits j = if j < n && C.isDigit (strAt bs j) then scanDigits (j + 1) else j
            i1 = if i0 < n && strAt bs i0 == '-' then i0 + 1 else i0
        in if i1 >= n || not (C.isDigit (strAt bs i1)) then Left "invalid JSON number"
           else
             let i2 = if strAt bs i1 == '0' then i1 + 1 else scanDigits i1
             in if strAt bs i1 == '0' && i2 < n && C.isDigit (strAt bs i2) then
                  Left "leading zero not allowed in JSON number"
                else
                  let parseFrac j =
                        if j < n && strAt bs j == '.' then
                          let j1 = scanDigits (j + 1)
                          in if j1 == j + 1 then Left "expected digit after '.' in JSON number"
                             else Right j1
                        else Right j
                      parseExp j =
                        if j < n && (strAt bs j == 'e' || strAt bs j == 'E') then
                          let j1 = if j + 1 < n && (strAt bs (j + 1) == '+' || strAt bs (j + 1) == '-')
                                   then j + 2 else j + 1
                              j2 = scanDigits j1
                          in if j2 == j1 then Left "expected digit in exponent"
                             else Right j2
                        else Right j
                  in do
                    i3 <- parseFrac i2
                    i4 <- parseExp i3
                    let slice = strSlice bs i0 (i4 - i0)
                    Right (Number (fromDecimal slice), i4)

      parseArr i0 =
        let i1 = skipWs (i0 + 1)
        in if i1 < n && strAt bs i1 == ']' then Right (Array [], i1 + 1)
           else
             let go i acc = do
                   (v, j0) <- parseVal i
                   let j = skipWs j0
                   if j >= n then Left "unterminated JSON array"
                   else if strAt bs j == ']' then Right (Array (reverse (v : acc)), j + 1)
                   else if strAt bs j == ',' then go (skipWs (j + 1)) (v : acc)
                   else Left ("expected ',' or ']' in JSON array at offset " ++ show j)
             in go i1 []

      parseObj i0 =
        let i1 = skipWs (i0 + 1)
        in if i1 < n && strAt bs i1 == '}' then Right (Object M.empty, i1 + 1)
           else
             let go i acc =
                   if i >= n || strAt bs i /= '"' then Left ("expected JSON object key at offset " ++ show i)
                   else do
                     (k, j0) <- parseStr i
                     let j1 = skipWs j0
                     if j1 >= n || strAt bs j1 /= ':' then Left ("expected ':' after JSON key at offset " ++ show j1)
                     else do
                       (v, j2) <- parseVal (skipWs (j1 + 1))
                       let j3 = skipWs j2
                           acc1 = M.insert k v acc
                       if j3 >= n then Left "unterminated JSON object"
                       else if strAt bs j3 == '}' then Right (Object acc1, j3 + 1)
                       else if strAt bs j3 == ',' then go (skipWs (j3 + 1)) acc1
                       else Left ("expected ',' or '}' in JSON object at offset " ++ show j3)
             in go i1 M.empty

      matchLit i lit val =
        let ln = strLen lit
        in if i + ln <= n && strEq (strSlice bs i ln) lit then Right (val, i + ln)
           else Left ("invalid JSON literal at offset " ++ show i)

      parseVal i0 =
        let i = skipWs i0
        in if i >= n then Left "unexpected end of JSON input"
           else case strAt bs i of
                  '{' -> parseObj i
                  '[' -> parseArr i
                  '"' -> do { (s, j) <- parseStr i; Right (String s, j) }
                  't' -> matchLit i "true"  (Bool True)
                  'f' -> matchLit i "false" (Bool False)
                  'n' -> matchLit i "null"  Null
                  _   -> parseNum i
  in do
    (val, end0) <- parseVal 0
    let end1 = skipWs end0
    if end1 /= n then Left ("trailing characters after JSON value at offset " ++ show end1)
    else Right val

eitherDecode :: FromJSON a => String -> Either String a
eitherDecode s = do
  v <- decodeValue s
  parseEither parseJSON v

decode :: FromJSON a => String -> Maybe a
decode s =
  case eitherDecode s of
    Left _  -> Nothing
    Right a -> Just a
