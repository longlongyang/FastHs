module FastHs.Spec(
  FVar,
  Atom(..),
  FExp(..),
  FFun(..),
  FProg(..),
  atomMTy,
  specializeProgram,
  showFProg,
  ) where
import Data.Char(isAlphaNum)
import Data.List(intercalate)
import Data.Maybe(fromMaybe)
import MicroHs.Error(mhsError, mhsErrorLoc)
import MicroHs.Expr(IdentModule, getSLoc)
import MicroHs.Ident
import qualified MicroHs.IdentMap as M
import MicroHs.State
import FastHs.Ty
import FastHs.Core

type FVar = (String, MTy)

data Atom
  = AVar FVar
  | AInt Integer
  | ABool Bool
  | AUnit
  | AStr String
  deriving (Eq, Show)

data FExp
  = FAtom Atom
  | FCall String [Atom]
  | FPrim String [Atom]
  | FCon MTy Int [Atom]
  | FAlloc MTy Int [Atom]
  | FConstCell MTy Int
  | FRegion Atom FExp
  | FLet FVar FExp FExp
  | FIf Atom FExp FExp
  | FCase Atom [(Int, [FVar], FExp)] (Maybe FExp)
  | FTrap String
  | FPanic Atom
  | FExit Atom
  deriving (Show)

data FFun = FFun {
  ffName     :: String,
  ffParams   :: [FVar],
  ffRet      :: MTy,
  ffInRegion :: Bool,
  ffBody     :: FExp
  } deriving (Show)

data FProg = FProg {
  fpLayouts :: [Layout],
  fpFuns    :: [FFun],
  fpMain    :: String
  } deriving (Show)

atomMTy :: Atom -> MTy
atomMTy (AVar (_, t)) = t
atomMTy (AInt _)      = MInt
atomMTy (ABool _)     = MBool
atomMTy AUnit         = MUnit
atomMTy (AStr _)      = MStr

data Val
  = VAtom Atom
  | VClo Clo
  deriving (Show)

data Clo = Clo Head [Val]
  deriving (Show)

data LamGroup = LamGroup {
  lgUid   :: Int,
  lgLoc   :: SLoc,
  lgNames :: [Ident],
  lgLams  :: [Exp]
  } deriving (Show)

data Head
  = HGlobal Ident [Ty]
  | HCon Ident [Ty]
  | HPrim String Ty SLoc
  | HLam LamGroup Int [Ty] [(Ident, Val)]
  deriving (Show)

data Env = Env {
  envVars     :: [(Ident, Val)],
  envOuterTys :: [Ty],
  envInRegion :: Bool
  }

data SpecState = SpecState {
  spTables     :: Tables,
  spCore       :: CoreState,
  spLayouts    :: [Layout],
  spLayoutMap  :: M.Map Int,
  spDataStack  :: [String],
  spMemo       :: M.Map String,
  spHeadCounts :: M.Map Int,
  spFuns       :: [FFun],
  spNextFun    :: Int,
  spNextVar    :: Int,
  spNextEtaUid :: Int
  }

type SpecM a = State SpecState a

supportedPrims :: [String]
supportedPrims =
  [ "+", "-", "*", "quot", "rem", "neg"
  , "==", "/=", "<", "<=", ">", ">="
  , "fast.andI", "fast.orI", "fast.xorI", "fast.shlI", "fast.shrI"
  , "fast.strLen", "fast.strAt", "fast.strSlice", "fast.strEq", "fast.strCmp"
  , "fast.strAppend", "fast.showInt", "fast.strAlloc", "fast.strPoke", "fast.strCopy"
  , "fast.printInt", "fast.readInt"
  , "fast.putStr", "fast.putInt", "fast.putChar", "fast.flush"
  , "fast.openOut", "fast.close", "fast.fileExists", "fast.readFile"
  , "fast.argCount", "fast.argAt", "fast.envHas", "fast.envGet"
  , "fast.procReset", "fast.procArg", "fast.procRun"
  , "fast.exit", "fast.panic"
  , "fast.withRegion", "fast.newRef", "fast.readRef", "fast.writeRef"
  ]

allocPrims :: [String]
allocPrims =
  [ "fast.strAppend", "fast.showInt", "fast.strAlloc", "fast.readFile", "fast.newRef" ]

maxInstancesPerHead :: Int
maxInstancesPerHead = 5000

maxTotalInstances :: Int
maxTotalInstances = 1000000

maxShapeDepth :: Int
maxShapeDepth = 30

maxDataDepth :: Int
maxDataDepth = 30

specializeProgram :: Tables -> IdentModule -> FProg
specializeProgram tbl mainMod =
  let st0 = SpecState {
        spTables     = tbl,
        spCore       = initCoreState,
        spLayouts    = [],
        spLayoutMap  = M.empty,
        spDataStack  = [],
        spMemo       = M.empty,
        spHeadCounts = M.empty,
        spFuns       = [],
        spNextFun    = 0,
        spNextVar    = 0,
        spNextEtaUid = -1
        }
      (mainFn, st1) = runState (specMain mainMod) st0
  in FProg {
       fpLayouts = spLayouts st1,
       fpFuns    = reverse (spFuns st1),
       fpMain    = mainFn
       }

