module FastPrelude where
import qualified Prelude()

infixr 9 .
infixl 7 *, /, `quot`, `rem`
infixl 6 +, -
infixr 5 ++
infix  4 ==, /=, <, <=, >, >=
infixr 3 &&
infixr 2 ||
infixl 1 >>=, >>
infixr 0 $

-- Core dialect types include Int, Float, Double, Bool, Str, Ref, lists and tuples.
type Char = Int

data World = World
newtype IO a = IO (World -> a)

data Maybe a = Nothing | Just a deriving (Eq, Ord, Show)
data Either a b = Left a | Right b deriving (Eq, Ord, Show)
data Ordering = LT | EQ | GT deriving (Eq, Ord, Show, Enum, Bounded)

unIO :: IO a -> World -> a
unIO (IO f) = f

fromString :: Str -> Str
fromString s = s

class Enum a where
  fromEnum :: a -> Int
  toEnum :: Int -> a
  succ, pred :: a -> a
  succ x = let n = fromEnum x in if n == maxBound then panic "succ out of range" else toEnum (n + 1)
  pred x = let n = fromEnum x in if n == minBound then panic "pred out of range" else toEnum (n - 1)

class Bounded a where
  minBound, maxBound :: a

enumFromTo :: Enum a => a -> a -> [a]
enumFromTo lo hi =
  let start = fromEnum lo
      end = fromEnum hi
      cap = end - start + 1
      go i acc = if i == start then reverse (primListSnoc cap acc lo)
                 else go (i - 1) (primListSnoc cap acc (toEnum i))
  in if end < start then [] else go end []

enumFromThenTo :: Enum a => a -> a -> a -> [a]
enumFromThenTo lo next hi =
  let start = fromEnum lo
      second = fromEnum next
      end = fromEnum hi
      step = second - start
      ascending = second >= start
      go cur acc =
        let after = cur + step
            acc1 = primListSnoc 0 acc (toEnum cur)
            more = if ascending then after > cur && after <= end else after < cur && after >= end
        in if more then go after acc1 else acc1
  in if (if ascending then start > end else start < end) then [] else go start []

class Num a where
  (+), (-), (*) :: a -> a -> a
  negate, abs :: a -> a
  fromInteger :: Int -> a

class Num a => Fractional a where
  (/) :: a -> a -> a
  fromDecimal :: Str -> a

class Eq a where
  (==), (/=) :: a -> a -> Bool
  x /= y = not (x == y)

class Eq a => Ord a where
  compare :: a -> a -> Ordering
  (<), (<=), (>), (>=) :: a -> a -> Bool
  compare x y = if x == y then EQ else if x <= y then LT else GT
  x <  y = case compare x y of { LT -> True; _ -> False }
  x <= y = case compare x y of { GT -> False; _ -> True }
  x >  y = case compare x y of { GT -> True; _ -> False }
  x >= y = case compare x y of { LT -> False; _ -> True }

class Show a where
  show :: a -> Str
  showPrec :: Int -> a -> Str
  showPrec _ x = show x

showParen :: Bool -> Str -> Str
showParen enclose s = if enclose then strConcat ["(", s, ")"] else s

showNumberPrec :: Int -> Str -> Str
showNumberPrec p s = showParen (p > 6 && strAt s 0 == '-') s

instance Show Int where
  show = showInt
  showPrec p x = showNumberPrec p (showInt x)

instance Show Float where
  show = showFloat
  showPrec p x = showNumberPrec p (showFloat x)

instance Show Double where
  show = showDouble
  showPrec p x = showNumberPrec p (showDouble x)

instance Bounded Int where
  minBound = -9223372036854775808
  maxBound = 9223372036854775807

instance Enum Int where
  fromEnum x = x
  toEnum x = x

instance Eq Str where
  (==) = strEq

instance Ord Str where
  compare = strCmp

