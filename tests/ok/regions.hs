module RegionsTest where

-- Each inner region allocates ~4800 bytes (200 list nodes * 24 bytes),
-- repeated 200 times (~960 KB total) inside a single 32 KB outer region.
-- Succeeds only because inner regions genuinely reclaim memory on exit.
oneIter :: Int -> IO Int
oneIter k = withRegion 24576 $ do
  let xs = [1..200]
      ys = map (\x -> x + k) xs
  return (sum ys)

loop :: Int -> Int -> IO Int
loop 0 acc = return acc
loop n acc = do
  v <- oneIter n
  loop (n - 1) (acc + v)

main :: IO ()
main = do
  total <- withRegion 32768 (loop 200 0)
  printInt total
