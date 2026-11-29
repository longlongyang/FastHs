module FastHs.Core(
  ConInfo(..),
  DataInfo(..),
  Tables(..),
  buildTables,
  lookupSig, lookupConInfo, lookupDataInfo, lookupPrim,
  Exp(..), Node(..),
  CoreState(..), initCoreState,
  getGlobalCore,
  freeVarsExp,
  substTysExp,
  showCoreExp,
  ) where
import Data.List(nub, intercalate)
import Data.Maybe(fromMaybe, isJust)
import qualified Mhs.IntMap as IM
import MicroHs.Error(mhsError, mhsErrorLoc)
import MicroHs.Expr
import MicroHs.Graph(stronglyConnComp, SCC(..))
import MicroHs.Ident
import qualified MicroHs.IdentMap as M
import MicroHs.State
import MicroHs.TypeCheck(TModule(..))
import FastHs.Load(LoadedModule(..))
import FastHs.Ty

data ConInfo = ConInfo {
  ciName    :: Ident,
  ciType    :: Ident,
  ciTyVars  :: [Ident],
  ciTag     :: Int,
  ciFields  :: [Ty],
  ciAll     :: [Ident],
  ciNewtype :: Bool
  } deriving (Show)

data DataInfo = DataInfo {
  diTyVars :: [Ident],
  diCons   :: [Ident],
  diLoc    :: SLoc,
  diBoxed  :: Bool
  } deriving (Show)

data Tables = Tables {
  tblTypeEnv :: TypeEnv,
  tblRawSigs :: M.Map (SLoc, EType),
  tblFcns    :: M.Map [Eqn],
  tblPrims   :: M.Map String,
  tblCons    :: M.Map ConInfo,
  tblData    :: M.Map DataInfo
  }

data Exp = Exp {
  eTy   :: Ty,
  eLoc  :: SLoc,
  eNode :: Node
  } deriving (Show)

data Node
  = CVar Ident
  | CGlobal Ident [Ty]
  | CCon Ident [Ty]
  | CLit Integer
  | CStr String
  | CApp Exp [Exp]
  | CLam SLoc Int [(Ident, Ty)] Exp
  | CLet Ident Exp Exp
  | CLetRec Int [(Ident, Exp)] Exp
  | CIf Exp Exp Exp
  | CCase Exp Ident [(Ident, [(Ident, Ty)], Exp)] (Maybe Exp)
  | CTrap String
  deriving (Show)

-- Build global tables from all loaded modules and mark recursive-SCC data types as boxed
buildTables :: [LoadedModule] -> Tables
buildTables mods =
  let tenv = foldl addTypeEnv emptyTypeEnv mods
      tbl0 = Tables tenv M.empty M.empty M.empty M.empty M.empty
      tbl1 = foldl addModTables tbl0 mods
  in markBoxedData tbl1

markBoxedData :: Tables -> Tables
markBoxedData tbl =
  let dataList = M.toList (tblData tbl)
      edges = [ (d, d, depsOf di) | (d, di) <- dataList ]
      depsOf di = nub (concatMap conDeps (diCons di))
      conDeps c =
        case M.lookup c (tblCons tbl) of
          Nothing -> []
          Just ci -> concatMap collectTConIdents (ciFields ci)
      sccs = stronglyConnComp edges
      boxedIds = [ d | CyclicSCC ds <- sccs, d <- ds ]
      upd (d, di) = (d, di { diBoxed = d `elem` boxedIds })
  in tbl { tblData = M.fromList (map upd dataList) }

addTypeEnv :: TypeEnv -> LoadedModule -> TypeEnv
addTypeEnv env lm = foldl (addDefTypeEnv (lmName lm) (lmIsUser lm)) env (tBindingsOf (lmModule lm))

addDefTypeEnv :: IdentModule -> Bool -> TypeEnv -> EDef -> TypeEnv
addDefTypeEnv mn _ env (Type (name, idks) rhs) =
  let qn = qualIdent mn name
      ps = map idKindIdent idks
      r  = rawETypeToTy rhs
  in env { teSyns = M.insert qn (ps, r) (teSyns env) }
addDefTypeEnv mn isUser env (Newtype (name, idks) (Constr exts ctx c _ fields) _) =
  if isUser && (not (null exts) || not (null ctx))
  then mhsErrorLoc (getSLoc c) "existential and constrained constructors are not supported"
  else
    let qn = qualIdent mn name
        ps = map idKindIdent idks
        fts = constrFieldTypes fields
    in case fts of
         [ft] -> env { teNewtypes = M.insert qn (ps, rawETypeToTy ft) (teNewtypes env) }
         _    -> mhsErrorLoc (getSLoc c) "newtype must have exactly one field"
addDefTypeEnv _ _ env _ = env

constrFieldTypes :: Either [SType] [ConstrField] -> [EType]
constrFieldTypes (Left sts)  = map snd sts
constrFieldTypes (Right cfs) = map (snd . snd) cfs

addModTables :: Tables -> LoadedModule -> Tables
addModTables tbl lm = foldl (addDefTable (lmName lm) (lmIsUser lm)) tbl (tBindingsOf (lmModule lm))

