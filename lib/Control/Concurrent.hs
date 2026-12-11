-- Strict, scoped parallelism. Only the caller allocates in its region.
module Control.Concurrent
  (parGenerate, parMap, parPair, parFoldMap, withChannel) where

-- Requested participants (including this thread), count, zero-based index.
parGenerate :: Int -> Int -> (Int -> a) -> [a]
parGenerate = _primitive "fast.parGenerate"

-- The compiler derives the count from this exact list, packs cons cells
-- once and borrows either direction of a packed view until the join.
parMap :: Int -> (a -> b) -> [a] -> [b]
parMap = _primitive "fast.parMap"

-- Internal targets of sum fusion. Only Int addition is reassociated.
parSumMap :: Int -> (a -> Int) -> [a] -> Int
parSumMap = _primitive "fast.parSumMap"

parSumIndices :: Int -> Int -> (Int -> Int) -> Int
parSumIndices = _primitive "fast.parSumIndices"

parSumFromTo :: Int -> (Int -> Int) -> Int -> Int -> Int
parSumFromTo w f lo hi =
  let n = if hi < lo then 0 else hi - lo + 1
  in parSumIndices w n (\i -> f (lo + i))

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
