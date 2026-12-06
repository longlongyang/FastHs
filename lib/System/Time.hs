module System.Time
  ( getMonotonicNs
  , getMonotonicMs
  , getEpochSeconds
  , getEpochMillis
  , timeAction
  ) where

import FastPrelude
import Foreign.Ptr (Ptr, ptrToAddr, addrToPtr)
import Foreign.C.Types (CInt, CLong)
import Foreign.Marshal.Alloc (allocaBytes)

-- High-resolution monotonic and wall-clock time via POSIX clock_gettime (zero malloc).

primHostPlatform :: World -> Int
primHostPlatform = _primitive "fast.hostPlatform"

foreign import ccall "clock_gettime" cClockGetTime :: CInt -> Ptr CLong -> IO CInt

readClockNs :: Int -> IO Int
readClockNs clkId =
  allocaBytes 16 $ \ts -> do
    let base = ptrToAddr ts
    rc <- cClockGetTime (fromIntegral clkId) (addrToPtr base)
    if rc /= 0 then return 0
    else do
      sec  <- IO (\w -> primPeekI64 base w)
      nsec <- IO (\w -> primPeekI64 (base + 8) w)
      return (sec * 1000000000 + nsec)

getMonotonicNs :: IO Int
getMonotonicNs = do
  host <- IO primHostPlatform
  -- CLOCK_MONOTONIC: 1 on Linux, 6 on macOS
  readClockNs (if host == 1 then 6 else 1)

getMonotonicMs :: IO Double
getMonotonicMs = do
  ns <- getMonotonicNs
  return (fromIntegral ns / 1000000.0)

getEpochSeconds :: IO Int
getEpochSeconds =
  allocaBytes 16 $ \ts -> do
    let base = ptrToAddr ts
    rc <- cClockGetTime 0 (addrToPtr base)
    if rc /= 0 then return 0
    else IO (\w -> primPeekI64 base w)

getEpochMillis :: IO Int
getEpochMillis = do
  ns <- readClockNs 0
  return (ns `quot` 1000000)

-- Measure elapsed wall time in milliseconds of an IO action.
timeAction :: IO a -> IO (a, Double)
timeAction act = do
  t0 <- getMonotonicNs
  res <- act
  t1 <- getMonotonicNs
  return (res, fromIntegral (t1 - t0) / 1000000.0)
