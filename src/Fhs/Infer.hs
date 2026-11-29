module Fhs.Infer where
import Fhs.Util
import Fhs.StrMap
import Fhs.IntMap
import Fhs.Syntax
import Fhs.Types
import Fhs.Classes
import Fhs.Desugar

-- =========================================================================
-- Core Program & Top-Level SCC Hindley-Milner Inference
-- =========================================================================

-- CoreProg tables globals nextId
data CoreProg = CoreProg Tables (StrMap (Scheme, Exp)) Int

cpTables :: CoreProg -> Tables
cpTables (CoreProg t _ _) = t

cpGlobals :: CoreProg -> StrMap (Scheme, Exp)
cpGlobals (CoreProg _ g _) = g

cpNextId :: CoreProg -> Int
cpNextId (CoreProg _ _ i) = i

lookupGlobalCore :: CoreProg -> Str -> Maybe (Scheme, Exp)
lookupGlobalCore (CoreProg _ gs _) g = smLookup g gs

getGlobalCore :: CoreProg -> Str -> (Scheme, Exp)
getGlobalCore (CoreProg _ gs _) g =
  case smLookup g gs of
    Just res -> res
    Nothing  -> die (strAppend "missing definition for global: " g)

-- =========================================================================
-- Dependency Collection over Renamed Decl AST (for Global SCC Ordering)
-- =========================================================================

collectDeclsDeps :: [Decl] -> [Str]
collectDeclsDeps ds =
  let go []     acc = nubStr (reverse acc)
      go (d:rs) acc = go rs (collectDeclDeps d acc)
  in go ds []

collectDeclDeps :: Decl -> [Str] -> [Str]
collectDeclDeps d acc =
  case d of
    DEqn _ _ ps rhs -> collectRhsDeps rhs (foldl (\a p -> collectPatDeps p a) acc ps)
    DPatBind _ p rhs -> collectRhsDeps rhs (collectPatDeps p acc)
    _ -> acc

collectPatDeps :: Pat -> [Str] -> [Str]
collectPatDeps pat acc =
  case pat of
    PInt _ _            -> "FastPrelude.fromInteger" : "FastPrelude.==" : acc
    PFloat _ _          -> "FastPrelude.fromDecimal" : "FastPrelude.==" : acc
    PChar _ _           -> "FastPrelude.==" : acc
    PCon _ _ ps         -> foldl (\a p -> collectPatDeps p a) acc ps
    PInfix _ l _ r      -> collectPatDeps r (collectPatDeps l acc)
    PAs _ _ p           -> collectPatDeps p acc
    PTuple _ ps         -> foldl (\a p -> collectPatDeps p a) acc ps
    PList _ ps          -> foldl (\a p -> collectPatDeps p a) acc ps
    PParen _ p          -> collectPatDeps p acc
    PSig _ p _          -> collectPatDeps p acc
    _                   -> acc

collectRhsDeps :: Rhs -> [Str] -> [Str]
collectRhsDeps (Rhs _ grhss whs) acc =
  let acc1 = foldl (\a d -> collectDeclDeps d a) acc whs
  in foldl (\a (GuardedRhs _ cs body) ->
              collectExprDeps body (foldl (\a1 c -> collectExprDeps c a1) a cs))
           acc1 grhss

