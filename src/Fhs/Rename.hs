module Fhs.Rename where
import Fhs.Util
import Fhs.StrMap
import Fhs.Syntax

-- =========================================================================
-- Module Exports & Scope Building
-- =========================================================================

-- ModExports types cons vals fixities classes
data ModExports = ModExports (StrMap Str) (StrMap Str) (StrMap Str) (StrMap (Assoc, Int)) (StrMap Str)

meTypes :: ModExports -> StrMap Str
meTypes (ModExports t _ _ _ _) = t

meCons :: ModExports -> StrMap Str
meCons (ModExports _ c _ _ _) = c

meVals :: ModExports -> StrMap Str
meVals (ModExports _ _ v _ _) = v

meFix :: ModExports -> StrMap (Assoc, Int)
meFix (ModExports _ _ _ f _) = f

meClasses :: ModExports -> StrMap Str
meClasses (ModExports _ _ _ _ c) = c

-- Scope types cons vals fixities classes
data Scope = Scope (StrMap [Str]) (StrMap [Str]) (StrMap [Str]) (StrMap (Assoc, Int)) (StrMap [Str])

scTypes :: Scope -> StrMap [Str]
scTypes (Scope t _ _ _ _) = t

scCons :: Scope -> StrMap [Str]
scCons (Scope _ c _ _ _) = c

scVals :: Scope -> StrMap [Str]
scVals (Scope _ _ v _ _) = v

scFix :: Scope -> StrMap (Assoc, Int)
scFix (Scope _ _ _ f _) = f

scClasses :: Scope -> StrMap [Str]
scClasses (Scope _ _ _ _ c) = c

collectExports :: Module -> ModExports
collectExports (Module _ mname _ decls) =
  let addClass m (DClass loc _ nm _ _) =
        if smMember nm m then dieLoc loc (strAppend "duplicate class: " nm)
        else smInsert nm (qualName mname nm) m
      addClass m _ = m
      classes = foldl addClass smEmpty decls
      go [] ts cs vs fx =
        case filter (\nm -> smMember nm ts) (smKeys classes) of
          nm : _ -> die (strAppend "duplicate type or class: " (qualName mname nm))
          [] -> ModExports ts cs vs fx classes
      go (d:ds) ts cs vs fx =
        case d of
          DFixity _ assoc prec ops ->
            let fx1 = foldl (\m op -> smInsert (qualName mname op) (assoc, prec) m) fx ops
            in go ds ts cs vs fx1
          DType _ nm _ _ ->
            go ds (smInsert nm (qualName mname nm) ts) cs vs fx
          DData _ nm _ cons ->
            let ts1 = smInsert nm (qualName mname nm) ts
                cs1 = foldl (\m (ConDecl _ c _) -> smInsert c (qualName mname c) m) cs cons
            in go ds ts1 cs1 vs fx
          DNewtype _ nm _ (ConDecl _ c _) ->
            let ts1 = smInsert nm (qualName mname nm) ts
                cs1 = smInsert c (qualName mname c) cs
            in go ds ts1 cs1 vs fx
          DClass _ _ _ _ members -> go (members ++ ds) ts cs vs fx
          DInstance _ _ _ _ _ -> go ds ts cs vs fx
          DSig _ nms _ _ ->
            let vs1 = foldl (\m v -> smInsert v (qualName mname v) m) vs nms
            in go ds ts cs vs1 fx
          DEqn _ nm _ _ ->
            go ds ts cs (smInsert nm (qualName mname nm) vs) fx
          DPatBind loc _ _ ->
            dieLoc loc "top-level pattern bindings are not supported"
  in go decls smEmpty smEmpty smEmpty smEmpty

addScopeEntry :: Str -> Str -> StrMap [Str] -> StrMap [Str]
addScopeEntry k canon m =
  case smLookup k m of
    Nothing -> smInsert k [canon] m
    Just xs -> if elemStr canon xs then m else smInsert k (canon : xs) m

