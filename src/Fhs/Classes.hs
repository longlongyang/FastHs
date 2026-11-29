module Fhs.Classes where
import Fhs.Util
import Fhs.StrMap
import Fhs.Syntax
import Fhs.Types
import Fhs.Derive (DerivedInstance)

-- Method names are canonical. The first quantified variable of a method
-- scheme is always the class parameter, even for result-only methods.
data ClassInfo = ClassInfo SLoc [Str] (StrMap Scheme) (StrMap [Decl])
data InstanceInfo = InstanceInfo SLoc Ty [Pred] (StrMap [Decl])
-- Class declarations, instances by class, and the owner of each method.
data ClassEnv = ClassEnv (StrMap ClassInfo) (StrMap [InstanceInfo]) (StrMap Str)

emptyClassEnv :: ClassEnv
emptyClassEnv = ClassEnv smEmpty smEmpty smEmpty

getClass :: SLoc -> Str -> StrMap ClassInfo -> ClassInfo
getClass loc cls classes =
  case smLookup cls classes of
    Just info -> info
    Nothing   -> dieLoc loc (strAppend "unknown class: " cls)

methodEquations :: StrMap Scheme -> [Decl] -> StrMap [Decl]
methodEquations sigs ds =
  let add d@(DEqn loc nm ps _) m =
        if not (smMember nm sigs) then dieLoc loc (strAppend "unknown method in class or instance: " nm)
        else case smLookup nm m of
               Nothing -> smInsert nm [d] m
               Just eqns -> if null ps then dieLoc loc (strAppend "duplicate method binding: " nm)
                            else smInsert nm (d : eqns) m
      add _ m = m
  in foldr add smEmpty ds

collectClass :: TypeEnv -> StrMap ClassInfo -> Decl -> StrMap ClassInfo
collectClass te classes (DClass loc ctx cls param members) =
  let superclass (PConstraint l q v) =
        if strEq v param then showQName q else dieLoc l "superclass must constrain the class parameter"
      addSig m (DSig l names ps pt) =
        let Scheme vs preds ty = ptypeToScheme l te ps pt
            sig = Scheme (param : filter (\v -> not (strEq v param)) vs) (IsIn cls (TVar param) : preds) ty
            insert acc nm = if smMember nm acc then dieLoc l (strAppend "duplicate method: " nm)
                            else smInsert nm sig acc
        in if elemStr param vs then foldl insert m names
           else dieLoc l "class parameter must occur in the method type"
      addSig m _ = m
      sigs = foldl addSig smEmpty members
  in smInsert cls (ClassInfo loc (map superclass ctx) sigs (methodEquations sigs members)) classes
collectClass _ classes _ = classes

-- Fully applied instance heads make each context variable a proper
-- subterm of the head. Resolution therefore terminates structurally.
validHeadType :: StrMap DataInfo -> Ty -> Bool
validHeadType datas (TCon c ts) =
  let arity = case smLookup c datas of
                Just di -> length (diTyVars di)
                Nothing -> case getTupleArity c of
                             Just n -> n
                             Nothing -> if strEq c tyConRef then 1 else if strEq c "->" then 2 else 0
  in length ts == arity && all (validHeadType datas) ts
validHeadType datas (TFun a b) = validHeadType datas a && validHeadType datas b
validHeadType _ _ = True

headsOverlap :: Ty -> Ty -> Bool
headsOverlap a b =
  let av = freeTyVarsTy a
      bv = freeTyVarsTy b
      fresh start vs = map (\(i, v) -> (v, TMeta (start + i))) (zipIdx vs)
  in case unify (substTy (fresh 0 av) a) (substTy (fresh (length av) bv) b) emptySubst of
       Right _ -> True
       Left _  -> False

collectInstance :: TypeEnv -> StrMap DataInfo -> StrMap ClassInfo -> StrMap [InstanceInfo] -> Decl -> StrMap [InstanceInfo]
collectInstance te datas classes instances (DInstance loc ps q pt members) =
  let cls = showQName q
      ClassInfo _ _ sigs defaults = getClass loc cls classes
      headTy = expandTy loc te (ptypeToTy pt)
      ctx = contextPreds (freeTyVarsTy headTy) ps
      defs = methodEquations sigs members
      required nm = not (smMember nm defs || smMember nm defaults)
      prev = case smLookup cls instances of { Just is -> is; Nothing -> [] }
      overlap (InstanceInfo _ other _ _) = headsOverlap headTy other
  in case headTy of
       TVar _ -> dieLoc loc "instance head must have a type constructor"
       _ -> if not (validHeadType datas headTy) then dieLoc loc (strAppend "wrong type constructor arity in instance head: " (showTy headTy))
            else if any overlap prev then dieLoc loc (strAppend "overlapping instances for " (showPred (IsIn cls headTy)))
            else case filter required (smKeys sigs) of
                   nm : _ -> dieLoc loc (strAppend "missing method in instance: " nm)
                   [] -> smInsert cls (InstanceInfo loc headTy ctx defs : prev) instances
