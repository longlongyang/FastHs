module Fhs.Desugar where
import Fhs.Util
import Fhs.StrMap
import Fhs.IntMap
import Fhs.Syntax
import Fhs.Types
import Fhs.Classes
import Fhs.Derive
import Fhs.Rename(patBoundVars)

-- =========================================================================
-- Core AST
-- =========================================================================

data Exp = Exp Ty SLoc Node

eTy :: Exp -> Ty
eTy (Exp t _ _) = t

eLoc :: Exp -> SLoc
eLoc (Exp _ l _) = l

eNode :: Exp -> Node
eNode (Exp _ _ n) = n

data Node
  = CVar Str
  | CGlobal Str [Ty]
  | CCon Str [Ty]
  | CLit Int
  | CStr Str
  | CApp Exp [Exp]
  | CLam SLoc Int [(Str, Ty)] Exp
  | CLet Str Exp Exp
  | CLetRec Int [(Str, Exp)] Exp
  | CIf Exp Exp Exp
  | CCase Exp Str [(Str, [(Str, Ty)], Exp)] (Maybe Exp)
  | CTrap Str
  | CAnn Ty Exp

-- =========================================================================
-- Global Tables
-- =========================================================================

-- Tables typeEnv sigs fcns prims cons dataInfos classes
data Tables = Tables
  TypeEnv
  (StrMap Scheme)
  (StrMap (SLoc, [Decl]))
  (StrMap Str)
  (StrMap ConInfo)
  (StrMap DataInfo)
  ClassEnv

tblTypeEnv :: Tables -> TypeEnv
tblTypeEnv (Tables te _ _ _ _ _ _) = te

tblSigs :: Tables -> StrMap Scheme
tblSigs (Tables _ s _ _ _ _ _) = s

tblFcns :: Tables -> StrMap (SLoc, [Decl])
tblFcns (Tables _ _ f _ _ _ _) = f

tblPrims :: Tables -> StrMap Str
tblPrims (Tables _ _ _ p _ _ _) = p

tblCons :: Tables -> StrMap ConInfo
tblCons (Tables _ _ _ _ c _ _) = c

tblData :: Tables -> StrMap DataInfo
tblData (Tables _ _ _ _ _ d _) = d

tblClasses :: Tables -> ClassEnv
tblClasses (Tables _ _ _ _ _ _ c) = c

insertSig :: Str -> Scheme -> Tables -> Tables
insertSig g sc (Tables te sigs fcns prims cons datas ce) =
  Tables te (smInsert g sc sigs) fcns prims cons datas ce

lookupSig :: Tables -> Str -> Maybe Scheme
lookupSig tbl g = smLookup g (tblSigs tbl)

lookupPrim :: Tables -> Str -> Maybe Str
lookupPrim tbl g = smLookup g (tblPrims tbl)

lookupConInfo :: Tables -> Str -> Maybe ConInfo
lookupConInfo tbl c =
  case smLookup c (tblCons tbl) of
    Just ci -> Just ci
    Nothing ->
      case getTupleArity c of
        Just 0 -> Just (ConInfo "()" "()" [] 0 [] ["()"] False)
        Just n ->
          let tvs = map (\k -> strAppend "$t" (showInt k)) [1..n]
          in Just (ConInfo c c tvs 0 (map TVar tvs) [c] False)
        Nothing -> Nothing

lookupDataInfo :: Tables -> Str -> Maybe DataInfo
lookupDataInfo tbl d =
  case smLookup d (tblData tbl) of
    Just di -> Just di
    Nothing ->
      case getTupleArity d of
        Just 0 -> Just (DataInfo [] ["()"] noLoc False)
        Just n ->
          let tvs = map (\k -> strAppend "$t" (showInt k)) [1..n]
          in Just (DataInfo tvs [d] noLoc False)
        Nothing -> Nothing

builtinCons :: StrMap ConInfo
builtinCons =
  smFromList
    [ ("False", ConInfo "False" "Bool" [] 0 [] ["False", "True"] False)
    , ("True",  ConInfo "True"  "Bool" [] 1 [] ["False", "True"] False)
    , ("[]",    ConInfo "[]"    "[]"   ["a"] 0 [] ["[]", ":"] False)
    , (":",     ConInfo ":"     "[]"   ["a"] 1 [TVar "a", TCon "[]" [TVar "a"]] ["[]", ":"] False)
    ]

builtinDatas :: StrMap DataInfo
builtinDatas =
  smFromList
    [ ("Bool", DataInfo []    ["False", "True"] noLoc False)
    , ("[]",   DataInfo ["a"] ["[]", ":"]       noLoc True)
    ]

buildTables :: [Module] -> Tables
buildTables mods =
  let tenv = foldl addModTypeEnv emptyTypeEnv mods
      decls = concatMap (\(Module _ _ _ items) -> items) mods
      generated = deriveBuiltins tenv decls ++ map (deriveDecl tenv) decls
      ds = decls ++ concatMap fst generated
      base = foldl addDeclTable (Tables tenv smEmpty smEmpty smEmpty builtinCons builtinDatas emptyClassEnv) ds
      classes = buildClassEnv tenv (tblData base) ds (concatMap snd generated)
      tbl1 = foldl addClassBinding base (classBindings classes)
      -- Reverse accumulated equation lists so they stay in source order
      fcnsRev = smFromList (map (\(k, (loc, ds)) -> (k, (loc, reverse ds))) (smToList (tblFcns tbl1)))
      tbl2 = Tables tenv (tblSigs tbl1) fcnsRev (tblPrims tbl1) (tblCons tbl1) (tblData tbl1) classes
  in markBoxedData tbl2

addModTypeEnv :: TypeEnv -> Module -> TypeEnv
addModTypeEnv te (Module _ _ _ decls) = foldl addDeclTypeEnv te decls