addMapEntries :: Bool -> Str -> StrMap Str -> StrMap [Str] -> StrMap [Str]
addMapEntries isQual qPfx srcMap dstMap =
  foldl (\m (k, canon) ->
           let m1 = addScopeEntry (qualName qPfx k) canon m
           in if isQual then m1 else addScopeEntry k canon m1)
        dstMap (smToList srcMap)

overrideLocalEntries :: Str -> StrMap Str -> StrMap [Str] -> StrMap [Str]
overrideLocalEntries mname srcMap dstMap =
  foldl (\m (k, canon) ->
           smInsert (qualName mname k) [canon] (smInsert k [canon] m))
        dstMap (smToList srcMap)

mergeFixMap :: StrMap (Assoc, Int) -> StrMap (Assoc, Int) -> StrMap (Assoc, Int)
mergeFixMap src dst =
  foldl (\m (k, v) -> smInsert k v m) dst (smToList src)

builtinTypeScope :: StrMap [Str]
builtinTypeScope =
  smFromList
    [ ("Int",  ["Int"])
    , ("Float", ["Float"])
    , ("Double", ["Double"])
    , ("Bool", ["Bool"])
    , ("Str",  ["Str"])
    , ("Ref",  ["Ref"])
    , ("[]",   ["[]"])
    , ("()",   ["()"])
    , ("->",   ["->"])
    ]

builtinConScope :: StrMap [Str]
builtinConScope =
  smFromList
    [ ("False", ["False"])
    , ("True",  ["True"])
    , ("[]",    ["[]"])
    , (":",     [":"])
    , ("()",    ["()"])
    ]

builtinFixScope :: StrMap (Assoc, Int)
builtinFixScope = smFromList [(":", (AssocRight, 5))]

buildScope :: StrMap ModExports -> Module -> Scope
buildScope expMap (Module _ mname imps _) =
  let addImp scope@(Scope ts cs vs fx classes) (ImportDecl _ isQual impMod alias _ isEmpty) =
        if isEmpty then scope
        else case smLookup impMod expMap of
               Nothing -> scope
               Just me ->
                 let qPfx = case alias of { Just al -> al; Nothing -> impMod }
                     ts1 = addMapEntries isQual qPfx (meTypes me) ts
                     cs1 = addMapEntries isQual qPfx (meCons me) cs
                     vs1 = addMapEntries isQual qPfx (meVals me) vs
                     fx1 = mergeFixMap (meFix me) fx
                 in Scope ts1 cs1 vs1 fx1 (addMapEntries isQual qPfx (meClasses me) classes)
      imported@(Scope tsI csI vsI fxI clsI) = foldl addImp (Scope builtinTypeScope builtinConScope smEmpty builtinFixScope smEmpty) imps
  in case smLookup mname expMap of
       Nothing -> imported
       Just me ->
         let tsL = overrideLocalEntries mname (meTypes me) tsI
             csL = overrideLocalEntries mname (meCons me) csI
             vsL = overrideLocalEntries mname (meVals me) vsI
             fxL = mergeFixMap (meFix me) fxI
         in Scope tsL csL vsL fxL (overrideLocalEntries mname (meClasses me) clsI)

-- =========================================================================
-- Name Resolution Helpers
-- =========================================================================

splitCanonQName :: Str -> QName
splitCanonQName s =
  let n = strLen s
      isModCont c = isAlphaNum c || c == '_' || c == '\''
      scanIdent i = if i < n && isModCont (strAt s i) then scanIdent (i + 1) else i
      go i lastDot =
        if i < n && isUpper (strAt s i)
        then let j = scanIdent (i + 1)
             in if j + 1 < n && strAt s j == '.'
                then go (j + 1) j
                else lastDot
        else lastDot
      dot = go 0 (-1)
  in if dot < 0
     then QName Nothing s
     else QName (Just (strTake dot s)) (strDrop (dot + 1) s)

