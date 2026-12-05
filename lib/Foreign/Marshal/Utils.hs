module Foreign.Marshal.Utils
  ( with
  , new
  , fromBool
  , toBool
  , maybeNew
  , maybeWith
  , maybePeek
  , withMany
  , copyBytes
  , moveBytes
  , fillBytes
  ) where

import FastPrelude
import Data.Word (Word8)
import Foreign.Ptr
import Foreign.Storable
import Foreign.Marshal.Alloc

with :: Storable a => a -> (Ptr a -> IO b) -> IO b
with val f = alloca (\ptr -> do { poke ptr val; f ptr })

new :: Storable a => a -> IO (Ptr a)
new val = do
  ptr <- malloc
  poke ptr val
  return ptr

fromBool :: Num a => Bool -> a
fromBool False = 0
fromBool True  = 1

toBool :: (Eq a, Num a) => a -> Bool
toBool = (/= 0)

maybeNew :: (a -> IO (Ptr b)) -> Maybe a -> IO (Ptr b)
maybeNew _ Nothing  = return nullPtr
maybeNew f (Just x) = f x

maybeWith :: (a -> (Ptr b -> IO c) -> IO c) -> Maybe a -> (Ptr b -> IO c) -> IO c
maybeWith _ Nothing  f = f nullPtr
maybeWith w (Just x) f = w x f

maybePeek :: (Ptr a -> IO b) -> Ptr a -> IO (Maybe b)
maybePeek f ptr =
  if ptr == nullPtr then return Nothing
  else fmap Just (f ptr)

withMany :: (a -> (b -> res) -> res) -> [a] -> ([b] -> res) -> res
withMany _ []     f = f []
withMany w (x:xs) f = w x (\y -> withMany w xs (\ys -> f (y : ys)))

copyBytes :: Ptr a -> Ptr a -> Int -> IO ()
copyBytes dst src n = IO (\w -> primCopyMem (ptrToAddr dst) (ptrToAddr src) n w)

moveBytes :: Ptr a -> Ptr a -> Int -> IO ()
moveBytes dst src n = IO (\w -> primMoveMem (ptrToAddr dst) (ptrToAddr src) n w)

fillBytes :: Ptr a -> Word8 -> Int -> IO ()
fillBytes dst byte n = IO (\w -> primFillMem (ptrToAddr dst) (fromIntegral byte) n w)