addDefTable :: IdentModule -> Bool -> Tables -> EDef -> Tables
addDefTable mn isUser tbl def =
  case def of
    Sign is et ->
      let ins t i =
            let qi = qualIdent mn i
            in t { tblRawSigs = M.insert qi (getSLoc i, et) (tblRawSigs t) }
      in foldl ins tbl is
    Fcn f eqns ->
      case isPrimEqns eqns of
        Just p  -> tbl { tblPrims = M.insert f p (tblPrims tbl) }
        Nothing -> tbl { tblFcns  = M.insert f eqns (tblFcns tbl) }
    PatBind p _ | isUser ->
      mhsErrorLoc (getSLoc p) "top-level pattern bindings are not supported"
    Data (name, idks) cs _ ->
      let qd = qualIdent mn name
          tvs = map idKindIdent idks
          allCs = [ qualIdent mn c | Constr _ _ c _ _ <- cs ]
          di = DataInfo tvs allCs (getSLoc name) False
          mkCon tag (Constr exts ctx c _ fields) =
            if isUser && (not (null exts) || not (null ctx))
            then mhsErrorLoc (getSLoc c) "existential and constrained constructors are not supported"
            else
              let qc = qualIdent mn c
                  fts = map (expandTy (getSLoc c) (tblTypeEnv tbl) . rawETypeToTy) (constrFieldTypes fields)
              in (qc, ConInfo qc qd tvs tag fts allCs False)
          conEntries = zipWith mkCon [0..] cs
          cons' = foldl (\m (k, v) -> M.insert k v m) (tblCons tbl) conEntries
      in tbl { tblData = M.insert qd di (tblData tbl), tblCons = cons' }
    Newtype (name, idks) (Constr exts ctx c _ fields) _ ->
      if isUser && (not (null exts) || not (null ctx))
      then mhsErrorLoc (getSLoc c) "existential and constrained constructors are not supported"
      else
        let qd = qualIdent mn name
            tvs = map idKindIdent idks
            qc = qualIdent mn c
            fts = map (expandTy (getSLoc c) (tblTypeEnv tbl) . rawETypeToTy) (constrFieldTypes fields)
            ci = ConInfo qc qd tvs 0 fts [qc] True
        in tbl { tblCons = M.insert qc ci (tblCons tbl) }
    _ -> tbl

isPrimEqns :: [Eqn] -> Maybe String
isPrimEqns [Eqn [] (EAlts [([], ELit _ (LPrim op))] [])] = Just (primOpName op)
isPrimEqns _ = Nothing

lookupSig :: Tables -> Ident -> Maybe ([Ident], Ty)
lookupSig tbl i =
  case M.lookup i (tblRawSigs tbl) of
    Nothing -> Nothing
    Just (loc, et) -> Just (etypeToScheme loc (tblTypeEnv tbl) et)

lookupPrim :: Tables -> Ident -> Maybe String
lookupPrim tbl i = M.lookup i (tblPrims tbl)

lookupConInfo :: Tables -> Ident -> Maybe ConInfo
lookupConInfo tbl i =
  case M.lookup i (tblCons tbl) of
    Just ci -> Just ci
    Nothing ->
      case getTupleConstr i of
        Just 0 ->
          let u = mkIdent "()"
          in Just (ConInfo u u [] 0 [] [u] False)
        Just n ->
          let tc = tupleConstr noSLoc n
              tvs = [ mkIdent ("$t" ++ show k) | k <- [1..n] ]
          in Just (ConInfo tc tc tvs 0 (map TVar tvs) [tc] False)
        Nothing -> Nothing

lookupDataInfo :: Tables -> Ident -> Maybe DataInfo
lookupDataInfo tbl i =
  case M.lookup i (tblData tbl) of
    Just di -> Just di
    Nothing ->
      case getTupleConstr i of
        Just 0 ->
          let u = mkIdent "()"
          in Just (DataInfo [] [u] (getSLoc i) False)
        Just n ->
          let tc = tupleConstr noSLoc n
              tvs = [ mkIdent ("$t" ++ show k) | k <- [1..n] ]
          in Just (DataInfo tvs [tc] (getSLoc i) False)
        Nothing -> Nothing

-- Global Core cache
data CoreState = CoreState {
  csNextId  :: Int,
  csGlobals :: M.Map (([Ident], Ty), Exp)
  }

initCoreState :: CoreState
initCoreState = CoreState 1 M.empty

getGlobalCore :: Tables -> Ident -> State CoreState (([Ident], Ty), Exp)
getGlobalCore tbl g = do
  st <- get
  case M.lookup g (csGlobals st) of
    Just res -> return res
    Nothing -> do
      let sig@(_, sigTy) =
            case lookupSig tbl g of
              Just s  -> s
              Nothing -> mhsErrorLoc (getSLoc g) ("missing type signature for global: " ++ showIdent g)
          eqns =
            case M.lookup g (tblFcns tbl) of
              Just eq -> eq
              Nothing -> mhsErrorLoc (getSLoc g) ("missing definition for global: " ++ showIdent g)
          convSt0 = ConvState (csNextId st) 0
          (rawExp, convSt1) = runState (convTopEqns tbl (getSLoc g) eqns) convSt0
          (zonkedExp, _) = inferAndZonk tbl (getSLoc g) sigTy rawExp (cvNextMeta convSt1)
          res = (sig, zonkedExp)
      put st { csNextId = cvNextId convSt1, csGlobals = M.insert g res (csGlobals st) }
      return res

-- Conversion monad
data ConvState = ConvState {
  cvNextId   :: Int,
  cvNextMeta :: Int
  }

type ConvM a = State ConvState a
type LocalEnv = [(Ident, Ident)]

freshId :: ConvM Int
freshId = do
  st <- get
  let n = cvNextId st
  put st { cvNextId = n + 1 }
  return n

freshLocal :: Ident -> ConvM Ident
freshLocal orig = do
  n <- freshId
  let base = unIdent orig
  return (mkIdentSLoc (getSLoc orig) (base ++ "#" ++ show n))

freshMeta :: ConvM Ty
freshMeta = do
  st <- get
  let n = cvNextMeta st
  put st { cvNextMeta = n + 1 }
  return (TMeta n)

freshMetas :: Int -> ConvM [Ty]
freshMetas n = mapM (const freshMeta) [1..n]

mkExp :: SLoc -> Node -> ConvM Exp
mkExp loc nd = do
  t <- freshMeta
  return (Exp t loc nd)

mkVar :: SLoc -> Ident -> ConvM Exp
mkVar loc x = mkExp loc (CVar x)

int64Min, int64Max :: Integer
int64Min = -9223372036854775808
int64Max =  9223372036854775807

mkLit :: SLoc -> Integer -> ConvM Exp
mkLit loc n
  | n < int64Min || n > int64Max = mhsErrorLoc loc ("integer literal out of 64-bit Int range: " ++ show n)
  | otherwise = mkExp loc (CLit n)

mkPatternFail :: SLoc -> ConvM Exp
mkPatternFail loc =
  let msg = if isNoSLoc loc then "pattern match failure" else showSLoc loc ++ ": pattern match failure"
  in mkExp loc (CTrap msg)

convTopEqns :: Tables -> SLoc -> [Eqn] -> ConvM Exp
convTopEqns tbl loc eqns = convEqns tbl [] loc eqns

convEqns :: Tables -> LocalEnv -> SLoc -> [Eqn] -> ConvM Exp
convEqns _ _ loc [] = mkExp loc (CTrap "empty function definition")
convEqns tbl env loc eqns@(Eqn ps0 _ : _)
  | null ps0 =
      case eqns of
        [Eqn [] alts] -> convAlts tbl env loc alts (mkPatternFail loc)
        _ -> matchRows tbl env loc [] [ (ps, alts) | Eqn ps alts <- eqns ] (mkPatternFail loc)
  | otherwise = do
      let n = length ps0
      params <- mapM (\k -> do
                        v <- freshLocal (mkIdentSLoc loc ("$q" ++ show k))
                        m <- freshMeta
                        return (v, m)) [1..n]
      uid <- freshId
      body <- matchRows tbl env loc (map fst params) [ (ps, alts) | Eqn ps alts <- eqns ] (mkPatternFail loc)
      mkExp loc (CLam loc uid params body)

identListNil, identListCons :: Ident
identListNil  = mkIdent "Data.List_Type.[]"
identListCons = mkIdent "Data.List_Type.:"

convExpr :: Tables -> LocalEnv -> Expr -> ConvM Exp
convExpr tbl env expr =
  case expr of
    EParen e -> convExpr tbl env e
    ESign e _ -> convExpr tbl env e
    EVar i ->
      case lookup i env of
        Just x -> mkVar (getSLoc i) x
        Nothing ->
          case lookupConInfo tbl i of
            Just ci -> convConInfo (getSLoc i) ci
            Nothing -> convGlobal tbl (getSLoc i) i
    ECon c ->
      let ciId = conFromECon c
      in case lookupConInfo tbl ciId of
           Just ci -> convConInfo (getSLoc ciId) ci
           Nothing -> mhsErrorLoc (getSLoc ciId) ("unknown constructor: " ++ showIdent ciId)
    ELit loc lit -> convLit loc lit
    ENegApp (ELit loc (LInteger n)) -> mkLit loc (-n)
    ENegApp (ELit loc (LInt n))     -> mkLit loc (-(toInteger n))
    ENegApp e -> do
      neg <- convGlobal tbl (getSLoc e) (mkIdentSLoc (getSLoc e) "FastPrelude.negate")
      ce  <- convExpr tbl env e
      mkExp (getSLoc e) (CApp neg [ce])
    EApp (EVar neg) (EApp (EVar fi) (ELit loc (LInteger 9223372036854775808)))
      | unIdent neg == "FastPrelude.negate" && unIdent fi == "FastPrelude.fromInteger" ->
          mkLit loc int64Min
    EApp (EVar neg) (ELit loc (LInteger 9223372036854775808))
      | unIdent neg == "FastPrelude.negate" ->
          mkLit loc int64Min
    EApp _ _ -> do
      let (f, args) = peelEApp expr []
      cf <- convExpr tbl env f
      cargs <- mapM (convExpr tbl env) args
      mkExp (eLoc cf) (CApp cf cargs)
    ELam loc eqns -> convEqns tbl env loc eqns
    ETuple [] ->
      case lookupConInfo tbl (mkIdent "()") of
        Just ci -> convConInfo (getSLoc expr) ci
        Nothing -> mhsError "internal error: unit constructor missing"
    ETuple es -> do
      let loc = getSLoc expr
          tc  = tupleConstr loc (length es)
      con <- case lookupConInfo tbl tc of
               Just ci -> convConInfo loc ci
               Nothing -> mhsError "internal error: tuple constructor missing"
      ces <- mapM (convExpr tbl env) es
      mkExp loc (CApp con ces)
    EIf c t e -> do
      cc <- convExpr tbl env c
      ct <- convExpr tbl env t
      ce <- convExpr tbl env e
      mkExp (getSLoc expr) (CIf cc ct ce)
    ECase s arms -> do
      let loc = getSLoc expr
      cs <- convExpr tbl env s
      x  <- freshLocal (mkIdentSLoc loc "$scrut")
      body <- matchRows tbl env loc [x] [ ([p], alts) | (p, alts) <- arms ] (mkPatternFail loc)
      mkExp loc (CLet x cs body)
    ELet binds body ->
      convBinds tbl env binds (\env' -> convExpr tbl env' body)
    EMultiIf alts ->
      convAlts tbl env (getSLoc expr) alts (mkPatternFail (getSLoc expr))
    EListish lish ->
      let loc = getSLoc expr
      in case lish of
           LList es -> convListExpr tbl env loc es
           LFromTo a b -> do
             fn <- convGlobal tbl loc (mkIdentSLoc loc "FastPrelude.enumFromTo")
             ca <- convExpr tbl env a
             cb <- convExpr tbl env b
             mkExp loc (CApp fn [ca, cb])
           LFromThenTo a b c -> do
             fn <- convGlobal tbl loc (mkIdentSLoc loc "FastPrelude.enumFromThenTo")
             ca <- convExpr tbl env a
             cb <- convExpr tbl env b
             cc <- convExpr tbl env c
             mkExp loc (CApp fn [ca, cb, cc])
           LCompr _ _ ->
             mhsErrorLoc loc "list comprehensions are not supported"
           _ ->
             mhsErrorLoc loc "infinite list enumerations are not supported"
    _ ->
      mhsErrorLoc (getSLoc expr) ("unsupported expression: " ++ show expr)

convListExpr :: Tables -> LocalEnv -> SLoc -> [Expr] -> ConvM Exp
convListExpr tbl _ loc [] =
  case lookupConInfo tbl identListNil of
    Just ci -> convConInfo loc ci
    Nothing -> mhsErrorLoc loc "internal error: list [] constructor missing"
convListExpr tbl env loc (e:es) = do
  consExp <- case lookupConInfo tbl identListCons of
               Just ci -> convConInfo loc ci
               Nothing -> mhsErrorLoc loc "internal error: list (:) constructor missing"
  ce   <- convExpr tbl env e
  rest <- convListExpr tbl env loc es
  mkExp loc (CApp consExp [ce, rest])

peelEApp :: Expr -> [Expr] -> (Expr, [Expr])
peelEApp (EApp f a) acc = peelEApp f (a : acc)
peelEApp (EParen e) acc = peelEApp e acc
peelEApp e          acc = (e, acc)

conFromECon :: Con -> Ident
conFromECon (ConData _ i _) = i
conFromECon (ConNew i _)    = i
conFromECon (ConSyn i _ _)  = mhsErrorLoc (getSLoc i) "pattern synonyms are not supported"

convConInfo :: SLoc -> ConInfo -> ConvM Exp
convConInfo loc ci = do
  ms <- freshMetas (length (ciTyVars ci))
  mkExp loc (CCon (ciName ci) ms)

convGlobal :: Tables -> SLoc -> Ident -> ConvM Exp
convGlobal tbl loc i =
  case lookupSig tbl i of
    Just (tvs, _) -> do
      ms <- freshMetas (length tvs)
      mkExp loc (CGlobal i ms)
    Nothing ->
      mhsErrorLoc loc ("unknown identifier: " ++ showIdent i)

convLit :: SLoc -> Lit -> ConvM Exp
convLit loc lit =
  case lit of
    LInt n     -> mkLit loc (toInteger n)
    LInt64 n   -> mkLit loc (toInteger n)
    LInteger n -> mkLit loc n
    LStr s     -> mkExp loc (CStr s)
    LChar c    -> mkLit loc (toInteger (fromEnum c))
    LDouble _  -> mhsErrorLoc loc "floating-point literals are not supported"
    LFloat _   -> mhsErrorLoc loc "floating-point literals are not supported"
    LRat _     -> mhsErrorLoc loc "floating-point literals are not supported"
    LBStr _    -> mhsErrorLoc loc "bytestring literals are not supported"
    LExn s     -> mkExp loc (CTrap s)
    LPrim op   -> mhsErrorLoc loc ("unexpected bare primitive: " ++ primOpName op)
    _          -> mhsErrorLoc loc ("unsupported literal: " ++ show lit)

-- Local let/where bindings with SCC splitting
data LocalBind
  = BVal SLoc Ident Exp
  | BPat SLoc EPat Exp [(Ident, Ident)]

convBinds :: Tables -> LocalEnv -> [EBind] -> (LocalEnv -> ConvM Exp) -> ConvM Exp
convBinds _ env [] mkInner = mkInner env
convBinds tbl env binds mkInner = do
  let valBinds = filter keepBind binds
  if null valBinds
    then mkInner env
    else do
      let origNames = nub (concatMap bindOrigNames valBinds)
      bindMap <- mapM (\v -> do { v' <- freshLocal v; return (v, v') }) origNames
      let env' = bindMap ++ env
      convItems <- mapM (convOneBind tbl env' bindMap) valBinds
      let indexed = zip [0 :: Int ..] convItems
          defOwner = [ (d, idx) | (idx, (defs, _, _)) <- indexed, d <- defs ]
          edges =
            [ (item, idx, nub [ j | u <- uses, Just j <- [lookup u defOwner] ])
            | (idx, (_, uses, item)) <- indexed
            ]
          sccs = stronglyConnComp edges
      inner <- mkInner env'
      foldrM (wrapSCC tbl env') inner sccs
  where
    keepBind (Sign _ _)     = False
    keepBind (DfltSign _ _) = False
    keepBind (Fcn _ _)      = True
    keepBind (PatBind _ _)  = True
    keepBind b = mhsErrorLoc (getSLoc b) ("unsupported local declaration: " ++ show b)

    bindOrigNames (Fcn f _)     = [f]
    bindOrigNames (PatBind p _) = [ v | v <- patVars p, not (isDummyIdent v) ]
    bindOrigNames _             = []

convOneBind :: Tables -> LocalEnv -> [(Ident, Ident)] -> EBind -> ConvM ([Ident], [Ident], LocalBind)
convOneBind tbl env' bindMap (Fcn f eqns) = do
  rhs <- convEqns tbl env' (getSLoc f) eqns
  let f' = fromMaybe f (lookup f bindMap)
  return ([f'], freeVarsExp rhs, BVal (getSLoc f) f' rhs)
convOneBind tbl env' bindMap (PatBind p rhs) = do
  crhs <- convExpr tbl env' rhs
  let pvs = [ v | v <- patVars p, not (isDummyIdent v) ]
      pmap = [ (v, fromMaybe v (lookup v bindMap)) | v <- pvs ]
      defs = map snd pmap
      uses = nub (freeVarsExp crhs ++ freeVarsEPat env' p)
  return (defs, uses, BPat (getSLoc p) p crhs pmap)
convOneBind _ _ _ b = mhsErrorLoc (getSLoc b) ("unsupported local binding: " ++ show b)

freeVarsEPat :: LocalEnv -> EPat -> [Ident]
freeVarsEPat env (EViewPat e p)      = freeVarsRawExpr env e ++ freeVarsEPat env p
freeVarsEPat env (EApp f a)          = freeVarsEPat env f ++ freeVarsEPat env a
freeVarsEPat env (ETuple ps)         = concatMap (freeVarsEPat env) ps
freeVarsEPat env (EListish (LList ps)) = concatMap (freeVarsEPat env) ps
freeVarsEPat env (EAt _ p)           = freeVarsEPat env p
freeVarsEPat env (ELazy _ p)         = freeVarsEPat env p
freeVarsEPat env (EParen p)          = freeVarsEPat env p
freeVarsEPat _   _                   = []

freeVarsRawExpr :: LocalEnv -> Expr -> [Ident]
freeVarsRawExpr env (EVar i)     = maybe [] (:[]) (lookup i env)
freeVarsRawExpr env (EApp f a)   = freeVarsRawExpr env f ++ freeVarsRawExpr env a
freeVarsRawExpr env (EParen e)   = freeVarsRawExpr env e
freeVarsRawExpr env (ETuple es)  = concatMap (freeVarsRawExpr env) es
freeVarsRawExpr env (EIf c t e)  = freeVarsRawExpr env c ++ freeVarsRawExpr env t ++ freeVarsRawExpr env e
freeVarsRawExpr _   _            = []

wrapSCC :: Tables -> LocalEnv -> SCC LocalBind -> Exp -> ConvM Exp
wrapSCC _ _ (AcyclicSCC (BVal loc f' rhs)) acc =
  mkExp loc (CLet f' rhs acc)
wrapSCC tbl env (AcyclicSCC (BPat loc p crhs pmap)) acc = do
  t <- freshLocal (mkIdentSLoc loc "$pat")
  matched <- matchPats tbl env [(t, p)]
               (\envInner -> bindPreAllocated loc envInner pmap acc)
               (mkPatternFail loc)
  mkExp loc (CLet t crhs matched)
wrapSCC _ _ (CyclicSCC items) acc = do
  let loc = case items of
              (BVal l _ _ : _)   -> l
              (BPat l _ _ _ : _) -> l
              []                 -> noSLoc
  lams <- mapM checkLam items
  uid <- freshId
  mkExp loc (CLetRec uid lams acc)
  where
    checkLam (BVal l f' rhs) =
      case eNode rhs of
        CLam{} -> return (f', rhs)
        _      -> mhsErrorLoc l "recursive value bindings are not supported"
    checkLam (BPat l _ _ _) =
      mhsErrorLoc l "recursive value bindings are not supported"

bindPreAllocated :: SLoc -> LocalEnv -> [(Ident, Ident)] -> Exp -> ConvM Exp
bindPreAllocated _ _ [] acc = return acc
bindPreAllocated loc envInner ((orig, pre):rest) acc = do
  inner <- bindPreAllocated loc envInner rest acc
  case lookup orig envInner of
    Just matchedVar -> do
      vm <- mkVar loc matchedVar
      mkExp loc (CLet pre vm inner)
    Nothing -> return inner

-- Pattern match compiler
failPoints :: Tables -> [EPat] -> EAlts -> Int
failPoints tbl ps (EAlts alts _) =
  sum (map (patFailPoints tbl) ps) + sum (map altFailPoints alts)
  where
    conFail ci = if ciNewtype ci || length (ciAll ci) <= 1 then 0 else 1
    patFailPoints t pat =
      case pat of
        EParen p            -> patFailPoints t p
        ELazy _ p           -> patFailPoints t p
        EAt _ p             -> patFailPoints t p
        EVar v
          | isDummyIdent v  -> 0
          | otherwise       -> maybe 0 conFail (lookupConInfo t v)
        ELit _ _            -> 1
        ENegApp (ELit _ _)  -> 1
        ETuple ps'          -> sum (map (patFailPoints t) ps')
        EListish (LList ps') -> length ps' + 1 + sum (map (patFailPoints t) ps')
        ECon c              -> maybe 1 conFail (lookupConInfo t (conFromECon c))
        EApp _ _ ->
          let (hd, args) = peelEApp pat []
              cf = case hd of
                     ECon c -> maybe 1 conFail (lookupConInfo t (conFromECon c))
                     EVar i -> maybe 1 conFail (lookupConInfo t i)
                     _      -> 1
          in cf + sum (map (patFailPoints t) args)
        _                   -> 1
    altFailPoints (stmts, _) = sum (map stmtFail stmts)
    stmtFail (SThen _)   = 1
    stmtFail (SBind _ _) = 1
    stmtFail _           = 0

expSizeUpTo :: Int -> Exp -> Int
expSizeUpTo limit = go 0
  where
    go acc _ | acc >= limit = acc
    go acc (Exp _ _ nd) =
      let acc1 = acc + 1
      in if acc1 >= limit then acc1
         else case nd of
           CVar _          -> acc1
           CGlobal _ _     -> acc1
           CCon _ _        -> acc1
           CLit _          -> acc1
           CStr _          -> acc1
           CTrap _         -> acc1
           CApp f args     -> goList (go acc1 f) args
           CLam _ _ _ b    -> go acc1 b
           CLet _ r b      -> go (go acc1 r) b
           CLetRec _ bs b  -> go (goList acc1 (map snd bs)) b
           CIf c t e       -> go (go (go acc1 c) t) e
           CCase s _ as md ->
             let a1 = go acc1 s
                 a2 = goList a1 [ b | (_, _, b) <- as ]
             in case md of
                  Nothing -> a2
                  Just d  -> go a2 d
    goList acc [] = acc
    goList acc (e:es)
      | acc >= limit = acc
      | otherwise    = goList (go acc e) es

matchRows :: Tables -> LocalEnv -> SLoc -> [Ident] -> [([EPat], EAlts)] -> ConvM Exp -> ConvM Exp
matchRows _ _ _ _ [] mkFail = mkFail
matchRows tbl env loc xs ((ps, alts) : rows) mkFail
  | null rows || failPoints tbl ps alts <= 1 =
      let nextFail = matchRows tbl env loc xs rows mkFail
      in matchPats tbl env (zip xs ps) (\env' -> convAlts tbl env' loc alts nextFail) nextFail
  | otherwise = do
      failExp <- matchRows tbl env loc xs rows mkFail
      if expSizeUpTo 41 failExp <= 40
        then
          let nextFail = matchRows tbl env loc xs rows mkFail
          in matchPats tbl env (zip xs ps) (\env' -> convAlts tbl env' loc alts nextFail) nextFail
        else do
          jn  <- freshLocal (mkIdentSLoc loc "$fail")
          u   <- freshLocal (mkIdentSLoc loc "$u")
          uid <- freshId
          lam <- mkExp loc (CLam loc uid [(u, tyUnit)] failExp)
          let callFail = do
                f <- mkVar loc jn
                unitE <- case lookupConInfo tbl (mkIdent "()") of
                           Just ci -> convConInfo loc ci
                           Nothing -> mhsError "internal error: unit constructor missing"
                mkExp loc (CApp f [unitE])
          body <- matchPats tbl env (zip xs ps) (\env' -> convAlts tbl env' loc alts callFail) callFail
          mkExp loc (CLet jn lam body)

desugarListPat :: SLoc -> [EPat] -> EPat
desugarListPat loc []     = EVar (mkIdentSLoc loc "Data.List_Type.[]")
desugarListPat loc (p:ps) = EApp (EApp (EVar (mkIdentSLoc loc "Data.List_Type.:")) p) (desugarListPat loc ps)

matchPats :: Tables -> LocalEnv -> [(Ident, EPat)] -> (LocalEnv -> ConvM Exp) -> ConvM Exp -> ConvM Exp
matchPats _ env [] mkBody _ = mkBody env
matchPats tbl env ((x, pat) : rest) mkBody mkFail =
  case pat of
    EParen p -> matchPats tbl env ((x, p) : rest) mkBody mkFail
    ELazy False p -> matchPats tbl env ((x, p) : rest) mkBody mkFail
    ELazy True p ->
      case stripParen p of
        EVar v | isDummyIdent v -> matchPats tbl env rest mkBody mkFail
        EVar v | not (isJust (lookupConInfo tbl v)) -> do
          v' <- freshLocal v
          inner <- matchPats tbl ((v, v') : env) rest mkBody mkFail
          vx <- mkVar (getSLoc v) x
          mkExp (getSLoc v) (CLet v' vx inner)
        _ -> mhsErrorLoc (getSLoc p) "lazy patterns (~p) are not supported"
    EVar v
      | isDummyIdent v -> matchPats tbl env rest mkBody mkFail
      | isJust (lookupConInfo tbl v) -> matchCon tbl env (getSLoc v) x v [] rest mkBody mkFail
      | otherwise -> do
          v' <- freshLocal v
          inner <- matchPats tbl ((v, v') : env) rest mkBody mkFail
          vx <- mkVar (getSLoc v) x
          mkExp (getSLoc v) (CLet v' vx inner)
    EAt v p -> do
      v' <- freshLocal v
      inner <- matchPats tbl ((v, v') : env) ((x, p) : rest) mkBody mkFail
      vx <- mkVar (getSLoc v) x
      mkExp (getSLoc v) (CLet v' vx inner)
    ETuple [] ->
      matchCon tbl env (getSLoc pat) x (mkIdent "()") [] rest mkBody mkFail
    ETuple ps ->
      matchCon tbl env (getSLoc pat) x (tupleConstr (getSLoc pat) (length ps)) ps rest mkBody mkFail
    EListish (LList ps) ->
      matchPats tbl env ((x, desugarListPat (getSLoc pat) ps) : rest) mkBody mkFail
    ECon c ->
      let ciId = conFromECon c
      in matchCon tbl env (getSLoc ciId) x ciId [] rest mkBody mkFail
    EApp _ _ ->
      let (hd, argPats) = peelEApp pat []
      in case hd of
           ECon c ->
             let ciId = conFromECon c
             in matchCon tbl env (getSLoc ciId) x ciId argPats rest mkBody mkFail
           EVar i ->
             matchCon tbl env (getSLoc i) x i argPats rest mkBody mkFail
           _ -> mhsErrorLoc (getSLoc pat) ("unsupported pattern application: " ++ show pat)
    EViewPat viewExpr subPat -> do
      let loc = getSLoc viewExpr
      ve <- convExpr tbl env viewExpr
      vx <- mkVar loc x
      app <- mkExp loc (CApp ve [vx])
      y <- freshLocal (mkIdentSLoc loc "$view")
      inner <- matchPats tbl env ((y, subPat) : rest) mkBody mkFail
      mkExp loc (CLet y app inner)
    ELit loc lit -> matchLitPat tbl env loc x lit rest mkBody mkFail
    ENegApp (ELit loc (LInt n))     -> matchLitPat tbl env loc x (LInteger (-(toInteger n))) rest mkBody mkFail
    ENegApp (ELit loc (LInteger n)) -> matchLitPat tbl env loc x (LInteger (-n)) rest mkBody mkFail
    EOr _ -> mhsErrorLoc (getSLoc pat) "or-patterns are not supported"
    _     -> mhsErrorLoc (getSLoc pat) ("unsupported pattern: " ++ show pat)

stripParen :: EPat -> EPat
stripParen (EParen p) = stripParen p
stripParen p          = p

matchLitPat :: Tables -> LocalEnv -> SLoc -> Ident -> Lit -> [(Ident, EPat)] -> (LocalEnv -> ConvM Exp) -> ConvM Exp -> ConvM Exp
matchLitPat tbl env loc x lit rest mkBody mkFail = do
  litExp <- convLit loc lit
  eqFn <- convGlobal tbl loc (mkIdentSLoc loc "FastPrelude.==")
  vx <- mkVar loc x
  cmp <- mkExp loc (CApp eqFn [vx, litExp])
  b <- freshLocal (mkIdentSLoc loc "$eq")
  tBranch <- matchPats tbl env rest mkBody mkFail
  fBranch <- mkFail
  vb <- mkVar loc b
  ifExp <- mkExp loc (CIf vb tBranch fBranch)
  mkExp loc (CLet b cmp ifExp)

matchCon :: Tables -> LocalEnv -> SLoc -> Ident -> Ident -> [EPat] -> [(Ident, EPat)] -> (LocalEnv -> ConvM Exp) -> ConvM Exp -> ConvM Exp
matchCon tbl env loc x conId argPats rest mkBody mkFail =
  case lookupConInfo tbl conId of
    Nothing -> mhsErrorLoc loc ("unknown constructor in pattern: " ++ showIdent conId)
    Just ci
      | ciNewtype ci ->
          case argPats of
            [p1] -> matchPats tbl env ((x, p1) : rest) mkBody mkFail
            _    -> mhsErrorLoc loc ("newtype constructor pattern arity mismatch: " ++ showIdent conId)
      | length argPats /= length (ciFields ci) ->
          mhsErrorLoc loc ("constructor pattern arity mismatch: " ++ showIdent conId)
      | otherwise -> do
          ys <- mapM (\k -> do
                        y <- freshLocal (mkIdentSLoc loc ("$f" ++ show k))
                        m <- freshMeta
                        return (y, m)) [0 .. length argPats - 1]
          body <- matchPats tbl env (zip (map fst ys) argPats ++ rest) mkBody mkFail
          mdef <- if length (ciAll ci) == 1
                  then return Nothing
                  else Just <$> mkFail
          sx <- mkVar loc x
          x' <- freshLocal (mkIdentSLoc loc "$sc")
          mkExp loc (CCase sx x' [(ciName ci, ys, body)] mdef)

convAlts :: Tables -> LocalEnv -> SLoc -> EAlts -> ConvM Exp -> ConvM Exp
convAlts tbl env loc (EAlts alts binds) mkFail =
  convBinds tbl env binds (\env' -> convGuardAlts tbl env' loc alts mkFail)

convGuardAlts :: Tables -> LocalEnv -> SLoc -> [EAlt] -> ConvM Exp -> ConvM Exp
convGuardAlts _ _ _ [] mkFail = mkFail
convGuardAlts tbl env loc ((stmts, rhs) : rest) mkFail =
  let nextFail = convGuardAlts tbl env loc rest mkFail
  in convGuardStmts tbl env loc stmts rhs nextFail

convGuardStmts :: Tables -> LocalEnv -> SLoc -> [EStmt] -> Expr -> ConvM Exp -> ConvM Exp
convGuardStmts tbl env _ [] rhs _ = convExpr tbl env rhs
convGuardStmts tbl env loc (stmt : ss) rhs nextFail =
  case stmt of
    SThen cond -> do
      cc <- convExpr tbl env cond
      t  <- convGuardStmts tbl env loc ss rhs nextFail
      f  <- nextFail
      mkExp (getSLoc cond) (CIf cc t f)
    SLet bs ->
      convBinds tbl env bs (\env' -> convGuardStmts tbl env' loc ss rhs nextFail)
    SBind pat e -> do
      ce <- convExpr tbl env e
      v  <- freshLocal (mkIdentSLoc (getSLoc e) "$g")
      matched <- matchPats tbl env [(v, pat)]
                   (\env' -> convGuardStmts tbl env' loc ss rhs nextFail)
                   nextFail
      mkExp (getSLoc e) (CLet v ce matched)
    SRec _ ->
      mhsErrorLoc loc "recursive guard bindings are not supported"

foldrM :: Monad m => (a -> b -> m b) -> b -> [a] -> m b
foldrM _ z [] = return z
foldrM f z (x:xs) = do
  r <- foldrM f z xs
  f x r

-- Type inference (unification) and zonking
data InferState = InferState {
  isSubst    :: Subst,
  isNextMeta :: Int
  }

type InferM a = State InferState a
type TyEnv = [(Ident, Ty)]

inferAndZonk :: Tables -> SLoc -> Ty -> Exp -> Int -> (Exp, Subst)
inferAndZonk tbl loc sigTy exp0 nextMeta0 =
  let st0 = InferState emptySubst nextMeta0
      ((), st1) = runState (do
                              unifyAt loc (eTy exp0) sigTy
                              inferExp tbl [] exp0) st0
      sub = isSubst st1
  in (zonkExp sub exp0, sub)

freshInferMeta :: InferM Ty
freshInferMeta = do
  st <- get
  let n = isNextMeta st
  put st { isNextMeta = n + 1 }
  return (TMeta n)

unifyAt :: SLoc -> Ty -> Ty -> InferM ()
unifyAt loc t1 t2 = do
  st <- get
  case unify t1 t2 (isSubst st) of
    Right sub' -> put st { isSubst = sub' }
    Left msg   -> mhsErrorLoc loc ("type inference failed (polymorphic local bindings are not supported; move them to top level): " ++ msg)

inferExp :: Tables -> TyEnv -> Exp -> InferM ()
inferExp tbl env (Exp ty loc node) =
  case node of
    CVar x ->
      case lookup x env of
        Just tx -> unifyAt loc ty tx
        Nothing -> mhsErrorLoc loc ("internal error: unbound local var during inference: " ++ showIdent x)
    CGlobal g ts ->
      case lookupSig tbl g of
        Just (tvs, gty) -> unifyAt loc ty (substTy (zip tvs ts) gty)
        Nothing -> mhsErrorLoc loc ("internal error: missing signature for global: " ++ showIdent g)
    CCon c ts ->
      case lookupConInfo tbl c of
        Just ci ->
          let s = zip (ciTyVars ci) ts
              conTy =
                if ciNewtype ci
                then case ciFields ci of
                       [ft] -> let rep = substTy s ft in TFun rep rep
                       _    -> mhsErrorLoc loc "internal error: bad newtype field count"
                else mkTFun (map (substTy s) (ciFields ci)) (TCon (ciType ci) ts)
          in unifyAt loc ty conTy
        Nothing -> mhsErrorLoc loc ("internal error: unknown constructor: " ++ showIdent c)
    CLit _ ->
      unifyAt loc ty tyInt
    CStr _ ->
      unifyAt loc ty tyStr
    CApp f args -> do
      inferExp tbl env f
      mapM_ (inferExp tbl env) args
      unifyAt loc (eTy f) (mkTFun (map eTy args) ty)
    CLam _ _ params body -> do
      let env' = params ++ env
      inferExp tbl env' body
      unifyAt loc ty (mkTFun (map snd params) (eTy body))
    CLet x rhs body -> do
      inferExp tbl env rhs
      inferExp tbl ((x, eTy rhs) : env) body
      unifyAt loc ty (eTy body)
    CLetRec _ binds body -> do
      let env' = [ (f, eTy e) | (f, e) <- binds ] ++ env
      mapM_ (\(_, e) -> inferExp tbl env' e) binds
      inferExp tbl env' body
      unifyAt loc ty (eTy body)
    CIf c t e -> do
      inferExp tbl env c
      inferExp tbl env t
      inferExp tbl env e
      unifyAt loc (eTy c) tyBool
      unifyAt loc (eTy t) ty
      unifyAt loc (eTy e) ty
    CCase scrut scrutVar alts mdef -> do
      inferExp tbl env scrut
      let envS = (scrutVar, eTy scrut) : env
      mapM_ (inferAlt tbl envS (eTy scrut) ty) alts
      case mdef of
        Nothing -> return ()
        Just d  -> do
          inferExp tbl envS d
          unifyAt loc (eTy d) ty
    CTrap _ ->
      return ()

inferAlt :: Tables -> TyEnv -> Ty -> Ty -> (Ident, [(Ident, Ty)], Exp) -> InferM ()
inferAlt tbl envS scrutTy resTy (conId, fbinds, body) =
  case lookupConInfo tbl conId of
    Nothing -> mhsErrorLoc (eLoc body) ("internal error: unknown constructor in case: " ++ showIdent conId)
    Just ci -> do
      ms <- mapM (const freshInferMeta) (ciTyVars ci)
      let s = zip (ciTyVars ci) ms
      unifyAt (eLoc body) scrutTy (TCon (ciType ci) ms)
      let expectedFields = map (substTy s) (ciFields ci)
      mapM_ (\((_, fty), expTy) -> unifyAt (eLoc body) fty expTy) (zip fbinds expectedFields)
      inferExp tbl (fbinds ++ envS) body
      unifyAt (eLoc body) (eTy body) resTy

zonkExp :: Subst -> Exp -> Exp
zonkExp sub (Exp ty loc node) = Exp (zonkTy sub ty) loc (zonkNode sub node)

zonkNode :: Subst -> Node -> Node
zonkNode sub node =
  case node of
    CVar x        -> CVar x
    CGlobal g ts  -> CGlobal g (map (zonkTy sub) ts)
    CCon c ts     -> CCon c (map (zonkTy sub) ts)
    CLit n        -> CLit n
    CStr s        -> CStr s
    CApp f as     -> CApp (zonkExp sub f) (map (zonkExp sub) as)
    CLam l u ps b -> CLam l u [ (p, zonkTy sub t) | (p, t) <- ps ] (zonkExp sub b)
    CLet x e b    -> CLet x (zonkExp sub e) (zonkExp sub b)
    CLetRec u bs b -> CLetRec u [ (f, zonkExp sub e) | (f, e) <- bs ] (zonkExp sub b)
    CIf c t e     -> CIf (zonkExp sub c) (zonkExp sub t) (zonkExp sub e)
    CCase s x alts md ->
      CCase (zonkExp sub s) x
        [ (c, [ (f, zonkTy sub ft) | (f, ft) <- fs ], zonkExp sub b) | (c, fs, b) <- alts ]
        (fmap (zonkExp sub) md)
    CTrap m       -> CTrap m

freeVarsExp :: Exp -> [Ident]
freeVarsExp = nub . go
  where
    go (Exp _ _ node) =
      case node of
        CVar x          -> [x]
        CGlobal _ _     -> []
        CCon _ _        -> []
        CLit _          -> []
        CStr _          -> []
        CApp f as       -> go f ++ concatMap go as
        CLam _ _ ps b   -> filter (`notElem` map fst ps) (go b)
        CLet x e b      -> go e ++ filter (/= x) (go b)
        CLetRec _ bs b  ->
          let ns = map fst bs
          in filter (`notElem` ns) (concatMap (go . snd) bs ++ go b)
        CIf c t e       -> go c ++ go t ++ go e
        CCase s x alts md ->
          go s ++ filter (/= x)
            (concatMap (\(_, ps, b) -> filter (`notElem` map fst ps) (go b)) alts
             ++ maybe [] go md)
        CTrap _         -> []

substTysExp :: [(Ident, Ty)] -> Exp -> Exp
substTysExp [] e = e
substTysExp s  e = go e
  where
    go (Exp ty loc node) = Exp (substTy s ty) loc (goN node)
    goN node =
      case node of
        CVar x         -> CVar x
        CGlobal g ts   -> CGlobal g (map (substTy s) ts)
        CCon c ts      -> CCon c (map (substTy s) ts)
        CLit n         -> CLit n
        CStr str       -> CStr str
        CApp f as      -> CApp (go f) (map go as)
        CLam l u ps b  -> CLam l u [ (p, substTy s t) | (p, t) <- ps ] (go b)
        CLet x a b     -> CLet x (go a) (go b)
        CLetRec u bs b -> CLetRec u [ (f, go a) | (f, a) <- bs ] (go b)
        CIf c t f      -> CIf (go c) (go t) (go f)
        CCase sc x alts md ->
          CCase (go sc) x
            [ (c, [ (f, substTy s ft) | (f, ft) <- fs ], go b) | (c, fs, b) <- alts ]
            (fmap go md)
        CTrap m        -> CTrap m

showCoreExp :: Int -> Exp -> String
showCoreExp ind (Exp ty _ node) =
  let pad = replicate ind ' '
  in case node of
       CVar x -> unIdent x
       CGlobal g [] -> unIdent g
       CGlobal g ts -> unIdent g ++ "@[" ++ intercalate ", " (map showTy ts) ++ "]"
       CCon c [] -> unIdent c
       CCon c ts -> unIdent c ++ "@[" ++ intercalate ", " (map showTy ts) ++ "]"
       CLit n -> show n
       CStr s -> show s
       CApp f as -> "(" ++ showCoreExp ind f ++ concatMap (\a -> " " ++ showCoreExp ind a) as ++ ")"
       CLam _ u ps b ->
         "(\\@" ++ show u ++ " " ++ unwords [ "(" ++ unIdent p ++ ":" ++ showTy t ++ ")" | (p, t) <- ps ]
         ++ " ->\n" ++ replicate (ind + 2) ' ' ++ showCoreExp (ind + 2) b ++ ")"
       CLet x e b ->
         "let " ++ unIdent x ++ " : " ++ showTy (eTy e) ++ " = " ++ showCoreExp (ind + 2) e
         ++ "\n" ++ pad ++ "in " ++ showCoreExp ind b
       CLetRec u bs b ->
         "letrec@" ++ show u ++ "\n"
         ++ concat [ replicate (ind + 2) ' ' ++ unIdent f ++ " : " ++ showTy (eTy e) ++ " = " ++ showCoreExp (ind + 4) e ++ "\n" | (f, e) <- bs ]
         ++ pad ++ "in " ++ showCoreExp ind b
       CIf c t e ->
         "if " ++ showCoreExp ind c
         ++ "\n" ++ pad ++ "then " ++ showCoreExp (ind + 2) t
         ++ "\n" ++ pad ++ "else " ++ showCoreExp (ind + 2) e
       CCase s _ alts md ->
         "case " ++ showCoreExp ind s ++ " of\n"
         ++ concat [ replicate (ind + 2) ' ' ++ unIdent c
                     ++ concatMap (\(f, ft) -> " (" ++ unIdent f ++ ":" ++ showTy ft ++ ")") fs
                     ++ " -> " ++ showCoreExp (ind + 4) b ++ "\n"
                   | (c, fs, b) <- alts ]
         ++ case md of
              Nothing -> ""
              Just d  -> replicate (ind + 2) ' ' ++ "_ -> " ++ showCoreExp (ind + 4) d
       CTrap m -> "trap(" ++ show m ++ ") : " ++ showTy ty