lookupScopeName :: SLoc -> Str -> StrMap [Str] -> QName -> Str
lookupScopeName loc kind m q =
  let key = showQName q
  in case smLookup key m of
       Nothing -> dieLoc loc (strConcat ["undefined ", kind, ": ", key])
       Just [] -> dieLoc loc (strConcat ["undefined ", kind, ": ", key])
       Just [c] -> c
       Just (c1 : c2 : _) ->
         dieLoc loc (strConcat ["ambiguous ", kind, ": ", key, " (", c1, ", ", c2, ")"])

resolveType :: Scope -> SLoc -> QName -> QName
resolveType sc loc q@(QName Nothing nm) =
  case getTupleArity nm of
    Just _  -> QName Nothing nm
    Nothing -> splitCanonQName (lookupScopeName loc "type" (scTypes sc) q)
resolveType sc loc q =
  splitCanonQName (lookupScopeName loc "type" (scTypes sc) q)

resolveCon :: Scope -> SLoc -> QName -> QName
resolveCon sc loc q@(QName Nothing nm) =
  case getTupleArity nm of
    Just _  -> QName Nothing nm
    Nothing -> splitCanonQName (lookupScopeName loc "constructor" (scCons sc) q)
resolveCon sc loc q =
  splitCanonQName (lookupScopeName loc "constructor" (scCons sc) q)

resolveVal :: Scope -> StrMap () -> SLoc -> QName -> QName
resolveVal sc locals loc q@(QName Nothing nm) =
  if smMember nm locals then QName Nothing nm
  else splitCanonQName (lookupScopeName loc "variable" (scVals sc) q)
resolveVal sc _ loc q =
  splitCanonQName (lookupScopeName loc "variable" (scVals sc) q)

resolveOp :: Scope -> StrMap () -> SLoc -> QName -> (Bool, QName)
resolveOp sc locals loc q =
  if isConName (qnameBase q)
  then (True, resolveCon sc loc q)
  else (False, resolveVal sc locals loc q)

lookupFixity :: Scope -> QName -> (Assoc, Int)
lookupFixity sc q =
  case smLookup (showQName q) (scFix sc) of
    Just fx -> fx
    Nothing -> (AssocLeft, 9)

-- =========================================================================
-- Fixity Resolution (Shunting Yard)
-- =========================================================================

data OpFrame
  = OpNeg SLoc
  | OpBin SLoc QName Bool Assoc Int

shouldReduceOp :: SLoc -> OpFrame -> Assoc -> Int -> Bool
shouldReduceOp _ (OpNeg _) assoc prec =
  if prec < 6 then True
  else if prec > 6 then False
  else case assoc of
         AssocLeft -> True
         _         -> dieLoc noLoc "cannot mix unary '-' with non-left-associative precedence-6 operator"
shouldReduceOp loc (OpBin _ topQ _ topAssoc topPrec) assoc prec =
  if topPrec > prec then True
  else if topPrec < prec then False
  else case (topAssoc, assoc) of
         (AssocLeft,  AssocLeft)  -> True
         (AssocRight, AssocRight) -> False
         _ -> dieLoc loc (strConcat ["cannot mix operators of same precedence: ", showQName topQ])

reduceOneExpr :: OpFrame -> [Expr] -> [Expr]
reduceOneExpr (OpNeg nloc) (v : vs) = ENeg nloc v : vs
reduceOneExpr (OpBin oloc q isCon _ _) (r : l : vs) =
  let opE = if isCon then ECon oloc q else EVar oloc q
  in EApp oloc (EApp oloc opE l) r : vs
reduceOneExpr _ _ = die "internal error: operator stack underflow in expression fixity resolution"

reduceWhileExpr :: SLoc -> Assoc -> Int -> [OpFrame] -> [Expr] -> ([OpFrame], [Expr])
reduceWhileExpr _ _ _ [] vals = ([], vals)
reduceWhileExpr loc assoc prec (f : fs) vals =
  if shouldReduceOp loc f assoc prec
  then reduceWhileExpr loc assoc prec fs (reduceOneExpr f vals)
  else (f : fs, vals)

