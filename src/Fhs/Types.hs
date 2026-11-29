module Fhs.Types where
import Fhs.Util
import Fhs.StrMap
import Fhs.IntMap
import Fhs.Syntax

-- =========================================================================
-- Core Types (Ty), TypeEnv, Unification, and MIR Types (MTy / Layout)
-- =========================================================================

data Ty
  = TCon Str [Ty]
  | TFun Ty Ty
  | TVar Str
  | TMeta Int

tyConInt, tyConBool, tyConUnit, tyConStr, tyConRef, tyConList, tyConWorld :: Str
tyConInt   = "Int"
tyConBool  = "Bool"
tyConUnit  = "()"
tyConStr   = "Str"
tyConRef   = "Ref"
tyConList  = "[]"
tyConWorld = "FastPrelude.World"

tyInt, tyBool, tyUnit, tyWorld, tyStr :: Ty
tyInt   = TCon tyConInt []
tyBool  = TCon tyConBool []
tyUnit  = TCon tyConUnit []
tyWorld = TCon tyConWorld []
tyStr   = TCon tyConStr []

tyEq :: Ty -> Ty -> Bool
tyEq (TCon c1 as1) (TCon c2 as2) = strEq c1 c2 && tyListEq as1 as2
tyEq (TFun a1 b1)  (TFun a2 b2)  = tyEq a1 a2 && tyEq b1 b2
tyEq (TVar a)      (TVar b)      = strEq a b
tyEq (TMeta a)     (TMeta b)     = a == b
tyEq _             _             = False

tyListEq :: [Ty] -> [Ty] -> Bool
tyListEq []     []     = True
tyListEq (x:xs) (y:ys) = tyEq x y && tyListEq xs ys
tyListEq _      _      = False

showTy :: Ty -> Str
showTy (TCon c [])   = c
showTy (TCon c args) = strConcat ["(", c, strConcat (map (\a -> strAppend " " (showTy a)) args), ")"]
showTy (TFun a b)    = strConcat ["(", showTy a, " -> ", showTy b, ")"]
showTy (TVar v)      = v
showTy (TMeta n)     = strAppend "?m" (showInt n)

tyArrows :: Ty -> ([Ty], Ty)
tyArrows (TFun a b) =
  let (as, r) = tyArrows b
  in (a : as, r)
tyArrows t = ([], t)

mkTFun :: [Ty] -> Ty -> Ty
mkTFun as r = foldr TFun r as

isFunTy :: Ty -> Bool
isFunTy (TFun _ _) = True
isFunTy _          = False

freeTyVarsTy :: Ty -> [Str]
freeTyVarsTy t =
  let go (TCon _ ts) acc = foldl (\a x -> go x a) acc ts
      go (TFun a b)  acc = go b (go a acc)
      go (TVar v)    acc = v : acc
      go (TMeta _)   acc = acc
  in nubStr (reverse (go t []))

freeMetasTy :: Ty -> [Int]
freeMetasTy t =
  let go (TCon _ ts) acc = foldl (\a x -> go x a) acc ts
      go (TFun a b)  acc = go b (go a acc)
      go (TVar _)    acc = acc
      go (TMeta n)   acc = n : acc
  in nubInt (reverse (go t []))

collectTConNames :: Ty -> [Str]
collectTConNames t =
  let go (TCon c ts) acc = foldl (\a x -> go x a) (c : acc) ts
      go (TFun a b)  acc = go b (go a acc)
      go (TVar _)    acc = acc
      go (TMeta _)   acc = acc
  in nubStr (reverse (go t []))

substTy :: [(Str, Ty)] -> Ty -> Ty
substTy [] t = t
substTy s  t =
  let go (TCon c ts) = TCon c (map go ts)
      go (TFun a b)  = TFun (go a) (go b)
      go (TVar v)    = case lookupStr v s of { Just ty -> ty; Nothing -> TVar v }
      go (TMeta n)   = TMeta n
  in go t

substMetaTy :: IntMap Ty -> Ty -> Ty
substMetaTy m t =
  let go (TCon c ts) = TCon c (map go ts)
      go (TFun a b)  = TFun (go a) (go b)
      go (TVar v)    = TVar v
      go (TMeta n)   = case imLookup n m of { Just ty -> ty; Nothing -> TMeta n }
  in go t