instance Show Str where
  show s =
    let hex n = if n < 10 then '0' + n else 'a' + n - 10
        escape '"'  = "\\\""
        escape '\\' = "\\\\"
        escape '\n' = "\\n"
        escape '\r' = "\\r"
        escape '\t' = "\\t"
        escape c = if c >= 32 && c <= 126 then strFromChars [c]
                   else strFromChars ['\\', 'x', hex (c `quot` 16), hex (c `rem` 16), '\\', '&']
    in strConcat ("\"" : map escape (strToChars s) ++ ["\""])

instance Eq a => Eq [a] where
  (==) [] [] = True
  (==) (x:xs) (y:ys) = if x == y then xs == ys else False
  (==) _ _ = False

instance Ord a => Ord [a] where
  compare [] [] = EQ
  compare [] _ = LT
  compare _ [] = GT
  compare (x:xs) (y:ys) = case compare x y of { EQ -> compare xs ys; order -> order }

instance Show a => Show [a] where
  show [] = "[]"
  show (x:xs) = strConcat ("[" : show x : concatMap (\y -> [",", show y]) xs ++ ["]"])

instance Num Int where
  (+) = _primitive "+"
  (-) = _primitive "-"
  (*) = _primitive "*"
  negate = _primitive "neg"
  abs x = if x < 0 then negate x else x
  fromInteger = _primitive "fast.intIdentity"

instance Num Float where
  (+) = _primitive "fast.f32.add"
  (-) = _primitive "fast.f32.sub"
  (*) = _primitive "fast.f32.mul"
  negate = _primitive "fast.f32.neg"
  abs = _primitive "fast.f32.abs"
  fromInteger = _primitive "fast.f32.fromInt"

instance Num Double where
  (+) = _primitive "fast.f64.add"
  (-) = _primitive "fast.f64.sub"
  (*) = _primitive "fast.f64.mul"
  negate = _primitive "fast.f64.neg"
  abs = _primitive "fast.f64.abs"
  fromInteger = _primitive "fast.f64.fromInt"

instance Fractional Float where
  (/) = _primitive "fast.f32.div"
  fromDecimal = _primitive "fast.f32.parse"

instance Fractional Double where
  (/) = _primitive "fast.f64.div"
  fromDecimal = _primitive "fast.f64.parse"

instance Eq Int where
  (==) = _primitive "=="
  (/=) = _primitive "/="

instance Ord Int where
  (<)  = _primitive "<"
  (<=) = _primitive "<="
  (>)  = _primitive ">"
  (>=) = _primitive ">="

instance Eq Float where
  (==) = _primitive "fast.f32.oeq"
  (/=) = _primitive "fast.f32.une"

instance Ord Float where
  (<)  = _primitive "fast.f32.olt"
  (<=) = _primitive "fast.f32.ole"
  (>)  = _primitive "fast.f32.ogt"
  (>=) = _primitive "fast.f32.oge"

instance Eq Double where
  (==) = _primitive "fast.f64.oeq"
  (/=) = _primitive "fast.f64.une"

instance Ord Double where
  (<)  = _primitive "fast.f64.olt"
  (<=) = _primitive "fast.f64.ole"
  (>)  = _primitive "fast.f64.ogt"
  (>=) = _primitive "fast.f64.oge"

quot :: Int -> Int -> Int
quot = _primitive "quot"

rem :: Int -> Int -> Int
rem = _primitive "rem"

max :: Ord a => a -> a -> a
max x y = if x >= y then x else y

min :: Ord a => a -> a -> a
min x y = if x <= y then x else y

floatToDouble :: Float -> Double
floatToDouble = _primitive "fast.f64.convert"

doubleToFloat :: Double -> Float
doubleToFloat = _primitive "fast.f32.convert"

truncateFloat :: Float -> Int
truncateFloat = _primitive "fast.f32.truncate"

truncateDouble :: Double -> Int
truncateDouble = _primitive "fast.f64.truncate"

andI :: Int -> Int -> Int
andI = _primitive "fast.andI"

orI :: Int -> Int -> Int
orI = _primitive "fast.orI"

xorI :: Int -> Int -> Int
xorI = _primitive "fast.xorI"