reduceAllExpr :: [OpFrame] -> [Expr] -> Expr
reduceAllExpr []     [v]  = v
reduceAllExpr (f:fs) vals = reduceAllExpr fs (reduceOneExpr f vals)
reduceAllExpr _      _    = die "internal error: malformed expression stack after fixity resolution"

resolveExprChain :: Scope -> StrMap () -> SLoc -> Bool -> Expr -> [(SLoc, QName, Expr)] -> Expr
resolveExprChain sc locals loc hasNeg e0 ops =
  let initOps  = if hasNeg then [OpNeg loc] else []
      initVals = [e0]
      go [] opStk valStk = reduceAllExpr opStk valStk
      go ((oloc, qop, rhs) : rest) opStk valStk =
        let (isCon, qres) = resolveOp sc locals oloc qop
            (assoc, prec) = lookupFixity sc qres
            (opStk1, valStk1) = reduceWhileExpr oloc assoc prec opStk valStk
            opStk2 = OpBin oloc qres isCon assoc prec : opStk1
        in go rest opStk2 (rhs : valStk1)
  in go ops initOps initVals

reduceOnePat :: OpFrame -> [Pat] -> [Pat]
reduceOnePat (OpBin oloc q _ _ _) (r : l : vs) = PCon oloc q [l, r] : vs
reduceOnePat _ _ = die "internal error: operator stack underflow in pattern fixity resolution"

reduceWhilePat :: SLoc -> Assoc -> Int -> [OpFrame] -> [Pat] -> ([OpFrame], [Pat])
reduceWhilePat _ _ _ [] vals = ([], vals)
reduceWhilePat loc assoc prec (f : fs) vals =
  if shouldReduceOp loc f assoc prec
  then reduceWhilePat loc assoc prec fs (reduceOnePat f vals)
  else (f : fs, vals)

reduceAllPat :: [OpFrame] -> [Pat] -> Pat
reduceAllPat []     [v]  = v
reduceAllPat (f:fs) vals = reduceAllPat fs (reduceOnePat f vals)
reduceAllPat _      _    = die "internal error: malformed pattern stack after fixity resolution"

resolvePatChain :: Scope -> SLoc -> Pat -> [(SLoc, QName, Pat)] -> Pat
resolvePatChain sc _ p0 ops =
  let go [] opStk valStk = reduceAllPat opStk valStk
      go ((oloc, qop, rhs) : rest) opStk valStk =
        let qres = resolveCon sc oloc qop
            (assoc, prec) = lookupFixity sc qres
            (opStk1, valStk1) = reduceWhilePat oloc assoc prec opStk valStk
            opStk2 = OpBin oloc qres True assoc prec : opStk1
        in go rest opStk2 (rhs : valStk1)
  in go ops [] [p0]

-- =========================================================================
-- Pattern & Declaration Bound-Variable Collection
-- =========================================================================

patBoundVars :: Pat -> [Str]
patBoundVars p0 =
  let go (PWild _)            acc = acc
      go (PVar _ v)           acc = v : acc
      go (PInt _ _)           acc = acc
      go (PFloat _ _)         acc = acc
      go (PChar _ _)          acc = acc
      go (PStr _ _)           acc = acc
      go (PCon _ _ ps)        acc = foldl (\a x -> go x a) acc ps
      go (PInfixChain _ p os) acc = foldl (\a (_, _, r) -> go r a) (go p acc) os
      go (PInfix _ l _ r)     acc = go r (go l acc)
      go (PAs _ v p)          acc = go p (v : acc)
      go (PTuple _ ps)        acc = foldl (\a x -> go x a) acc ps
      go (PList _ ps)         acc = foldl (\a x -> go x a) acc ps
      go (PParen _ p)         acc = go p acc
      go (PSig _ p _)         acc = go p acc
  in reverse (go p0 [])