collectInstance _ _ _ instances _ = instances

-- Close each superclass list once, including in diamond hierarchies.
closeClass :: StrMap ClassInfo -> [Str] -> StrMap ClassInfo -> Str -> StrMap ClassInfo
closeClass raw path done cls =
  if smMember cls done then done
  else
    let ClassInfo loc parents sigs defs = getClass noLoc cls raw
    in if elemStr cls path then dieLoc loc (strAppend "cyclic superclass: " cls)
       else
         let done1 = foldl (closeClass raw (cls : path)) done parents
             ancestors p = case getClass loc p done1 of { ClassInfo _ supers _ _ -> supers }
             supers = nubStr (parents ++ concatMap ancestors parents)
         in smInsert cls (ClassInfo loc supers sigs defs) done1

buildClassEnv :: TypeEnv -> StrMap DataInfo -> [Decl] -> [DerivedInstance] -> ClassEnv
buildClassEnv te datas ds derived =
  let raw = foldl (collectClass te) smEmpty ds
      classes = foldl (closeClass raw []) smEmpty (smKeys raw)
      addOwners m (cls, ClassInfo loc _ sigs _) =
        foldl (\acc nm -> if smMember nm acc then dieLoc loc (strAppend "duplicate method: " nm)
                          else smInsert nm cls acc) m (smKeys sigs)
      owners = foldl addOwners smEmpty (smToList classes)
      instances = foldl (collectInstance te datas classes) smEmpty (ds ++ map fst derived)
      fieldEntry (DInstance l _ q pt _, fields) =
        (instanceName (showQName q) (expandTy l te (ptypeToTy pt)), fields)
      fieldEntry _ = die "internal error: invalid derived instance"
      env@(ClassEnv _ solved _) = inferDerivedContexts (smFromList (map fieldEntry derived)) (ClassEnv classes instances owners)
      missingSupers (cls, is) =
        let ClassInfo _ supers _ _ = getClass noLoc cls classes
            missing (InstanceInfo loc ty ctx _) =
              map (\p -> (loc, p)) (concatMap (\s -> reducePred env loc ctx (IsIn s ty)) supers)
        in concatMap missing is
  in case concatMap missingSupers (smToList solved) of
       [] -> env
       (loc, p) : _ -> dieLoc loc (strAppend "missing superclass constraint: " (showPred p))

-- Start derived instances with empty contexts. Each round propagates field
-- requirements through manual and derived heads, including mutual recursion.
-- Only constraints on a head variable survive reduction, a finite set.
inferDerivedContexts :: StrMap [Ty] -> ClassEnv -> ClassEnv
inferDerivedContexts fields env@(ClassEnv classes instances owners) =
  let add acc p = if any (\q -> impliesPred env q p) acc then acc
                  else p : filter (\q -> not (impliesPred env p q)) acc
      refine cls i@(InstanceInfo loc hd ctx defs) =
        case smLookup (instanceName cls hd) fields of
          Nothing -> (False, i)
          Just fs ->
            let ClassInfo _ supers _ _ = getClass loc cls classes
                needs = map (IsIn cls) fs ++ map (\s -> IsIn s hd) supers
                wanted = concatMap (reducePred env loc ctx) needs
            in (not (null wanted), InstanceInfo loc hd (foldl add ctx wanted) defs)
      group (cls, is) =
        let rows = map (refine cls) is
        in (any fst rows, (cls, map snd rows))
      groups = map group (smToList instances)
  in if any fst groups then inferDerivedContexts fields (ClassEnv classes (smFromList (map snd groups)) owners)
     else env

-- One-way matching. Only variables belonging to the instance can bind.
matchHead :: Ty -> Ty -> [(Str, Ty)] -> Maybe [(Str, Ty)]
matchHead (TVar v) ty sub =
  case lookupStr v sub of
    Nothing -> Just ((v, ty) : sub)
    Just t  -> if tyEq t ty then Just sub else Nothing
