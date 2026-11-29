module Fhs.Spec where
import Fhs.Util
import Fhs.StrMap
import Fhs.Types
import Fhs.Classes
import Fhs.Desugar
import Fhs.Infer

-- =========================================================================
-- First-Order Specialized IR
-- =========================================================================

type FVar = (Str, MTy)

data Atom
  = AVar FVar
  | AInt Int
  | AFloat FPWidth Int
  | ABool Bool
  | AUnit
  | AStr Str

data FExp
  = FAtom Atom
  | FCall Str [Atom]
  | FPrim Str [Atom]
  | FCon MTy Int [Atom]
  | FAlloc MTy Int [Atom]
  | FConstCell MTy Int
  | FRegion Atom FExp
  | FLet FVar FExp FExp
  | FIf Atom FExp FExp
  | FCase Atom [(Int, [FVar], FExp)] (Maybe FExp)
  | FTrap Str
  | FPanic Atom
  | FExit Atom

-- FFun name params retTy inRegion body
data FFun = FFun Str [FVar] MTy Bool FExp

ffName :: FFun -> Str
ffName (FFun n _ _ _ _) = n

ffParams :: FFun -> [FVar]
ffParams (FFun _ ps _ _ _) = ps

ffRet :: FFun -> MTy
ffRet (FFun _ _ r _ _) = r

ffInRegion :: FFun -> Bool
ffInRegion (FFun _ _ _ ir _) = ir

ffBody :: FFun -> FExp
ffBody (FFun _ _ _ _ b) = b

-- FProg layouts funs mainName
data FProg = FProg [Layout] [FFun] Str

fpLayouts :: FProg -> [Layout]
fpLayouts (FProg ls _ _) = ls

fpFuns :: FProg -> [FFun]
fpFuns (FProg _ fs _) = fs

fpMain :: FProg -> Str
fpMain (FProg _ _ m) = m

atomMTy :: Atom -> MTy
atomMTy (AVar (_, t)) = t
atomMTy (AInt _)      = MInt
atomMTy (AFloat w _)  = MFloat w
atomMTy (ABool _)     = MBool
atomMTy AUnit         = MUnit
atomMTy (AStr _)      = MStr

-- =========================================================================
-- Compile-time Values & Closures
-- =========================================================================

data Val
  = VAtom Atom
  | VClo Clo

data Clo = Clo Head [Val]

-- LamGroup uid loc names lams
data LamGroup = LamGroup Int SLoc [Str] [Exp]

lgUid :: LamGroup -> Int
lgUid (LamGroup u _ _ _) = u

lgLoc :: LamGroup -> SLoc
lgLoc (LamGroup _ l _ _) = l

lgNames :: LamGroup -> [Str]
lgNames (LamGroup _ _ ns _) = ns

lgLams :: LamGroup -> [Exp]
lgLams (LamGroup _ _ _ ls) = ls

data Head
  = HGlobal Str [Ty]
  | HCon Str [Ty]
  | HPrim Str Ty SLoc
  | HLam LamGroup Int [Ty] [(Str, Val)]

-- Env vars outerTys inRegion
data Env = Env [(Str, Val)] [Ty] Bool

envVars :: Env -> [(Str, Val)]
envVars (Env vs _ _) = vs

envOuterTys :: Env -> [Ty]
envOuterTys (Env _ ts _) = ts

envInRegion :: Env -> Bool
envInRegion (Env _ _ ir) = ir

extendEnv :: Str -> Val -> Env -> Env
extendEnv x v (Env vs ts ir) = Env ((x, v) : vs) ts ir

setInRegion :: Bool -> Env -> Env
setInRegion ir (Env vs ts _) = Env vs ts ir

-- SpecState coreProg layouts layoutMap dataStack memo headCounts funs nextFun nextVar nextEtaUid
data SpecState = SpecState
  CoreProg
  [Layout]
  (StrMap Int)
  [Str]
  (StrMap Str)
  (StrMap Int)
  [FFun]
  Int
  Int
  Int

spCore :: SpecState -> CoreProg
spCore (SpecState cp _ _ _ _ _ _ _ _ _) = cp

spTables :: SpecState -> Tables
spTables st = cpTables (spCore st)

spLayouts :: SpecState -> [Layout]
spLayouts (SpecState _ ls _ _ _ _ _ _ _ _) = ls

spLayoutMap :: SpecState -> StrMap Int
spLayoutMap (SpecState _ _ lm _ _ _ _ _ _ _) = lm

spDataStack :: SpecState -> [Str]
spDataStack (SpecState _ _ _ ds _ _ _ _ _ _) = ds

spMemo :: SpecState -> StrMap Str
spMemo (SpecState _ _ _ _ m _ _ _ _ _) = m

spHeadCounts :: SpecState -> StrMap Int
spHeadCounts (SpecState _ _ _ _ _ hc _ _ _ _) = hc

spFuns :: SpecState -> [FFun]
spFuns (SpecState _ _ _ _ _ _ fs _ _ _) = fs

spNextFun :: SpecState -> Int
spNextFun (SpecState _ _ _ _ _ _ _ nf _ _) = nf

-- =========================================================================
-- Supported Primitives & Limits
-- =========================================================================

isSupportedPrim :: Str -> Bool
isSupportedPrim p =
  strEq p "+" || strEq p "-" || strEq p "*" || strEq p "quot" || strEq p "rem" || strEq p "neg" ||
  strEq p "==" || strEq p "/=" || strEq p "<" || strEq p "<=" || strEq p ">" || strEq p ">=" ||
  strEq p "fast.andI" || strEq p "fast.orI" || strEq p "fast.xorI" || strEq p "fast.shlI" || strEq p "fast.shrI" ||
  strEq p "fast.strLen" || strEq p "fast.strAt" || strEq p "fast.strSlice" || strEq p "fast.strEq" || strEq p "fast.strCmp" ||
  strEq p "fast.strAppend" || strEq p "fast.showInt" || strEq p "fast.strAlloc" || strEq p "fast.strPoke" || strEq p "fast.strCopy" ||
  strEq p "fast.listSnoc" || strEq p "fast.listReverse" || strEq p "fast.listSpan" || strEq p "fast.packedAt" ||
  strEq p "fast.printInt" || strEq p "fast.readInt" ||
  strEq p "fast.putStr" || strEq p "fast.putInt" || strEq p "fast.putChar" || strEq p "fast.flush" ||
  strEq p "fast.openOut" || strEq p "fast.close" || strEq p "fast.fileExists" || strEq p "fast.readFile" ||
  strEq p "fast.hostPlatform" || strEq p "fast.argCount" || strEq p "fast.argAt" || strEq p "fast.envHas" || strEq p "fast.envGet" ||
  strEq p "fast.procReset" || strEq p "fast.procArg" || strEq p "fast.procRun" ||
  strEq p "fast.exit" || strEq p "fast.panic" ||
  strEq p "fast.withRegion" || strEq p "fast.newRef" || strEq p "fast.readRef" || strEq p "fast.writeRef" ||
  strEq p "fast.decimalBits" || (case floatPrim p of { Just _ -> True; Nothing -> False })