declBoundVars :: [Decl] -> [Str]
declBoundVars ds =
  let go []     acc = acc
      go (d:rs) acc =
        case d of
          DEqn _ nm _ _  -> go rs (nm : acc)
          DPatBind _ p _ -> go rs (patBoundVars p ++ acc)
          _              -> go rs acc
  in go ds []

extendLocals :: [Str] -> StrMap () -> StrMap ()
extendLocals vs m = foldl (\acc v -> smInsert v () acc) m vs

-- =========================================================================
-- AST Renaming Traversal
-- =========================================================================

renameProgram :: [Module] -> [Module]
renameProgram mods =
  let expMap = foldl (\m md@(Module _ mname _ _) -> smInsert mname (collectExports md) m) smEmpty mods
  in map (\md -> renameModule (buildScope expMap md) md) mods

renameModule :: Scope -> Module -> Module
renameModule sc (Module loc mname imps decls) =
  let decls1 = concatMap (renameTopDecl sc mname) decls
  in Module loc mname imps decls1

renameTopDecl :: Scope -> Str -> Decl -> [Decl]
renameTopDecl sc mname d =
  case d of
    DFixity _ _ _ _ -> []
    DType loc nm vs ty ->
      [DType loc (qualName mname nm) vs (renameType sc (Just vs) ty)]
    DData loc nm vs cons ->
      let cons1 = map (\(ConDecl cloc c fts) -> ConDecl cloc (qualName mname c) (map (renameType sc (Just vs)) fts)) cons
      in [DData loc (qualName mname nm) vs cons1]
    DNewtype loc nm vs (ConDecl cloc c fts) ->
      [DNewtype loc (qualName mname nm) vs (ConDecl cloc (qualName mname c) (map (renameType sc (Just vs)) fts))]
    DClass loc ctx nm v members ->
      [DClass loc (map (renameConstraint sc) ctx) (qualName mname nm) v
         (concatMap (renameClassMember sc mname) members)]
    DInstance loc ctx q ty members ->
      let cls = splitCanonQName (lookupScopeName loc "class" (scClasses sc) q)
      in case qnameMod cls of
           Just owner ->
             [DInstance loc (map (renameConstraint sc) ctx) cls (renameType sc Nothing ty)
                (concatMap (renameInstanceMember sc owner) members)]
           Nothing -> dieLoc loc "expected a qualified class name after renaming"
    DSig loc nms ctx ty ->
      [DSig loc (map (qualName mname) nms) (map (renameConstraint sc) ctx) (renameType sc Nothing ty)]
    DEqn loc nm pats rhs ->
      let pats1 = map (renamePat sc) pats
          locals = extendLocals (concatMap patBoundVars pats1) smEmpty
          rhs1 = renameRhs sc locals rhs
      in [DEqn loc (qualName mname nm) pats1 rhs1]
    DPatBind loc _ _ ->
      dieLoc loc "top-level pattern bindings are not supported"

renameConstraint :: Scope -> PConstraint -> PConstraint
renameConstraint sc (PConstraint loc q v) =
  PConstraint loc (splitCanonQName (lookupScopeName loc "class" (scClasses sc) q)) v

renameClassMember :: Scope -> Str -> Decl -> [Decl]
renameClassMember sc owner d =
  case d of
    DSig _ _ _ _    -> renameTopDecl sc owner d
    DEqn _ _ _ _    -> renameTopDecl sc owner d
    DFixity _ _ _ _ -> []
    _ -> die "expected a method signature, default equation or fixity in class"

renameInstanceMember :: Scope -> Str -> Decl -> [Decl]
renameInstanceMember sc owner d@(DEqn _ _ _ _) = renameTopDecl sc owner d
renameInstanceMember _ _ _ = die "expected a method equation in instance"

