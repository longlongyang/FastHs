module Fhs.Dependencies where
import Fhs.Util
import Fhs.Syntax

-- Global names for SCC ordering and tuple constructors used by a program.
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
    DData _ _ _ cs _ -> foldl (\a (ConDecl _ _ fs) -> foldr collectTypeDeps a fs) acc cs
    DNewtype _ _ _ (ConDecl _ _ fs) _ -> foldr collectTypeDeps acc fs
    DType _ _ _ ty -> collectTypeDeps ty acc
    DSig _ _ _ ty -> collectTypeDeps ty acc
    DClass _ _ _ _ ds -> foldr collectDeclDeps acc ds
    DInstance _ _ _ ty ds -> foldr collectDeclDeps (collectTypeDeps ty acc) ds
    _ -> acc

collectTypeDeps :: PType -> [Str] -> [Str]
collectTypeDeps (PTVar _ _) acc = acc
collectTypeDeps (PTCon _ q) acc = showQName q : acc
collectTypeDeps (PTApp _ a b) acc = collectTypeDeps a (collectTypeDeps b acc)
collectTypeDeps (PTFun _ a b) acc = collectTypeDeps a (collectTypeDeps b acc)
collectTypeDeps (PTList _ t) acc = collectTypeDeps t acc
collectTypeDeps (PTTuple _ ts) acc = tupleConName (length ts) : foldr collectTypeDeps acc ts

collectPatDeps :: Pat -> [Str] -> [Str]
collectPatDeps pat acc =
  case pat of
    PInt _ _            -> "FastPrelude.fromInteger" : "FastPrelude.==" : acc
    PFloat _ _          -> "FastPrelude.fromDecimal" : "FastPrelude.==" : acc
    PChar _ _           -> "FastPrelude.==" : acc
    PCon _ q ps         -> showQName q : foldl (\a p -> collectPatDeps p a) acc ps
    PInfix _ l _ r      -> collectPatDeps r (collectPatDeps l acc)
    PAs _ _ p           -> collectPatDeps p acc
    PTuple _ ps         -> tupleConName (length ps) : foldl (\a p -> collectPatDeps p a) acc ps
    PList _ ps          -> foldl (\a p -> collectPatDeps p a) acc ps
    PParen _ p          -> collectPatDeps p acc
    PSig _ p t          -> collectTypeDeps t (collectPatDeps p acc)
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
    ECon _ q                    -> showQName q : acc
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
    ETuple _ es             -> tupleConName (length es) : foldl (\a e -> collectExprDeps e a) acc es
    EList _ es              -> foldl (\a e -> collectExprDeps e a) acc es
    EEnumFromTo _ a b       -> collectExprDeps b (collectExprDeps a ("FastPrelude.enumFromTo" : acc))
    EEnumFromThenTo _ a b c -> collectExprDeps c (collectExprDeps b (collectExprDeps a ("FastPrelude.enumFromThenTo" : acc)))
    ENeg _ e                -> collectExprDeps e ("FastPrelude.negate" : acc)
    ESectL _ e q@(QName (Just _) _) -> collectExprDeps e (showQName q : acc)
    ESectL _ e _            -> collectExprDeps e acc
    ESectR _ q@(QName (Just _) _) e -> collectExprDeps e (showQName q : acc)
    ESectR _ _ e            -> collectExprDeps e acc
    ESig _ e t              -> collectTypeDeps t (collectExprDeps e acc)
    EParen _ e              -> collectExprDeps e acc
    _                       -> acc