addDeclTypeEnv :: TypeEnv -> Decl -> TypeEnv
addDeclTypeEnv te@(TypeEnv syns nts reps) d =
  case d of
    DType _ nm vs pty ->
      TypeEnv (smInsert nm (vs, ptypeToTy pty) syns) nts reps
    DNewtype loc nm vs (ConDecl _ _ fts) ds ->
      case fts of
        [ft] -> let rep = (vs, ptypeToTy ft)
                in if null ds then TypeEnv syns (smInsert nm rep nts) reps
                   else TypeEnv syns nts (smInsert nm rep reps)
        _    -> dieLoc loc "newtype must have exactly one field"
    _ -> te

addClassBinding :: Tables -> (Str, Scheme, [Decl]) -> Tables
addClassBinding tbl (nm, sig, ds) =
  let addEqn t (DEqn l _ ps rhs) = addDeclTable t (DEqn l nm ps rhs)
      addEqn _ _ = die "internal error: invalid method equation"
  in if smMember nm (tblSigs tbl) || smMember nm (tblFcns tbl) || smMember nm (tblPrims tbl)
     then die (strAppend "duplicate method or top-level binding: " nm)
     else foldl addEqn (insertSig nm sig tbl) ds

isPrimDecl :: Decl -> Maybe (Str, Str)
isPrimDecl (DEqn _ nm [] (Rhs _ [GuardedRhs _ [] (EPrim _ p)] [])) = Just (nm, p)
isPrimDecl _ = Nothing

addDeclTable :: Tables -> Decl -> Tables
addDeclTable tbl@(Tables te sigs fcns prims cons datas ce) d =
  case d of
    DSig loc nms ctx pty ->
      let sc = ptypeToScheme loc te ctx pty
          sigs1 = foldl (\m nm -> smInsert nm sc m) sigs nms
      in Tables te sigs1 fcns prims cons datas ce
    DEqn loc nm _ _ ->
      case isPrimDecl d of
        Just (_, p) ->
          Tables te sigs fcns (smInsert nm p prims) cons datas ce
        Nothing ->
          let fcns1 =
                case smLookup nm fcns of
                  Nothing        -> smInsert nm (loc, [d]) fcns
                  Just (l0, acc) -> smInsert nm (l0, d : acc) fcns
          in Tables te sigs fcns1 prims cons datas ce
    DData loc qd tvs cdecls _ ->
      let allCs = map (\(ConDecl _ c _) -> c) cdecls
          di = DataInfo tvs allCs loc False
          addCon m (tag, ConDecl cloc qc fts) =
            let ftys = map (\ft -> expandTy cloc te (ptypeToTy ft)) fts
            in smInsert qc (ConInfo qc qd tvs tag ftys allCs False) m
          cons1 = foldl addCon cons (zipIdx cdecls)
      in Tables te sigs fcns prims cons1 (smInsert qd di datas) ce
    DNewtype loc qd tvs (ConDecl cloc qc fts) ds ->
      let ftys = map (\ft -> expandTy cloc te (ptypeToTy ft)) fts
          ci = ConInfo qc qd tvs 0 ftys [qc] True
          datas1 = if null ds then datas else smInsert qd (DataInfo tvs [qc] loc False) datas
      in Tables te sigs fcns prims (smInsert qc ci cons) datas1 ce
    _ -> tbl

markBoxedData :: Tables -> Tables
markBoxedData (Tables te sigs fcns prims cons datas ce) =
  let dList = smToList datas
      n = length dList
      nameToIdx = foldl (\m (i, (nm, _)) -> smInsert nm i m) smEmpty (zipIdx dList)
      conDeps c =
        case smLookup c cons of
          Nothing -> []
          Just ci -> concatMap collectTConNames (ciFields ci)
      depsOf di =
        let raw = nubStr (concatMap conDeps (diCons di))
            go []     acc = reverse acc
            go (x:xs) acc =
              case smLookup x nameToIdx of
                Just j  -> go xs (j : acc)
                Nothing -> go xs acc
        in go raw []
      adj = map (\(i, (_, di)) -> (i, depsOf di)) (zipIdx dList)
      sccs = stronglyConnCompInt n adj
      boxedIdx = foldl (\m scc ->
                          case scc of
                            CyclicSCC is -> foldl (\m1 i -> imInsert i () m1) m is
                            AcyclicSCC _ -> m)
                       imEmpty sccs
      datas1 = foldl (\m (i, (nm, DataInfo vs cs l _)) ->
                        smInsert nm (DataInfo vs cs l (imMember i boxedIdx)) m)
                     smEmpty (zipIdx dList)
  in Tables te sigs fcns prims cons datas1 ce

-- =========================================================================
-- Conversion State & Fresh Helpers
-- =========================================================================

-- ConvState nextId nextMeta
data ConvState = ConvState Int Int

csNextId :: ConvState -> Int
csNextId (ConvState i _) = i

csNextMeta :: ConvState -> Int
csNextMeta (ConvState _ m) = m

freshId :: ConvState -> (Int, ConvState)
freshId (ConvState i m) = (i, ConvState (i + 1) m)

freshLocal :: Str -> ConvState -> (Str, ConvState)
freshLocal base (ConvState i m) =
  (strConcat [base, "#", showInt i], ConvState (i + 1) m)

freshMeta :: ConvState -> (Ty, ConvState)
freshMeta (ConvState i m) = (TMeta m, ConvState i (m + 1))

freshMetas :: Int -> ConvState -> ([Ty], ConvState)
freshMetas n st0 =
  let go k st acc =
        if k <= 0 then (reverse acc, st)
        else let (t, st1) = freshMeta st
             in go (k - 1) st1 (t : acc)
  in go n st0 []

mkExp :: SLoc -> Node -> ConvState -> (Exp, ConvState)
mkExp loc nd st =
  let (t, st1) = freshMeta st
  in (Exp t loc nd, st1)