isAllocPrim :: Str -> Bool
isAllocPrim p =
  strEq p "fast.listSnoc" || strEq p "fast.listReverse" ||
  strEq p "fast.strAppend" || strEq p "fast.showInt" || strEq p "fast.strAlloc" ||
  strEq p "fast.readFile"  || strEq p "fast.newRef" || strEq p "fast.f32.show" || strEq p "fast.f64.show"

maxInstancesPerHead :: Int
maxInstancesPerHead = 5000

maxTotalInstances :: Int
maxTotalInstances = 1000000

maxShapeDepth :: Int
maxShapeDepth = 30

maxDataDepth :: Int
maxDataDepth = 30

-- =========================================================================
-- Entry Point
-- =========================================================================

specializeProgram :: CoreProg -> Str -> FProg
specializeProgram cprog mainMod =
  let st0 = SpecState cprog [] smEmpty [] smEmpty smEmpty [] 0 0 (-1)
      (mainFn, st1) = specMain mainMod st0
  in FProg (spLayouts st1) (reverse (spFuns st1)) mainFn

specMain :: Str -> SpecState -> (Str, SpecState)
specMain mainMod st =
  let tbl = spTables st
      mainId = qualName mainMod "main"
  in case lookupSig tbl mainId of
       Nothing -> die (strConcat ["module ", mainMod, " does not define main"])
       Just (Scheme tvs _ sigTy) ->
         if not (null tvs) || not (tyEq sigTy (TFun tyWorld tyUnit))
         then die (strAppend "main must have type IO (), got: " (showTy sigTy))
         else
           let (res, st1) = callInst False (HGlobal mainId []) [VAtom AUnit] st
           in case res of
                FCall fn _ -> (fn, st1)
                _          -> die "internal error: main specialization did not produce call"

freshFVar :: Str -> MTy -> SpecState -> (FVar, SpecState)
freshFVar hint ty (SpecState cp ls lm ds memo hc fs nf nv ne) =
  ((strConcat [sanitizeId hint, "_", showInt nv], ty),
   SpecState cp ls lm ds memo hc fs nf (nv + 1) ne)

freshEtaUid :: SpecState -> (Int, SpecState)
freshEtaUid (SpecState cp ls lm ds memo hc fs nf nv ne) =
  (ne, SpecState cp ls lm ds memo hc fs nf nv (ne - 1))

-- =========================================================================
-- Monomorphic Type Representation & Layout Registration
-- =========================================================================

mtyOf :: SLoc -> Ty -> SpecState -> (MTy, SpecState)
mtyOf loc ty st =
  case ty of
    TCon c [] ->
      if strEq c tyConInt then (MInt, st)
      else if strEq c "Float" then (MFloat F32, st)
      else if strEq c "Double" then (MFloat F64, st)
      else if strEq c tyConBool then (MBool, st)
      else if strEq c tyConStr then (MStr, st)
      else mtyOfData loc ty c [] st
    TCon c [et] ->
      if strEq c tyConRef then
        let (emt, st1) = mtyOf loc et st
        in (MRef emt, st1)
      else mtyOfData loc ty c [et] st
    TCon d args ->
      mtyOfData loc ty d args st
    TFun _ _ ->
      dieLoc loc (strAppend "function value escapes into first-order context: " (showTy ty))
    TVar _ ->
      dieLoc loc (strAppend "internal error: unresolved type variable in mtyOf: " (showTy ty))
    TMeta _ ->
      dieLoc loc (strAppend "internal error: unresolved meta type in mtyOf: " (showTy ty))

mtyOfData :: SLoc -> Ty -> Str -> [Ty] -> SpecState -> (MTy, SpecState)
mtyOfData loc ty d args st =
  let tbl = spTables st
      te = tblTypeEnv tbl
      unwrap depth name fields =
        case smLookup name (newtypeReps te) of
          Nothing -> TCon name fields
          Just (vs, rep) ->
            if depth > 50 then dieLoc loc (strAppend "recursive newtype: " name)
            else case expandTy loc te (substTy (zip vs fields) rep) of
                   TCon c ts -> unwrap (depth + 1) c ts
                   t -> t
  in if smMember d (newtypeReps te) then mtyOf loc (unwrap 0 d args) st
     else case lookupDataInfo tbl d of
       Nothing -> dieLoc loc (strAppend "unknown data type: " d)
       Just di ->
         let dloc = orLoc (diLoc di) loc
             cons = diCons di
         in if null cons then dieLoc dloc (strAppend "unsupported primitive data type: " d)
            else if not (diBoxed di) && isUnitLikeData tbl cons then (MUnit, st)
            else
              let box i = if strEq d tyConList then MList i else MBox i
                  key = showTy ty
              in case smLookup key (spLayoutMap st) of
                   Just idx -> (if diBoxed di then box idx else MData idx, st)
                   Nothing ->
                     if diBoxed di then
                       if length (spDataStack st) > maxDataDepth
                       then dieLoc dloc (strAppend "unbounded recursive type instantiation: " key)
                       else
                         let SpecState cp ls lm ds memo hc fs nf nv ne = st
                             idx = length ls
                             placeholder = Layout key [] True
                             st1 = SpecState cp (ls ++ [placeholder]) (smInsert key idx lm) (key : ds) memo hc fs nf nv ne
                             (conLayouts, st2) = buildConLayouts dloc args cons st1
                             SpecState cp2 ls2 lm2 ds2 memo2 hc2 fs2 nf2 nv2 ne2 = st2
                             st3 = SpecState cp2 (replaceAt idx (Layout key conLayouts True) ls2) lm2 (drop 1 ds2) memo2 hc2 fs2 nf2 nv2 ne2
                         in (box idx, st3)
                     else
                       if elemStr key (spDataStack st) || length (spDataStack st) > maxDataDepth
                       then dieLoc dloc (strConcat ["recursive data type '", d, "' requires boxing"])
                       else
                         let SpecState cp ls lm ds memo hc fs nf nv ne = st
                             st1 = SpecState cp ls lm (key : ds) memo hc fs nf nv ne
                             (conLayouts, st2) = buildConLayouts dloc args cons st1
                             SpecState cp2 ls2 lm2 ds2 memo2 hc2 fs2 nf2 nv2 ne2 = st2
                             idx = length ls2
                             ly  = Layout key conLayouts False
                             st3 = SpecState cp2 (ls2 ++ [ly]) (smInsert key idx lm2) (drop 1 ds2) memo2 hc2 fs2 nf2 nv2 ne2
                         in (MData idx, st3)

