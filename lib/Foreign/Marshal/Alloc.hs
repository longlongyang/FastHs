module Foreign.Marshal.Alloc
  ( alloca
  , allocaBytes
  , allocaBytesAligned
  , malloc
  , mallocBytes
  , calloc
  , callocBytes
  , realloc
  , reallocBytes
  , free
  , finalizerFree
  ) where

import FastPrelude
import Foreign.Ptr
import Foreign.Storable

-- Region-backed FFI memory allocation (zero libc malloc; reclaimed on region exit).
mallocBytes :: Int -> IO (Ptr a)
mallocBytes n = IO (\w -> addrToPtr (primAllocaBytes (if n <= 0 then 8 else n) w))

mallocWith :: Storable a => a -> IO (Ptr a)
mallocWith x = mallocBytes (sizeOf x)

malloc :: Storable a => IO (Ptr a)
malloc = mallocWith (primZeroVal ())

callocBytes :: Int -> IO (Ptr a)
callocBytes n = do
  p <- mallocBytes n
  IO (\w -> primFillMem (ptrToAddr p) 0 n w)
  return p

callocWith :: Storable a => a -> IO (Ptr a)
callocWith x = callocBytes (sizeOf x)

calloc :: Storable a => IO (Ptr a)
calloc = callocWith (primZeroVal ())

allocaBytes :: Int -> (Ptr a -> IO b) -> IO b
allocaBytes n f = do
  p <- mallocBytes n
  f p

allocaBytesAligned :: Int -> Int -> (Ptr a -> IO b) -> IO b
allocaBytesAligned n align f = do
  let extra = if align > 8 then align else 0
  raw <- mallocBytes (n + extra)
  f (alignPtr raw align)

allocaWith :: Storable a => a -> (Ptr a -> IO b) -> IO b
allocaWith x f = allocaBytesAligned (sizeOf x) (alignment x) f

alloca :: Storable a => (Ptr a -> IO b) -> IO b
alloca f = allocaWith (primZeroVal ()) f

reallocBytes :: Ptr a -> Int -> IO (Ptr b)
reallocBytes p n =
  if n <= 0 then return nullPtr
  else do
    np <- mallocBytes n
    if p /= nullPtr then IO (\w -> primCopyMem (ptrToAddr np) (ptrToAddr p) n w) else return ()
    return np

reallocWith :: Storable b => b -> Ptr a -> IO (Ptr b)
reallocWith x p = reallocBytes p (sizeOf x)

realloc :: Storable b => Ptr a -> IO (Ptr b)
realloc p = reallocWith (primZeroVal ()) p

free :: Ptr a -> IO ()
free _ = return ()

finalizerFree :: FunPtr (Ptr a -> IO ())
finalizerFree = nullFunPtr