renameLocalDecl :: Scope -> StrMap () -> Decl -> [Decl]
renameLocalDecl sc locals d =
  case d of
    DFixity loc _ _ _ -> dieLoc loc "local fixity declarations are not supported"
    DType loc _ _ _   -> dieLoc loc "local type declarations are not supported"
    DData loc _ _ _   -> dieLoc loc "local data declarations are not supported"
    DNewtype loc _ _ _ -> dieLoc loc "local newtype declarations are not supported"
    DClass loc _ _ _ _ -> dieLoc loc "local class declarations are not supported"
    DInstance loc _ _ _ _ -> dieLoc loc "local instance declarations are not supported"
    DSig loc nms ctx ty ->
      if null ctx then [DSig loc nms [] (renameType sc Nothing ty)]
      else dieLoc loc "local bindings are monomorphic; move the constrained signature to top level"
    DEqn loc nm pats rhs ->
      let pats1 = map (renamePat sc) pats
          locals1 = extendLocals (concatMap patBoundVars pats1) locals
          rhs1 = renameRhs sc locals1 rhs
      in [DEqn loc nm pats1 rhs1]
    DPatBind loc p rhs ->
      let p1 = renamePat sc p
          rhs1 = renameRhs sc locals rhs
      in [DPatBind loc p1 rhs1]

renameLocalDecls :: Scope -> StrMap () -> [Decl] -> (StrMap (), [Decl])
renameLocalDecls sc locals ds =
  let locals1 = extendLocals (declBoundVars ds) locals
      ds1 = concatMap (renameLocalDecl sc locals1) ds
  in (locals1, ds1)

renameType :: Scope -> Maybe [Str] -> PType -> PType
renameType sc mAllowed pt =
  case pt of
    PTVar loc v ->
      case mAllowed of
        Nothing -> PTVar loc v
        Just vs ->
          if elemStr v vs then PTVar loc v
          else dieLoc loc (strAppend "unbound type variable: " v)
    PTCon loc q     -> PTCon loc (resolveType sc loc q)
    PTApp loc a b   -> PTApp loc (renameType sc mAllowed a) (renameType sc mAllowed b)
    PTFun loc a b   -> PTFun loc (renameType sc mAllowed a) (renameType sc mAllowed b)
    PTList loc a    -> PTList loc (renameType sc mAllowed a)
    PTTuple loc ts  -> PTTuple loc (map (renameType sc mAllowed) ts)

renamePat :: Scope -> Pat -> Pat
renamePat sc pat =
  case pat of
    PWild loc          -> PWild loc
    PVar loc v         -> PVar loc v
    PInt loc n         -> PInt loc n
    PFloat loc s       -> PFloat loc s
    PChar loc n        -> PChar loc n
    PStr loc _         -> dieLoc loc "string literal patterns are not supported"
    PCon loc q ps      -> PCon loc (resolveCon sc loc q) (map (renamePat sc) ps)
    PInfixChain loc p0 ops ->
      let p0'  = renamePat sc p0
          ops' = map (\(ol, q, r) -> (ol, q, renamePat sc r)) ops
      in resolvePatChain sc loc p0' ops'
    PInfix loc l q r   -> PCon loc (resolveCon sc loc q) [renamePat sc l, renamePat sc r]
    PAs loc v p        -> PAs loc v (renamePat sc p)
    PTuple loc ps      -> PTuple loc (map (renamePat sc) ps)
    PList loc ps       -> PList loc (map (renamePat sc) ps)
    PParen _ p         -> renamePat sc p
    PSig loc p ty      -> PSig loc (renamePat sc p) (renameType sc Nothing ty)

renameRhs :: Scope -> StrMap () -> Rhs -> Rhs
renameRhs sc locals (Rhs loc grhss wheres) =
  let (locals1, wheres1) = renameLocalDecls sc locals wheres
      grhss1 = map (renameGuardedRhs sc locals1) grhss
  in Rhs loc grhss1 wheres1