shlI :: Int -> Int -> Int
shlI = _primitive "fast.shlI"

shrI :: Int -> Int -> Int
shrI = _primitive "fast.shrI"

-- Bool and basic combinators
(&&) :: Bool -> Bool -> Bool
True  && y = y
False && _ = False

(||) :: Bool -> Bool -> Bool
True  || _ = True
False || y = y

not :: Bool -> Bool
not True  = False
not False = True

otherwise :: Bool
otherwise = True

id :: a -> a
id x = x

const :: a -> b -> a
const x _ = x

(.) :: (b -> c) -> (a -> b) -> a -> c
(f . g) x = f (g x)

flip :: (a -> b -> c) -> b -> a -> c
flip f x y = f y x

($) :: (a -> b) -> a -> b
f $ x = f x

fst :: (a, b) -> a
fst (x, _) = x

snd :: (a, b) -> b
snd (_, y) = y

-- IO monad combinators
(>>=) :: IO a -> (a -> IO b) -> IO b
m >>= k = IO (\w -> unIO (k (unIO m w)) w)

(>>) :: IO a -> IO b -> IO b
m >> k = IO (\w -> let r = unIO m w in unIO k w)

return :: a -> IO a
return x = IO (\_ -> x)

mapM_ :: (a -> IO b) -> [a] -> IO ()
mapM_ f xs = IO (\w ->
  let go []     = ()
      go (a:as) = let r = unIO (f a) w in go as
  in go xs)

forM_ :: [a] -> (a -> IO b) -> IO ()
forM_ xs f = mapM_ f xs

when :: Bool -> IO () -> IO ()
when True  act = act
when False _   = return ()

unless :: Bool -> IO () -> IO ()
unless True  _   = return ()
unless False act = act

-- Char predicates (Char = Int)
ord :: Char -> Int
ord c = c

chr :: Int -> Char
chr n = n

isDigit :: Char -> Bool
isDigit c = c >= '0' && c <= '9'

isUpper :: Char -> Bool
isUpper c = c >= 'A' && c <= 'Z'

isLower :: Char -> Bool
isLower c = c >= 'a' && c <= 'z'

isAlpha :: Char -> Bool
isAlpha c = isUpper c || isLower c

isAlphaNum :: Char -> Bool
isAlphaNum c = isAlpha c || isDigit c

isSpace :: Char -> Bool
isSpace c = c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f'

-- Strings
strLen :: Str -> Int
strLen = _primitive "fast.strLen"

strAt :: Str -> Int -> Char
strAt = _primitive "fast.strAt"

strSlice :: Str -> Int -> Int -> Str
strSlice = _primitive "fast.strSlice"

strEq :: Str -> Str -> Bool
strEq = _primitive "fast.strEq"

primStrCmp :: Str -> Str -> Int
primStrCmp = _primitive "fast.strCmp"

strCmp :: Str -> Str -> Ordering
strCmp a b =
  let c = primStrCmp a b
  in if c < 0 then LT else if c > 0 then GT else EQ

strAppend :: Str -> Str -> Str
strAppend = _primitive "fast.strAppend"

showInt :: Int -> Str
showInt = _primitive "fast.showInt"

primStrAlloc :: Int -> Str
primStrAlloc = _primitive "fast.strAlloc"

primStrPoke :: Str -> Int -> Char -> Str
primStrPoke = _primitive "fast.strPoke"

primStrCopy :: Str -> Int -> Str -> Str
primStrCopy = _primitive "fast.strCopy"

strFromChars :: [Char] -> Str
strFromChars cs =
  let n  = length cs
      s0 = primStrAlloc n
      go []     _ s = s
      go (c:xs) i s = go xs (i + 1) (primStrPoke s i c)
  in go cs 0 s0

strToChars :: Str -> [Char]
strToChars s =
  let go i acc = if i < 0 then acc else go (i - 1) (strAt s i : acc)
  in go (strLen s - 1) []

