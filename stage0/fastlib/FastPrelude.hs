module FastPrelude(module FastPrelude, Int, Bool(..)) where
import qualified Prelude()
import Primitives(
  Int,
  primIntAdd, primIntSub, primIntMul, primIntQuot, primIntRem, primIntNeg,
  primIntEQ, primIntNE, primIntLT, primIntLE, primIntGT, primIntGE
  )
import Data.Bool_Type(Bool(..))

infixr 9 .
infixl 7 *, `quot`, `rem`
infixl 6 +, -
infix  4 ==, /=, <, <=, >, >=
infixr 3 &&
infixr 2 ||
infixl 1 >>=, >>
infixr 0 $

data World = World deriving ()
newtype IO a = IO (World -> a) deriving ()

unIO :: IO a -> World -> a
unIO (IO f) = f

fromInteger :: Int -> Int
fromInteger x = x

negate :: Int -> Int
negate = primIntNeg

(+) :: Int -> Int -> Int
(+) = primIntAdd

(-) :: Int -> Int -> Int
(-) = primIntSub

(*) :: Int -> Int -> Int
(*) = primIntMul

quot :: Int -> Int -> Int
quot = primIntQuot

rem :: Int -> Int -> Int
rem = primIntRem

(==) :: Int -> Int -> Bool
(==) = primIntEQ

(/=) :: Int -> Int -> Bool
(/=) = primIntNE

(<) :: Int -> Int -> Bool
(<) = primIntLT

(<=) :: Int -> Int -> Bool
(<=) = primIntLE

(>) :: Int -> Int -> Bool
(>) = primIntGT

(>=) :: Int -> Int -> Bool
(>=) = primIntGE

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

max :: Int -> Int -> Int
max x y = if x >= y then x else y

min :: Int -> Int -> Int
min x y = if x <= y then x else y

(>>=) :: IO a -> (a -> IO b) -> IO b
m >>= k = IO (\w -> unIO (k (unIO m w)) w)

(>>) :: IO a -> IO b -> IO b
m >> k = IO (\w -> let r = unIO m w in unIO k w)

return :: a -> IO a
return x = IO (\_ -> x)

primPrintInt :: Int -> World -> ()
primPrintInt = _primitive "fast.printInt"

printInt :: Int -> IO ()
printInt n = IO (\w -> primPrintInt n w)

primReadInt :: World -> Int
primReadInt = _primitive "fast.readInt"

readInt :: IO Int
readInt = IO (\w -> primReadInt w)