specMain :: IdentModule -> SpecM String
specMain mainMod = do
  tbl <- gets spTables
  let mainId = qualIdent mainMod (mkIdent "main")
  case lookupSig tbl mainId of
    Nothing ->
      mhsError $ "module " ++ showIdent mainMod ++ " does not define main"
    Just (tvs, sigTy) ->
      if not (null tvs) || sigTy /= TFun tyWorld tyUnit
      then mhsErrorLoc (getSLoc mainId) ("main must have type IO (), got: " ++ showTy sigTy)
      else do
        res <- callInst False (HGlobal mainId []) [VAtom AUnit]
        case res of
          FCall fn _ -> return fn
          _          -> mhsError "internal error: main specialization did not produce call"

getCore :: Ident -> SpecM (([Ident], Ty), Exp)
getCore g = do
  st <- get
  let (res, cs') = runState (getGlobalCore (spTables st) g) (spCore st)
  put st { spCore = cs' }
  return res

freshFVar :: String -> MTy -> SpecM FVar
freshFVar hint ty = do
  st <- get
  let n = spNextVar st
  put st { spNextVar = n + 1 }
  return (sanitize hint ++ "_" ++ show n, ty)

freshEtaUid :: SpecM Int
freshEtaUid = do
  st <- get
  let u = spNextEtaUid st
  put st { spNextEtaUid = u - 1 }
  return u

sanitize :: String -> String
sanitize s =
  let s' = map (\c -> if isAlphaNum c || c == '_' then c else '_') s
  in if null s' then "v" else s'

replaceAt :: Int -> a -> [a] -> [a]
replaceAt _ _ []     = []
replaceAt 0 v (_:xs) = v : xs
replaceAt i v (x:xs) = x : replaceAt (i - 1) v xs

-- Monomorphic type representation and layout registration
mtyOf :: SLoc -> Ty -> SpecM MTy
mtyOf loc ty =
  case ty of
    TCon c [] | unIdent c == "Primitives.Int"     -> return MInt
    TCon c [] | unIdent c == "Data.Bool_Type.Bool" -> return MBool
    TCon c [] | c == identStrCon                  -> return MStr
    TCon c [et] | c == identRefCon -> do
      emt <- mtyOf loc et
      return (MRef emt)
    TCon d args -> do
      tbl <- gets spTables
      case lookupDataInfo tbl d of
        Nothing -> mhsErrorLoc loc ("unknown data type: " ++ showIdent d)
        Just di
          | null (diCons di) ->
              mhsErrorLoc (orSLoc (diLoc di) loc) ("unsupported primitive data type: " ++ showIdent d)
          | not (diBoxed di), [c] <- diCons di, Just ci <- lookupConInfo tbl c, null (ciFields ci) ->
              return MUnit
          | otherwise -> do
              let key  = showTy ty
                  keyI = mkIdent key
              st <- get
              case M.lookup keyI (spLayoutMap st) of
                Just idx -> return (if diBoxed di then MBox idx else MData idx)
                Nothing ->
                  if diBoxed di
                  then do
                    if length (spDataStack st) > maxDataDepth
                      then mhsErrorLoc (orSLoc (diLoc di) loc)
                             ("unbounded recursive type instantiation: " ++ key)
                      else do
                        let idx = length (spLayouts st)
                            placeholder = Layout key [] True
                        put st {
                          spDataStack = key : spDataStack st,
                          spLayouts   = spLayouts st ++ [placeholder],
                          spLayoutMap = M.insert keyI idx (spLayoutMap st)
                          }
                        conLayouts <- mapM (buildConLayout (orSLoc (diLoc di) loc) args) (diCons di)
                        stAfter <- get
                        put stAfter {
                          spDataStack = tail (spDataStack stAfter),
                          spLayouts   = replaceAt idx (Layout key conLayouts True) (spLayouts stAfter)
                          }
                        return (MBox idx)
                  else do
                    if key `elem` spDataStack st || length (spDataStack st) > maxDataDepth
                      then mhsErrorLoc (orSLoc (diLoc di) loc)
                             ("recursive data type '" ++ showIdent d ++ "' requires boxing")
                      else do
                        put st { spDataStack = key : spDataStack st }
                        conLayouts <- mapM (buildConLayout (orSLoc (diLoc di) loc) args) (diCons di)
                        stAfter <- get
                        let idx = length (spLayouts stAfter)
                            ly  = Layout key conLayouts False
                        put stAfter {
                          spDataStack = tail (spDataStack stAfter),
                          spLayouts   = spLayouts stAfter ++ [ly],
                          spLayoutMap = M.insert keyI idx (spLayoutMap stAfter)
                          }
                        return (MData idx)
    TFun _ _ ->
      mhsErrorLoc loc ("function value escapes into first-order context: " ++ showTy ty)
    TVar _ ->
      mhsErrorLoc loc ("internal error: unresolved type variable in mtyOf: " ++ showTy ty)
    TMeta _ ->
      mhsErrorLoc loc ("internal error: unresolved meta type in mtyOf: " ++ showTy ty)

buildConLayout :: SLoc -> [Ty] -> Ident -> SpecM (String, [MTy])
buildConLayout loc dargs c = do
  tbl <- gets spTables
  case lookupConInfo tbl c of
    Nothing -> mhsErrorLoc loc ("internal error: missing constructor info: " ++ showIdent c)
    Just ci -> do
      let sub = zip (ciTyVars ci) dargs
          cloc = orSLoc (slocIdent c) loc
      ftys <- mapM (checkField cloc c sub) (ciFields ci)
      return (unIdent c, ftys)
  where
    checkField cloc cn sub rawFt = do
      let ft = substTy sub rawFt
      if isFunTy ft
        then mhsErrorLoc cloc
               ("function value escapes into data: constructor '" ++ showIdent cn ++ "' has a field of function type " ++ showTy ft)
        else mtyOf cloc ft

-- Head type & arity
headType :: Head -> SpecM Ty
headType (HGlobal g ts) = do
  tbl <- gets spTables
  case lookupSig tbl g of
    Just (tvs, sigTy) -> return (substTy (zip tvs ts) sigTy)
    Nothing -> mhsErrorLoc (getSLoc g) ("internal error: missing sig for " ++ showIdent g)
headType (HCon c ts) = do
  tbl <- gets spTables
  case lookupConInfo tbl c of
    Just ci ->
      let s = zip (ciTyVars ci) ts
      in if ciNewtype ci
         then case ciFields ci of
                [ft] -> let rep = substTy s ft in return (TFun rep rep)
                _    -> mhsErrorLoc (getSLoc c) "internal error: invalid newtype"
         else return (mkTFun (map (substTy s) (ciFields ci)) (TCon (ciType ci) ts))
    Nothing -> mhsErrorLoc (getSLoc c) ("internal error: missing con " ++ showIdent c)
headType (HPrim _ ty _) = return ty
headType (HLam lg j _ _) = return (eTy (lgLams lg !! j))

headArity :: Head -> SpecM Int
headArity h = do
  t <- headType h
  return (length (fst (tyArrows t)))

headLoc :: Head -> SLoc
headLoc (HGlobal g _)   = getSLoc g
headLoc (HCon c _)      = getSLoc c
headLoc (HPrim _ _ loc) = loc
headLoc (HLam lg _ _ _) = lgLoc lg

headDisplayName :: Head -> String
headDisplayName (HGlobal g _)   = showIdent g
headDisplayName (HCon c _)      = showIdent c
headDisplayName (HPrim p _ _)   = p
headDisplayName (HLam lg j _ _) =
  if j < length (lgNames lg)
  then showIdent (lgNames lg !! j)
  else "lambda#" ++ show (lgUid lg)

headIdentityKey :: Head -> String
headIdentityKey (HGlobal g _)   = "G:" ++ unIdent g
headIdentityKey (HCon c _)      = "C:" ++ unIdent c
headIdentityKey (HPrim p _ _)   = "P:" ++ p
headIdentityKey (HLam lg j _ _) = "L:" ++ show (lgUid lg) ++ "." ++ show j

headShortName :: Head -> String
headShortName (HGlobal g _)   = sanitize (unIdent g)
headShortName (HCon c _)      = sanitize (unIdent c)
headShortName (HPrim p _ _)   = sanitize p
headShortName (HLam lg j _ _) =
  if j < length (lgNames lg)
  then sanitize (unIdent (lgNames lg !! j))
  else "lam" ++ sanitize (show (lgUid lg))

lookupEnv :: SLoc -> Ident -> Env -> Val
lookupEnv loc x env =
  case lookup x (envVars env) of
    Just v  -> v
    Nothing -> mhsErrorLoc loc ("internal error: unbound var in Spec: " ++ showIdent x)

extendEnv :: Ident -> Val -> Env -> Env
extendEnv x v env = env { envVars = (x, v) : envVars env }

transApp :: Env -> Exp -> [Val] -> SpecM FExp
transApp env (Exp ty loc node) vs =
  let inReg = envInRegion env
  in case node of
       CVar x -> applyVal inReg loc (lookupEnv loc x env) vs
       CGlobal g ts -> do
         tbl <- gets spTables
         case lookupPrim tbl g of
           Just p -> do
             pty <- headType (HGlobal g ts)
             applyClo inReg loc (Clo (HPrim p pty loc) []) vs
           Nothing ->
             applyClo inReg loc (Clo (HGlobal g ts) []) vs
       CCon c ts
         | unIdent c == "Data.Bool_Type.True"  ->
             if null vs then return (FAtom (ABool True))
             else mhsErrorLoc loc "internal error: True applied to arguments"
         | unIdent c == "Data.Bool_Type.False" ->
             if null vs then return (FAtom (ABool False))
             else mhsErrorLoc loc "internal error: False applied to arguments"
         | otherwise -> do
             tbl <- gets spTables
             case lookupConInfo tbl c of
               Nothing -> mhsErrorLoc loc ("internal error: unknown constructor " ++ showIdent c)
               Just ci
                 | not (ciNewtype ci) && null (ciFields ci) -> do
                     mt <- mtyOf loc (TCon (ciType ci) ts)
                     case mt of
                       MUnit ->
                         if null vs then return (FAtom AUnit)
                         else mhsErrorLoc loc "internal error: unit value applied to arguments"
                       _ -> applyClo inReg loc (Clo (HCon c ts) []) vs
                 | otherwise ->
                     applyClo inReg loc (Clo (HCon c ts) []) vs
       CLit n ->
         if null vs then return (FAtom (AInt n))
         else mhsErrorLoc loc "internal error: Int literal applied to arguments"
       CStr s ->
         if null vs then return (FAtom (AStr s))
         else mhsErrorLoc loc "internal error: Str literal applied to arguments"
       CApp f args
         | CGlobal g _ <- eNode f, unIdent g == "FastPrelude.$", (f1 : restArgs) <- args ->
             let (f0, as0) = flattenCApp f1
             in transApp env (Exp (eTy (Exp ty loc (CApp f args))) loc (CApp f0 (as0 ++ restArgs))) vs
         | CGlobal g _ <- eNode f, unIdent g == "FastPrelude.withRegion", [capExp, actExp] <- args ->
             case vs of
               [wVal] -> do
                 let retTy = case ty of
                               TFun _ r -> r
                               _        -> ty
                 retMTy <- mtyOf loc retTy
                 layouts <- gets spLayouts
                 if not (isRegionFree layouts retMTy)
                   then mhsErrorLoc loc ("value of type " ++ showTy retTy ++ " escapes region")
                   else transVal env capExp $ \capV -> do
                     capA <- expectAtom loc "withRegion capacity must be an Int" capV
                     body <- transApp (env { envInRegion = True }) actExp [wVal]
                     return (FRegion capA body)
               (_ : _ : _) ->
                 mhsErrorLoc loc "function value escapes region"
               [] ->
                 mhsErrorLoc loc "internal error: withRegion missing world argument"
         | null vs, length args == 2, CGlobal g [] <- eNode f, unIdent g == "FastPrelude.&&" -> do
             let [a, b] = args
             transVal env a $ \va -> case va of
               VAtom atomA -> do
                 fb <- transApp env b []
                 return (FIf atomA fb (FAtom (ABool False)))
               VClo _ -> mhsErrorLoc loc "internal error: non-bool in &&"
         | null vs, length args == 2, CGlobal g [] <- eNode f, unIdent g == "FastPrelude.||" -> do
             let [a, b] = args
             transVal env a $ \va -> case va of
               VAtom atomA -> do
                 fb <- transApp env b []
                 return (FIf atomA (FAtom (ABool True)) fb)
               VClo _ -> mhsErrorLoc loc "internal error: non-bool in ||"
         | otherwise ->
             transArgs env args (\avs -> transApp env f (avs ++ vs))
       CLam _ _ ps body ->
         let n = length ps
         in if length vs < n
            then mhsErrorLoc loc "internal error: under-saturated lambda in transApp"
            else
              let (used, rest) = splitAt n vs
                  env' = env { envVars = zip (map fst ps) used ++ envVars env }
              in transApp env' body rest
       CLet x e b ->
         transVal env e (\v -> transApp (extendEnv x v env) b vs)
       CLetRec uid binds b ->
         let names = map fst binds
             lams  = map snd binds
             lg    = LamGroup uid loc names lams
             capVars = filter (`notElem` names) (concatMap freeVarsExp lams)
             cap     = [ (v, lookupEnv loc v env) | v <- nubIdents capVars ]
             recBinds = [ (nm, VClo (Clo (HLam lg j (envOuterTys env) cap) []))
                        | (j, nm) <- zip [0..] names ]
             env' = env { envVars = recBinds ++ envVars env }
         in transApp env' b vs
       CIf c t e ->
         transVal env c $ \vc -> case vc of
           VAtom ac -> do
             ft <- transApp env t vs
             fe <- transApp env e vs
             return (FIf ac ft fe)
           VClo _ -> mhsErrorLoc loc "internal error: function value in if condition"
       CCase scrut scrutVar alts mdef ->
         transVal env scrut $ \sv -> case sv of
           VClo _ -> mhsErrorLoc loc "internal error: case on function value"
           VAtom a -> do
             let envS = extendEnv scrutVar (VAtom a) env
             scMTy <- mtyOf (eLoc scrut) (eTy scrut)
             case scMTy of
               MBool -> do
                 let mTrue  = lookup (mkIdent "Data.Bool_Type.True")  [ (c, b) | (c, _, b) <- alts ]
                     mFalse = lookup (mkIdent "Data.Bool_Type.False") [ (c, b) | (c, _, b) <- alts ]
                     doDef  = case mdef of
                                Just d  -> transApp envS d vs
                                Nothing -> return (FTrap "pattern match failure")
                 ft <- maybe doDef (\b -> transApp envS b vs) mTrue
                 ff <- maybe doDef (\b -> transApp envS b vs) mFalse
                 return (FIf a ft ff)
               MUnit ->
                 case alts of
                   ((_, _, b) : _) -> transApp envS b vs
                   [] -> case mdef of
                           Just d  -> transApp envS d vs
                           Nothing -> return (FTrap "pattern match failure")
               MData layIdx -> transDataCase envS a layIdx alts mdef vs
               MBox  layIdx -> transDataCase envS a layIdx alts mdef vs
               _ ->
                 mhsErrorLoc loc ("internal error: direct case on non-ADT type " ++ showMTy scMTy)
       CTrap msg ->
         return (FTrap msg)

transDataCase :: Env -> Atom -> Int -> [(Ident, [(Ident, Ty)], Exp)] -> Maybe Exp -> [Val] -> SpecM FExp
transDataCase envS a layIdx alts mdef vs = do
  st <- get
  let tbl = spTables st
      Layout _ conLayouts _ = spLayouts st !! layIdx
  alts' <- mapM (transCaseAlt tbl envS conLayouts vs) alts
  mdef' <- if length alts' == length conLayouts
           then return Nothing
           else case mdef of
                  Just d  -> Just <$> transApp envS d vs
                  Nothing -> return Nothing
  return (FCase a alts' mdef')

transCaseAlt :: Tables -> Env -> [(String, [MTy])] -> [Val] -> (Ident, [(Ident, Ty)], Exp) -> SpecM (Int, [FVar], FExp)
transCaseAlt tbl envS conLayouts vs (conId, fbinds, body) =
  case lookupConInfo tbl conId of
    Nothing -> mhsErrorLoc (eLoc body) ("internal error: unknown con in case: " ++ showIdent conId)
    Just ci -> do
      let tag = ciTag ci
          (_, fmtys) = conLayouts !! tag
      fvars <- mapM (\(fid, mt) -> freshFVar (unIdent fid) mt) (zip (map fst fbinds) fmtys)
      let envAlt = envS { envVars = zip (map fst fbinds) (map (VAtom . AVar) fvars) ++ envVars envS }
      body' <- transApp envAlt body vs
      return (tag, fvars, body')

transVal :: Env -> Exp -> (Val -> SpecM FExp) -> SpecM FExp
transVal env e@(Exp ty loc node) k
  | not (isFunTy ty) = do
      fe <- transApp env e []
      case fe of
        FAtom a -> k (VAtom a)
        _ -> do
          mt <- mtyOf loc ty
          v  <- freshFVar "tmp" mt
          rest <- k (VAtom (AVar v))
          return (FLet v fe rest)
  | otherwise =
      case node of
        CVar x -> k (lookupEnv loc x env)
        CGlobal g ts -> do
          tbl <- gets spTables
          case lookupPrim tbl g of
            Just p  -> k (VClo (Clo (HPrim p ty loc) []))
            Nothing -> k (VClo (Clo (HGlobal g ts) []))
        CCon c ts ->
          k (VClo (Clo (HCon c ts) []))
        CApp f args
          | CGlobal g _ <- eNode f, unIdent g == "FastPrelude.$", (f1 : restArgs) <- args ->
              let (f0, as0) = flattenCApp f1
              in transVal env (Exp ty loc (CApp f0 (as0 ++ restArgs))) k
          | CGlobal g _ <- eNode f, unIdent g == "FastPrelude.withRegion", [_, _] <- args ->
              etaExpandVal env e k
          | otherwise ->
              transArgs env args $ \avs ->
                transVal env f $ \vf -> case vf of
                  VClo (Clo h us) -> k (VClo (Clo h (us ++ avs)))
                  VAtom _ -> mhsErrorLoc loc "internal error: applying non-function value"
        CLam lamLoc uid _ _ ->
          let lg = LamGroup uid lamLoc [] [e]
              cap = [ (v, lookupEnv loc v env) | v <- nubIdents (freeVarsExp e) ]
          in k (VClo (Clo (HLam lg 0 (envOuterTys env) cap) []))
        _ -> etaExpandVal env e k

flattenCApp :: Exp -> (Exp, [Exp])
flattenCApp (Exp _ _ (CApp f as)) =
  let (f0, as0) = flattenCApp f
  in (f0, as0 ++ as)
flattenCApp e = (e, [])

etaExpandVal :: Env -> Exp -> (Val -> SpecM FExp) -> SpecM FExp
etaExpandVal env e@(Exp ty loc _) k = do
  let (paramTys, retTy) = tyArrows ty
  etaUid <- freshEtaUid
  params <- mapM (\ (idx, pt) -> do
                    let nm = mkIdentSLoc loc ("$eta_" ++ show (negate etaUid) ++ "_" ++ show idx)
                    return (nm, pt)) (zip [0 :: Int ..] paramTys)
  let argExps = [ Exp pt loc (CVar nm) | (nm, pt) <- params ]
      bodyExp = Exp retTy loc (CApp e argExps)
      lamExp  = Exp ty loc (CLam loc etaUid params bodyExp)
      lg      = LamGroup etaUid loc [] [lamExp]
      cap     = [ (v, lookupEnv loc v env) | v <- nubIdents (freeVarsExp lamExp) ]
  k (VClo (Clo (HLam lg 0 (envOuterTys env) cap) []))

transArgs :: Env -> [Exp] -> ([Val] -> SpecM FExp) -> SpecM FExp
transArgs _ [] k = k []
transArgs env (a:as) k =
  transVal env a (\v -> transArgs env as (\vs -> k (v : vs)))

applyVal :: Bool -> SLoc -> Val -> [Val] -> SpecM FExp
applyVal _     _   (VAtom a) [] = return (FAtom a)
applyVal _     loc (VAtom _) _  = mhsErrorLoc loc "internal error: atom applied to arguments"
applyVal inReg loc (VClo c)  vs = applyClo inReg loc c vs

applyClo :: Bool -> SLoc -> Clo -> [Val] -> SpecM FExp
applyClo inReg loc (Clo h us) vs = do
  let allArgs = us ++ vs
  ar <- headArity h
  if length allArgs == ar
    then callClo inReg loc h allArgs
    else mhsErrorLoc loc ("internal error: closure arity mismatch for " ++ headDisplayName h
                          ++ ": expected " ++ show ar ++ ", got " ++ show (length allArgs))

callClo :: Bool -> SLoc -> Head -> [Val] -> SpecM FExp
callClo inReg loc h vs =
  case h of
    HPrim "fast.withRegion" ty ploc ->
      case vs of
        [capV, actV, wV] -> do
          let eloc = orSLoc ploc loc
          capA <- expectAtom eloc "withRegion capacity must be an Int" capV
          _wA  <- expectAtom eloc "withRegion world token must be unit" wV
          let (_, retTy) = tyArrows ty
          retMTy <- mtyOf eloc retTy
          layouts <- gets spLayouts
          if not (isRegionFree layouts retMTy)
            then mhsErrorLoc eloc ("value of type " ++ showTy retTy ++ " escapes region")
            else do
              body <- applyVal True eloc actV [wV]
              return (FRegion capA body)
        (_ : _ : _ : _ : _) ->
          mhsErrorLoc (orSLoc ploc loc) "function value escapes region"
        _ -> mhsErrorLoc (orSLoc ploc loc) "internal error: fast.withRegion arity mismatch"

    HPrim "fast.panic" _ ploc ->
      case vs of
        (msgV : _) -> do
          msgA <- expectAtom (orSLoc ploc loc) "panic message must be a Str" msgV
          return (FPanic msgA)
        [] -> mhsErrorLoc (orSLoc ploc loc) "internal error: fast.panic with 0 args"

    HPrim "fast.exit" _ ploc ->
      case vs of
        (codeV : _wV : _) -> do
          codeA <- expectAtom (orSLoc ploc loc) "exitWith code must be an Int" codeV
          return (FExit codeA)
        _ -> mhsErrorLoc (orSLoc ploc loc) "internal error: fast.exit arity mismatch"

    HPrim "fast.newRef" _ ploc -> do
      let eloc = orSLoc ploc loc
      if not inReg
        then mhsErrorLoc eloc "allocation outside of any region (wrap the computation in withRegion)"
        else do
          atoms <- mapM (expectAtom eloc "function value passed to newRef") vs
          case atoms of
            [valA, _wA] -> do
              layouts <- gets spLayouts
              if not (isRegionFree layouts (atomMTy valA))
                then mhsErrorLoc eloc "Ref contents must be region-free"
                else return (FPrim "fast.newRef" atoms)
            _ -> mhsErrorLoc eloc "internal error: fast.newRef arity mismatch"

    HPrim "fast.writeRef" _ ploc -> do
      let eloc = orSLoc ploc loc
      atoms <- mapM (expectAtom eloc "function value passed to writeRef") vs
      case atoms of
        [_refA, valA, _wA] -> do
          layouts <- gets spLayouts
          if not (isRegionFree layouts (atomMTy valA))
            then mhsErrorLoc eloc "Ref contents must be region-free"
            else return (FPrim "fast.writeRef" atoms)
        _ -> mhsErrorLoc eloc "internal error: fast.writeRef arity mismatch"

    HPrim p _ ploc -> do
      let eloc = orSLoc ploc loc
      if p `notElem` supportedPrims
        then mhsErrorLoc eloc ("primitive '" ++ p ++ "' is not supported by the FastHs backend")
        else if p `elem` allocPrims && not inReg
          then mhsErrorLoc eloc "allocation outside of any region (wrap the computation in withRegion)"
          else do
            atoms <- mapM (expectAtom eloc ("function value passed to primitive '" ++ p ++ "'")) vs
            return (FPrim p atoms)

    HCon c ts -> do
      tbl <- gets spTables
      case lookupConInfo tbl c of
        Nothing -> mhsErrorLoc loc ("internal error: missing con " ++ showIdent c)
        Just ci
          | ciNewtype ci ->
              case vs of
                (v0 : rest) -> applyVal inReg loc v0 rest
                []          -> mhsErrorLoc loc "internal error: newtype constructor with 0 args"
          | otherwise -> do
              let cloc = orSLoc (slocIdent c) loc
              atoms <- mapM (\(idx, v) ->
                               expectAtom cloc ("function value escapes into data: constructor '"
                                                ++ showIdent c ++ "' field " ++ show idx) v)
                            (zip [0 :: Int ..] vs)
              mt <- mtyOf cloc (TCon (ciType ci) ts)
              case mt of
                MUnit -> return (FAtom AUnit)
                MData _ -> return (FCon mt (ciTag ci) atoms)
                MBox _ ->
                  if null atoms
                  then return (FConstCell mt (ciTag ci))
                  else if not inReg
                       then mhsErrorLoc cloc "allocation outside of any region (wrap the computation in withRegion)"
                       else return (FAlloc mt (ciTag ci) atoms)
                _ -> mhsErrorLoc cloc ("internal error: unexpected MTy for constructor: " ++ showMTy mt)

    HGlobal _ _  -> callInst inReg h vs
    HLam _ _ _ _ -> callInst inReg h vs

expectAtom :: SLoc -> String -> Val -> SpecM Atom
expectAtom _   _   (VAtom a) = return a
expectAtom loc msg (VClo _)  = mhsErrorLoc loc msg

-- Function specialization and memoization
callInst :: Bool -> Head -> [Val] -> SpecM FExp
callInst inReg h vs = do
  let regPfx = if inReg then "R1|" else "R0|"
      key    = regPfx ++ keyHead h ++ "|" ++ concatMap shapeVal vs
      keyId  = mkIdent key
  st <- get
  case M.lookup keyId (spMemo st) of
    Just fnName ->
      return (FCall fnName (leavesHead h ++ concatMap leavesVal vs))
    Nothing -> do
      checkLimits h vs
      let n = spNextFun st
          fnName = "fh" ++ show n ++ "_" ++ headShortName h
          hid = mkIdent (headIdentityKey h)
          oldCnt = fromMaybe 0 (M.lookup hid (spHeadCounts st))
      put st {
        spNextFun    = n + 1,
        spMemo       = M.insert keyId fnName (spMemo st),
        spHeadCounts = M.insert hid (oldCnt + 1) (spHeadCounts st)
        }
      (h', ps1) <- freshenHead h
      freshened <- mapM freshenVal vs
      let (vs', pss) = unzip freshened
          params = ps1 ++ concat pss
      ht <- headType h'
      let (_, retTy) = tyArrows ht
      retMTy <- mtyOf (headLoc h) retTy
      body <- instBody inReg h' vs'
      stEnd <- get
      put stEnd { spFuns = FFun fnName params retMTy inReg body : spFuns stEnd }
      return (FCall fnName (leavesHead h ++ concatMap leavesVal vs))

checkLimits :: Head -> [Val] -> SpecM ()
checkLimits h vs = do
  st <- get
  let hid = mkIdent (headIdentityKey h)
      cnt = fromMaybe 0 (M.lookup hid (spHeadCounts st))
      depth = max (headDepth h) (maximum (0 : map valDepth vs))
      tdepth = headTyDepth h
      total = spNextFun st
  if cnt >= maxInstancesPerHead || depth > maxShapeDepth || tdepth > maxShapeDepth || total >= maxTotalInstances
    then mhsErrorLoc (headLoc h)
           ("unbounded specialization of '" ++ headDisplayName h
            ++ "': function arguments or types grow on recursive calls")
    else return ()

instBody :: Bool -> Head -> [Val] -> SpecM FExp
instBody inReg (HGlobal g ts) vs = do
  ((tvs, _), body0) <- getCore g
  let body = substTysExp (zip tvs ts) body0
  transApp (Env [] ts inReg) body vs
instBody inReg (HLam lg j outerTys envFresh) vs = do
  let selfBinds = [ (nm, VClo (Clo (HLam lg k outerTys envFresh) []))
                  | (k, nm) <- zip [0..] (lgNames lg) ]
      env = Env (selfBinds ++ envFresh) outerTys inReg
  transApp env (lgLams lg !! j) vs
instBody _ h _ =
  mhsErrorLoc (headLoc h) ("internal error: instBody on non-function head: " ++ headDisplayName h)

-- Shape keys, depths, freshening, and leaf extraction (strictly matching order!)
shapeVal :: Val -> String
shapeVal (VAtom a)            = "a(" ++ showMTy (atomMTy a) ++ ");"
shapeVal (VClo (Clo h args))  = "c(" ++ keyHead h ++ "|" ++ concatMap shapeVal args ++ ");"

keyHead :: Head -> String
keyHead (HGlobal g ts) = "G:" ++ unIdent g ++ "[" ++ intercalate "," (map showTy ts) ++ "]"
keyHead (HCon c ts)    = "C:" ++ unIdent c ++ "[" ++ intercalate "," (map showTy ts) ++ "]"
keyHead (HPrim p _ _)  = "P:" ++ p
keyHead (HLam lg j ts cap) =
  "L:" ++ show (lgUid lg) ++ "." ++ show j
  ++ "[" ++ intercalate "," (map showTy ts) ++ "]"
  ++ "{" ++ concatMap (\(i, v) -> unIdent i ++ "=" ++ shapeVal v) cap ++ "}"

valDepth :: Val -> Int
valDepth (VAtom _)           = 0
valDepth (VClo (Clo h args)) = 1 + max (headDepth h) (maximum (0 : map valDepth args))

headDepth :: Head -> Int
headDepth (HLam _ _ _ cap) = maximum (0 : map (valDepth . snd) cap)
headDepth _                = 0

tyDepth :: Ty -> Int
tyDepth (TCon _ ts) = 1 + maximum (0 : map tyDepth ts)
tyDepth (TFun a b)  = 1 + max (tyDepth a) (tyDepth b)
tyDepth _           = 1

headTyDepth :: Head -> Int
headTyDepth (HGlobal _ ts)  = maximum (0 : map tyDepth ts)
headTyDepth (HCon _ ts)     = maximum (0 : map tyDepth ts)
headTyDepth (HLam _ _ ts _) = maximum (0 : map tyDepth ts)
headTyDepth _               = 0

freshenVal :: Val -> SpecM (Val, [FVar])
freshenVal (VAtom a) = do
  v <- freshFVar "arg" (atomMTy a)
  return (VAtom (AVar v), [v])
freshenVal (VClo (Clo h args)) = do
  (h', ps1) <- freshenHead h
  res <- mapM freshenVal args
  let (args', pss) = unzip res
  return (VClo (Clo h' args'), ps1 ++ concat pss)

freshenHead :: Head -> SpecM (Head, [FVar])
freshenHead (HLam lg j ts cap) = do
  res <- mapM (\(i, v) -> do { (v', ps) <- freshenVal v; return ((i, v'), ps) }) cap
  let (cap', pss) = unzip res
  return (HLam lg j ts cap', concat pss)
freshenHead h = return (h, [])

leavesVal :: Val -> [Atom]
leavesVal (VAtom a)           = [a]
leavesVal (VClo (Clo h args)) = leavesHead h ++ concatMap leavesVal args

leavesHead :: Head -> [Atom]
leavesHead (HLam _ _ _ cap) = concatMap (leavesVal . snd) cap
leavesHead _                = []

nubIdents :: [Ident] -> [Ident]
nubIdents [] = []
nubIdents (x:xs) = x : nubIdents (filter (/= x) xs)

showFProg :: FProg -> String
showFProg prog =
  "=== Layouts ===\n"
  ++ concat [ "L" ++ show i ++ (if lyBoxed ly then " [boxed] " else " [val] ")
              ++ "(" ++ lyName ly ++ ") = "
              ++ intercalate " | " [ c ++ "(" ++ intercalate ", " (map showMTy fs) ++ ")" | (c, fs) <- lyCons ly ]
              ++ "\n"
            | (i, ly) <- zip [0 :: Int ..] (fpLayouts prog) ]
  ++ "\n=== Entry: " ++ fpMain prog ++ " ===\n\n"
  ++ concatMap showFFun (fpFuns prog)

showFFun :: FFun -> String
showFFun fn =
  "fun " ++ ffName fn ++ (if ffInRegion fn then " [region]" else "")
  ++ "(" ++ intercalate ", " [ n ++ ":" ++ showMTy t | (n, t) <- ffParams fn ]
  ++ ") -> " ++ showMTy (ffRet fn) ++ " =\n  "
  ++ showFExp 2 (ffBody fn) ++ "\n\n"

showAtom :: Atom -> String
showAtom (AVar (n, _)) = n
showAtom (AInt k)      = show k
showAtom (ABool b)     = if b then "true" else "false"
showAtom AUnit         = "()"
showAtom (AStr s)      = show s

showFExp :: Int -> FExp -> String
showFExp ind e =
  let pad = replicate ind ' '
  in case e of
       FAtom a -> showAtom a
       FCall f as -> f ++ "(" ++ intercalate ", " (map showAtom as) ++ ")"
       FPrim p as -> "prim[" ++ p ++ "](" ++ intercalate ", " (map showAtom as) ++ ")"
       FCon t tag as -> "con " ++ showMTy t ++ "#" ++ show tag ++ "(" ++ intercalate ", " (map showAtom as) ++ ")"
       FAlloc t tag as -> "alloc " ++ showMTy t ++ "#" ++ show tag ++ "(" ++ intercalate ", " (map showAtom as) ++ ")"
       FConstCell t tag -> "const_cell " ++ showMTy t ++ "#" ++ show tag
       FRegion cap b -> "withRegion(" ++ showAtom cap ++ ") {\n" ++ replicate (ind + 2) ' ' ++ showFExp (ind + 2) b ++ "\n" ++ pad ++ "}"
       FLet (n, t) rhs b ->
         "let " ++ n ++ ":" ++ showMTy t ++ " = " ++ showFExp (ind + 2) rhs
         ++ "\n" ++ pad ++ "in " ++ showFExp ind b
       FIf c t f ->
         "if " ++ showAtom c
         ++ "\n" ++ pad ++ "then " ++ showFExp (ind + 2) t
         ++ "\n" ++ pad ++ "else " ++ showFExp (ind + 2) f
       FCase a alts md ->
         "case " ++ showAtom a ++ " of\n"
         ++ concat [ replicate (ind + 2) ' ' ++ "tag" ++ show tag
                     ++ "(" ++ intercalate ", " [ n ++ ":" ++ showMTy t | (n, t) <- vs ] ++ ") -> "
                     ++ showFExp (ind + 4) b ++ "\n"
                   | (tag, vs, b) <- alts ]
         ++ case md of
              Nothing -> ""
              Just d  -> replicate (ind + 2) ' ' ++ "_ -> " ++ showFExp (ind + 4) d
       FTrap m  -> "trap(" ++ show m ++ ")"
       FPanic a -> "panic(" ++ showAtom a ++ ")"
       FExit a  -> "exit(" ++ showAtom a ++ ")"