mkVar :: SLoc -> Str -> ConvState -> (Exp, ConvState)
mkVar loc x st = mkExp loc (CVar x) st

mkPatternFail :: SLoc -> ConvState -> (Exp, ConvState)
mkPatternFail loc st =
  let msg = if isNoLoc loc then "pattern match failure"
            else strAppend (showLoc loc) ": pattern match failure"
  in mkExp loc (CTrap msg) st

convConInfo :: SLoc -> ConInfo -> ConvState -> (Exp, ConvState)
convConInfo loc ci st =
  let (ms, st1) = freshMetas (length (ciTyVars ci)) st
  in mkExp loc (CCon (ciName ci) ms) st1

convGlobal :: Tables -> SLoc -> Str -> ConvState -> (Exp, ConvState)
convGlobal tbl loc g st =
  case lookupSig tbl g of
    Just (Scheme tvs _ _) ->
      let (ms, st1) = freshMetas (length tvs) st
      in mkExp loc (CGlobal g ms) st1
    Nothing -> dieLoc loc (strAppend "unknown global identifier: " g)

-- =========================================================================
-- First-Order Continuations for Pattern Match & Local Binding Desugaring
-- =========================================================================

type LocalEnv = [(Str, Str)]

data FailAction
  = FailTrap SLoc
  | FailCall SLoc Str
  | FailRows LocalEnv SLoc [Str] [([Pat], Rhs)] FailAction
  | FailGuards LocalEnv SLoc [GuardedRhs] FailAction

data MatchBody
  = BodyRhs SLoc Rhs FailAction
  | BodyPatBind SLoc [(Str, Str)] Exp

data BindCont
  = BCExpr Expr
  | BCGuards SLoc [GuardedRhs] FailAction

runFail :: Tables -> FailAction -> ConvState -> (Exp, ConvState)
runFail _ (FailTrap loc) st = mkPatternFail loc st
runFail tbl (FailCall loc jn) st =
  let (fv, st1) = mkVar loc jn st
      unitCI = case lookupConInfo tbl "()" of
                 Just ci -> ci
                 Nothing -> die "internal error: unit constructor missing"
      (unitE, st2) = convConInfo loc unitCI st1
  in mkExp loc (CApp fv [unitE]) st2
runFail tbl (FailRows env loc xs rows tailFail) st =
  matchRows tbl env loc xs rows tailFail st
runFail tbl (FailGuards env loc grhss tailFail) st =
  convGuardRhss tbl env loc grhss tailFail st

runMatchBody :: Tables -> LocalEnv -> MatchBody -> ConvState -> (Exp, ConvState)
runMatchBody tbl env (BodyRhs loc rhs failAct) st =
  convRhs tbl env loc rhs failAct st
runMatchBody _ env (BodyPatBind loc pmap acc) st =
  bindPreAllocated loc env pmap acc st

runBindCont :: Tables -> LocalEnv -> BindCont -> ConvState -> (Exp, ConvState)
runBindCont tbl env (BCExpr e) st = convExpr tbl env e st
runBindCont tbl env (BCGuards loc grhss failAct) st = convGuardRhss tbl env loc grhss failAct st

-- =========================================================================
-- Equation & Expression Desugaring
-- =========================================================================

convTopEqns :: Tables -> SLoc -> [Decl] -> ConvState -> (Exp, ConvState)
convTopEqns tbl loc eqns st = convEqns tbl [] loc eqns st

extractEqnRow :: Decl -> ([Pat], Rhs)
extractEqnRow (DEqn _ _ ps rhs) = (ps, rhs)
extractEqnRow _                 = die "internal error: non-equation in convEqns"

checkSameArity :: SLoc -> Int -> [([Pat], Rhs)] -> Bool
checkSameArity _   _ []            = True
checkSameArity loc n ((ps, _) : r) =
  if length ps /= n then dieLoc loc "equations have different numbers of arguments"
  else checkSameArity loc n r

convEqns :: Tables -> LocalEnv -> SLoc -> [Decl] -> ConvState -> (Exp, ConvState)
convEqns _ _ loc [] st = mkExp loc (CTrap "empty function definition") st
convEqns tbl env loc eqns st =
  let rows = map extractEqnRow eqns
  in case rows of
       [] -> mkExp loc (CTrap "empty function definition") st
       ((ps0, rhs0) : restRows) ->
         let n = length ps0
         in if not (checkSameArity loc n restRows) then dieLoc loc "arity mismatch"
            else if n == 0 then
              case rows of
                [([], r0)] -> convRhs tbl env loc r0 (FailTrap loc) st
                _          -> matchRows tbl env loc [] rows (FailTrap loc) st
            else
              let mkParams k s acc =
                    if k > n then (reverse acc, s)
                    else let (v, s1) = freshLocal (strAppend "$q" (showInt k)) s
                             (m, s2) = freshMeta s1
                         in mkParams (k + 1) s2 ((v, m) : acc)
                  (params, st1) = mkParams 1 st []
                  (uid, st2) = freshId st1
                  (body, st3) = matchRows tbl env loc (map fst params) rows (FailTrap loc) st2
              in mkExp loc (CLam loc uid params body) st3

-- Keep the integer payload of fromInteger monomorphic, including when
-- compiling a program that opts out of FastPrelude.
convNumber :: Tables -> SLoc -> Node -> ConvState -> (Exp, ConvState)
convNumber tbl loc payload st =
  let (raw, st1) = mkExp loc payload st
      hook = case payload of { CLit _ -> "FastPrelude.fromInteger"; _ -> "FastPrelude.fromDecimal" }
  in case lookupSig tbl hook of
       Just _ -> let (fn, st2) = convGlobal tbl loc hook st1
                 in mkExp loc (CApp fn [raw]) st2
       Nothing -> case payload of
                    CLit _ -> (raw, st1)
                    _ -> dieLoc loc "floating-point literal requires FastPrelude.fromDecimal"