-- Convert renamed surface PType -> raw Ty
ptypeToTy :: PType -> Ty
ptypeToTy (PTVar _ v)    = TVar v
ptypeToTy (PTCon _ q)    = TCon (showQName q) []
ptypeToTy (PTFun _ a b)  = TFun (ptypeToTy a) (ptypeToTy b)
ptypeToTy (PTList _ a)   = TCon tyConList [ptypeToTy a]
ptypeToTy (PTTuple _ []) = tyUnit
ptypeToTy (PTTuple _ ts) = TCon (tupleConName (length ts)) (map ptypeToTy ts)
ptypeToTy pt@(PTApp loc _ _) =
  let peel (PTApp _ f a) acc = peel f (a : acc)
      peel h             acc = (h, acc)
      (hd, args) = peel pt []
  in case hd of
       PTVar l _ -> dieLoc l "higher-kinded type variables are not supported"
       PTCon l q ->
         let nm = showQName q
             targs = map ptypeToTy args
         in if strEq nm "->"
            then case targs of
                   [a, b] -> TFun a b
                   _      -> dieLoc l "partially applied (->) type constructor is not supported"
            else if strEq nm "()"
            then if null targs then tyUnit
                 else dieLoc l "unexpected arguments to unit type ()"
            else case getTupleArity nm of
                   Just n ->
                     if length targs == n
                     then TCon nm targs
                     else dieLoc l "partially applied tuple type constructor is not supported"
                   Nothing -> TCon nm targs
       _ -> dieLoc loc "unsupported type application"

-- Type synonyms & newtypes expansion
-- Derived newtypes have their own instance heads. Their representation is
-- expanded after instance selection. Other newtypes retain alias semantics.
data TypeEnv = TypeEnv (StrMap ([Str], Ty)) (StrMap ([Str], Ty)) (StrMap ([Str], Ty))

emptyTypeEnv :: TypeEnv
emptyTypeEnv = TypeEnv smEmpty smEmpty smEmpty

teSyns :: TypeEnv -> StrMap ([Str], Ty)
teSyns (TypeEnv s _ _) = s

teNewtypes :: TypeEnv -> StrMap ([Str], Ty)
teNewtypes (TypeEnv _ n _) = n

newtypeReps :: TypeEnv -> StrMap ([Str], Ty)
newtypeReps (TypeEnv _ _ r) = r

expandTy :: SLoc -> TypeEnv -> Ty -> Ty
expandTy loc env ty0 =
  let go depth t =
        if depth > 50 then dieLoc loc "recursive type synonym/newtype"
        else case t of
               TFun a b -> TFun (go depth a) (go depth b)
               TVar v   -> TVar v
               TMeta n  -> TMeta n
               TCon c args ->
                 let args' = map (go depth) args
                 in case smLookup c (teSyns env) of
                      Just (params, rhs) -> expandApp depth c params rhs args'
                      Nothing ->
                        case smLookup c (teNewtypes env) of
                          Just (params, rhs) -> expandApp depth c params rhs args'
                          Nothing            -> TCon c args'
      expandApp depth c params rhs args =
        let n = length params
        in if length args < n
           then dieLoc loc (strAppend "partially applied type synonym or newtype: " c)
           else
             let (used, extra) = splitAt n args
                 inst = substTy (zip params used) rhs
                 applied = applyExtra extra inst
             in go (depth + 1) applied
      applyExtra [] t = t
      applyExtra extra (TCon c bs) = TCon c (bs ++ extra)
      applyExtra _ _ = dieLoc loc "higher-kinded type application after synonym/newtype expansion is not supported"
  in go 0 ty0

data Pred = IsIn Str Ty
data Scheme = Scheme [Str] [Pred] Ty

showPred :: Pred -> Str
showPred (IsIn cls ty) = strConcat [cls, " ", showTy ty]

substPred :: [(Str, Ty)] -> Pred -> Pred
substPred sub (IsIn cls ty) = IsIn cls (substTy sub ty)

contextPreds :: [Str] -> [PConstraint] -> [Pred]
contextPreds vs = map (\(PConstraint loc cls v) ->
  if elemStr v vs then IsIn (showQName cls) (TVar v)
  else dieLoc loc (strAppend "ambiguous constraint variable: " v))

ptypeToScheme :: SLoc -> TypeEnv -> [PConstraint] -> PType -> Scheme
ptypeToScheme loc env ctx pt =
  let ty = expandTy loc env (ptypeToTy pt)
      vs = freeTyVarsTy ty
  in Scheme vs (contextPreds vs ctx) ty

-- =========================================================================
-- Unification
-- =========================================================================

type Subst = IntMap Ty

emptySubst :: Subst
emptySubst = imEmpty

applySubst :: Subst -> Ty -> Ty
applySubst s (TMeta n) =
  case imLookup n s of
    Just t  -> applySubst s t
    Nothing -> TMeta n
applySubst s (TCon c ts) = TCon c (map (applySubst s) ts)
applySubst s (TFun a b)  = TFun (applySubst s a) (applySubst s b)
applySubst _ (TVar v)    = TVar v

zonkTy :: Subst -> Ty -> Ty
zonkTy s (TMeta n) =
  case imLookup n s of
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

