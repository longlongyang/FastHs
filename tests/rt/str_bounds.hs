module StrBounds where

main :: IO ()
main = do
  let s = "abc"
  printInt (strAt s 5)
