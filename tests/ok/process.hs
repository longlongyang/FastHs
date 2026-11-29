module ProcessTest where

main :: IO ()
main = withRegion (1024 * 1024) $ do
  rc1 <- system ["sh", "-c", "exit 3"]
  printInt rc1
  rc2 <- system ["sh", "-c", "exit 0"]
  printInt rc2
