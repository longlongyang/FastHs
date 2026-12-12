module Main where
foreign import ccall "collide" asInt :: Int -> Int
foreign import ccall "collide" asDouble :: Double -> Int
main :: IO ()
main = printInt (asInt 7 + asDouble 1.5)
