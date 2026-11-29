module FastHs.Ty(
  Ty(..),
  showTy,
  tyInt, tyBool, tyUnit, tyWorld, tyStr,
  identListCon, identStrCon, identRefCon,
  tyArrows, mkTFun, isFunTy,
  freeTyVarsTy, collectTConIdents,
  substTy,
  TypeEnv(..), emptyTypeEnv,
  rawETypeToTy,
  expandTy,
  etypeToScheme,
  Subst, emptySubst, applySubst, zonkTy, unify,
  MTy(..), Layout(..),
  isScalarMTy, isRegionFree, showMTy,
  mtySize, layoutSize,
  ) where
import Data.List(nub)
import Data.Maybe(fromMaybe)
import qualified Mhs.IntMap as IM
import MicroHs.Error(mhsErrorLoc)
import MicroHs.Expr(Expr(..), EType, Listish(..), IdKind(..), idKindIdent, getArrow, getImplies, tupleConstr, getTupleConstr, getSLoc)
import MicroHs.Ident
import qualified MicroHs.IdentMap as M

data Ty
  = TCon Ident [Ty]
  | TFun Ty Ty
  | TVar Ident
  | TMeta Int
  deriving (Eq, Show)

showTy :: Ty -> String
showTy (TCon c [])   = unIdent c
showTy (TCon c args) = "(" ++ unIdent c ++ concatMap (\a -> " " ++ showTy a) args ++ ")"
showTy (TFun a b)    = "(" ++ showTy a ++ " -> " ++ showTy b ++ ")"
showTy (TVar v)      = unIdent v
showTy (TMeta n)     = "?m" ++ show n

identListCon, identStrCon, identRefCon :: Ident
identListCon = mkIdent "Data.List_Type.[]"
identStrCon  = mkIdent "FastPrelude.Str"
identRefCon  = mkIdent "FastPrelude.Ref"

tyInt, tyBool, tyUnit, tyWorld, tyStr :: Ty
tyInt   = TCon (mkIdent "Primitives.Int") []
tyBool  = TCon (mkIdent "Data.Bool_Type.Bool") []
tyUnit  = TCon (mkIdent "()") []
tyWorld = TCon (mkIdent "FastPrelude.World") []
tyStr   = TCon identStrCon []

tyArrows :: Ty -> ([Ty], Ty)
tyArrows (TFun a b) = let (as, r) = tyArrows b in (a : as, r)
tyArrows t          = ([], t)

mkTFun :: [Ty] -> Ty -> Ty
mkTFun as r = foldr TFun r as

isFunTy :: Ty -> Bool
isFunTy (TFun _ _) = True
isFunTy _          = False

freeTyVarsTy :: Ty -> [Ident]
freeTyVarsTy = nub . go
  where
    go (TCon _ ts) = concatMap go ts
    go (TFun a b)  = go a ++ go b
    go (TVar v)    = [v]
    go (TMeta _)   = []

collectTConIdents :: Ty -> [Ident]
collectTConIdents = nub . go
  where
    go (TCon c ts) = c : concatMap go ts
    go (TFun a b)  = go a ++ go b
    go (TVar _)    = []
    go (TMeta _)   = []

substTy :: [(Ident, Ty)] -> Ty -> Ty
substTy [] t = t
substTy s  t = go t
  where
    go (TCon c ts) = TCon c (map go ts)
    go (TFun a b)  = TFun (go a) (go b)
    go (TVar v)    = fromMaybe (TVar v) (lookup v s)
    go (TMeta n)   = TMeta n

data TypeEnv = TypeEnv {
  teSyns     :: M.Map ([Ident], Ty),
  teNewtypes :: M.Map ([Ident], Ty)
  }

emptyTypeEnv :: TypeEnv
emptyTypeEnv = TypeEnv M.empty M.empty

