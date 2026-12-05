module Data.List
  ( (++)
  , head
  , last
  , tail
  , init
  , null
  , length
  , map
  , reverse
  , intersperse
  , intercalate
  , transpose
  , subsequences
  , permutations
  , foldl
  , foldl'
  , foldl1
  , foldr
  , foldr1
  , concat
  , concatMap
  , and
  , or
  , any
  , all
  , sum
  , product
  , maximum
  , minimum
  , scanl
  , scanl1
  , scanr
  , scanr1
  , mapAccumL
  , mapAccumR
  , replicate
  , unfoldr
  , take
  , drop
  , splitAt
  , takeWhile
  , dropWhile
  , dropWhileEnd
  , span
  , break
  , stripPrefix
  , group
  , groupBy
  , inits
  , tails
  , isPrefixOf
  , isSuffixOf
  , isInfixOf
  , elem
  , notElem
  , lookup
  , find
  , filter
  , partition
  , (!!)
  , elemIndex
  , elemIndices
  , findIndex
  , findIndices
  , zip
  , zip3
  , zipWith
  , zipWith3
  , unzip
  , unzip3
  , lines
  , words
  , unlines
  , unwords
  , nub
  , nubBy
  , delete
  , deleteBy
  , (\\)
  , deleteFirstsBy
  , union
  , unionBy
  , intersect
  , intersectBy
  , sort
  , sortBy
  , sortOn
  , insert
  , insertBy
  , maximumBy
  , minimumBy
  , genericLength
  , genericTake
  , genericDrop
  , genericSplitAt
  , genericIndex
  , genericReplicate
  ) where

infix 5 \\

intersperse :: a -> [a] -> [a]
intersperse _ []     = []
intersperse _ [x]    = [x]
intersperse sep (x:xs) =
  let go []     acc = reverse acc
      go (y:ys) acc = go ys (y : sep : acc)
  in go xs [x]

intercalate :: [a] -> [[a]] -> [a]
intercalate sep xss = concat (intersperse sep xss)

transpose :: [[a]] -> [[a]]
transpose [] = []
transpose ([] : xss) = transpose xss
transpose ((x:xs) : xss) =
  let nonEmpty = filter (\ys -> not (null ys)) xss
      hs = map head nonEmpty
      ts = map tail nonEmpty
  in (x : hs) : transpose (xs : ts)

subsequences :: [a] -> [[a]]
subsequences [] = [[]]
subsequences (x:xs) =
  let subs = subsequences xs
  in subs ++ map (\s -> x : s) subs

insertEverywhere :: a -> [a] -> [[a]]
insertEverywhere x []     = [[x]]
insertEverywhere x (y:ys) = (x : y : ys) : map (\zs -> y : zs) (insertEverywhere x ys)

permutations :: [a] -> [[a]]
permutations []     = [[]]
permutations (x:xs) = concatMap (insertEverywhere x) (permutations xs)

scanl1 :: (a -> a -> a) -> [a] -> [a]
scanl1 _ []     = []
scanl1 f (x:xs) = scanl f x xs

scanr1 :: (a -> a -> a) -> [a] -> [a]
scanr1 _ [] = []
scanr1 f xs =
  case reverse xs of
    []     -> []
    (l:rs) ->
      let go _   []     acc = acc
          go cur (a:as) acc = let nxt = f a cur in go nxt as (nxt : acc)
      in go l rs [l]

