module Data.Trie
  ( Trie
  , empty
  , singleton
  , null
  , size
  , insert
  , delete
  , lookup
  , member
  , fromList
  , toList
  , submap
  , prefixMatches
  , keysWithPrefix
  , longestPrefix
  , union
  , mapValues
  ) where

import FastPrelude hiding (null, lookup)
import qualified Data.Map as M

-- Persistent prefix tree (Trie) indexed by Char keys, backed by Data.Map.
-- Ideal for autocomplete, IP/URL routing, dictionary lookup, and longest-prefix matching.

data Trie a = Trie (Maybe a) (M.Map Char (Trie a))

empty :: Trie a
empty = Trie Nothing M.empty

singleton :: String -> a -> Trie a
singleton k v = insert k v empty

null :: Trie a -> Bool
null (Trie Nothing cs) = M.null cs
null _                 = False

size :: Trie a -> Int
size (Trie mv cs) =
  let self = case mv of { Just _ -> 1; Nothing -> 0 }
  in foldl (\acc (_, sub) -> acc + size sub) self (M.toList cs)

insert :: String -> a -> Trie a -> Trie a
insert [] v (Trie _ cs) = Trie (Just v) cs
insert (c:rs) v (Trie mv cs) =
  let child = case M.lookup c cs of
                Just sub -> sub
                Nothing  -> empty
      child' = insert rs v child
  in Trie mv (M.insert c child' cs)

delete :: String -> Trie a -> Trie a
delete [] (Trie _ cs) = Trie Nothing cs
delete (c:rs) t@(Trie mv cs) =
  case M.lookup c cs of
    Nothing  -> t
    Just sub ->
      let sub' = delete rs sub
          cs'  = if null sub' then M.delete c cs else M.insert c sub' cs
      in Trie mv cs'

lookup :: String -> Trie a -> Maybe a
lookup [] (Trie mv _) = mv
lookup (c:rs) (Trie _ cs) =
  case M.lookup c cs of
    Nothing  -> Nothing
    Just sub -> lookup rs sub

member :: String -> Trie a -> Bool
member k t =
  case lookup k t of
    Just _  -> True
    Nothing -> False

submap :: String -> Trie a -> Trie a
submap [] t = t
submap (c:rs) (Trie _ cs) =
  case M.lookup c cs of
    Nothing  -> empty
    Just sub -> submap rs sub

collect :: String -> Trie a -> [(String, a)] -> [(String, a)]
collect revPfx (Trie mv cs) acc0 =
  let acc1 = case mv of
               Just v  -> (reverse revPfx, v) : acc0
               Nothing -> acc0
  in foldl (\acc (c, sub) -> collect (c : revPfx) sub acc) acc1 (M.toList cs)

toList :: Trie a -> [(String, a)]
toList t = reverse (collect [] t [])

fromList :: [(String, a)] -> Trie a
fromList xs = foldl (\t (k, v) -> insert k v t) empty xs

prefixMatches :: String -> Trie a -> [(String, a)]
prefixMatches pfx t =
  let sub = submap pfx t
      revPfx = reverse pfx
  in reverse (collect revPfx sub [])

keysWithPrefix :: String -> Trie a -> [String]
keysWithPrefix pfx t = map fst (prefixMatches pfx t)

longestPrefix :: String -> Trie a -> Maybe (String, a)
longestPrefix s0 t0 = go s0 [] t0 Nothing
  where
    go [] revPfx (Trie mv _) best =
      case mv of
        Just v  -> Just (reverse revPfx, v)
        Nothing -> best
    go (c:rs) revPfx (Trie mv cs) best =
      let best1 = case mv of
                    Just v  -> Just (reverse revPfx, v)
                    Nothing -> best
      in case M.lookup c cs of
           Nothing  -> best1
           Just sub -> go rs (c : revPfx) sub best1

union :: Trie a -> Trie a -> Trie a
union (Trie mv1 cs1) (Trie mv2 cs2) =
  let mv = case mv1 of { Just _ -> mv1; Nothing -> mv2 }
      cs = foldl (\m (c, sub2) ->
                    case M.lookup c m of
                      Just sub1 -> M.insert c (union sub1 sub2) m
                      Nothing   -> M.insert c sub2 m)
                 cs1 (M.toList cs2)
  in Trie mv cs

mapValues :: (a -> b) -> Trie a -> Trie b
mapValues f (Trie mv cs) =
  let mv' = case mv of { Just v -> Just (f v); Nothing -> Nothing }
      cs' = M.map (mapValues f) cs
  in Trie mv' cs'
