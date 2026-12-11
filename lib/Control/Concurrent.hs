-- Strict, scoped parallelism. Only the caller allocates in its region.
module Control.Concurrent
  (parGenerate, parMap, parPair, parFoldMap, withChannel) where

-- Requested participants (including this thread), count, zero-based index.
parGenerate :: Int -> Int -> (Int -> a) -> [a]
parGenerate = _primitive "fast.parGenerate"

-- Pack linked inputs once. Packed and reverse-packed inputs are borrowed.
parMap :: Int -> (a -> b) -> [a] -> [b]
parMap workers f xs =
  let linked = primListSpan xs == 0
      packed = if linked then reverse xs else xs
      n = abs (primListSpan packed)
  in parGenerate workers n (\i -> f (primPackedAt packed (if linked then n - i - 1 else i)))

-- Thunks are explicit because function arguments are strict.
parPair :: (() -> a) -> (() -> b) -> (a, b)
parPair left right =
  let results = parGenerate 2 2 (\i -> if i == 0 then Left (left ()) else Right (right ()))
  in case (primPackedAt results 0, primPackedAt results 1) of
    (Left a, Right b) -> (a, b)
    _ -> panic "parPair: invalid result"

-- Map [0,count) into fixed-size chunks, then combine in index order.
-- combine must be associative with identity z. Chunking is independent of
-- scheduling, so changing the number of workers preserves evaluation order.
parFoldMap :: Int -> Int -> Int -> (a -> a -> a) -> a -> (Int -> a) -> a
parFoldMap workers grain count combine z f =
  if grain <= 0 then panic "parFoldMap: non-positive grain"
  else
    let chunks = if count <= 0 then 0 else 1 + quot (count - 1) grain
        chunk j =
          let lo = j * grain
              hi = lo + min grain (count - lo)
              go i acc = if i == hi then acc else go (i + 1) (combine acc (f i))
          in go lo z
    in foldl combine z (parGenerate workers chunks chunk)

-- The producer and consumer are specialized together. Neither endpoint
-- contains a pointer or a handle that can be saved for another invocation.
primChannel :: (Int -> a) -> [a]
primChannel = _primitive "fast.parChannel"

primSend :: Int -> World -> Int
primSend = _primitive "fast.channelSend"

primReceive :: World -> Int
primReceive = _primitive "fast.channelReceive"

primReceived :: World -> Int
primReceived = _primitive "fast.channelReceived"

-- False means the consumer has finished. Nothing is EOF after draining.
withChannel :: ((Int -> IO Bool) -> IO ()) -> (IO (Maybe Int) -> IO a) -> IO a
withChannel produce consume = IO (\w ->
  let send x = IO (\s -> primSend x s /= 0)
      receive = IO (\s -> let v = primReceive s
                          in if primReceived s == 0 then Nothing else Just v)
      run i = if i == 0 then let _ = unIO (produce send) w in Nothing
              else Just (unIO (consume receive) w)
  in case primPackedAt (primChannel run) 1 of
    Just x -> x
    Nothing -> panic "withChannel: invalid result")
