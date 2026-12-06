module Data.CSV
  ( Record
  , CSV
  , parseCSV
  , parseCSVWith
  , parseCSVRecords
  , encodeCSV
  , encodeCSVWith
  ) where

import FastPrelude
import qualified Data.List as L
import qualified Data.Map as M

type Record = [String]
type CSV    = [Record]

-- RFC 4180 CSV parser (handles quoted fields, escaped "", embedded newlines, CRLF/LF).
parseCSVWith :: Char -> String -> Either String CSV
parseCSVWith delim input =
  let bs = strFromChars input
      n  = strLen bs
      parseQuoted i acc =
        if i >= n then Left "unterminated quoted field in CSV"
        else
          let c = strAt bs i
          in if c == '"' then
               if i + 1 < n && strAt bs (i + 1) == '"'
               then parseQuoted (i + 2) ('"' : acc)
               else Right (reverse acc, i + 1)
             else parseQuoted (i + 1) (c : acc)
      parsePlain i acc =
        if i >= n then (reverse acc, i)
        else
          let c = strAt bs i
          in if c == delim || c == '\n' || c == '\r'
             then (reverse acc, i)
             else parsePlain (i + 1) (c : acc)
      parseField i =
        if i < n && strAt bs i == '"' then parseQuoted (i + 1) []
        else Right (parsePlain i [])
      parseRow i fields = do
        (fld, j) <- parseField i
        let fields1 = fld : fields
        if j >= n then Right (reverse fields1, j)
        else
          let c = strAt bs j
          in if c == delim then parseRow (j + 1) fields1
             else if c == '\r' then
               let nextJ = if j + 1 < n && strAt bs (j + 1) == '\n' then j + 2 else j + 1
               in Right (reverse fields1, nextJ)
             else if c == '\n' then Right (reverse fields1, j + 1)
             else Left ("unexpected character after quoted field: " ++ [c])
      parseAll i rows =
        if i >= n then Right (reverse rows)
        else do
          (row, j) <- parseRow i []
          parseAll j (row : rows)
  in if n == 0 then Right [] else parseAll 0 []

parseCSV :: String -> Either String CSV
parseCSV = parseCSVWith ','

-- Parse CSV with header row into a list of column-name -> value Maps.
parseCSVRecords :: String -> Either String [M.Map String String]
parseCSVRecords input = do
  rows <- parseCSV input
  case rows of
    [] -> Right []
    (hdr : body) -> Right (map (\r -> M.fromList (zip hdr r)) body)

escapeField :: Char -> String -> String
escapeField delim s =
  let needsQuote = any (\c -> c == delim || c == '"' || c == '\n' || c == '\r') s
      dblQuotes [] = []
      dblQuotes ('"' : cs) = '"' : '"' : dblQuotes cs
      dblQuotes (c : cs)   = c : dblQuotes cs
  in if needsQuote then '"' : dblQuotes s ++ "\"" else s

encodeCSVWith :: Char -> CSV -> String
encodeCSVWith delim rows =
  let encRow r = L.intercalate [delim] (map (escapeField delim) r)
  in L.intercalate "\n" (map encRow rows)

encodeCSV :: CSV -> String
encodeCSV = encodeCSVWith ','