convExpr :: Tables -> LocalEnv -> Expr -> ConvState -> (Exp, ConvState)
convExpr tbl env expr st =
  case expr of
    EParen _ e -> convExpr tbl env e st
    ESig loc e pty ->
      let (ce, st1) = convExpr tbl env e st
          annTy = expandTy loc (tblTypeEnv tbl) (ptypeToTy pty)
      in mkExp loc (CAnn annTy ce) st1
    EVar loc (QName Nothing v) ->
      case lookupStr v env of
        Just x  -> mkVar loc x st
        Nothing -> dieLoc loc (strAppend "unbound local variable: " v)
    EVar loc q@(QName (Just _) _) ->
      convGlobal tbl loc (showQName q) st
    ECon loc q ->
      let cnm = showQName q
      in case lookupConInfo tbl cnm of
           Just ci -> convConInfo loc ci st
           Nothing -> dieLoc loc (strAppend "unknown constructor: " cnm)
    EInt loc n -> convNumber tbl loc (CLit n) st
    EFloat loc s -> convNumber tbl loc (CStr s) st
    EChar loc n -> mkExp loc (CLit n) st
    EStr loc s -> mkExp loc (CStr s) st
    EPrim loc p -> dieLoc loc (strAppend "unexpected bare primitive: " p)
    ENeg loc e ->
      case stripEParen e of
        EInt _ n -> convNumber tbl loc (CLit (negate n)) st
        EFloat _ s -> convNumber tbl loc (CStr (strAppend "-" s)) st
        _ ->
          let (negFn, st1) = convGlobal tbl loc "FastPrelude.negate" st
              (ce, st2)    = convExpr tbl env e st1
          in mkExp loc (CApp negFn [ce]) st2
    EApp _ _ _ ->
      let (f, args) = peelAppExpr expr []
          (cf, st1) = convExpr tbl env f st
          (cargs, st2) = convExprList tbl env args st1
      in mkExp (eLoc cf) (CApp cf cargs) st2
    ELam loc pats body ->
      let fakeEqn = DEqn loc "$lam" pats (Rhs loc [GuardedRhs loc [] body] [])
      in convEqns tbl env loc [fakeEqn] st
    ELet _ ds body ->
      convBinds tbl env ds (BCExpr body) st
    EIf loc c t e ->
      let (cc, st1) = convExpr tbl env c st
          (ct, st2) = convExpr tbl env t st1
          (ce, st3) = convExpr tbl env e st2
      in mkExp loc (CIf cc ct ce) st3
    ECase loc s alts ->
      let (cs, st1) = convExpr tbl env s st
          (x, st2)  = freshLocal "$scrut" st1
          rows = map (\(Alt aloc p grhss whs) -> ([p], Rhs aloc grhss whs)) alts
          (body, st3) = matchRows tbl env loc [x] rows (FailTrap loc) st2
      in mkExp loc (CLet x cs body) st3
    EDo loc stmts ->
      convExpr tbl env (desugarDo loc stmts) st
    ETuple loc [] ->
      case lookupConInfo tbl "()" of
        Just ci -> convConInfo loc ci st
        Nothing -> die "internal error: unit constructor missing"
    ETuple loc es ->
      let tc = tupleConName (length es)
          conCI = case lookupConInfo tbl tc of
                    Just ci -> ci
                    Nothing -> die "internal error: tuple constructor missing"
          (conE, st1) = convConInfo loc conCI st
          (ces, st2)  = convExprList tbl env es st1
      in mkExp loc (CApp conE ces) st2
    EList loc es ->
      convListExpr tbl env loc es st
    EEnumFromTo loc a b ->
      let (fn, st1) = convGlobal tbl loc "FastPrelude.enumFromTo" st
          (ca, st2) = convExpr tbl env a st1
          (cb, st3) = convExpr tbl env b st2
      in mkExp loc (CApp fn [ca, cb]) st3
    EEnumFromThenTo loc a b c ->
      let (fn, st1) = convGlobal tbl loc "FastPrelude.enumFromThenTo" st
          (ca, st2) = convExpr tbl env a st1
          (cb, st3) = convExpr tbl env b st2
          (cc, st4) = convExpr tbl env c st3
      in mkExp loc (CApp fn [ca, cb, cc]) st4
    ESectL loc e qop ->
      let (v, st1) = freshLocal "$sl" st
          opE = if isConName (qnameBase qop) then ECon loc qop else EVar loc qop
          lam = ELam loc [PVar loc v] (EApp loc (EApp loc opE e) (EVar loc (QName Nothing v)))
      in convExpr tbl env lam st1
    ESectR loc qop e ->
      let (v, st1) = freshLocal "$sr" st
          opE = if isConName (qnameBase qop) then ECon loc qop else EVar loc qop
          lam = ELam loc [PVar loc v] (EApp loc (EApp loc opE (EVar loc (QName Nothing v))) e)
      in convExpr tbl env lam st1
    EInfixChain loc _ _ _ ->
      dieLoc loc "internal error: unresolved infix chain reached Desugar"

stripEParen :: Expr -> Expr
stripEParen (EParen _ e) = stripEParen e
stripEParen e            = e

peelAppExpr :: Expr -> [Expr] -> (Expr, [Expr])
peelAppExpr (EApp _ f a) acc = peelAppExpr f (a : acc)
peelAppExpr (EParen _ e) acc = peelAppExpr e acc
peelAppExpr e            acc = (e, acc)

convExprList :: Tables -> LocalEnv -> [Expr] -> ConvState -> ([Exp], ConvState)
convExprList tbl env es0 st0 =
  let go []     st acc = (reverse acc, st)
      go (e:es) st acc =
        let (ce, st1) = convExpr tbl env e st
        in go es st1 (ce : acc)
  in go es0 st0 []

