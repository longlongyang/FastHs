module Data.String
  ( String
  , IsString(..)
  , lines
  , words
  , unlines
  , unwords
  ) where
import FastPrelude hiding (lines, words, unlines, unwords)

lines :: String -> [String]
lines [] = []
lines s =
  let (l, s') = break (== '\n') s
  in l : case s' of
           []      -> []
           (_:s'') -> lines s''

unlines :: [String] -> String
unlines = concatMap (\l -> l ++ "\n")

words :: String -> [String]
words s =
  case dropWhile isSpace s of
    [] -> []
    s' ->
      let (w, s'') = break isSpace s'
      in w : words s''

unwords :: [String] -> String
unwords []     = []
unwords [w]    = w
unwords (w:ws) = w ++ concatMap (\x -> ' ' : x) ws