strConcat :: [Str] -> Str
strConcat ss =
  let tot = foldl (\acc s -> acc + strLen s) 0 ss
      s0  = primStrAlloc tot
      go []     _   buf = buf
      go (x:xs) off buf = go xs (off + strLen x) (primStrCopy buf off x)
  in go ss 0 s0

strNull :: Str -> Bool
strNull s = strLen s == 0

-- Tail-recursive list operations
-- Append to a packed prefix. The optional initial capacity is in elements.
primListSnoc :: Int -> [a] -> a -> [a]
primListSnoc = _primitive "fast.listSnoc"

snoc :: [a] -> a -> [a]
snoc xs x = primListSnoc 0 xs x

-- A signed length for packed views, zero for ordinary cons cells and [].
primListSpan :: [a] -> Int
primListSpan = _primitive "fast.listSpan"

reverse :: [a] -> [a]
reverse = _primitive "fast.listReverse"

primPackedAt :: [a] -> Int -> a
primPackedAt = _primitive "fast.packedAt"

map :: (a -> b) -> [a] -> [b]
map f xs =
  let cap = abs (primListSpan xs)
  in foldl (\acc x -> primListSnoc cap acc (f x)) [] xs

filter :: (a -> Bool) -> [a] -> [a]
filter p xs = foldl (\acc x -> if p x then snoc acc x else acc) [] xs

foldl :: (b -> a -> b) -> b -> [a] -> b
foldl f z xs =
  let packed ys n i acc = if i == n then acc
                          else packed ys n (i + 1) (f acc (primPackedAt ys i))
      go acc ys = let n = abs (primListSpan ys)
                  in if n /= 0 then packed ys n 0 acc
                     else case ys of { [] -> acc; (a:as) -> go (f acc a) as }
  in go z xs

foldr :: (a -> b -> b) -> b -> [a] -> b
foldr f z xs = foldl (\acc x -> f x acc) z (reverse xs)

length :: [a] -> Int
length xs =
  let go ys n = let k = primListSpan ys
                in if k /= 0 then n + abs k
                   else case ys of { [] -> n; (_:as) -> go as (n + 1) }
  in go xs 0

(++) :: [a] -> [a] -> [a]
xs ++ ys =
  let go []     acc = acc
      go (a:as) acc = go as (a : acc)
  in go (reverse xs) ys

concat :: [[a]] -> [a]
concat xss =
  let pushAll []     acc = acc
      pushAll (a:as) acc = pushAll as (a : acc)
      go []       acc = reverse acc
      go (ys:yss) acc = go yss (pushAll ys acc)
  in go xss []

concatMap :: (a -> [b]) -> [a] -> [b]
concatMap f xs =
  let pushAll []     acc = acc
      pushAll (b:bs) acc = pushAll bs (b : acc)
      go []     acc = reverse acc
      go (a:as) acc = go as (pushAll (f a) acc)
  in go xs []

zip :: [a] -> [b] -> [(a, b)]
zip xs ys =
  let go []     _      acc = reverse acc
      go _      []     acc = reverse acc
      go (a:as) (b:bs) acc = go as bs ((a, b) : acc)
  in go xs ys []

zipWith :: (a -> b -> c) -> [a] -> [b] -> [c]
zipWith f xs ys =
  let go []     _      acc = reverse acc
      go _      []     acc = reverse acc
      go (a:as) (b:bs) acc = go as bs (f a b : acc)
  in go xs ys []

unzip :: [(a, b)] -> ([a], [b])
unzip ps =
  let go []          as bs = (reverse as, reverse bs)
      go ((a, b):xs) as bs = go xs (a : as) (b : bs)
  in go ps [] []

null :: [a] -> Bool
null []    = True
null (_:_) = False

head :: [a] -> a
head (a:_) = a
head []    = panic "head: empty list"

tail :: [a] -> [a]
tail (_:as) = as
tail []     = panic "tail: empty list"

last :: [a] -> a
last []     = panic "last: empty list"
last (a:as) =
  let go cur []     = cur
      go _   (x:xs) = go x xs
  in go a as