isUnitLikeData :: Tables -> [Str] -> Bool
isUnitLikeData tbl [c] =
  case lookupConInfo tbl c of
    Just ci -> null (ciFields ci)
    Nothing -> False
isUnitLikeData _ _ = False

buildConLayouts :: SLoc -> [Ty] -> [Str] -> SpecState -> ([(Str, [MTy])], SpecState)
buildConLayouts loc dargs cs0 st0 =
  let go []     st acc = (reverse acc, st)
      go (c:cs) st acc =
        let (cl, st1) = buildConLayout loc dargs c st
        in go cs st1 (cl : acc)
  in go cs0 st0 []

buildConLayout :: SLoc -> [Ty] -> Str -> SpecState -> ((Str, [MTy]), SpecState)
buildConLayout loc dargs c st =
  let tbl = spTables st
  in case lookupConInfo tbl c of
       Nothing -> dieLoc loc (strAppend "internal error: missing constructor info: " c)
       Just ci ->
         let sub = zip (ciTyVars ci) dargs
             go []     s acc = (reverse acc, s)
             go (f:fs) s acc =
               let ft = substTy sub f
               in if isFunTy ft
                  then dieLoc loc (strConcat ["function value escapes into data: constructor '", c, "' has a field of function type ", showTy ft])
                  else let (mt, s1) = mtyOf loc ft s
                       in go fs s1 (mt : acc)
             (ftys, st1) = go (ciFields ci) st []
         in ((c, ftys), st1)

-- =========================================================================
-- Head Type, Arity, Keys
-- =========================================================================

headType :: Tables -> Head -> Ty
headType tbl h =
  case h of
    HGlobal g ts ->
      case lookupSig tbl g of
        Just (Scheme tvs _ sigTy) -> substTy (zip tvs ts) sigTy
        Nothing -> die (strAppend "internal error: missing sig for " g)
    HCon c ts ->
      case lookupConInfo tbl c of
        Just ci -> constructorType (tblTypeEnv tbl) ci ts
        Nothing -> die (strAppend "internal error: missing con " c)
    HPrim _ ty _ -> ty
    HLam lg j _ _ -> eTy (nth (lgLams lg) j)

headArity :: Tables -> Head -> Int
headArity tbl h =
  let (as, _) = tyArrows (headType tbl h)
  in length as

headLoc :: Head -> SLoc
headLoc (HGlobal _ _)   = noLoc
headLoc (HCon _ _)      = noLoc
headLoc (HPrim _ _ loc) = loc
headLoc (HLam lg _ _ _) = lgLoc lg

headDisplayName :: Head -> Str
headDisplayName (HGlobal g _)   = g
headDisplayName (HCon c _)      = c
headDisplayName (HPrim p _ _)   = p
headDisplayName (HLam lg j _ _) =
  if j < length (lgNames lg) then nth (lgNames lg) j
  else strAppend "lambda#" (showInt (lgUid lg))

headIdentityKey :: Head -> Str
headIdentityKey (HGlobal g _)   = strAppend "G:" g
headIdentityKey (HCon c _)      = strAppend "C:" c
headIdentityKey (HPrim p _ _)   = strAppend "P:" p
headIdentityKey (HLam lg j _ _) = strConcat ["L:", showInt (lgUid lg), ".", showInt j]

headShortName :: Head -> Str
headShortName (HGlobal g _)   = sanitizeId g
headShortName (HCon c _)      = sanitizeId c
headShortName (HPrim p _ _)   = sanitizeId p
headShortName (HLam lg j _ _) =
  if j < length (lgNames lg) then sanitizeId (nth (lgNames lg) j)
  else strAppend "lam" (sanitizeId (showInt (lgUid lg)))

lookupEnv :: SLoc -> Str -> Env -> Val
lookupEnv loc x env =
  case lookupStr x (envVars env) of
    Just v  -> v
    Nothing -> dieLoc loc (strAppend "internal error: unbound var in Spec: " x)

-- =========================================================================
-- Direct-Style Translation (ZERO Recursive CPS Closures!)
-- =========================================================================

wrapFLets :: [(FVar, FExp)] -> FExp -> FExp
wrapFLets []           body = body
wrapFLets ((v, fe):bs) body = FLet v fe (wrapFLets bs body)

flattenCApp :: Exp -> (Exp, [Exp])
flattenCApp (Exp _ _ (CApp f as)) =
  let (f0, as0) = flattenCApp f
  in (f0, as0 ++ as)
flattenCApp e = (e, [])

-- Direct calls, partial applications and higher-order arguments must all
-- use the same resolved head in the specialization cache.
globalHead :: Tables -> SLoc -> Str -> [Ty] -> Ty -> Head
globalHead tbl loc nm args ty =
  let (g, ts) = resolveMethod (tblClasses tbl) loc nm args
  in case lookupPrim tbl g of
       Just p  -> HPrim p ty loc
       Nothing -> HGlobal g ts

