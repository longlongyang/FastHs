-- Fixed-width comparisons on a borrowed Str. The least significant bit
-- corresponds to offset i, even when the slice is not aligned.
module Data.ByteScan (mask32, trailingZeros, leadingZeros, population) where

-- Compare (byte & mask) == (value & mask) in each lane. Uses the low
-- eight bits of value and mask. Requires 32 accessible bytes at offset i.
mask32 :: Str -> Int -> Int -> Int -> Int
mask32 = primMask32

-- Both zero counts return 64 when the argument is zero.
trailingZeros :: Int -> Int
trailingZeros = primTrailingZeros

leadingZeros :: Int -> Int
leadingZeros = primLeadingZeros

population :: Int -> Int
population = primPopCount