mapAccumL :: (acc -> x -> (acc, y)) -> acc -> [x] -> (acc, [y])
mapAccumL f s0 xs0 =
  let go s []     acc = (s, reverse acc)
      go s (x:xs) acc = let (s', y) = f s x in go s' xs (y : acc)
  in go s0 xs0 []

mapAccumR :: (acc -> x -> (acc, y)) -> acc -> [x] -> (acc, [y])
mapAccumR f s0 xs0 =
  let go s []     acc = (s, acc)
      go s (x:xs) acc = let (s', y) = f s x in go s' xs (y : acc)
  in go s0 (reverse xs0) []

unfoldr :: (b -> Maybe (a, b)) -> b -> [a]
unfoldr f b0 =
  let go b acc =
        case f b of
          Nothing     -> reverse acc
          Just (a, c) -> go c (a : acc)
  in go b0 []

dropWhileEnd :: (a -> Bool) -> [a] -> [a]
dropWhileEnd p xs =
  let n = abs (primListSpan xs)
  in if n /= 0 then
       let go i = if i < 0 then []
                  else if p (primPackedAt xs i) then go (i - 1)
                  else primListSlice xs 0 (i + 1)
       in go (n - 1)
     else reverse (dropWhile p (reverse xs))

stripPrefix :: Eq a => [a] -> [a] -> Maybe [a]
stripPrefix [] ys = Just ys
stripPrefix (x:xs) (y:ys)
  | x == y    = stripPrefix xs ys
  | otherwise = Nothing
stripPrefix _ [] = Nothing

groupBy :: (a -> a -> Bool) -> [a] -> [[a]]
groupBy eq xs0 =
  let go [] acc = reverse acc
      go (x:xs) acc =
        let (ys, zs) = span (eq x) xs
        in go zs ((x : ys) : acc)
  in go xs0 []

group :: Eq a => [a] -> [[a]]
group = groupBy (==)

inits :: [a] -> [[a]]
inits xs =
  let go []     cur acc = reverse (reverse cur : acc)
      go (a:as) cur acc = go as (a : cur) (reverse cur : acc)
  in go xs [] []

tails :: [a] -> [[a]]
tails []         = [[]]
tails xs@(_:as)  = xs : tails as

isPrefixOf :: Eq a => [a] -> [a] -> Bool
isPrefixOf []     _      = True
isPrefixOf _      []     = False
isPrefixOf (x:xs) (y:ys) = x == y && isPrefixOf xs ys

isSuffixOf :: Eq a => [a] -> [a] -> Bool
isSuffixOf xs ys = isPrefixOf (reverse xs) (reverse ys)

isInfixOf :: Eq a => [a] -> [a] -> Bool
isInfixOf needle haystack = any (isPrefixOf needle) (tails haystack)

find :: (a -> Bool) -> [a] -> Maybe a
find _ []     = Nothing
find p (x:xs) = if p x then Just x else find p xs

partition :: (a -> Bool) -> [a] -> ([a], [a])
partition p xs0 =
  let go []     ts fs = (reverse ts, reverse fs)
      go (x:xs) ts fs = if p x then go xs (x : ts) fs else go xs ts (x : fs)
  in go xs0 [] []

findIndex :: (a -> Bool) -> [a] -> Maybe Int
findIndex p xs0 =
  let go _ []     = Nothing
      go i (x:xs) = if p x then Just i else go (i + 1) xs
  in go 0 xs0

findIndices :: (a -> Bool) -> [a] -> [Int]
findIndices p xs0 =
  let go _ []     acc = reverse acc
      go i (x:xs) acc = go (i + 1) xs (if p x then i : acc else acc)
  in go 0 xs0 []

elemIndex :: Eq a => a -> [a] -> Maybe Int
elemIndex x = findIndex (== x)

elemIndices :: Eq a => a -> [a] -> [Int]
elemIndices x = findIndices (== x)

nubBy :: (a -> a -> Bool) -> [a] -> [a]
nubBy eq xs0 =
  let go []     seen = reverse seen
      go (x:xs) seen = if elemBy eq x seen then go xs seen else go xs (x : seen)
  in go xs0 []

nub :: Eq a => [a] -> [a]
nub = nubBy (==)

deleteBy :: (a -> a -> Bool) -> a -> [a] -> [a]
deleteBy eq x xs0 =
  let go []     acc = reverse acc
      go (y:ys) acc = if eq x y then reverse acc ++ ys else go ys (y : acc)
  in go xs0 []

delete :: Eq a => a -> [a] -> [a]
delete = deleteBy (==)

deleteFirstsBy :: (a -> a -> Bool) -> [a] -> [a] -> [a]
deleteFirstsBy eq = foldl (flip (deleteBy eq))

(\\) :: Eq a => [a] -> [a] -> [a]
(\\) = deleteFirstsBy (==)

unionBy :: (a -> a -> Bool) -> [a] -> [a] -> [a]
unionBy eq xs ys = xs ++ foldl (flip (deleteBy eq)) (nubBy eq ys) xs

union :: Eq a => [a] -> [a] -> [a]
union = unionBy (==)

intersectBy :: (a -> a -> Bool) -> [a] -> [a] -> [a]
intersectBy eq xs ys = filter (\x -> elemBy eq x ys) xs

intersect :: Eq a => [a] -> [a] -> [a]
intersect = intersectBy (==)

insertBy :: (a -> a -> Ordering) -> a -> [a] -> [a]
insertBy cmp x xs0 =
  let go []     acc = reverse (x : acc)
      go (y:ys) acc =
        case cmp x y of
          GT -> go ys (y : acc)
          _  -> reverse acc ++ (x : y : ys)
  in go xs0 []

insert :: Ord a => a -> [a] -> [a]
insert = insertBy compare

mergeBy :: (a -> a -> Ordering) -> [a] -> [a] -> [a]
mergeBy cmp xs0 ys0 =
  let go []     ys     acc = reverse acc ++ ys
      go xs     []     acc = reverse acc ++ xs
      go (x:xs) (y:ys) acc =
        case cmp x y of
          GT -> go (x:xs) ys (y : acc)
          _  -> go xs (y:ys) (x : acc)
  in go xs0 ys0 []

mergePairsBy :: (a -> a -> Ordering) -> [[a]] -> [[a]]
mergePairsBy cmp (a:b:rest) = mergeBy cmp a b : mergePairsBy cmp rest
mergePairsBy _   xs         = xs

mergeAllBy :: (a -> a -> Ordering) -> [[a]] -> [a]
mergeAllBy _   []   = []
mergeAllBy _   [xs] = xs
mergeAllBy cmp xss  = mergeAllBy cmp (mergePairsBy cmp xss)

sortBy :: (a -> a -> Ordering) -> [a] -> [a]
sortBy cmp xs = mergeAllBy cmp (map (\x -> [x]) xs)

sort :: Ord a => [a] -> [a]
sort = sortBy compare

sortOn :: Ord b => (a -> b) -> [a] -> [a]
sortOn f xs = map fst (sortBy (\(_, b1) (_, b2) -> compare b1 b2) (map (\x -> (x, f x)) xs))

maximumBy :: (a -> a -> Ordering) -> [a] -> a
maximumBy _   []     = panic "Data.List.maximumBy: empty list"
maximumBy cmp (x:xs) = foldl (\best y -> case cmp best y of { LT -> y; _ -> best }) x xs

minimumBy :: (a -> a -> Ordering) -> [a] -> a
minimumBy _   []     = panic "Data.List.minimumBy: empty list"
minimumBy cmp (x:xs) = foldl (\best y -> case cmp best y of { GT -> y; _ -> best }) x xs

genericLength :: Num i => [a] -> i
genericLength xs = fromIntegral (length xs)

genericTake :: Integral i => i -> [a] -> [a]
genericTake n xs = take (toInt n) xs

genericDrop :: Integral i => i -> [a] -> [a]
genericDrop n xs = drop (toInt n) xs

genericSplitAt :: Integral i => i -> [a] -> ([a], [a])
genericSplitAt n xs = splitAt (toInt n) xs

genericIndex :: Integral i => [a] -> i -> a
genericIndex xs n = xs !! toInt n

genericReplicate :: Integral i => i -> a -> [a]
genericReplicate n x = replicate (toInt n) x
