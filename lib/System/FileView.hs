-- A regular file borrowed until the end of the current region. Keep the
-- input stable while borrowed. Concurrent truncation of a mapped file can
-- cause a bus error. Use readFile when a private snapshot is required.
module System.FileView (readFileView, readWindow, parWindowSum) where

primFileView :: Str -> World -> Str
primFileView = _primitive "fast.fileView"

-- Nothing means open, size check, mapping or read failed.
readFileView :: Str -> IO (Maybe Str)
readFileView path = do
  s <- IO (\w -> primFileView path w)
  return (if strLen s < 0 then Nothing else Just s)

primFileWindow :: Str -> World -> Str
primFileWindow = _primitive "fast.fileWindow"

-- Materialize one slice in the current region. Non-mapped data may be
-- borrowed directly. Pass a bounded slice and scope each window separately.
readWindow :: Str -> IO Str
readWindow s = IO (\w -> primFileWindow s w)

-- Sum the results of a read-only callback over the slices and their
-- zero-based indices. On mapped inputs, each worker reuses private scratch
-- for windows of at most 60 KiB. Larger slices use the original view.
parWindowSum :: Int -> (Str -> Int -> Int) -> [Str] -> Int
parWindowSum = _primitive "fast.parWindowSum"