convListExpr :: Tables -> LocalEnv -> SLoc -> [Expr] -> ConvState -> (Exp, ConvState)
convListExpr tbl env loc es st0 =
  let nilCI  = case lookupConInfo tbl "[]" of { Just ci -> ci; Nothing -> die "missing []" }
      consCI = case lookupConInfo tbl ":"  of { Just ci -> ci; Nothing -> die "missing :" }
      go []     st = convConInfo loc nilCI st
      go (e:rs) st =
        let (cE, st1)   = convConInfo loc consCI st
            (ce, st2)   = convExpr tbl env e st1
            (rest, st3) = go rs st2
        in mkExp loc (CApp cE [ce, rest]) st3
  in go es st0

desugarDo :: SLoc -> [Stmt] -> Expr
desugarDo loc [] = dieLoc loc "empty do block"
desugarDo _ [SExpr _ e] = e
desugarDo loc [SBind _ _ _] = dieLoc loc "do block must end with an expression"
desugarDo loc [SLet _ _]    = dieLoc loc "do block must end with an expression"
desugarDo loc (SExpr l e : rest) =
  let seqOp = EVar l (QName (Just "FastPrelude") ">>")
  in EApp l (EApp l seqOp e) (desugarDo loc rest)
desugarDo loc (SLet l ds : rest) =
  ELet l ds (desugarDo loc rest)
desugarDo loc (SBind l p e : rest) =
  let bindOp = EVar l (QName (Just "FastPrelude") ">>=")
  in EApp l (EApp l bindOp e) (ELam l [p] (desugarDo loc rest))

-- =========================================================================
-- Local let/where Bindings with Grouping & SCC Splitting
-- =========================================================================

data LocalDef
  = LDVal SLoc Str [Decl]
  | LDPat SLoc Pat Rhs

data LocalBind
  = BVal SLoc Str Exp
  | BPat SLoc Pat Exp [(Str, Str)]

-- Group local declarations: combine multiple DEqn for same function name, ignore DSig
groupLocalDecls :: [Decl] -> [LocalDef]
groupLocalDecls ds =
  let go []     acc = reverse acc
      go (d:rs) acc =
        case d of
          DSig _ _ _ _   -> go rs acc
          DPatBind l p r -> go rs (LDPat l p r : acc)
          DEqn l nm _ _  ->
            let (same, others) = partitionEqn nm rs [] []
            in go others (LDVal l nm (d : same) : acc)
          _ -> die "unsupported local declaration"
      partitionEqn _  []            s o = (reverse s, reverse o)
      partitionEqn nm (x@(DEqn _ nm2 _ _) : rs) s o =
        if strEq nm nm2 then partitionEqn nm rs (x : s) o
        else partitionEqn nm rs s (x : o)
      partitionEqn nm (x : rs) s o = partitionEqn nm rs s (x : o)
  in go ds []

localDefNames :: LocalDef -> [Str]
localDefNames (LDVal _ nm _)  = [nm]
localDefNames (LDPat _ p _)   = patBoundVars p