renameGuardedRhs :: Scope -> StrMap () -> GuardedRhs -> GuardedRhs
renameGuardedRhs sc locals (GuardedRhs loc conds body) =
  GuardedRhs loc (map (renameExpr sc locals) conds) (renameExpr sc locals body)

renameExpr :: Scope -> StrMap () -> Expr -> Expr
renameExpr sc locals expr =
  case expr of
    EVar loc q        -> EVar loc (resolveVal sc locals loc q)
    ECon loc q        -> ECon loc (resolveCon sc loc q)
    EInt loc n        -> EInt loc n
    EFloat loc s      -> EFloat loc s
    EChar loc n       -> EChar loc n
    EStr loc s        -> EStr loc s
    EPrim loc p       -> EPrim loc p
    EApp loc f a      -> EApp loc (renameExpr sc locals f) (renameExpr sc locals a)
    ELam loc ps body  ->
      let ps1 = map (renamePat sc) ps
          locals1 = extendLocals (concatMap patBoundVars ps1) locals
      in ELam loc ps1 (renameExpr sc locals1 body)
    ELet loc ds body  ->
      let (locals1, ds1) = renameLocalDecls sc locals ds
      in ELet loc ds1 (renameExpr sc locals1 body)
    EIf loc c t e     -> EIf loc (renameExpr sc locals c) (renameExpr sc locals t) (renameExpr sc locals e)
    ECase loc s alts  -> ECase loc (renameExpr sc locals s) (map (renameAlt sc locals) alts)
    EDo loc stmts     -> EDo loc (renameStmts sc locals stmts)
    ETuple loc es     -> ETuple loc (map (renameExpr sc locals) es)
    EList loc es      -> EList loc (map (renameExpr sc locals) es)
    EEnumFromTo loc a b -> EEnumFromTo loc (renameExpr sc locals a) (renameExpr sc locals b)
    EEnumFromThenTo loc a b c ->
      EEnumFromThenTo loc (renameExpr sc locals a) (renameExpr sc locals b) (renameExpr sc locals c)
    EInfixChain loc hasNeg e0 ops ->
      let e0'  = renameExpr sc locals e0
          ops' = map (\(ol, q, r) -> (ol, q, renameExpr sc locals r)) ops
      in resolveExprChain sc locals loc hasNeg e0' ops'
    ENeg loc e        -> ENeg loc (renameExpr sc locals e)
    ESectL loc e qop  ->
      let (_, qres) = resolveOp sc locals loc qop
      in ESectL loc (renameExpr sc locals e) qres
    ESectR loc qop e  ->
      let (_, qres) = resolveOp sc locals loc qop
      in ESectR loc qres (renameExpr sc locals e)
    ESig loc e ty     -> ESig loc (renameExpr sc locals e) (renameType sc Nothing ty)
    EParen _ e        -> renameExpr sc locals e

renameAlt :: Scope -> StrMap () -> Alt -> Alt
renameAlt sc locals (Alt loc p grhss wheres) =
  let p1 = renamePat sc p
      locals1 = extendLocals (patBoundVars p1) locals
      (locals2, wheres1) = renameLocalDecls sc locals1 wheres
      grhss1 = map (renameGuardedRhs sc locals2) grhss
  in Alt loc p1 grhss1 wheres1

renameStmts :: Scope -> StrMap () -> [Stmt] -> [Stmt]
renameStmts _  _      [] = []
renameStmts sc locals (s : ss) =
  case s of
    SBind loc p e ->
      let e1 = renameExpr sc locals e
          p1 = renamePat sc p
          locals1 = extendLocals (patBoundVars p1) locals
      in SBind loc p1 e1 : renameStmts sc locals1 ss
    SLet loc ds ->
      let (locals1, ds1) = renameLocalDecls sc locals ds
      in SLet loc ds1 : renameStmts sc locals1 ss
    SExpr loc e ->
      SExpr loc (renameExpr sc locals e) : renameStmts sc locals ss
