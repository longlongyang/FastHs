module Data.Array
  ( module Data.Ix
  , Array
  , array
  , listArray
  , accumArray
  , (!)
  , bounds
  , indices
  , elems
  , assocs
  , (//)
  , accum
  , ixmap
  ) where

import FastPrelude
import Data.Ix

infixl 9 !
infixl 9 //

-- Region-allocated immutable array backed by a contiguous packed array for O(1) indexing.
-- Slots use Maybe e to faithfully represent H2010 undefined array entries under strict evaluation.
data Array i e = Array (i, i) [Maybe e]

initSlots :: Int -> Maybe e -> [Maybe e]
initSlots n val =
  if n <= 0 then []
  else
    let arr = primListAlloc n
        go i a = if i >= n then a else go (i + 1) (primListPoke a i val)
    in go 0 arr

cloneSlots :: Int -> [Maybe e] -> [Maybe e]
cloneSlots n src =
  if n <= 0 then []
  else
    let arr = primListAlloc n
        go i a = if i >= n then a else go (i + 1) (primListPoke a i (primPackedAt src i))
    in go 0 arr

array :: Ix i => (i, i) -> [(i, e)] -> Array i e
array b ivs =
  let n = rangeSize b
      arr0 = initSlots n Nothing
      go [] a = a
      go ((i, v):rs) a =
        let k = index b i
        in go rs (primListPoke a k (Just v))
  in Array b (go ivs arr0)

listArray :: Ix i => (i, i) -> [e] -> Array i e
listArray b xs =
  let n = rangeSize b
      arr0 = initSlots n Nothing
      go _ [] a = a
      go k (v:vs) a =
        if k >= n then a
        else go (k + 1) vs (primListPoke a k (Just v))
  in Array b (go 0 xs arr0)

accumArray :: Ix i => (e -> a -> e) -> e -> (i, i) -> [(i, a)] -> Array i e
accumArray f z b ivs =
  let n = rangeSize b
      arr0 = initSlots n (Just z)
      go [] a = a
      go ((i, v):rs) a =
        let k = index b i
            cur = case primPackedAt a k of
                    Just e  -> e
                    Nothing -> z
        in go rs (primListPoke a k (Just (f cur v)))
  in Array b (go ivs arr0)

(!) :: Ix i => Array i e -> i -> e
(!) (Array b xs) i =
  let k = index b i
  in case primPackedAt xs k of
       Just v  -> v
       Nothing -> error "Data.Array.!: undefined array element"

bounds :: Array i e -> (i, i)
bounds (Array b _) = b

indices :: Ix i => Array i e -> [i]
indices (Array b _) = range b

elems :: Ix i => Array i e -> [e]
elems arr@(Array b _) = map (arr !) (range b)

assocs :: Ix i => Array i e -> [(i, e)]
assocs arr@(Array b _) = map (\i -> (i, arr ! i)) (range b)

(//) :: Ix i => Array i e -> [(i, e)] -> Array i e
(//) (Array b xs) ivs =
  let n = rangeSize b
      arr0 = cloneSlots n xs
      go [] a = a
      go ((i, v):rs) a =
        let k = index b i
        in go rs (primListPoke a k (Just v))
  in Array b (go ivs arr0)

accum :: Ix i => (e -> a -> e) -> Array i e -> [(i, a)] -> Array i e
accum f (Array b xs) ivs =
  let n = rangeSize b
      arr0 = cloneSlots n xs
      go [] a = a
      go ((i, v):rs) a =
        let k = index b i
            cur = case primPackedAt a k of
                    Just e  -> e
                    Nothing -> error "Data.Array.accum: undefined array element"
        in go rs (primListPoke a k (Just (f cur v)))
  in Array b (go ivs arr0)

ixmap :: (Ix i, Ix j) => (i, i) -> (i -> j) -> Array j e -> Array i e
ixmap b f arr = array b (map (\i -> (i, arr ! f i)) (range b))

instance Ix i => Functor (Array i) where
  fmap f (Array b xs) =
    let n = rangeSize b
        arr0 = primListAlloc n
        go k a =
          if k >= n then a
          else go (k + 1) (primListPoke a k (fmap f (primPackedAt xs k)))
    in Array b (if n <= 0 then [] else go 0 arr0)

instance Ix i => Foldable (Array i) where
  foldr f z arr = foldr f z (elems arr)
  foldl f z arr = foldl f z (elems arr)

instance Ix i => Traversable (Array i) where
  traverse f arr@(Array b _) = fmap (listArray b) (traverse f (elems arr))

instance (Ix i, Eq e) => Eq (Array i e) where
  a == b = bounds a == bounds b && elems a == elems b

instance (Ix i, Ord e) => Ord (Array i e) where
  compare a b = compare (assocs a) (assocs b)

instance (Ix i, Show i, Show e) => Show (Array i e) where
  showsPrec p a =
    showParen (p > 10)
      (showString "array " . showsPrec 11 (bounds a) . showChar ' ' . showsPrec 11 (assocs a))

instance (Ix i, Read i, Read e) => Read (Array i e) where
  readsPrec p =
    readParen (p > 10) (\r ->
      let step1 (_, s1) =
            concatMap (\(b, s2) -> map (\(as, s3) -> (array b as, s3)) (readsPrec 11 s2))
              (readsPrec 11 s1)
      in concatMap step1 (readConTok "array" r))
