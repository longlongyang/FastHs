module ListCompr where

main :: IO ()
main = withRegion 65536 $ do
  let xs = [ x * 2 | x <- [1..5] ]
  printInt (sum xs)
