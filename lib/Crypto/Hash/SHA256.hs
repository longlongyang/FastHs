module Crypto.Hash.SHA256
  ( sha256Bytes
  , sha256
  , sha256Hex
  , sha224Bytes
  , sha224
  , sha224Hex
  ) where

import FastPrelude
import Data.Word
import Data.Hex (encodeHex, strToBytes)

-- FIPS 180-4 SHA-256 & SHA-224 (pure FastHs, zero-malloc, packed-array schedule).

m32 :: Int -> Int
m32 x = andI x 4294967295

rotr32 :: Int -> Int -> Int
rotr32 x n = m32 (orI (shrI x n) (shlI x (32 - n)))

sha256K :: [Int]
sha256K =
  let xs =
        [ 0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5
        , 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174
        , 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da
        , 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967
        , 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85
        , 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070
        , 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3
        , 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
        ]
      buf0 = primListAlloc 64
      fill _ [] b = b
      fill i (v:vs) b = fill (i + 1) vs (primListPoke b i v)
  in fill 0 xs buf0

padMsg :: [Word8] -> ([Word8], Int)
padMsg msg =
  let n = length msg
      bitLen = n * 8
      -- total length = multiple of 64 with room for 0x80 and 8-byte big-endian length
      rem64 = (n + 9) `rem` 64
      padZeros = if rem64 == 0 then 0 else 64 - rem64
      total = n + 9 + padZeros
      buf0 = primListAlloc total
      copySrc =
        let m = abs (primListSpan msg)
        in if m /= 0 then
             let go i b = if i >= m then b else go (i + 1) (primListPoke b i (primPackedAt msg i))
             in go 0 buf0
           else
             let go _ [] b = b
                 go i (x:xs) b = go (i + 1) xs (primListPoke b i x)
             in go 0 msg buf0
      buf1 = primListPoke copySrc n (fromIntegral (128 :: Int))
      zeroFill i b = if i >= total - 8 then b else zeroFill (i + 1) (primListPoke b i 0)
      buf2 = zeroFill (n + 1) buf1
      writeLen k b =
        if k >= 8 then b
        else
          let byteVal = andI (shrI bitLen ((7 - k) * 8)) 255
          in writeLen (k + 1) (primListPoke b (total - 8 + k) (fromIntegral byteVal))
  in (writeLen 0 buf2, total)

data State8 = State8 Int Int Int Int Int Int Int Int

compressBlock :: [Int] -> [Word8] -> Int -> State8 -> State8
compressBlock ktbl buf off (State8 h0 h1 h2 h3 h4 h5 h6 h7) =
  let w0 = primListAlloc 64
      bAt i = fromIntegral (primPackedAt buf (off + i)) :: Int
      loadW i w =
        if i >= 16 then w
        else
          let j = i * 4
              v = orI (shlI (bAt j) 24) (orI (shlI (bAt (j + 1)) 16) (orI (shlI (bAt (j + 2)) 8) (bAt (j + 3))))
          in loadW (i + 1) (primListPoke w i v)
      expandW i w =
        if i >= 64 then w
        else
          let wm15 = primPackedAt w (i - 15)
              wm2  = primPackedAt w (i - 2)
              s0   = xorI (xorI (rotr32 wm15 7) (rotr32 wm15 18)) (shrI wm15 3)
              s1   = xorI (xorI (rotr32 wm2 17) (rotr32 wm2 19)) (shrI wm2 10)
              val  = m32 (primPackedAt w (i - 16) + s0 + primPackedAt w (i - 7) + s1)
          in expandW (i + 1) (primListPoke w i val)
      wArr = expandW 16 (loadW 0 w0)
      step i a b c d e f g h =
        if i >= 64 then
          State8 (m32 (h0 + a)) (m32 (h1 + b)) (m32 (h2 + c)) (m32 (h3 + d))
                 (m32 (h4 + e)) (m32 (h5 + f)) (m32 (h6 + g)) (m32 (h7 + h))
        else
          let s1    = xorI (xorI (rotr32 e 6) (rotr32 e 11)) (rotr32 e 25)
              ch    = xorI (andI e f) (andI (m32 (xorI e 4294967295)) g)
              temp1 = m32 (h + s1 + ch + primPackedAt ktbl i + primPackedAt wArr i)
              s0    = xorI (xorI (rotr32 a 2) (rotr32 a 13)) (rotr32 a 22)
              maj   = xorI (xorI (andI a b) (andI a c)) (andI b c)
              temp2 = m32 (s0 + maj)
          in step (i + 1) (m32 (temp1 + temp2)) a b c (m32 (d + temp1)) e f g
  in step 0 h0 h1 h2 h3 h4 h5 h6 h7

emitWords32 :: [Int] -> [Word8]
emitWords32 ws =
  let n = length ws
      buf0 = primListAlloc (n * 4)
      go _ [] b = b
      go i (w:rest) b =
        let o = i * 4
            b1 = primListPoke b  o       (fromIntegral (andI (shrI w 24) 255))
            b2 = primListPoke b1 (o + 1) (fromIntegral (andI (shrI w 16) 255))
            b3 = primListPoke b2 (o + 2) (fromIntegral (andI (shrI w 8)  255))
            b4 = primListPoke b3 (o + 3) (fromIntegral (andI w 255))
        in go (i + 1) rest b4
  in go 0 ws buf0

runSha256 :: State8 -> Int -> [Word8] -> [Word8]
runSha256 initSt outWords msg =
  let ktbl = sha256K
      (padded, total) = padMsg msg
      loop off st =
        if off >= total then st
        else loop (off + 64) (compressBlock ktbl padded off st)
      State8 h0 h1 h2 h3 h4 h5 h6 h7 = loop 0 initSt
  in emitWords32 (take outWords [h0, h1, h2, h3, h4, h5, h6, h7])

sha256Bytes :: [Word8] -> [Word8]
sha256Bytes =
  runSha256 (State8 0x6a09e667 0xbb67ae85 0x3c6ef372 0xa54ff53a 0x510e527f 0x9b05688c 0x1f83d9ab 0x5be0cd19) 8

sha256 :: String -> [Word8]
sha256 = sha256Bytes . strToBytes

sha256Hex :: String -> String
sha256Hex = encodeHex . sha256

sha224Bytes :: [Word8] -> [Word8]
sha224Bytes =
  runSha256 (State8 0xc1059ed8 0x367cd507 0x3070dd17 0xf70e5939 0xffc00b31 0x68581511 0x64f98fa7 0xbefa4fa4) 7

sha224 :: String -> [Word8]
sha224 = sha224Bytes . strToBytes

sha224Hex :: String -> String
sha224Hex = encodeHex . sha224
