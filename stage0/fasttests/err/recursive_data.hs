module RecursiveData where

data List = Nil | Cons Int List

len :: List -> Int
len Nil         = 0
len (Cons _ xs) = 1 + len xs

main :: IO ()
main = printInt (len (Cons 1 Nil))