transApp :: Env -> Exp -> [Val] -> SpecState -> (FExp, SpecState)
transApp env e0@(Exp ty loc node) vs st =
  let inReg = envInRegion env
      tbl   = spTables st
  in case node of
       CVar x -> applyVal inReg loc (lookupEnv loc x env) vs st
       CGlobal g ts ->
         applyClo inReg loc (Clo (globalHead tbl loc g ts ty) []) vs st
       CCon c ts ->
         if strEq c "True" then
           if null vs then (FAtom (ABool True), st)
           else dieLoc loc "internal error: True applied to arguments"
         else if strEq c "False" then
           if null vs then (FAtom (ABool False), st)
           else dieLoc loc "internal error: False applied to arguments"
         else
           case lookupConInfo tbl c of
             Nothing -> dieLoc loc (strAppend "internal error: unknown constructor " c)
             Just ci ->
               if not (ciNewtype ci) && null (ciFields ci) then
                 let (mt, st1) = mtyOf loc (TCon (ciType ci) ts) st
                 in case mt of
                      MUnit ->
                        if null vs then (FAtom AUnit, st1)
                        else dieLoc loc "internal error: unit value applied to arguments"
                      _ -> applyClo inReg loc (Clo (HCon c ts) []) vs st1
               else applyClo inReg loc (Clo (HCon c ts) []) vs st
       CLit n ->
         if null vs then (FAtom (AInt n), st)
         else dieLoc loc "internal error: Int literal applied to arguments"
       CStr s ->
         if null vs then (FAtom (AStr s), st)
         else dieLoc loc "internal error: Str literal applied to arguments"
       CApp f args ->
         transCApp env ty loc f args vs st
       CLam _ _ ps body ->
         let n = length ps
         in if length vs < n
            then dieLoc loc "internal error: under-saturated lambda in transApp"
            else
              let (used, rest) = splitAt n vs
                  env' = Env (zip (map fst ps) used ++ envVars env) (envOuterTys env) inReg
              in transApp env' body rest st
       CLet x e b ->
         let (v, binds, st1) = transVal env e st
             (res, st2)      = transApp (extendEnv x v env) b vs st1
         in (wrapFLets binds res, st2)
       CLetRec uid binds b ->
         let names = map fst binds
             lams  = map snd binds
             lg    = LamGroup uid loc names lams
             capVars = filter (\v -> not (elemStr v names)) (concatMap freeVarsExp lams)
             cap     = map (\v -> (v, lookupEnv loc v env)) (nubStr capVars)
             recBinds = map (\(j, nm) -> (nm, VClo (Clo (HLam lg j (envOuterTys env) cap) []))) (zipIdx names)
             env' = Env (recBinds ++ envVars env) (envOuterTys env) inReg
         in transApp env' b vs st
       CIf c t e ->
         let (vc, binds, st1) = transVal env c st
         in case vc of
              VAtom ac ->
                let (ft, st2) = transApp env t vs st1
                    (fe, st3) = transApp env e vs st2
                in (wrapFLets binds (FIf ac ft fe), st3)
              VClo _ -> dieLoc loc "internal error: function value in if condition"
       CCase scrut scrutVar alts mdef ->
         let (sv, binds, st1) = transVal env scrut st
             envS = extendEnv scrutVar sv env
             unwrapped = case alts of
                           [(c, [(field, _)], body)] -> case lookupConInfo tbl c of
                             Just ci -> if ciNewtype ci then Just (field, body) else Nothing
                             Nothing -> Nothing
                           _ -> Nothing
         in case unwrapped of
              Just (field, body) ->
                let (res, st2) = transApp (extendEnv field sv envS) body vs st1
                in (wrapFLets binds res, st2)
              Nothing -> case sv of
                VClo _ -> dieLoc loc "internal error: case on function value"
                VAtom a ->
                  let (scMTy, st2) = mtyOf (eLoc scrut) (eTy scrut) st1
                      (res, st3) = transCaseScrut loc envS a scMTy alts mdef vs st2
                  in (wrapFLets binds res, st3)
       CTrap msg -> (FTrap msg, st)
       CAnn _ inner -> transApp env inner vs st

transCApp :: Env -> Ty -> SLoc -> Exp -> [Exp] -> [Val] -> SpecState -> (FExp, SpecState)
transCApp env ty loc f args vs st =
  case eNode f of
    CGlobal g _ ->
      if strEq g "FastPrelude.$" then
        case args of
          (f1 : restArgs) ->
            let (f0, as0) = flattenCApp f1
            in transApp env (Exp ty loc (CApp f0 (as0 ++ restArgs))) vs st
          [] ->
            let (avs, binds, st1) = transArgs env args st
                (res, st2)        = transApp env f (avs ++ vs) st1
            in (wrapFLets binds res, st2)
      else if strEq g "FastPrelude.withRegion" then
        case args of
          [capExp, actExp] ->
            case vs of
              [wVal] ->
                let retTy = case ty of { TFun _ r -> r; _ -> ty }
                    (retMTy, st1) = mtyOf loc retTy st
                in if not (isRegionFree (spLayouts st1) retMTy)
                   then dieLoc loc (strConcat ["value of type ", showTy retTy, " escapes region"])
                   else
                     let (capV, binds, st2) = transVal env capExp st1
                         capA = expectAtom loc "withRegion capacity must be an Int" capV
                         (body, st3) = transApp (setInRegion True env) actExp [wVal] st2
                     in (wrapFLets binds (FRegion capA body), st3)
              (_ : _ : _) -> dieLoc loc "function value escapes region"
              []          -> dieLoc loc "internal error: withRegion missing world argument"
          _ ->
            let (avs, binds, st1) = transArgs env args st
                (res, st2)        = transApp env f (avs ++ vs) st1
            in (wrapFLets binds res, st2)
      else if null vs && strEq g "FastPrelude.&&" then
        case args of
          [a, b] ->
            let (va, binds, st1) = transVal env a st
            in case va of
                 VAtom atomA ->
                   let (fb, st2) = transApp env b [] st1
                   in (wrapFLets binds (FIf atomA fb (FAtom (ABool False))), st2)
                 VClo _ -> dieLoc loc "internal error: non-bool in &&"
          _ ->
            let (avs, binds, st1) = transArgs env args st
                (res, st2)        = transApp env f (avs ++ vs) st1
            in (wrapFLets binds res, st2)
      else if null vs && strEq g "FastPrelude.||" then
        case args of
          [a, b] ->
            let (va, binds, st1) = transVal env a st
            in case va of
                 VAtom atomA ->
                   let (fb, st2) = transApp env b [] st1
                   in (wrapFLets binds (FIf atomA (FAtom (ABool True)) fb), st2)
                 VClo _ -> dieLoc loc "internal error: non-bool in ||"
          _ ->
            let (avs, binds, st1) = transArgs env args st
                (res, st2)        = transApp env f (avs ++ vs) st1
            in (wrapFLets binds res, st2)
      else
        let (avs, binds, st1) = transArgs env args st
            (res, st2)        = transApp env f (avs ++ vs) st1
        in (wrapFLets binds res, st2)
    _ ->
      let (avs, binds, st1) = transArgs env args st
          (res, st2)        = transApp env f (avs ++ vs) st1
      in (wrapFLets binds res, st2)