convBinds :: Tables -> LocalEnv -> [Decl] -> BindCont -> ConvState -> (Exp, ConvState)
convBinds tbl env [] cont st = runBindCont tbl env cont st
convBinds tbl env ds cont st0 =
  let defs = groupLocalDecls ds
  in if null defs then runBindCont tbl env cont st0
     else
       let origNames = nubStr (concatMap localDefNames defs)
           mkBindMap []     st acc = (reverse acc, st)
           mkBindMap (v:vs) st acc =
             let (v', st1) = freshLocal v st
             in mkBindMap vs st1 ((v, v') : acc)
           (bindMap, st1) = mkBindMap origNames st0 []
           env' = bindMap ++ env
           convAll []     st acc = (reverse acc, st)
           convAll (d:rs) st acc =
             let (item, stA) = convOneBind tbl env' bindMap d st
             in convAll rs stA (item : acc)
           (items, st2) = convAll defs st1 []
           n = length items
           indexed = zipIdx items
           defOwner = foldl (\m (idx, (dNames, _, _)) ->
                               foldl (\m1 dn -> smInsert dn idx m1) m dNames)
                            smEmpty indexed
           edges = map (\(idx, (_, uses, _)) ->
                          let deps = foldl (\acc u ->
                                              case smLookup u defOwner of
                                                Just j  -> j : acc
                                                Nothing -> acc)
                                           [] uses
                          in (idx, nubInt (reverse deps)))
                       indexed
           sccs = stronglyConnCompInt n edges
           (inner, st3) = runBindCont tbl env' cont st2
           -- Wrap SCCs inside-out (reverse sccs puts dependencies on the outside!)
           wrapAll []         acc st = (acc, st)
           wrapAll (scc:rest) acc st =
             let (acc1, stA) = wrapSCC tbl env' items scc acc st
             in wrapAll rest acc1 stA
       in wrapAll (reverse sccs) inner st3

convOneBind :: Tables -> LocalEnv -> [(Str, Str)] -> LocalDef -> ConvState -> (([Str], [Str], LocalBind), ConvState)
convOneBind tbl env' bindMap (LDVal loc nm eqns) st =
  let (rhs, st1) = convEqns tbl env' loc eqns st
      f' = case lookupStr nm bindMap of { Just v -> v; Nothing -> nm }
  in (([f'], freeVarsExp rhs, BVal loc f' rhs), st1)
convOneBind tbl env' bindMap (LDPat loc p rhs) st =
  let (crhs, st1) = convRhs tbl env' loc rhs (FailTrap loc) st
      pvs = nubStr (patBoundVars p)
      pmap = map (\v -> (v, case lookupStr v bindMap of { Just v' -> v'; Nothing -> v })) pvs
      defs = map snd pmap
      uses = freeVarsExp crhs
  in ((defs, uses, BPat loc p crhs pmap), st1)

wrapSCC :: Tables -> LocalEnv -> [([Str], [Str], LocalBind)] -> SCC Int -> Exp -> ConvState -> (Exp, ConvState)
wrapSCC tbl env items (AcyclicSCC idx) acc st =
  let (_, _, lb) = nth items idx
  in case lb of
       BVal loc f' rhs -> mkExp loc (CLet f' rhs acc) st
       BPat loc p crhs pmap ->
         let (t, st1) = freshLocal "$pat" st
             (matched, st2) = matchPats tbl env [(t, p)] (BodyPatBind loc pmap acc) (FailTrap loc) st1
         in mkExp loc (CLet t crhs matched) st2
wrapSCC _ _ items (CyclicSCC idxs) acc st =
  let lbs = map (\i -> let (_, _, lb) = nth items i in lb) idxs
      loc = case lbs of
              (BVal l _ _ : _)   -> l
              (BPat l _ _ _ : _) -> l
              []                 -> noLoc
      checkLam (BVal l f' rhs) =
        case eNode rhs of
          CLam _ _ _ _ -> (f', rhs)
          _            -> dieLoc l "recursive value bindings are not supported"
      checkLam (BPat l _ _ _) =
        dieLoc l "recursive value bindings are not supported"
      lams = map checkLam lbs
      (uid, st1) = freshId st
  in mkExp loc (CLetRec uid lams acc) st1

bindPreAllocated :: SLoc -> LocalEnv -> [(Str, Str)] -> Exp -> ConvState -> (Exp, ConvState)
bindPreAllocated _   _        []               acc st = (acc, st)
bindPreAllocated loc envInner ((orig, pre):rs) acc st =
  let (inner, st1) = bindPreAllocated loc envInner rs acc st
  in case lookupStr orig envInner of
       Just matchedVar ->
         let (vm, st2) = mkVar loc matchedVar st1
         in mkExp loc (CLet pre vm inner) st2
       Nothing -> (inner, st1)

-- =========================================================================
-- Pattern Match Compiler with Join-Point Sharing (Step A Rule)
-- =========================================================================

conFailCount :: ConInfo -> Int
conFailCount ci = if ciNewtype ci || length (ciAll ci) <= 1 then 0 else 1

patFailPoints :: Tables -> Pat -> Int
patFailPoints tbl pat =
  case pat of
    PParen _ p          -> patFailPoints tbl p
    PAs _ _ p           -> patFailPoints tbl p
    PSig _ p _          -> patFailPoints tbl p
    PWild _             -> 0
    PVar _ _            -> 0
    PInt _ _            -> 1
    PFloat _ _          -> 1
    PChar _ _           -> 1
    PStr _ _            -> 1
    PTuple _ ps         -> sum (map (patFailPoints tbl) ps)
    PList _ ps          -> length ps + 1 + sum (map (patFailPoints tbl) ps)
    PCon _ q ps ->
      let cf = case lookupConInfo tbl (showQName q) of
                 Just ci -> conFailCount ci
                 Nothing -> 1
      in cf + sum (map (patFailPoints tbl) ps)
    PInfix _ l q r ->
      let cf = case lookupConInfo tbl (showQName q) of
                 Just ci -> conFailCount ci
                 Nothing -> 1
      in cf + patFailPoints tbl l + patFailPoints tbl r
    PInfixChain _ _ _   -> 1

failPoints :: Tables -> [Pat] -> Rhs -> Int
failPoints tbl ps (Rhs _ grhss _) =
  sum (map (patFailPoints tbl) ps) +
  sum (map (\(GuardedRhs _ cs _) -> length cs) grhss)

expSizeUpTo :: Int -> Exp -> Int
expSizeUpTo limit e0 =
  let go acc (Exp _ _ nd) =
        if acc >= limit then acc
        else
          let acc1 = acc + 1
          in if acc1 >= limit then acc1
             else case nd of
               CVar _          -> acc1
               CGlobal _ _     -> acc1
               CCon _ _        -> acc1
               CLit _          -> acc1
               CStr _          -> acc1
               CTrap _         -> acc1
               CAnn _ e        -> go acc1 e
               CApp f args     -> goList (go acc1 f) args
               CLam _ _ _ b    -> go acc1 b
               CLet _ r b      -> go (go acc1 r) b
               CLetRec _ bs b  -> go (goList acc1 (map snd bs)) b
               CIf c t e       -> go (go (go acc1 c) t) e
               CCase s _ as md ->
                 let a1 = go acc1 s
                     a2 = goList a1 (map (\(_, _, b) -> b) as)
                 in case md of
                      Nothing -> a2
                      Just d  -> go a2 d
      goList acc []     = acc
      goList acc (e:es) = if acc >= limit then acc else goList (go acc e) es
  in go 0 e0

matchRows :: Tables -> LocalEnv -> SLoc -> [Str] -> [([Pat], Rhs)] -> FailAction -> ConvState -> (Exp, ConvState)
matchRows tbl _ _ _ [] tailFail st = runFail tbl tailFail st
matchRows tbl env loc xs ((ps, rhs) : rows) tailFail st =
  if null rows || failPoints tbl ps rhs <= 1
  then
    let nextFail = FailRows env loc xs rows tailFail
    in matchPats tbl env (zip xs ps) (BodyRhs loc rhs nextFail) nextFail st
  else
    let (failExp, st1) = matchRows tbl env loc xs rows tailFail st
    in if expSizeUpTo 41 failExp <= 40
       then
         let nextFail = FailRows env loc xs rows tailFail
         in matchPats tbl env (zip xs ps) (BodyRhs loc rhs nextFail) nextFail st1
       else
         let (jn,  st2) = freshLocal "$fail" st1
             (u,   st3) = freshLocal "$u" st2
             (uid, st4) = freshId st3
             (lam, st5) = mkExp loc (CLam loc uid [(u, tyUnit)] failExp) st4
             callFail   = FailCall loc jn
             (body, st6) = matchPats tbl env (zip xs ps) (BodyRhs loc rhs callFail) callFail st5
         in mkExp loc (CLet jn lam body) st6

desugarListPat :: SLoc -> [Pat] -> Pat
desugarListPat loc []     = PCon loc (QName Nothing "[]") []
desugarListPat loc (p:ps) = PCon loc (QName Nothing ":") [p, desugarListPat loc ps]

matchPats :: Tables -> LocalEnv -> [(Str, Pat)] -> MatchBody -> FailAction -> ConvState -> (Exp, ConvState)
matchPats tbl env [] body _ st = runMatchBody tbl env body st
matchPats tbl env ((x, pat) : rest) body failAct st =
  case pat of
    PParen _ p -> matchPats tbl env ((x, p) : rest) body failAct st
    PWild _    -> matchPats tbl env rest body failAct st
    PVar loc v ->
      let (v', st1)    = freshLocal v st
          (inner, st2) = matchPats tbl ((v, v') : env) rest body failAct st1
          (vx, st3)    = mkVar loc x st2
      in mkExp loc (CLet v' vx inner) st3
    PAs loc v p ->
      let (v', st1)    = freshLocal v st
          (inner, st2) = matchPats tbl ((v, v') : env) ((x, p) : rest) body failAct st1
          (vx, st3)    = mkVar loc x st2
      in mkExp loc (CLet v' vx inner) st3
    PSig loc p pty ->
      let (inner, st1) = matchPats tbl env ((x, p) : rest) body failAct st
          (vx, st2)    = mkVar loc x st1
          annTy        = expandTy loc (tblTypeEnv tbl) (ptypeToTy pty)
          (annE, st3)  = mkExp loc (CAnn annTy vx) st2
          (dum, st4)   = freshLocal "$psig" st3
      in mkExp loc (CLet dum annE inner) st4
    PTuple loc [] ->
      matchCon tbl env loc x "()" [] rest body failAct st
    PTuple loc ps ->
      matchCon tbl env loc x (tupleConName (length ps)) ps rest body failAct st
    PList loc ps ->
      matchPats tbl env ((x, desugarListPat loc ps) : rest) body failAct st
    PCon loc q argPats ->
      matchCon tbl env loc x (showQName q) argPats rest body failAct st
    PInfix loc l q r ->
      matchCon tbl env loc x (showQName q) [l, r] rest body failAct st
    PInt loc n ->
      matchNumberPat tbl env loc x (EInt loc n) rest body failAct st
    PFloat loc s ->
      matchNumberPat tbl env loc x (EFloat loc s) rest body failAct st
    PChar loc n ->
      matchNumberPat tbl env loc x (EChar loc n) rest body failAct st
    PStr loc _ ->
      dieLoc loc "string literal patterns are not supported"
    PInfixChain loc _ _ ->
      dieLoc loc "internal error: unresolved pattern infix chain reached Desugar"

matchNumberPat :: Tables -> LocalEnv -> SLoc -> Str -> Expr -> [(Str, Pat)] -> MatchBody -> FailAction -> ConvState -> (Exp, ConvState)
matchNumberPat tbl env loc x literal rest body failAct st =
  let (litE, st1) = convExpr tbl env literal st
      (eqFn, st2) = convGlobal tbl loc "FastPrelude.==" st1
      (vx,   st3) = mkVar loc x st2
      (cmp,  st4) = mkExp loc (CApp eqFn [vx, litE]) st3
      (b,    st5) = freshLocal "$eq" st4
      (tBr,  st6) = matchPats tbl env rest body failAct st5
      (fBr,  st7) = runFail tbl failAct st6
      (vb,   st8) = mkVar loc b st7
      (ifE,  st9) = mkExp loc (CIf vb tBr fBr) st8
  in mkExp loc (CLet b cmp ifE) st9

matchCon :: Tables -> LocalEnv -> SLoc -> Str -> Str -> [Pat] -> [(Str, Pat)] -> MatchBody -> FailAction -> ConvState -> (Exp, ConvState)
matchCon tbl env loc x conName argPats rest body failAct st =
  case lookupConInfo tbl conName of
    Nothing -> dieLoc loc (strAppend "unknown constructor in pattern: " conName)
    Just ci ->
      if ciNewtype ci && smMember (ciType ci) (teNewtypes (tblTypeEnv tbl)) then
        case argPats of
          [p1] -> matchPats tbl env ((x, p1) : rest) body failAct st
          _    -> dieLoc loc (strAppend "newtype constructor pattern arity mismatch: " conName)
      else if length argPats /= length (ciFields ci) then
        dieLoc loc (strAppend "constructor pattern arity mismatch: " conName)
      else
        let mkFields k s acc =
              if k >= length argPats then (reverse acc, s)
              else let (y, s1) = freshLocal (strAppend "$f" (showInt k)) s
                       (m, s2) = freshMeta s1
                   in mkFields (k + 1) s2 ((y, m) : acc)
            (ys, st1) = mkFields 0 st []
            (bodyE, st2) = matchPats tbl env (zip (map fst ys) argPats ++ rest) body failAct st1
            (mdef, st3) =
              if length (ciAll ci) == 1 then (Nothing, st2)
              else let (fE, sA) = runFail tbl failAct st2
                   in (Just fE, sA)
            (sx, st4) = mkVar loc x st3
            (x', st5) = freshLocal "$sc" st4
        in mkExp loc (CCase sx x' [(ciName ci, ys, bodyE)] mdef) st5

convRhs :: Tables -> LocalEnv -> SLoc -> Rhs -> FailAction -> ConvState -> (Exp, ConvState)
convRhs tbl env loc (Rhs _ grhss wheres) failAct st =
  convBinds tbl env wheres (BCGuards loc grhss failAct) st

convGuardRhss :: Tables -> LocalEnv -> SLoc -> [GuardedRhs] -> FailAction -> ConvState -> (Exp, ConvState)
convGuardRhss tbl _ _ [] failAct st = runFail tbl failAct st
convGuardRhss tbl env loc (GuardedRhs gloc conds rhs : rest) failAct st =
  let nextFail = FailGuards env loc rest failAct
  in convGuardConds tbl env gloc conds rhs nextFail st

convGuardConds :: Tables -> LocalEnv -> SLoc -> [Expr] -> Expr -> FailAction -> ConvState -> (Exp, ConvState)
convGuardConds tbl env _ [] rhs _ st = convExpr tbl env rhs st
convGuardConds tbl env loc (c : cs) rhs nextFail st =
  let (cc, st1) = convExpr tbl env c st
      (tE, st2) = convGuardConds tbl env loc cs rhs nextFail st1
      (fE, st3) = runFail tbl nextFail st2
  in mkExp loc (CIf cc tE fE) st3

-- =========================================================================
-- Core AST Utilities: Free Vars, Type Substitution, Pretty Printing
-- =========================================================================

freeVarsExp :: Exp -> [Str]
freeVarsExp e0 =
  let go (Exp _ _ nd) bound acc =
        case nd of
          CVar x -> if smMember x bound then acc else x : acc
          CGlobal _ _ -> acc
          CCon _ _    -> acc
          CLit _      -> acc
          CStr _      -> acc
          CTrap _     -> acc
          CAnn _ e    -> go e bound acc
          CApp f as   -> foldl (\a x -> go x bound a) (go f bound acc) as
          CLam _ _ ps b ->
            let bound1 = foldl (\m (p, _) -> smInsert p () m) bound ps
            in go b bound1 acc
          CLet x r b ->
            let acc1 = go r bound acc
            in go b (smInsert x () bound) acc1
          CLetRec _ bs b ->
            let bound1 = foldl (\m (f, _) -> smInsert f () m) bound bs
                acc1 = foldl (\a (_, e) -> go e bound1 a) acc bs
            in go b bound1 acc1
          CIf c t e -> go e bound (go t bound (go c bound acc))
          CCase s x alts md ->
            let acc1 = go s bound acc
                boundS = smInsert x () bound
                acc2 = foldl (\a (_, fs, b) ->
                                let bF = foldl (\m (fn, _) -> smInsert fn () m) boundS fs
                                in go b bF a)
                             acc1 alts
            in case md of
                 Nothing -> acc2
                 Just d  -> go d boundS acc2
  in nubStr (reverse (go e0 smEmpty []))

substTysExp :: [(Str, Ty)] -> Exp -> Exp
substTysExp [] e = e
substTysExp s  e0 =
  let go (Exp ty loc nd) = Exp (substTy s ty) loc (goN nd)
      goN nd =
        case nd of
          CVar x        -> CVar x
          CGlobal g ts  -> CGlobal g (map (substTy s) ts)
          CCon c ts     -> CCon c (map (substTy s) ts)
          CLit n        -> CLit n
          CStr str      -> CStr str
          CApp f as     -> CApp (go f) (map go as)
          CLam l u ps b -> CLam l u (map (\(p, t) -> (p, substTy s t)) ps) (go b)
          CLet x a b    -> CLet x (go a) (go b)
          CLetRec u bs b -> CLetRec u (map (\(f, e) -> (f, go e)) bs) (go b)
          CIf c t e     -> CIf (go c) (go t) (go e)
          CCase sc x alts md ->
            CCase (go sc) x
              (map (\(c, fs, b) -> (c, map (\(f, ft) -> (f, substTy s ft)) fs, go b)) alts)
              (case md of { Nothing -> Nothing; Just d -> Just (go d) })
          CTrap m       -> CTrap m
          CAnn t e      -> CAnn (substTy s t) (go e)
  in go e0

showCoreExp :: Exp -> Str
showCoreExp (Exp ty _ nd) =
  let s =
        case nd of
          CVar x         -> x
          CGlobal g []   -> g
          CGlobal g ts   -> strConcat [g, "@[", strJoin "," (map showTy ts), "]"]
          CCon c []      -> c
          CCon c ts      -> strConcat [c, "@[", strJoin "," (map showTy ts), "]"]
          CLit n         -> showInt n
          CStr str       -> strConcat ["\"", str, "\""]
          CApp f as      -> strConcat ["(", showCoreExp f, strConcat (map (\a -> strAppend " " (showCoreExp a)) as), ")"]
          CLam _ u ps b  ->
            strConcat ["(\\#", showInt u, " ",
                       strJoin " " (map (\(p, t) -> strConcat ["(", p, ":", showTy t, ")"]) ps),
                       " -> ", showCoreExp b, ")"]
          CLet x e b     -> strConcat ["(let ", x, " = ", showCoreExp e, " in ", showCoreExp b, ")"]
          CLetRec u bs b ->
            strConcat ["(letrec#", showInt u, " { ",
                       strJoin "; " (map (\(f, e) -> strConcat [f, " = ", showCoreExp e]) bs),
                       " } in ", showCoreExp b, ")"]
          CIf c t e      -> strConcat ["(if ", showCoreExp c, " then ", showCoreExp t, " else ", showCoreExp e, ")"]
          CCase sc x alts md ->
            strConcat ["(case ", showCoreExp sc, " as ", x, " of { ",
                       strJoin "; " (map (\(c, fs, b) ->
                                            strConcat [c, strConcat (map (\(f, _) -> strAppend " " f) fs),
                                                       " -> ", showCoreExp b]) alts),
                       case md of { Nothing -> ""; Just d -> strAppend "; _ -> " (showCoreExp d) },
                       " })"]
          CTrap m        -> strConcat ["<trap: ", m, ">"]
          CAnn t e       -> strConcat ["(", showCoreExp e, " :: ", showTy t, ")"]
  in strConcat ["(", s, " : ", showTy ty, ")"]