collectExprDeps :: Expr -> [Str] -> [Str]
collectExprDeps expr acc =
  case expr of
    EVar _ q@(QName (Just _) _) -> showQName q : acc
    EVar _ _                    -> acc
    EInt _ _                    -> "FastPrelude.fromInteger" : acc
    EFloat _ _                  -> "FastPrelude.fromDecimal" : acc
    EApp _ f a                  -> collectExprDeps a (collectExprDeps f acc)
    ELam _ ps b                 -> collectExprDeps b (foldl (\a p -> collectPatDeps p a) acc ps)
    ELet _ ds b                 -> collectExprDeps b (foldl (\a d -> collectDeclDeps d a) acc ds)
    EIf _ c t e                 -> collectExprDeps e (collectExprDeps t (collectExprDeps c acc))
    ECase _ s alts ->
      let acc1 = collectExprDeps s acc
      in foldl (\a (Alt _ p grhss whs) ->
                  let a1 = collectPatDeps p a
                      a2 = foldl (\x d -> collectDeclDeps d x) a1 whs
                  in foldl (\x (GuardedRhs _ cs b) ->
                              collectExprDeps b (foldl (\x1 c -> collectExprDeps c x1) x cs))
                           a2 grhss)
               acc1 alts
    EDo _ stmts ->
      let acc1 = "FastPrelude.>>=" : "FastPrelude.>>" : acc
      in foldl (\a s ->
                  case s of
                    SBind _ p e -> collectExprDeps e (collectPatDeps p a)
                    SLet _ ds   -> foldl (\x d -> collectDeclDeps d x) a ds
                    SExpr _ e   -> collectExprDeps e a)
               acc1 stmts
    ETuple _ es             -> foldl (\a e -> collectExprDeps e a) acc es
    EList _ es              -> foldl (\a e -> collectExprDeps e a) acc es
    EEnumFromTo _ a b       -> collectExprDeps b (collectExprDeps a ("FastPrelude.enumFromTo" : acc))
    EEnumFromThenTo _ a b c -> collectExprDeps c (collectExprDeps b (collectExprDeps a ("FastPrelude.enumFromThenTo" : acc)))
    ENeg _ e                -> collectExprDeps e ("FastPrelude.negate" : acc)
    ESectL _ e q@(QName (Just _) _) -> collectExprDeps e (showQName q : acc)
    ESectL _ e _            -> collectExprDeps e acc
    ESectR _ q@(QName (Just _) _) e -> collectExprDeps e (showQName q : acc)
    ESectR _ _ e            -> collectExprDeps e acc
    ESig _ e _              -> collectExprDeps e acc
    EParen _ e              -> collectExprDeps e acc
    _                       -> acc

-- =========================================================================
-- Inference State & Unification
-- =========================================================================

-- Wanted predicates retain the call site for instance diagnostics.
data InferState = InferState Subst Int [(SLoc, Pred)]

isSubst :: InferState -> Subst
isSubst (InferState s _ _) = s

freshInferMeta :: InferState -> (Ty, InferState)
freshInferMeta (InferState s m ws) = (TMeta m, InferState s (m + 1) ws)

unifyAt :: SLoc -> Ty -> Ty -> InferState -> InferState
unifyAt loc t1 t2 (InferState s m ws) =
  case unify t1 t2 s of
    Right s' -> InferState s' m ws
    Left msg ->
      dieLoc loc (strAppend "type inference failed (polymorphic local bindings are not supported; move them to top level): " msg)

type TyEnv = [(Str, Ty)]

