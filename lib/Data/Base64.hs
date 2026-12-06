module Data.Base64
  ( encodeBase64
  , encodeBase64Str
  , decodeBase64
  , decodeBase64Str
  , encodeBase64Url
  , decodeBase64Url
  ) where

import FastPrelude
import Data.Word
import Data.Hex (strToBytes, bytesToStr)

stdAlpha :: Str
stdAlpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

urlAlpha :: Str
urlAlpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

toPackedBytes :: [Word8] -> ([Word8], Int)
toPackedBytes xs =
  let n = abs (primListSpan xs)
  in if n /= 0 then (xs, n)
     else
       let m = length xs
       in if m == 0 then ([], 0)
          else
            let buf0 = primListAlloc m
                go _ [] b = (b, m)
                go i (w:ws) b = go (i + 1) ws (primListPoke b i w)
            in go 0 xs buf0

encodeWith :: Str -> Bool -> [Word8] -> String
encodeWith alpha pad xs0 =
  let (xs, n) = toPackedBytes xs0
  in if n == 0 then ""
     else
       let fullTriples = n `quot` 3
           remBytes    = n `rem` 3
           outLen      = fullTriples * 4 + (if remBytes == 0 then 0 else if pad then 4 else remBytes + 1)
           buf0        = primStrAlloc outLen
           byteAt k    = fromIntegral (primPackedAt xs k) :: Int
           go i o b
             | i + 3 <= n =
                 let v  = orI (shlI (byteAt i) 16) (orI (shlI (byteAt (i + 1)) 8) (byteAt (i + 2)))
                     b1 = primStrPoke b  o       (strAt alpha (andI (shrI v 18) 63))
                     b2 = primStrPoke b1 (o + 1) (strAt alpha (andI (shrI v 12) 63))
                     b3 = primStrPoke b2 (o + 2) (strAt alpha (andI (shrI v 6)  63))
                     b4 = primStrPoke b3 (o + 3) (strAt alpha (andI v 63))
                 in go (i + 3) (o + 4) b4
             | i + 2 == n =
                 let v  = orI (shlI (byteAt i) 16) (shlI (byteAt (i + 1)) 8)
                     b1 = primStrPoke b  o       (strAt alpha (andI (shrI v 18) 63))
                     b2 = primStrPoke b1 (o + 1) (strAt alpha (andI (shrI v 12) 63))
                     b3 = primStrPoke b2 (o + 2) (strAt alpha (andI (shrI v 6)  63))
                 in if pad then strToChars (primStrPoke b3 (o + 3) '=') else strToChars b3
             | i + 1 == n =
                 let v  = shlI (byteAt i) 16
                     b1 = primStrPoke b  o       (strAt alpha (andI (shrI v 18) 63))
                     b2 = primStrPoke b1 (o + 1) (strAt alpha (andI (shrI v 12) 63))
                 in if pad then strToChars (primStrPoke (primStrPoke b2 (o + 2) '=') (o + 3) '=')
                    else strToChars b2
             | otherwise = strToChars b
       in go 0 0 buf0

encodeBase64 :: [Word8] -> String
encodeBase64 = encodeWith stdAlpha True

encodeBase64Str :: String -> String
encodeBase64Str = encodeBase64 . strToBytes

encodeBase64Url :: [Word8] -> String
encodeBase64Url = encodeWith urlAlpha False

decodeChar :: Bool -> Char -> Int
decodeChar isUrl c
  | c >= 'A' && c <= 'Z' = ord c - ord 'A'
  | c >= 'a' && c <= 'z' = ord c - ord 'a' + 26
  | c >= '0' && c <= '9' = ord c - ord '0' + 52
  | not isUrl && c == '+' = 62
  | not isUrl && c == '/' = 63
  | isUrl && c == '-'     = 62
  | isUrl && c == '_'     = 63
  | otherwise             = -1

decodeWith :: Bool -> String -> Either String [Word8]
decodeWith isUrl input =
  let -- Ignore ASCII whitespace per MIME/PEM tolerance
      clean = filter (\c -> not (isSpace c)) input
      bs    = strFromChars clean
      rawN  = strLen bs
      -- Strip trailing '=' padding
      stripEq k = if k > 0 && strAt bs (k - 1) == '=' then stripEq (k - 1) else k
      n     = stripEq rawN
      remC  = n `rem` 4
  in if n == 0 then Right []
     else if remC == 1 then Left "Data.Base64: invalid base64 length"
     else
       let outLen = (n `quot` 4) * 3 + (if remC == 0 then 0 else remC - 1)
           buf0   = primListAlloc outLen
           go i o b
             | i + 4 <= n =
                 let v0 = decodeChar isUrl (strAt bs i)
                     v1 = decodeChar isUrl (strAt bs (i + 1))
                     v2 = decodeChar isUrl (strAt bs (i + 2))
                     v3 = decodeChar isUrl (strAt bs (i + 3))
                 in if v0 < 0 || v1 < 0 || v2 < 0 || v3 < 0
                    then Left "Data.Base64: invalid base64 character"
                    else
                      let w  = orI (shlI v0 18) (orI (shlI v1 12) (orI (shlI v2 6) v3))
                          b1 = primListPoke b  o       (fromIntegral (andI (shrI w 16) 255))
                          b2 = primListPoke b1 (o + 1) (fromIntegral (andI (shrI w 8)  255))
                          b3 = primListPoke b2 (o + 2) (fromIntegral (andI w 255))
                      in go (i + 4) (o + 3) b3
             | i + 3 == n =
                 let v0 = decodeChar isUrl (strAt bs i)
                     v1 = decodeChar isUrl (strAt bs (i + 1))
                     v2 = decodeChar isUrl (strAt bs (i + 2))
                 in if v0 < 0 || v1 < 0 || v2 < 0
                    then Left "Data.Base64: invalid base64 character"
                    else
                      let w  = orI (shlI v0 18) (orI (shlI v1 12) (shlI v2 6))
                          b1 = primListPoke b  o       (fromIntegral (andI (shrI w 16) 255))
                          b2 = primListPoke b1 (o + 1) (fromIntegral (andI (shrI w 8)  255))
                      in Right b2
             | i + 2 == n =
                 let v0 = decodeChar isUrl (strAt bs i)
                     v1 = decodeChar isUrl (strAt bs (i + 1))
                 in if v0 < 0 || v1 < 0
                    then Left "Data.Base64: invalid base64 character"
                    else
                      let w  = orI (shlI v0 18) (shlI v1 12)
                          b1 = primListPoke b o (fromIntegral (andI (shrI w 16) 255))
                      in Right b1
             | otherwise = Right b
       in go 0 0 buf0

decodeBase64 :: String -> Either String [Word8]
decodeBase64 = decodeWith False

decodeBase64Str :: String -> Either String String
decodeBase64Str s = fmap bytesToStr (decodeBase64 s)

decodeBase64Url :: String -> Either String [Word8]
decodeBase64Url = decodeWith True