matchHead (TCon c ps) (TCon d ts) sub =
  if strEq c d then matchHeads ps ts sub else Nothing
matchHead (TFun p q) (TFun a b) sub = matchHeads [p, q] [a, b] sub
matchHead _ _ _ = Nothing

matchHeads :: [Ty] -> [Ty] -> [(Str, Ty)] -> Maybe [(Str, Ty)]
matchHeads [] [] sub = Just sub
matchHeads (p:ps) (t:ts) sub =
  case matchHead p t sub of
    Just sub1 -> matchHeads ps ts sub1
    Nothing   -> Nothing
matchHeads _ _ _ = Nothing

findInstance :: ClassEnv -> SLoc -> Pred -> (InstanceInfo, [(Str, Ty)])
findInstance (ClassEnv _ instances _) loc pred@(IsIn cls ty) =
  let search [] = dieLoc loc (strAppend "no instance for " (showPred pred))
      search (i@(InstanceInfo _ hd _ _) : rest) =
        case matchHead hd ty [] of
          Just sub -> (i, sub)
          Nothing  -> search rest
  in case smLookup cls instances of { Just is -> search is; Nothing -> search [] }

impliesPred :: ClassEnv -> Pred -> Pred -> Bool
impliesPred (ClassEnv classes _ _) (IsIn given a) (IsIn wanted b) =
  tyEq a b && (strEq given wanted ||
    (case getClass noLoc given classes of { ClassInfo _ supers _ _ -> elemStr wanted supers }))

-- Reduce structured predicates using instances and keep variable predicates
-- for generalization. Metas are checked before ordinary zonking defaults them.
reducePred :: ClassEnv -> SLoc -> [Pred] -> Pred -> [Pred]
reducePred env loc givens p@(IsIn _ ty) =
  if any (\g -> impliesPred env g p) givens then []
  else case ty of
         TVar _  -> [p]
         TMeta _ -> [p]
         _ -> let (InstanceInfo _ _ ctx _, sub) = findInstance env loc p
              in concatMap (\q -> reducePred env loc givens (substPred sub q)) ctx

defaultName :: Str -> Str
defaultName nm = strAppend nm "$default"

instanceName :: Str -> Ty -> Str
instanceName nm hd = strConcat [nm, "$inst$", showTy hd]

-- Instance variables and method-only variables have independent scopes.
instanceScheme :: Ty -> [Pred] -> Scheme -> Scheme
instanceScheme hd ctx (Scheme (v:vs) (_:ps) ty) =
  let extra = map (strAppend "$method$") vs
      sub = (v, hd) : zip vs (map TVar extra)
  in Scheme (freeTyVarsTy hd ++ extra) (ctx ++ map (substPred sub) ps) (substTy sub ty)
instanceScheme _ _ _ = die "internal error: invalid method scheme"

-- Public methods only contribute signatures. Implementations and defaults
-- enter ordinary SCC inference under private names and have no entry roots.
classBindings :: ClassEnv -> [(Str, Scheme, [Decl])]
classBindings (ClassEnv classes instances _) =
  let methods (ClassInfo _ _ sigs defaults) =
        let binding (nm, sig) = (nm, sig, []) :
              (case smLookup nm defaults of { Just ds -> [(defaultName nm, sig, ds)]; Nothing -> [] })
        in concatMap binding (smToList sigs)
      implementations (cls, is) =
        let ClassInfo _ _ sigs _ = getClass noLoc cls classes
            impl (InstanceInfo loc hd ctx defs) =
              let binding (nm, ds) =
                    case smLookup nm sigs of
                      Just sig -> (instanceName nm hd, instanceScheme hd ctx sig, ds)
                      Nothing  -> dieLoc loc (strAppend "unknown method: " nm)
              in map binding (smToList defs)
        in concatMap impl is
  in concatMap methods (smVals classes) ++ concatMap implementations (smToList instances)

resolveMethod :: ClassEnv -> SLoc -> Str -> [Ty] -> (Str, [Ty])
resolveMethod env@(ClassEnv _ _ owners) loc nm ts =
  case smLookup nm owners of
    Nothing -> (nm, ts)
    Just cls ->
      case ts of
        ty : rest ->
          let (InstanceInfo _ hd _ defs, sub) = findInstance env loc (IsIn cls ty)
          in if smMember nm defs
             then (instanceName nm hd, map (\v -> substTy sub (TVar v)) (freeTyVarsTy hd) ++ rest)
             else (defaultName nm, ts)
        [] -> dieLoc loc (strAppend "missing class type argument for " nm)
