module ClassErr where

class MyEq a where
  myEq :: a -> a -> Bool

main :: IO ()
main = printInt 0
