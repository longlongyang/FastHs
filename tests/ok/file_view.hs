module Main where

import Control.Concurrent (parGenerate)
import System.FileView

expand :: Int -> Str -> Str
expand 0 s = s
expand n s = expand (n - 1) (strAppend s s)

-- The outer view must stay readable after reusing the inner region.
verify :: Str -> Str -> Int -> IO ()
verify path outer n =
  when (n > 0) $ do
    ok <- withRegion (2 * 1024 * 1024) $ do
      copy <- readFileView path
      case copy of
        Nothing -> return False
        Just s -> do
          let byte i = ord (strAt s (i * 1024 + 1))
          let items = [strSlice s 1 640, strSlice outer 0 65536, "", "ok", strSlice s 2 33]
              score t i = if t == items !! i then i + 1 else 0
          local <- readWindow (strSlice outer 7 4097)
          return (s == outer && sum (parGenerate 2 1024 byte) == 1024 * 98
                  && local == strSlice outer 7 4097
                  && parWindowSum 3 score items == 15
                  && parWindowSum 2 (\t i -> strLen t + i) [] == 0)
    if ok then verify path outer (n - 1) else panic "nested view"

main :: IO ()
main = withRegion (8 * 1024 * 1024) $ do
  tmp <- getEnv "TMPDIR"
  let path = strAppend (maybe "/tmp" id tmp) "/fasths_view.txt"
      check s = do
        writeFile path s
        v <- readFileView path
        when (v /= Just s) (panic "small file")
      contents = expand 18 "abcd"
  missing <- readFileView "nonexistent_fasths_view"
  when (missing /= Nothing) (panic "missing file")
  check ""
  check "short"
  writeFile path contents
  view <- readFileView path
  case view of
    Nothing -> panic "open view"
    Just s -> do
      verify path s 4
      when (s /= contents) (panic "outer view")
      putStrLn "views OK"
