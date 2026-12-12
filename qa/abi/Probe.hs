module Main where
import Foreign

type Signed = Int16
newtype Wrap a = Wrap a
newtype Small = Small (Wrap Signed)
newtype Handle a = Handle (Wrap (Ptr a))

unSmall :: Small -> Int
unSmall (Small (Wrap n)) = fromIntegral n

plusOne :: Small -> Small
plusOne (Small (Wrap n)) = Small (Wrap (n + 1))
foreign export ccall "abi_wrapped_plus" plusOne :: Small -> Small
foreign import ccall "abi_wrapped_neg" wrappedNeg :: Small -> Small
foreign import ccall "abi_wrapped_ptr" isNull :: Handle Int -> Int

foreign import ccall "abi_i8" sx8 :: Int8 -> Int
foreign import ccall "abi_i16" sx16 :: Int16 -> Int
foreign import ccall "abi_u8" zx8 :: Word8 -> Int
foreign import ccall "abi_u16" zx16 :: Word16 -> Int
foreign import ccall "abi_invert" invertByte :: Word8 -> Word8
foreign import ccall "abi_neg" negateSmall :: Int16 -> Int16
foreign import ccall "&abi_i8" callback :: FunPtr (Int8 -> Int)
foreign import ccall "dynamic" invoke :: FunPtr (Int8 -> Int) -> Int8 -> Int
foreign import ccall "abi_mixed" mixed :: Int8 -> Float -> Word16 -> Double -> Int32 -> Word32 -> Int -> Int -> Int -> Ptr Int -> IO (Ptr Int)
foreign import ccall "abi_exports" callExports :: IO Int

sub16 :: Int16 -> Int16 -> Int16
sub16 x y = x - y
foreign export ccall "abi_sub16" sub16 :: Int16 -> Int16 -> Int16

byte8 :: Word8 -> Word8
byte8 x = 255 - x
foreign export ccall "abi_byte8" byte8 :: Word8 -> Word8

affine :: Float -> Double -> Double
affine a b = realToFrac a * b + 0.25
foreign export ccall "abi_affine" affine :: Float -> Double -> Double

main :: IO ()
main = withRegion 4096 $ do
  printInt (sx8 (-128))
  printInt (sx16 (-32768))
  printInt (zx8 255)
  printInt (zx16 65535)
  printInt (fromIntegral (invertByte 2))
  printInt (fromIntegral (negateSmall 258))
  printInt (invoke callback (-127))
  printInt (unSmall (wrappedNeg (Small (Wrap 258))))
  printInt (isNull (Handle (Wrap nullPtr)))
  p <- mallocArray 2
  pokeElemOff p 0 (70 :: Int)
  q <- mixed (-7) 1.5 65280 (-2.125) (-2147483648) 4294967295 4294967297 8 9 p
  if q == advancePtr p 1 then peek q >>= printInt else printInt (-1)
  callExports >>= printInt
