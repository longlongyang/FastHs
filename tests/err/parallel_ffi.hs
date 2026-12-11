module Main where
import Control.Concurrent

foreign import ccall "opaque_call" opaque :: Int -> Int

helper :: Int -> Int
helper i = if i < 0 then helper (i + 1) else opaque i

main :: IO ()
main = withRegion 65536 (printInt (sum (parGenerate 2 100 helper)))