unify :: Ty -> Ty -> Subst -> Either Str Subst
unify t1 t2 s =
  let go (TMeta a) (TMeta b) st =
        if a == b then Right st else Right (imInsert a (TMeta b) st)
      go (TMeta a) t st =
        if occursMeta a t then Left (strConcat ["infinite type: ", showTy (TMeta a), " ~ ", showTy t])
        else Right (imInsert a t st)
      go t (TMeta b) st =
        if occursMeta b t then Left (strConcat ["infinite type: ", showTy t, " ~ ", showTy (TMeta b)])
        else Right (imInsert b t st)
      go (TVar a) (TVar b) st =
        if strEq a b then Right st
        else Left (strConcat [showTy (TVar a), " vs ", showTy (TVar b)])
      go (TFun a1 b1) (TFun a2 b2) st =
        case unify a1 a2 st of
          Left err  -> Left err
          Right st1 -> unify b1 b2 st1
      go (TCon c1 as1) (TCon c2 as2) st =
        if strEq c1 c2 && length as1 == length as2
        then unifyList as1 as2 st
        else Left (strConcat [showTy (TCon c1 as1), " vs ", showTy (TCon c2 as2)])
      go a b _ = Left (strConcat [showTy a, " vs ", showTy b])

      unifyList []     []     st = Right st
      unifyList (x:xs) (y:ys) st =
        case unify x y st of
          Left err  -> Left err
          Right st1 -> unifyList xs ys st1
      unifyList _ _ _ = Left "type argument count mismatch"
  in go (applySubst s t1) (applySubst s t2) s

-- =========================================================================
-- Constructor / Data info
-- =========================================================================

-- ConInfo name typeName tyVars tag fields allCons isNewtype
data ConInfo = ConInfo Str Str [Str] Int [Ty] [Str] Bool

ciName :: ConInfo -> Str
ciName (ConInfo n _ _ _ _ _ _) = n

ciType :: ConInfo -> Str
ciType (ConInfo _ t _ _ _ _ _) = t

ciTyVars :: ConInfo -> [Str]
ciTyVars (ConInfo _ _ vs _ _ _ _) = vs

ciTag :: ConInfo -> Int
ciTag (ConInfo _ _ _ tag _ _ _) = tag

ciFields :: ConInfo -> [Ty]
ciFields (ConInfo _ _ _ _ fs _ _) = fs

ciAll :: ConInfo -> [Str]
ciAll (ConInfo _ _ _ _ _ allCs _) = allCs

ciNewtype :: ConInfo -> Bool
ciNewtype (ConInfo _ _ _ _ _ _ nt) = nt

constructorType :: TypeEnv -> ConInfo -> [Ty] -> Ty
constructorType te ci ts =
  let fields = map (substTy (zip (ciTyVars ci) ts)) (ciFields ci)
      result = if ciNewtype ci && smMember (ciType ci) (teNewtypes te)
               then head fields else TCon (ciType ci) ts
  in mkTFun fields result

-- DataInfo tyVars cons loc isBoxed
data DataInfo = DataInfo [Str] [Str] SLoc Bool

diTyVars :: DataInfo -> [Str]
diTyVars (DataInfo vs _ _ _) = vs

diCons :: DataInfo -> [Str]
diCons (DataInfo _ cs _ _) = cs

diLoc :: DataInfo -> SLoc
diLoc (DataInfo _ _ l _) = l

diBoxed :: DataInfo -> Bool
diBoxed (DataInfo _ _ _ b) = b

-- =========================================================================
-- Monomorphic / MIR Types and Layouts
-- =========================================================================

data FPWidth = F32 | F64

fpBits :: FPWidth -> Int
fpBits F32 = 32
fpBits F64 = 64

otherWidth :: FPWidth -> FPWidth
otherWidth F32 = F64
otherWidth F64 = F32

data MTy
  = MInt
  | MFloat FPWidth
  | MBool
  | MUnit
  | MStr
  | MData Int
  | MList Int
  | MBox Int
  | MRef MTy

mtyEq :: MTy -> MTy -> Bool
mtyEq MInt      MInt      = True
mtyEq (MFloat a) (MFloat b) = fpBits a == fpBits b
mtyEq MBool     MBool     = True
mtyEq MUnit     MUnit     = True
mtyEq MStr      MStr      = True
mtyEq (MData a) (MData b) = a == b
mtyEq (MList a) (MList b) = a == b
mtyEq (MBox a)  (MBox b)  = a == b
mtyEq (MRef a)  (MRef b)  = mtyEq a b
mtyEq _         _         = False

-- Layout name cons isBoxed
data Layout = Layout Str [(Str, [MTy])] Bool

lyName :: Layout -> Str
lyName (Layout n _ _) = n

lyCons :: Layout -> [(Str, [MTy])]
lyCons (Layout _ cs _) = cs