transCaseScrut :: SLoc -> Env -> Atom -> MTy -> [(Str, [(Str, Ty)], Exp)] -> Maybe Exp -> [Val] -> SpecState -> (FExp, SpecState)
transCaseScrut loc envS a scMTy alts mdef vs st =
  case scMTy of
    MBool ->
      let mTrue  = lookupStr "True"  (map (\(c, _, b) -> (c, b)) alts)
          mFalse = lookupStr "False" (map (\(c, _, b) -> (c, b)) alts)
          runBranch mb s =
            case mb of
              Just b  -> transApp envS b vs s
              Nothing ->
                case mdef of
                  Just d  -> transApp envS d vs s
                  Nothing -> (FTrap "pattern match failure", s)
          (ft, st1) = runBranch mTrue st
          (ff, st2) = runBranch mFalse st1
      in (FIf a ft ff, st2)
    MUnit ->
      case alts of
        ((_, _, b) : _) -> transApp envS b vs st
        [] ->
          case mdef of
            Just d  -> transApp envS d vs st
            Nothing -> (FTrap "pattern match failure", st)
    MData layIdx -> transDataCase envS a layIdx alts mdef vs st
    MList layIdx -> transDataCase envS a layIdx alts mdef vs st
    MBox  layIdx -> transDataCase envS a layIdx alts mdef vs st
    _ -> dieLoc loc (strAppend "internal error: direct case on non-ADT type " (showMTy scMTy))