rawETypeToScheme :: EType -> ([Ident], Ty)
rawETypeToScheme (EForall _ vs t) =
  let (vs', ty) = rawETypeToScheme t
  in (map idKindIdent vs ++ vs', ty)
rawETypeToScheme t = ([], rawETypeToTy t)

rawETypeToTy :: EType -> Ty
rawETypeToTy t
  | Just (_, _) <- getImplies t =
      mhsErrorLoc (getSLoc t) "type classes are not supported"
  | Just (a, b) <- getArrow t =
      TFun (rawETypeToTy a) (rawETypeToTy b)
rawETypeToTy (EForall _ _ t) = rawETypeToTy t
rawETypeToTy (EParen t) = rawETypeToTy t
rawETypeToTy (ETuple ts) =
  let n = length ts
  in TCon (tupleConstr noSLoc n) (map rawETypeToTy ts)
rawETypeToTy (EListish (LList [et])) =
  TCon identListCon [rawETypeToTy et]
rawETypeToTy e@(EListish _) =
  mhsErrorLoc (getSLoc e) ("unsupported list type syntax: " ++ show e)
rawETypeToTy e =
  let (hd, args) = peelApp e []
  in case hd of
       EVar i
         | isTypeVarIdent i ->
             if null args
             then TVar i
             else mhsErrorLoc (getSLoc i) "higher-kinded type variables are not supported"
         | unIdent i == "[]" || unIdent i == "Data.List_Type.[]" ->
             TCon identListCon (map rawETypeToTy args)
         | otherwise ->
             case getTupleConstr i of
               Just 0 ->
                 if null args
                 then tyUnit
                 else mhsErrorLoc (getSLoc i) "unexpected arguments to unit type ()"
               Just n ->
                 if length args == n
                 then TCon (tupleConstr noSLoc n) (map rawETypeToTy args)
                 else mhsErrorLoc (getSLoc i) "partially applied tuple type constructor is not supported"
               Nothing ->
                 TCon i (map rawETypeToTy args)
       ETuple ts | null args ->
         let n = length ts
         in TCon (tupleConstr noSLoc n) (map rawETypeToTy ts)
       EListish (LList [et]) | null args ->
         TCon identListCon [rawETypeToTy et]
       _ ->
         mhsErrorLoc (getSLoc e) $ "unsupported type form: " ++ show e

peelApp :: Expr -> [Expr] -> (Expr, [Expr])
peelApp (EApp f a) acc = peelApp f (a : acc)
peelApp (EParen e) acc = peelApp e acc
peelApp e          acc = (e, acc)

isTypeVarIdent :: Ident -> Bool
isTypeVarIdent i =
  case unIdent i of
    []    -> False
    (c:_) -> isLower_ c

expandTy :: SLoc -> TypeEnv -> Ty -> Ty
expandTy loc env = go 0
  where
    go :: Int -> Ty -> Ty
    go depth _ | depth > 50 =
      mhsErrorLoc loc "recursive type synonym/newtype"
    go depth (TFun a b) = TFun (go depth a) (go depth b)
    go _     (TVar v)   = TVar v
    go _     (TMeta n)  = TMeta n
    go depth (TCon c args) =
      let args' = map (go depth) args
      in case M.lookup c (teSyns env) of
           Just (params, rhs) -> expandApp depth c params rhs args'
           Nothing ->
             case M.lookup c (teNewtypes env) of
               Just (params, rhs) -> expandApp depth c params rhs args'
               Nothing -> TCon c args'

    expandApp :: Int -> Ident -> [Ident] -> Ty -> [Ty] -> Ty
    expandApp depth c params rhs args =
      let n = length params
      in if length args < n
         then mhsErrorLoc loc $ "partially applied type synonym or newtype: " ++ showIdent c
         else
           let (used, extra) = splitAt n args
               inst = substTy (zip params used) rhs
               applied = applyExtra extra inst
           in go (depth + 1) applied

    applyExtra :: [Ty] -> Ty -> Ty
    applyExtra [] t = t
    applyExtra extra (TCon c bs) = TCon c (bs ++ extra)
    applyExtra _ _ = mhsErrorLoc loc "higher-kinded type application after synonym/newtype expansion is not supported"

etypeToScheme :: SLoc -> TypeEnv -> EType -> ([Ident], Ty)
etypeToScheme loc env et =
  let (fvs, raw) = rawETypeToScheme et
      ty = expandTy loc env raw
      allFvs = nub (fvs ++ freeTyVarsTy ty)
  in (allFvs, ty)

-- Unification
type Subst = IM.IntMap Ty

emptySubst :: Subst
emptySubst = IM.empty

applySubst :: Subst -> Ty -> Ty
applySubst s (TMeta n) =
  case IM.lookup n s of
    Just t  -> applySubst s t
    Nothing -> TMeta n
applySubst s (TCon c ts) = TCon c (map (applySubst s) ts)
applySubst s (TFun a b)  = TFun (applySubst s a) (applySubst s b)
applySubst _ (TVar v)    = TVar v

zonkTy :: Subst -> Ty -> Ty
zonkTy s (TMeta n) =
  case IM.lookup n s of
    Just t  -> zonkTy s t
    Nothing -> tyUnit
zonkTy s (TCon c ts) = TCon c (map (zonkTy s) ts)
zonkTy s (TFun a b)  = TFun (zonkTy s a) (zonkTy s b)
zonkTy _ (TVar v)    = TVar v

occursMeta :: Int -> Ty -> Bool
occursMeta n (TMeta m)   = n == m
occursMeta n (TCon _ ts) = any (occursMeta n) ts
occursMeta n (TFun a b)  = occursMeta n a || occursMeta n b
occursMeta _ (TVar _)    = False

unify :: Ty -> Ty -> Subst -> Either String Subst
unify t1 t2 s = go (applySubst s t1) (applySubst s t2) s
  where
    go (TMeta a) (TMeta b) st
      | a == b    = Right st
      | otherwise = Right (IM.insert a (TMeta b) st)
    go (TMeta a) t st
      | occursMeta a t = Left ("infinite type: " ++ showTy (TMeta a) ++ " ~ " ++ showTy t)
      | otherwise      = Right (IM.insert a t st)
    go t (TMeta b) st
      | occursMeta b t = Left ("infinite type: " ++ showTy t ++ " ~ " ++ showTy (TMeta b))
      | otherwise      = Right (IM.insert b t st)
    go (TVar a) (TVar b) st
      | a == b    = Right st
      | otherwise = Left (showTy (TVar a) ++ " vs " ++ showTy (TVar b))
    go (TFun a1 b1) (TFun a2 b2) st = do
      st1 <- unify a1 a2 st
      unify b1 b2 st1
    go (TCon c1 as1) (TCon c2 as2) st
      | c1 == c2 && length as1 == length as2 = unifyList as1 as2 st
      | otherwise = Left (showTy (TCon c1 as1) ++ " vs " ++ showTy (TCon c2 as2))
    go a b _ = Left (showTy a ++ " vs " ++ showTy b)

    unifyList [] [] st = Right st
    unifyList (x:xs) (y:ys) st = do
      st1 <- unify x y st
      unifyList xs ys st1
    unifyList _ _ _ = Left "type argument count mismatch"

-- Monomorphic / MIR types and layouts
data MTy
  = MInt
  | MBool
  | MUnit
  | MStr
  | MData Int
  | MBox Int
  | MRef MTy
  deriving (Eq, Show)

data Layout = Layout {
  lyName  :: String,
  lyCons  :: [(String, [MTy])],
  lyBoxed :: Bool
  } deriving (Eq, Show)

isScalarMTy :: MTy -> Bool
isScalarMTy (MData _) = False
isScalarMTy _         = True

isRegionFree :: [Layout] -> MTy -> Bool
isRegionFree _  MInt      = True
isRegionFree _  MBool     = True
isRegionFree _  MUnit     = True
isRegionFree _  MStr      = False
isRegionFree _  (MBox _)  = False
isRegionFree _  (MRef _)  = False
isRegionFree ls (MData i) =
  all (all (isRegionFree ls) . snd) (lyCons (ls !! i))

showMTy :: MTy -> String
showMTy MInt      = "i64"
showMTy MBool     = "bool"
showMTy MUnit     = "unit"
showMTy MStr      = "str"
showMTy (MData i) = "L" ++ show i
showMTy (MBox i)  = "box(L" ++ show i ++ ")"
showMTy (MRef t)  = "ref(" ++ showMTy t ++ ")"

mtySize :: [Layout] -> MTy -> Int
mtySize _  MInt      = 8
mtySize _  MBool     = 8
mtySize _  MUnit     = 8
mtySize _  MStr      = 16
mtySize _  (MBox _)  = 8
mtySize _  (MRef _)  = 8
mtySize ls (MData i) = layoutSize ls i

layoutSize :: [Layout] -> Int -> Int
layoutSize ls i =
  let ly = ls !! i
      fieldsBytes = sum [ mtySize ls f | (_, fs) <- lyCons ly, f <- fs ]
  in 8 + fieldsBytes