inferExp :: Tables -> TyEnv -> Exp -> InferState -> InferState
inferExp tbl env (Exp ty loc node) st =
  case node of
    CVar x ->
      case lookupStr x env of
        Just tx -> unifyAt loc ty tx st
        Nothing -> dieLoc loc (strAppend "internal error: unbound local var during inference: " x)
    CGlobal g ts ->
      case lookupSig tbl g of
        Just (Scheme tvs ctx gty) ->
          let sub = zip tvs ts
              InferState s m ws = unifyAt loc ty (substTy sub gty) st
          in InferState s m (foldl (\acc p -> (loc, substPred sub p) : acc) ws ctx)
        Nothing -> dieLoc loc (strAppend "internal error: missing signature for global: " g)
    CCon c ts ->
      case lookupConInfo tbl c of
        Just ci ->
          let s = zip (ciTyVars ci) ts
              conTy =
                if ciNewtype ci then
                  case ciFields ci of
                    [ft] -> let rep = substTy s ft in TFun rep rep
                    _    -> dieLoc loc "internal error: bad newtype field count"
                else mkTFun (map (substTy s) (ciFields ci)) (TCon (ciType ci) ts)
          in unifyAt loc ty conTy st
        Nothing -> dieLoc loc (strAppend "internal error: unknown constructor: " c)
    CLit _ ->
      unifyAt loc ty tyInt st
    CStr _ ->
      unifyAt loc ty tyStr st
    CAnn annTy e ->
      let st1 = inferExp tbl env e st
          st2 = unifyAt loc (eTy e) annTy st1
      in unifyAt loc ty annTy st2
    CApp f args ->
      let st1 = inferExp tbl env f st
          st2 = foldl (\s a -> inferExp tbl env a s) st1 args
      in unifyAt loc (eTy f) (mkTFun (map eTy args) ty) st2
    CLam _ _ params body ->
      let env' = params ++ env
          st1  = inferExp tbl env' body st
      in unifyAt loc ty (mkTFun (map snd params) (eTy body)) st1
    CLet x rhs body ->
      let st1 = inferExp tbl env rhs st
          st2 = inferExp tbl ((x, eTy rhs) : env) body st1
      in unifyAt loc ty (eTy body) st2
    CLetRec _ binds body ->
      let env' = map (\(f, e) -> (f, eTy e)) binds ++ env
          st1  = foldl (\s (_, e) -> inferExp tbl env' e s) st binds
          st2  = inferExp tbl env' body st1
      in unifyAt loc ty (eTy body) st2
    CIf c t e ->
      let st1 = inferExp tbl env c st
          st2 = inferExp tbl env t st1
          st3 = inferExp tbl env e st2
          st4 = unifyAt loc (eTy c) tyBool st3
          st5 = unifyAt loc (eTy t) ty st4
      in unifyAt loc (eTy e) ty st5
    CCase scrut scrutVar alts mdef ->
      let st1  = inferExp tbl env scrut st
          envS = (scrutVar, eTy scrut) : env
          st2  = foldl (\s alt -> inferAlt tbl envS (eTy scrut) ty alt s) st1 alts
      in case mdef of
           Nothing -> st2
           Just d  ->
             let st3 = inferExp tbl envS d st2
             in unifyAt loc (eTy d) ty st3
    CTrap _ -> st

inferAlt :: Tables -> TyEnv -> Ty -> Ty -> (Str, [(Str, Ty)], Exp) -> InferState -> InferState
inferAlt tbl envS scrutTy resTy (conName, fbinds, body) st =
  let aloc = eLoc body
  in case lookupConInfo tbl conName of
       Nothing -> dieLoc aloc (strAppend "internal error: unknown constructor in case: " conName)
       Just ci ->
         let mkMs k s acc =
               if k <= 0 then (reverse acc, s)
               else let (m, s1) = freshInferMeta s
                    in mkMs (k - 1) s1 (m : acc)
             (ms, st1) = mkMs (length (ciTyVars ci)) st []
             sub = zip (ciTyVars ci) ms
             st2 = unifyAt aloc scrutTy (TCon (ciType ci) ms) st1
             expFields = map (substTy sub) (ciFields ci)
             st3 = foldl (\s ((_, fty), ef) -> unifyAt aloc fty ef s) st2 (zip fbinds expFields)
             st4 = inferExp tbl (fbinds ++ envS) body st3
         in unifyAt aloc (eTy body) resTy st4

-- =========================================================================
-- Zonking & Generalization
-- =========================================================================

zonkAndGenTy :: Subst -> IntMap Ty -> Ty -> Ty
zonkAndGenTy sub genMap ty =
  let t1 = applySubst sub ty
      t2 = if imNull genMap then t1 else substMetaTy genMap t1
  in zonkTy emptySubst t2

zonkExp :: Subst -> IntMap Ty -> StrMap [Ty] -> Exp -> Exp
zonkExp sub genMap patchGlobals e0 =
  let zt t = zonkAndGenTy sub genMap t
      go (Exp ty loc node) =
        case node of
          CAnn _ inner -> go inner
          CVar x       -> Exp (zt ty) loc (CVar x)
          CGlobal g ts ->
            let ts' = if null ts then
                        case smLookup g patchGlobals of
                          Just pts -> pts
                          Nothing  -> []
                      else map zt ts
            in Exp (zt ty) loc (CGlobal g ts')
          CCon c ts     -> Exp (zt ty) loc (CCon c (map zt ts))
          CLit n        -> Exp (zt ty) loc (CLit n)
          CStr s        -> Exp (zt ty) loc (CStr s)
          CApp f as     -> Exp (zt ty) loc (CApp (go f) (map go as))
          CLam l u ps b -> Exp (zt ty) loc (CLam l u (map (\(p, t) -> (p, zt t)) ps) (go b))
          CLet x r b    -> Exp (zt ty) loc (CLet x (go r) (go b))
          CLetRec u bs b -> Exp (zt ty) loc (CLetRec u (map (\(f, e) -> (f, go e)) bs) (go b))
          CIf c t e     -> Exp (zt ty) loc (CIf (go c) (go t) (go e))
          CCase sc x alts md ->
            Exp (zt ty) loc
              (CCase (go sc) x
                (map (\(c, fs, b) -> (c, map (\(f, ft) -> (f, zt ft)) fs, go b)) alts)
                (case md of { Nothing -> Nothing; Just d -> Just (go d) }))
          CTrap m       -> Exp (zt ty) loc (CTrap m)
  in go e0

-- =========================================================================
-- Whole-Program SCC Inference Driver
-- =========================================================================

-- Default only numeric metas that will not be quantified in this group.
-- A fractional use wins even if an integer literal also occurs at that type.
defaultNumbers :: [Int] -> InferState -> InferState
defaultNumbers keep (InferState sub next wanted) =
  let choose defaults (_, IsIn cls ty) =
        if strEq cls "FastPrelude.Num" || strEq cls "FastPrelude.Fractional" then
          case applySubst sub ty of
            TMeta m -> if elemInt m keep then defaults
                       else if strEq cls "FastPrelude.Fractional" then imInsert m (TCon "Double" []) defaults
                       else if imMember m defaults then defaults else imInsert m tyInt defaults
            _ -> defaults
        else defaults
      defaults = foldl choose imEmpty wanted
  in InferState (foldl (\s (m, t) -> imInsert m t s) sub (imToList defaults)) next wanted

inferContext :: ClassEnv -> InferState -> IntMap Ty -> [Str] -> Maybe [Pred] -> [Pred]
inferContext env (InferState sub _ wanted) genMap tvs declared =
  let givens = case declared of { Just ps -> ps; Nothing -> [] }
      add loc acc p@(IsIn _ ty) =
        if not (null (freeMetasTy ty)) || any (\v -> not (elemStr v tvs)) (freeTyVarsTy ty)
        then dieLoc loc (strAppend "ambiguous class constraint: " (showPred p))
        else case declared of
               Just _ -> dieLoc loc (strAppend "missing constraint: " (showPred p))
               Nothing -> if any (\q -> impliesPred env q p) acc then acc
                          else p : filter (\q -> not (impliesPred env p q)) acc
      solve acc (loc, IsIn cls ty) =
        let t = substMetaTy genMap (applySubst sub ty)
        in foldl (add loc) acc (reducePred env loc givens (IsIn cls t))
  in foldl solve givens wanted

checkPrimSigs :: Tables -> [(Str, Str)] -> Bool
checkPrimSigs _   []          = True
checkPrimSigs tbl ((g, _) : r) =
  case lookupSig tbl g of
    Just _  -> checkPrimSigs tbl r
    Nothing -> die (strAppend "missing type signature for primitive: " g)

inferAllGlobals :: Tables -> CoreProg
inferAllGlobals tbl0 =
  if not (checkPrimSigs tbl0 (smToList (tblPrims tbl0)))
  then CoreProg tbl0 smEmpty 1
  else
    let fcnList = smToList (tblFcns tbl0)
        n = length fcnList
        -- A signed callee already has its full scheme. Only unsigned
        -- callees tie the knot of a monomorphic inference group.
        nameToIdx = foldl (\m (i, (nm, _)) -> if smMember nm (tblSigs tbl0) then m else smInsert nm i m)
                          smEmpty (zipIdx fcnList)
        adj = map (\(i, (_, (_, eqns))) ->
                     let deps = collectDeclsDeps eqns
                         idxs = foldl (\acc d ->
                                         case smLookup d nameToIdx of
                                           Just j  -> j : acc
                                           Nothing -> acc)
                                      [] deps
                     in (i, nubInt (reverse idxs)))
                  (zipIdx fcnList)
        sccs = stronglyConnCompInt n adj
        processAll []         tbl gs nextId = CoreProg tbl gs nextId
        processAll (scc:rest) tbl gs nextId =
          let members = case scc of
                          AcyclicSCC i  -> [nth fcnList i]
                          CyclicSCC  is -> map (\i -> nth fcnList i) is
              (tbl1, gs1, nextId1) = inferSCC members tbl gs nextId
          in processAll rest tbl1 gs1 nextId1
    in processAll sccs tbl0 smEmpty 1

inferSCC :: [(Str, (SLoc, [Decl]))] -> Tables -> StrMap (Scheme, Exp) -> Int -> (Tables, StrMap (Scheme, Exp), Int)
inferSCC members tbl0 gs0 nextId0 =
  let -- 1. Assign fresh metas to unsigned globals in this SCC
      prep [] t meta uns = (t, meta, reverse uns)
      prep ((g, _) : rs) t meta uns =
        case lookupSig t g of
          Just _  -> prep rs t meta uns
          Nothing ->
            let t1 = insertSig g (Scheme [] [] (TMeta meta)) t
            in prep rs t1 (meta + 1) ((g, meta) : uns)
      (tbl1, meta1, unsList) = prep members tbl0 0 []
      -- 2. Desugar all members in this SCC
      desugarAll [] st acc = (reverse acc, st)
      desugarAll ((g, (loc, eqns)) : rs) st acc =
        let (e, st1) = convTopEqns tbl1 loc eqns st
        in desugarAll rs st1 ((g, loc, e) : acc)
      (rawItems, convSt1) = desugarAll members (ConvState nextId0 meta1) []
      -- 3. Infer all members with shared InferState
      inferOne s (g, loc, e) =
        let sigTy = case lookupSig tbl1 g of
                      Just (Scheme _ _ ty) -> ty
                      Nothing      -> dieLoc loc (strAppend "internal error: missing sig for " g)
            s1 = unifyAt loc (eTy e) sigTy s
        in inferExp tbl1 [] e s1
      inferred = foldl inferOne (InferState emptySubst (csNextMeta convSt1) []) rawItems
      -- 4. Generalize unsigned globals (if any)
      allFreeMs = nubInt (concatMap (\(_, m) -> freeMetasTy (applySubst (isSubst inferred) (TMeta m))) unsList)
      infSt1 = defaultNumbers allFreeMs inferred
      sub = isSubst infSt1
      genMap = foldl (\mp (k, m) -> imInsert m (TVar (strAppend "$a" (showInt k))) mp) imEmpty (zipIdx allFreeMs)
      finalizeUns (t, patch) (g, m) =
        let ty0   = applySubst sub (TMeta m)
            genTy = zonkAndGenTy sub genMap ty0
            tvs   = freeTyVarsTy genTy
            ctx   = inferContext (tblClasses t) infSt1 genMap tvs Nothing
            t1    = insertSig g (Scheme tvs ctx genTy) t
            p1    = smInsert g (map TVar tvs) patch
        in (t1, p1)
      (tbl2, patchMap) = foldl finalizeUns (tbl1, smEmpty) unsList
      -- 5. Zonk and store all members
      storeOne gs (g, loc, e) =
        let sig = case lookupSig tbl0 g of
                    Just (Scheme vs ctx ty) ->
                      Scheme vs (inferContext (tblClasses tbl0) infSt1 genMap vs (Just ctx)) ty
                    Nothing -> case lookupSig tbl2 g of
                                 Just s  -> s
                                 Nothing -> dieLoc loc (strAppend "internal error: missing finalized sig for " g)
            ze = zonkExp sub genMap patchMap e
        in smInsert g (sig, ze) gs
      gs1 = foldl storeOne gs0 rawItems
  in (tbl2, gs1, csNextId convSt1)