transDataCase :: Env -> Atom -> Int -> [(Str, [(Str, Ty)], Exp)] -> Maybe Exp -> [Val] -> SpecState -> (FExp, SpecState)
transDataCase envS a layIdx alts mdef vs st0 =
  let Layout _ conLayouts _ = nth (spLayouts st0) layIdx
      go []     st acc = (reverse acc, st)
      go (al:r) st acc =
        let (al', st1) = transCaseAlt envS conLayouts vs al st
        in go r st1 (al' : acc)
      (alts', st1) = go alts st0 []
      (mdef', st2) =
        if length alts' == length conLayouts then (Nothing, st1)
        else case mdef of
               Just d  -> let (d', sA) = transApp envS d vs st1 in (Just d', sA)
               Nothing -> (Nothing, st1)
  in (FCase a alts' mdef', st2)

transCaseAlt :: Env -> [(Str, [MTy])] -> [Val] -> (Str, [(Str, Ty)], Exp) -> SpecState -> ((Int, [FVar], FExp), SpecState)
transCaseAlt envS conLayouts vs (conName, fbinds, body) st0 =
  let tbl = spTables st0
  in case lookupConInfo tbl conName of
       Nothing -> dieLoc (eLoc body) (strAppend "internal error: unknown con in case: " conName)
       Just ci ->
         let tag = ciTag ci
             (_, fmtys) = nth conLayouts tag
             mkFVars []              st acc = (reverse acc, st)
             mkFVars ((fn, mt) : rs) st acc =
               let (fv, st1) = freshFVar fn mt st
               in mkFVars rs st1 (fv : acc)
             (fvars, st1) = mkFVars (zip (map fst fbinds) fmtys) st0 []
             envAlt = Env (zip (map fst fbinds) (map (\fv -> VAtom (AVar fv)) fvars) ++ envVars envS)
                          (envOuterTys envS) (envInRegion envS)
             (body', st2) = transApp envAlt body vs st1
         in ((tag, fvars, body'), st2)

transVal :: Env -> Exp -> SpecState -> (Val, [(FVar, FExp)], SpecState)
transVal env e@(Exp ty loc node) st =
  if not (isFunTy ty) then
    let (fe, st1) = transApp env e [] st
    in case fe of
         FAtom a -> (VAtom a, [], st1)
         _ ->
           let (mt, st2) = mtyOf loc ty st1
               (v,  st3) = freshFVar "tmp" mt st2
           in (VAtom (AVar v), [(v, fe)], st3)
  else
    case node of
      CVar x -> (lookupEnv loc x env, [], st)
      CGlobal g ts ->
        (VClo (Clo (globalHead (spTables st) loc g ts ty) []), [], st)
      CCon c ts ->
        (VClo (Clo (HCon c ts) []), [], st)
      CApp f args ->
        case eNode f of
          CGlobal g _ ->
            if strEq g "FastPrelude.$" then
              case args of
                (f1 : restArgs) ->
                  let (f0, as0) = flattenCApp f1
                  in transVal env (Exp ty loc (CApp f0 (as0 ++ restArgs))) st
                [] -> transValApp env loc f args st
            else if strEq g "FastPrelude.withRegion" && length args == 2 then
              etaExpandVal env e st
            else transValApp env loc f args st
          _ -> transValApp env loc f args st
      CLam lamLoc uid _ _ ->
        let lg  = LamGroup uid lamLoc [] [e]
            cap = map (\v -> (v, lookupEnv loc v env)) (nubStr (freeVarsExp e))
        in (VClo (Clo (HLam lg 0 (envOuterTys env) cap) []), [], st)
      CAnn _ inner -> transVal env inner st
      _ -> etaExpandVal env e st

transValApp :: Env -> SLoc -> Exp -> [Exp] -> SpecState -> (Val, [(FVar, FExp)], SpecState)
transValApp env loc f args st =
  let (avs, bArgs, st1) = transArgs env args st
      (vf,  bFun,  st2) = transVal env f st1
  in case vf of
       VClo (Clo h us) -> (VClo (Clo h (us ++ avs)), bArgs ++ bFun, st2)
       VAtom _         -> dieLoc loc "internal error: applying non-function value"

etaExpandVal :: Env -> Exp -> SpecState -> (Val, [(FVar, FExp)], SpecState)
etaExpandVal env e@(Exp ty loc _) st =
  let (paramTys, retTy) = tyArrows ty
      (etaUid, st1) = freshEtaUid st
      params = map (\(idx, pt) -> (strConcat ["$eta_", showInt (negate etaUid), "_", showInt idx], pt)) (zipIdx paramTys)
      argExps = map (\(nm, pt) -> Exp pt loc (CVar nm)) params
      bodyExp = Exp retTy loc (CApp e argExps)
      lamExp  = Exp ty loc (CLam loc etaUid params bodyExp)
      lg      = LamGroup etaUid loc [] [lamExp]
      cap     = map (\v -> (v, lookupEnv loc v env)) (nubStr (freeVarsExp lamExp))
  in (VClo (Clo (HLam lg 0 (envOuterTys env) cap) []), [], st1)

transArgs :: Env -> [Exp] -> SpecState -> ([Val], [(FVar, FExp)], SpecState)
transArgs env args0 st0 =
  let go []     st vals binds = (reverse vals, binds, st)
      go (a:as) st vals binds =
        let (v, bs, st1) = transVal env a st
        in go as st1 (v : vals) (binds ++ bs)
  in go args0 st0 [] []

-- =========================================================================
-- Closure Application, Primitive Handling, and Function Memoization
-- =========================================================================

expectAtom :: SLoc -> Str -> Val -> Atom
expectAtom _   _   (VAtom a) = a
expectAtom loc msg (VClo _)  = dieLoc loc msg

applyVal :: Bool -> SLoc -> Val -> [Val] -> SpecState -> (FExp, SpecState)
applyVal _     _   (VAtom a) [] st = (FAtom a, st)
applyVal _     loc (VAtom _) _  _  = dieLoc loc "internal error: atom applied to arguments"
applyVal inReg loc (VClo c)  vs st = applyClo inReg loc c vs st

applyClo :: Bool -> SLoc -> Clo -> [Val] -> SpecState -> (FExp, SpecState)
applyClo inReg loc (Clo h us) vs st =
  let allArgs = us ++ vs
      ar = headArity (spTables st) h
  in if length allArgs == ar
     then callClo inReg loc h allArgs st
     else dieLoc loc (strConcat ["internal error: closure arity mismatch for ", headDisplayName h,
                                 ": expected ", showInt ar, ", got ", showInt (length allArgs)])

decimalBits :: Int -> Str -> Int
decimalBits = _primitive "fast.decimalBits"

callClo :: Bool -> SLoc -> Head -> [Val] -> SpecState -> (FExp, SpecState)
callClo inReg loc h vs st =
  case h of
    HPrim p ty ploc ->
      let eloc = orLoc ploc loc
      in if strEq p "fast.withRegion" then
           case vs of
             [capV, actV, wV] ->
               let capA = expectAtom eloc "withRegion capacity must be an Int" capV
                   _    = expectAtom eloc "withRegion world token must be unit" wV
                   (_, retTy) = tyArrows ty
                   (retMTy, st1) = mtyOf eloc retTy st
               in if not (isRegionFree (spLayouts st1) retMTy)
                  then dieLoc eloc (strConcat ["value of type ", showTy retTy, " escapes region"])
                  else
                    let (body, st2) = applyVal True eloc actV [wV] st1
                    in (FRegion capA body, st2)
             (_ : _ : _ : _ : _) -> dieLoc eloc "function value escapes region"
             _ -> dieLoc eloc "internal error: fast.withRegion arity mismatch"
         else if strEq p "fast.panic" then
           case vs of
             (msgV : _) -> (FPanic (expectAtom eloc "panic message must be a Str" msgV), st)
             []         -> dieLoc eloc "internal error: fast.panic with 0 args"
         else if strEq p "fast.exit" then
           case vs of
             (codeV : _ : _) -> (FExit (expectAtom eloc "exitWith code must be an Int" codeV), st)
             _               -> dieLoc eloc "internal error: fast.exit arity mismatch"
         else if strEq p "fast.newRef" then
           if not inReg
           then dieLoc eloc "allocation outside of any region (wrap the computation in withRegion)"
           else
             let atoms = map (expectAtom eloc "function value passed to newRef") vs
             in case atoms of
                  [valA, _] ->
                    if not (isRegionFree (spLayouts st) (atomMTy valA))
                    then dieLoc eloc "Ref contents must be region-free"
                    else (FPrim "fast.newRef" atoms, st)
                  _ -> dieLoc eloc "internal error: fast.newRef arity mismatch"
         else if strEq p "fast.writeRef" then
           let atoms = map (expectAtom eloc "function value passed to writeRef") vs
           in case atoms of
                [_, valA, _] ->
                  if not (isRegionFree (spLayouts st) (atomMTy valA))
                  then dieLoc eloc "Ref contents must be region-free"
                  else (FPrim "fast.writeRef" atoms, st)
                _ -> dieLoc eloc "internal error: fast.writeRef arity mismatch"
         else if strEq p "fast.intIdentity" then
           case vs of
             [VAtom a] -> (FAtom a, st)
             _ -> dieLoc eloc "invalid fromInteger argument"
         else if strEq p "fast.f32.parse" || strEq p "fast.f64.parse" then
           let w = if strEq p "fast.f32.parse" then F32 else F64
           in case vs of
                [VAtom a@(AStr s)] ->
                  let bits = decimalBits (fpBits w) s
                  in if bits == -1 then (FPrim p [a], st) else (FAtom (AFloat w bits), st)
                [VAtom a] -> (FPrim p [a], st)
                _ -> dieLoc eloc "invalid fromDecimal argument"
         else if not (isSupportedPrim p) then
           dieLoc eloc (strConcat ["primitive '", p, "' is not supported by the FastHs backend"])
         else if isAllocPrim p && not inReg then
           dieLoc eloc "allocation outside of any region (wrap the computation in withRegion)"
         else
           let msg = strConcat ["function value passed to primitive '", p, "'"]
               atoms = map (expectAtom eloc msg) vs
           in (FPrim p atoms, st)

    HCon c ts ->
      let tbl = spTables st
      in case lookupConInfo tbl c of
           Nothing -> dieLoc loc (strAppend "internal error: missing con " c)
           Just ci ->
             if ciNewtype ci then
               case vs of
                 (v0 : rest) -> applyVal inReg loc v0 rest st
                 []          -> dieLoc loc "internal error: newtype constructor with 0 args"
             else
               let atoms = map (\(idx, v) ->
                                  expectAtom loc (strConcat ["function value escapes into data: constructor '", c, "' field ", showInt idx]) v)
                               (zipIdx vs)
                   (mt, st1) = mtyOf loc (TCon (ciType ci) ts) st
                   boxed rep =
                     if null atoms then (FConstCell rep (ciTag ci), st1)
                     else if inReg then (FAlloc rep (ciTag ci) atoms, st1)
                     else dieLoc loc "allocation outside of any region (wrap the computation in withRegion)"
               in case mt of
                    MUnit   -> (FAtom AUnit, st1)
                    MData _ -> (FCon mt (ciTag ci) atoms, st1)
                    MBox _  -> boxed mt
                    MList _ -> boxed mt
                    _ -> dieLoc loc (strAppend "internal error: unexpected constructor type " (showMTy mt))

    HGlobal _ _  -> callInst inReg h vs st
    HLam _ _ _ _ -> callInst inReg h vs st

callInst :: Bool -> Head -> [Val] -> SpecState -> (FExp, SpecState)
callInst inReg h vs st =
  let regPfx = if inReg then "R1|" else "R0|"
      key    = strConcat [regPfx, keyHead h, "|", strConcat (map shapeVal vs)]
  in case smLookup key (spMemo st) of
       Just fnName ->
         (FCall fnName (leavesHead h ++ concatMap leavesVal vs), st)
       Nothing ->
         if not (checkLimits st h vs) then die "unbounded specialization"
         else
           let SpecState cp ls lm ds memo hc fs n nv ne = st
               fnName = strConcat ["fh", showInt n, "_", headShortName h]
               hid = headIdentityKey h
               oldCnt = case smLookup hid hc of { Just k -> k; Nothing -> 0 }
               st1 = SpecState cp ls lm ds (smInsert key fnName memo) (smInsert hid (oldCnt + 1) hc) fs (n + 1) nv ne
               (h', ps1, st2) = freshenHead h st1
               (vs', pss, st3) = freshenVals vs st2
               params = ps1 ++ pss
               ht = headType (spTables st3) h'
               (_, retTy) = tyArrows ht
               (retMTy, st4) = mtyOf (headLoc h) retTy st3
               (body, st5) = instBody inReg h' vs' st4
               SpecState cpE lsE lmE dsE memoE hcE fsE nE nvE neE = st5
               st6 = SpecState cpE lsE lmE dsE memoE hcE (FFun fnName params retMTy inReg body : fsE) nE nvE neE
           in (FCall fnName (leavesHead h ++ concatMap leavesVal vs), st6)

checkLimits :: SpecState -> Head -> [Val] -> Bool
checkLimits st h vs =
  let hid = headIdentityKey h
      cnt = case smLookup hid (spHeadCounts st) of { Just k -> k; Nothing -> 0 }
      depth = max (headDepth h) (foldl max 0 (map valDepth vs))
      tdepth = headTyDepth h
      total = spNextFun st
  in if cnt >= maxInstancesPerHead || depth > maxShapeDepth || tdepth > maxShapeDepth || total >= maxTotalInstances
     then dieLoc (headLoc h) (strConcat ["unbounded specialization of '", headDisplayName h,
                                         "': function arguments or types grow on recursive calls"])
     else True

instBody :: Bool -> Head -> [Val] -> SpecState -> (FExp, SpecState)
instBody inReg (HGlobal g ts) vs st =
  let (Scheme tvs _ _, body0) = getGlobalCore (spCore st) g
      body = substTysExp (zip tvs ts) body0
  in transApp (Env [] ts inReg) body vs st
instBody inReg (HLam lg j outerTys envFresh) vs st =
  let selfBinds = map (\(k, nm) -> (nm, VClo (Clo (HLam lg k outerTys envFresh) []))) (zipIdx (lgNames lg))
      env = Env (selfBinds ++ envFresh) outerTys inReg
  in transApp env (nth (lgLams lg) j) vs st
instBody _ h _ _ =
  dieLoc (headLoc h) (strAppend "internal error: instBody on non-function head: " (headDisplayName h))

-- =========================================================================
-- Shape Keys, Depths, Freshening, and Leaf Extraction
-- =========================================================================

shapeVal :: Val -> Str
shapeVal (VAtom a)           = strConcat ["a(", showMTy (atomMTy a), ");"]
shapeVal (VClo (Clo h args)) = strConcat ["c(", keyHead h, "|", strConcat (map shapeVal args), ");"]

keyHead :: Head -> Str
keyHead (HGlobal g ts) = strConcat ["G:", g, "[", strJoin "," (map showTy ts), "]"]
keyHead (HCon c ts)    = strConcat ["C:", c, "[", strJoin "," (map showTy ts), "]"]
keyHead (HPrim p _ _)  = strAppend "P:" p
keyHead (HLam lg j ts cap) =
  strConcat [ "L:", showInt (lgUid lg), ".", showInt j
            , "[", strJoin "," (map showTy ts), "]{"
            , strConcat (map (\(i, v) -> strConcat [i, "=", shapeVal v]) cap)
            , "}"
            ]

valDepth :: Val -> Int
valDepth (VAtom _)           = 0
valDepth (VClo (Clo h args)) = 1 + max (headDepth h) (foldl max 0 (map valDepth args))

headDepth :: Head -> Int
headDepth (HLam _ _ _ cap) = foldl (\m (_, v) -> max m (valDepth v)) 0 cap
headDepth _                = 0

tyDepth :: Ty -> Int
tyDepth (TCon _ ts) = 1 + foldl max 0 (map tyDepth ts)
tyDepth (TFun a b)  = 1 + max (tyDepth a) (tyDepth b)
tyDepth _           = 1

headTyDepth :: Head -> Int
headTyDepth (HGlobal _ ts)  = foldl max 0 (map tyDepth ts)
headTyDepth (HCon _ ts)     = foldl max 0 (map tyDepth ts)
headTyDepth (HLam _ _ ts _) = foldl max 0 (map tyDepth ts)
headTyDepth _               = 0

freshenVal :: Val -> SpecState -> (Val, [FVar], SpecState)
freshenVal (VAtom a) st =
  let (v, st1) = freshFVar "arg" (atomMTy a) st
  in (VAtom (AVar v), [v], st1)
freshenVal (VClo (Clo h args)) st =
  let (h', ps1, st1)    = freshenHead h st
      (args', ps2, st2) = freshenVals args st1
  in (VClo (Clo h' args'), ps1 ++ ps2, st2)

freshenVals :: [Val] -> SpecState -> ([Val], [FVar], SpecState)
freshenVals vs0 st0 =
  let go []     st vAcc pAcc = (reverse vAcc, pAcc, st)
      go (v:vs) st vAcc pAcc =
        let (v', ps, st1) = freshenVal v st
        in go vs st1 (v' : vAcc) (pAcc ++ ps)
  in go vs0 st0 [] []

freshenHead :: Head -> SpecState -> (Head, [FVar], SpecState)
freshenHead (HLam lg j ts cap) st0 =
  let go []          st cAcc pAcc = (HLam lg j ts (reverse cAcc), pAcc, st)
      go ((i, v):rs) st cAcc pAcc =
        let (v', ps, st1) = freshenVal v st
        in go rs st1 ((i, v') : cAcc) (pAcc ++ ps)
  in go cap st0 [] []
freshenHead h st = (h, [], st)

leavesVal :: Val -> [Atom]
leavesVal (VAtom a)           = [a]
leavesVal (VClo (Clo h args)) = leavesHead h ++ concatMap leavesVal args

leavesHead :: Head -> [Atom]
leavesHead (HLam _ _ _ cap) = concatMap (\(_, v) -> leavesVal v) cap
leavesHead _                = []

-- =========================================================================
-- Pretty Printer for --dump-first
-- =========================================================================

showFProg :: FProg -> Str
showFProg (FProg layouts funs mainFn) =
  strConcat
    [ "=== Layouts ===\n"
    , strConcat (map (\(i, Layout nm cons boxed) ->
                        strConcat [ "L", showInt i, if boxed then " [boxed] " else " [val] "
                                  , "(", nm, ") = "
                                  , strJoin " | " (map (\(c, fs) -> strConcat [c, "(", strJoin ", " (map showMTy fs), ")"]) cons)
                                  , "\n"
                                  ]) (zipIdx layouts))
    , "\n=== Entry: ", mainFn, " ===\n\n"
    , strConcat (map showFFun funs)
    ]

showFFun :: FFun -> Str
showFFun (FFun nm ps ret inReg body) =
  strConcat
    [ "fun ", nm, if inReg then " [region]" else ""
    , "(", strJoin ", " (map (\(n, t) -> strConcat [n, ":", showMTy t]) ps)
    , ") -> ", showMTy ret, " =\n  "
    , showFExp 2 body, "\n\n"
    ]

showAtom :: Atom -> Str
showAtom (AVar (n, _)) = n
showAtom (AInt k)      = showInt k
showAtom (AFloat w k)  = strConcat [showMTy (MFloat w), " bits(", showInt k, ")"]
showAtom (ABool b)     = if b then "true" else "false"
showAtom AUnit         = "()"
showAtom (AStr s)      = strConcat ["\"", s, "\""]

indentStr :: Int -> Str
indentStr n = strFromChars (replicate n ' ')

showFExp :: Int -> FExp -> Str
showFExp ind e =
  let pad = indentStr ind
  in case e of
       FAtom a -> showAtom a
       FCall f as -> strConcat [f, "(", strJoin ", " (map showAtom as), ")"]
       FPrim p as -> strConcat ["prim[", p, "](", strJoin ", " (map showAtom as), ")"]
       FCon t tag as -> strConcat ["con ", showMTy t, "#", showInt tag, "(", strJoin ", " (map showAtom as), ")"]
       FAlloc t tag as -> strConcat ["alloc ", showMTy t, "#", showInt tag, "(", strJoin ", " (map showAtom as), ")"]
       FConstCell t tag -> strConcat ["const_cell ", showMTy t, "#", showInt tag]
       FRegion cap b -> strConcat ["withRegion(", showAtom cap, ") {\n", indentStr (ind + 2), showFExp (ind + 2) b, "\n", pad, "}"]
       FLet (n, t) rhs b ->
         strConcat ["let ", n, ":", showMTy t, " = ", showFExp (ind + 2) rhs, "\n", pad, "in ", showFExp ind b]
       FIf c t f ->
         strConcat ["if ", showAtom c, "\n", pad, "then ", showFExp (ind + 2) t, "\n", pad, "else ", showFExp (ind + 2) f]
       FCase a alts md ->
         strConcat
           [ "case ", showAtom a, " of\n"
           , strConcat (map (\(tag, vs, b) ->
                               strConcat [ indentStr (ind + 2), "tag", showInt tag, "("
                                         , strJoin ", " (map (\(n, t) -> strConcat [n, ":", showMTy t]) vs)
                                         , ") -> ", showFExp (ind + 4) b, "\n"
                                         ]) alts)
           , case md of
               Nothing -> ""
               Just d  -> strConcat [indentStr (ind + 2), "_ -> ", showFExp (ind + 4) d]
           ]
       FTrap m  -> strConcat ["trap(\"", m, "\")"]
       FPanic a -> strConcat ["panic(", showAtom a, ")"]
       FExit a  -> strConcat ["exit(", showAtom a, ")"]