lyBoxed :: Layout -> Bool
lyBoxed (Layout _ _ b) = b

-- The builtin [] and (:) have reserved constructor names.
listElement :: Layout -> Maybe MTy
listElement (Layout _ [(nil, []), (cons, [et, MList _])] True) =
  if strEq nil "[]" && strEq cons ":" then Just et else Nothing
listElement _ = Nothing

boxedLayoutTy :: Layout -> Int -> MTy
boxedLayoutTy ly i = case listElement ly of { Just _ -> MList i; Nothing -> MBox i }

boxedLayoutIndex :: MTy -> Int
boxedLayoutIndex (MBox i) = i
boxedLayoutIndex (MList i) = i
boxedLayoutIndex t = die (strAppend "expected a boxed layout: " (showMTy t))

isScalarMTy :: MTy -> Bool
isScalarMTy (MData _) = False
isScalarMTy _         = True

isRegionFree :: [Layout] -> MTy -> Bool
isRegionFree _  MInt      = True
isRegionFree _  (MFloat _) = True
isRegionFree _  MBool     = True
isRegionFree _  MUnit     = True
isRegionFree _  MStr      = False
isRegionFree _  (MList _) = False
isRegionFree _  (MBox _)  = False
isRegionFree _  (MRef _)  = False
isRegionFree ls (MData i) =
  all (\(_, fs) -> all (isRegionFree ls) fs) (lyCons (nth ls i))

showMTy :: MTy -> Str
showMTy MInt      = "i64"
showMTy (MFloat F32) = "f32"
showMTy (MFloat F64) = "f64"
showMTy MBool     = "bool"
showMTy MUnit     = "unit"
showMTy MStr      = "str"
showMTy (MData i) = strAppend "L" (showInt i)
showMTy (MList i) = strConcat ["list(L", showInt i, ")"]
showMTy (MBox i)  = strConcat ["box(L", showInt i, ")"]
showMTy (MRef t)  = strConcat ["ref(", showMTy t, ")"]

mtySize :: [Layout] -> MTy -> Int
mtySize _  MInt      = 8
mtySize _  (MFloat _) = 8  -- conservative aligned slot size, as for Bool
mtySize _  MBool     = 8
mtySize _  MUnit     = 8
mtySize _  MStr      = 16
mtySize _  (MList _) = 16
mtySize _  (MBox _)  = 8
mtySize _  (MRef _)  = 8
mtySize ls (MData i) = layoutSize ls i

layoutSize :: [Layout] -> Int -> Int
layoutSize ls i =
  let ly = nth ls i
      fieldsBytes = sum (map (\(_, fs) -> sum (map (mtySize ls) fs)) (lyCons ly))
  in 8 + fieldsBytes

-- One description drives primitive validation and LLVM instruction selection.
data FPOp = FPBinary Str | FPCompare Str | FPNeg | FPAbs | FPFromInt | FPConvert
          | FPTruncate | FPParse | FPRead | FPPrint | FPShow

floatPrim :: Str -> Maybe (FPWidth, FPOp)
floatPrim p =
  let op w =
        let name = strDrop 9 p
            found instr = Just (w, instr)
        in if strEq name "add" then found (FPBinary "fadd")
           else if strEq name "sub" then found (FPBinary "fsub")
           else if strEq name "mul" then found (FPBinary "fmul")
           else if strEq name "div" then found (FPBinary "fdiv")
           else if elemStr name ["oeq", "une", "olt", "ole", "ogt", "oge"] then found (FPCompare name)
           else if strEq name "neg" then found FPNeg
           else if strEq name "abs" then found FPAbs
           else if strEq name "fromInt" then found FPFromInt
           else if strEq name "convert" then found FPConvert
           else if strEq name "truncate" then found FPTruncate
           else if strEq name "parse" then found FPParse
           else if strEq name "read" then found FPRead
           else if strEq name "print" then found FPPrint
           else if strEq name "show" then found FPShow
           else Nothing
  in if strStartsWith "fast.f32." p then op F32
     else if strStartsWith "fast.f64." p then op F64 else Nothing

floatPrimSig :: FPWidth -> FPOp -> ([MTy], MTy)
floatPrimSig w op =
  let t = MFloat w
  in case op of
       FPBinary _  -> ([t, t], t)
       FPCompare _ -> ([t, t], MBool)
       FPNeg       -> ([t], t)
       FPAbs       -> ([t], t)
       FPFromInt   -> ([MInt], t)
       FPConvert   -> ([MFloat (otherWidth w)], t)
       FPTruncate  -> ([t], MInt)
       FPParse     -> ([MStr], t)
       FPRead      -> ([MUnit], t)
       FPPrint     -> ([t, MUnit], MUnit)
       FPShow      -> ([t], MStr)