init :: [a] -> [a]
init []     = panic "init: empty list"
init (a:as) =
  let go _   []     acc = reverse acc
      go cur (x:xs) acc = go x xs (cur : acc)
  in go a as []

take :: Int -> [a] -> [a]
take n xs =
  let go k _      acc | k <= 0 = reverse acc
      go _ []     acc          = reverse acc
      go k (a:as) acc          = go (k - 1) as (a : acc)
  in go n xs []

drop :: Int -> [a] -> [a]
drop n xs =
  let go k ys     | k <= 0 = ys
      go _ []              = []
      go k (_:as)          = go (k - 1) as
  in go n xs

splitAt :: Int -> [a] -> ([a], [a])
splitAt n xs =
  let go k ys     acc | k <= 0 = (reverse acc, ys)
      go _ []     acc          = (reverse acc, [])
      go k (a:as) acc          = go (k - 1) as (a : acc)
  in go n xs []

span :: (a -> Bool) -> [a] -> ([a], [a])
span p xs =
  let go []     acc = (reverse acc, [])
      go (a:as) acc = if p a then go as (a : acc) else (reverse acc, a : as)
  in go xs []

takeWhile :: (a -> Bool) -> [a] -> [a]
takeWhile p xs =
  let go []     acc = reverse acc
      go (a:as) acc = if p a then go as (a : acc) else reverse acc
  in go xs []

dropWhile :: (a -> Bool) -> [a] -> [a]
dropWhile p xs =
  let go []     = []
      go (a:as) = if p a then go as else a : as
  in go xs

replicate :: Int -> a -> [a]
replicate n x =
  let go k acc = if k <= 0 then acc else go (k - 1) (primListSnoc n acc x)
  in go n []

sum :: Num a => [a] -> a
sum xs = foldl (+) 0 xs

and :: [Bool] -> Bool
and []     = True
and (b:bs) = if b then and bs else False

or :: [Bool] -> Bool
or []     = False
or (b:bs) = if b then True else or bs

any :: (a -> Bool) -> [a] -> Bool
any _ []     = False
any p (a:as) = if p a then True else any p as

all :: (a -> Bool) -> [a] -> Bool
all _ []     = True
all p (a:as) = if p a then all p as else False

elemBy :: (a -> a -> Bool) -> a -> [a] -> Bool
elemBy _  _ []     = False
elemBy eq x (a:as) = if eq x a then True else elemBy eq x as

lookupBy :: (k -> k -> Bool) -> k -> [(k, v)] -> Maybe v
lookupBy _  _ []          = Nothing
lookupBy eq k ((a, v):xs) = if eq k a then Just v else lookupBy eq k xs

-- IO primitives and helpers
primPrintInt :: Int -> World -> ()
primPrintInt = _primitive "fast.printInt"

printInt :: Int -> IO ()
printInt n = IO (\w -> primPrintInt n w)

printFloat :: Float -> IO ()
printFloat = _primitive "fast.f32.print"

printDouble :: Double -> IO ()
printDouble = _primitive "fast.f64.print"

readFloat :: IO Float
readFloat = _primitive "fast.f32.read"

readDouble :: IO Double
readDouble = _primitive "fast.f64.read"

showFloat :: Float -> Str
showFloat = _primitive "fast.f32.show"

showDouble :: Double -> Str
showDouble = _primitive "fast.f64.show"

primReadInt :: World -> Int
primReadInt = _primitive "fast.readInt"

readInt :: IO Int
readInt = IO (\w -> primReadInt w)

primPutStr :: Int -> Str -> World -> ()
primPutStr = _primitive "fast.putStr"

primPutInt :: Int -> Int -> World -> ()
primPutInt = _primitive "fast.putInt"

primPutChar :: Int -> Char -> World -> ()
primPutChar = _primitive "fast.putChar"

primFlush :: World -> ()
primFlush = _primitive "fast.flush"

primOpenOut :: Str -> World -> Int
primOpenOut = _primitive "fast.openOut"

primClose :: Int -> World -> ()
primClose = _primitive "fast.close"

