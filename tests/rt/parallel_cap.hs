module Main where

import Control.Concurrent

main :: IO ()
main = withRegion 64 (printInt (sum (parGenerate 4 100 (\i -> i))))