primFileExists :: Str -> World -> Bool
primFileExists = _primitive "fast.fileExists"

primReadFile :: Str -> World -> Str
primReadFile = _primitive "fast.readFile"

primArgCount :: World -> Int
primArgCount = _primitive "fast.argCount"

primArgAt :: Int -> World -> Str
primArgAt = _primitive "fast.argAt"

primEnvHas :: Str -> World -> Bool
primEnvHas = _primitive "fast.envHas"

primEnvGet :: Str -> World -> Str
primEnvGet = _primitive "fast.envGet"

primProcReset :: World -> ()
primProcReset = _primitive "fast.procReset"

primProcArg :: Str -> World -> ()
primProcArg = _primitive "fast.procArg"

primProcRun :: World -> Int
primProcRun = _primitive "fast.procRun"

primExit :: Int -> World -> a
primExit = _primitive "fast.exit"

panic :: Str -> a
panic = _primitive "fast.panic"

putInt :: Int -> IO ()
putInt n = IO (\w -> primPutInt 1 n w)

putStr :: Str -> IO ()
putStr s = IO (\w -> primPutStr 1 s w)

putStrLn :: Str -> IO ()
putStrLn s = IO (\w -> let r = primPutStr 1 s w in primPutChar 1 '\n' w)

ePutStr :: Str -> IO ()
ePutStr s = IO (\w -> primPutStr 2 s w)

ePutStrLn :: Str -> IO ()
ePutStrLn s = IO (\w -> let r = primPutStr 2 s w in primPutChar 2 '\n' w)

putChar :: Char -> IO ()
putChar c = IO (\w -> primPutChar 1 c w)

hPutStr :: Int -> Str -> IO ()
hPutStr fd s = IO (\w -> primPutStr fd s w)

hPutStrLn :: Int -> Str -> IO ()
hPutStrLn fd s = IO (\w -> let r = primPutStr fd s w in primPutChar fd '\n' w)

hPutInt :: Int -> Int -> IO ()
hPutInt fd n = IO (\w -> primPutInt fd n w)

hClose :: Int -> IO ()
hClose fd = IO (\w -> primClose fd w)

openOut :: Str -> IO Int
openOut path = IO (\w -> primOpenOut path w)

fileExists :: Str -> IO Bool
fileExists path = IO (\w -> primFileExists path w)

readFile :: Str -> IO Str
readFile path = IO (\w -> primReadFile path w)

getArgs :: IO [Str]
getArgs = IO (\w ->
  let n = primArgCount w
      go i acc = if i < 1 then acc else go (i - 1) (primArgAt i w : acc)
  in go (n - 1) [])

getEnv :: Str -> IO (Maybe Str)
getEnv name = IO (\w ->
  if primEnvHas name w
  then Just (primEnvGet name w)
  else Nothing)

system :: [Str] -> IO Int
system args =
  IO (\w ->
    let r0 = primProcReset w
    in let feed []     = ()
           feed (a:as) = let r = primProcArg a w in feed as
       in let r1 = feed args
          in primProcRun w)

exitWith :: Int -> IO a
exitWith code = IO (\w -> primExit code w)

-- Explicit regions and mutable Refs (region-free contents only)
primWithRegion :: Int -> (World -> a) -> World -> a
primWithRegion = _primitive "fast.withRegion"

withRegion :: Int -> IO a -> IO a
withRegion cap (IO f) = IO (\w -> primWithRegion cap f w)

primNewRef :: a -> World -> Ref a
primNewRef = _primitive "fast.newRef"

primReadRef :: Ref a -> World -> a
primReadRef = _primitive "fast.readRef"

primWriteRef :: Ref a -> a -> World -> ()
primWriteRef = _primitive "fast.writeRef"

newRef :: a -> IO (Ref a)
newRef x = IO (\w -> primNewRef x w)

readRef :: Ref a -> IO a
readRef r = IO (\w -> primReadRef r w)

writeRef :: Ref a -> a -> IO ()
writeRef r x = IO (\w -> primWriteRef r x w)
