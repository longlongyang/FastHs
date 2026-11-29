module Fhs.Derive where
import Fhs.Util
import Fhs.Syntax
import Fhs.Types
import Fhs.Dependencies

-- Generate renamed declarations so that local bindings and import aliases
-- cannot capture the methods, constructors, or private tag function.
data Stock = StockEq | StockOrd | StockShow | StockEnum | StockBounded

stockClass :: SLoc -> QName -> Stock
stockClass loc q =
  let cls = showQName q
  in if strEq cls "FastPrelude.Eq" then StockEq
     else if strEq cls "FastPrelude.Ord" then StockOrd
     else if strEq cls "FastPrelude.Show" then StockShow
     else if strEq cls "FastPrelude.Enum" then StockEnum
     else if strEq cls "FastPrelude.Bounded" then StockBounded
     else dieLoc loc (strAppend "cannot derive an instance for " cls)

preludeName :: Str -> QName
preludeName = QName (Just "FastPrelude")

stockMethod :: SLoc -> Str -> [Pat] -> Expr -> Decl
stockMethod loc nm ps body =
  DEqn loc (qualName "FastPrelude" nm) ps (Rhs loc [GuardedRhs loc [] body] [])

call :: SLoc -> Str -> [Expr] -> Expr
call loc nm = foldl (EApp loc) (EVar loc (preludeName nm))

local :: SLoc -> Str -> Expr
local loc nm = EVar loc (QName Nothing nm)

-- A single tag helper is shared by Eq on enumerations, Ord and Enum.
tagName :: Str -> QName
tagName ty = case splitCanonQName ty of
  QName Nothing nm -> preludeName (strAppend nm "$tag")
  QName owner nm -> QName owner (strAppend nm "$tag")

tagDecls :: SLoc -> Str -> PType -> [ConDecl] -> [Decl]
tagDecls loc ty hd cs =
  let nm = showQName (tagName ty)
      row (i, ConDecl l c fs) =
        DEqn l nm [PCon l (splitCanonQName c) (map (\_ -> PWild l) fs)]
          (Rhs l [GuardedRhs l [] (EInt l i)] [])
  in DSig loc [nm] [] (PTFun loc hd (PTCon loc (QName Nothing "Int"))) : map row (zipIdx cs)

nullary :: ConDecl -> Bool
nullary (ConDecl _ _ fs) = null fs

fieldNames :: Str -> [PType] -> [Str]
fieldNames prefix fs = map (\(i, _) -> strAppend prefix (showInt i)) (zipIdx fs)

stockMembers :: Stock -> SLoc -> Str -> [ConDecl] -> [Decl]
stockMembers stock loc ty cs =
  let method = stockMethod loc
      var = local loc
      app = call loc
      p = PVar loc
      con = ECon loc
      true = con (QName Nothing "True")
      false = con (QName Nothing "False")
      equal = con (preludeName "EQ")
      tagged x = EApp loc (EVar loc (tagName ty)) (var x)
      tags nm = app nm [tagged "$x", tagged "$y"]
      xs = [p "$x", p "$y"]
      same combine nm (ConDecl l c fs) =
        let names = fieldNames "$a" fs
            others = fieldNames "$b" fs
            pat ns = PCon l (splitCanonQName c) (map p ns)
        in method nm [pat names, pat others] (combine (zip (map var names) (map var others)))
      eqFields [] = true
      eqFields [(a,b)] = app "==" [a,b]
      eqFields ((a,b):rest) = EIf loc (app "==" [a,b]) (eqFields rest) false
      cmpFields [] = equal
      cmpFields [(a,b)] = app "compare" [a,b]
      cmpFields ((a,b):rest) =
        ECase loc (app "compare" [a,b])
          [ Alt loc (PCon loc (preludeName "EQ") []) [GuardedRhs loc [] (cmpFields rest)] []
          , Alt loc (p "$ord") [GuardedRhs loc [] (var "$ord")] [] ]
      showRow (ConDecl l c fs) =
        let nm = qnameBase (splitCanonQName c)
            ns = fieldNames "$a" fs
            rendered prec = map (\x -> app "showPrec" [EInt l prec, var x]) ns
            body = if null fs then EStr l nm
                   else case getTupleArity nm of
                     Just _ -> app "strConcat" [EList l ([EStr l "("] ++ separated (EStr l ",") (rendered 0) ++ [EStr l ")"])]
                     Nothing ->
                       let parts = EStr l nm : concatMap (\s -> [EStr l " ", s]) (rendered 11)
                       in app "showParen" [app ">" [var "$prec", EInt l 10], app "strConcat" [EList l parts]]
        in method "showPrec" [p "$prec", PCon l (splitCanonQName c) (map p ns)] body
      bound nm (ConDecl l c fs) =
        method nm [] (foldl (EApp l) (con (splitCanonQName c)) (map (\_ -> app nm []) fs))
      enumRow (i, ConDecl l c _) = method "toEnum" [PInt l i] (con (splitCanonQName c))
  in if null cs then dieLoc loc (strAppend "cannot derive an instance for empty data type " ty)
     else case stock of
       StockEq ->
         if length cs > 1 && all nullary cs then [method "==" xs (tags "==")]
         else map (same eqFields "==") cs ++ (if length cs > 1 then [method "==" [PWild loc, PWild loc] false] else [])
       StockOrd ->
         if length cs == 1 then map (same cmpFields "compare") cs
         else map (same cmpFields "compare") (filter (\c -> not (nullary c)) cs) ++ [method "compare" xs (tags "compare")]
       StockShow ->
         method "show" [p "$x"] (app "showPrec" [EInt loc 0, var "$x"]) : map showRow cs
       StockEnum ->
         if all nullary cs then
           method "fromEnum" [p "$x"] (tagged "$x") : map enumRow (zipIdx cs) ++
             [method "toEnum" [PWild loc] (app "panic" [EStr loc (strAppend "toEnum out of range for " ty)])]
         else dieLoc loc "deriving Enum requires constructors with no fields"
       StockBounded ->
         if length cs == 1 || all nullary cs then [bound "minBound" (head cs), bound "maxBound" (last cs)]
         else dieLoc loc "deriving Bounded requires an enumeration or a single constructor"

separated :: a -> [a] -> [a]
separated _ [] = []
separated sep (x:xs) = x : concatMap (\y -> [sep, y]) xs

-- Field obligations are reduced together after all instance heads are known.
type DerivedInstance = (Decl, [Ty])

deriveType :: TypeEnv -> SLoc -> Str -> [Str] -> [ConDecl] -> Deriving -> ([Decl], [DerivedInstance])
deriveType te loc ty vs cs ds =
  let hd = foldl (PTApp loc) (PTCon loc (splitCanonQName ty)) (map (PTVar loc) vs)
      fields = concatMap (\(ConDecl l _ fs) -> map (\f -> expandTy l te (ptypeToTy f)) fs) cs
      make (l, q) = (DInstance l [] q hd (stockMembers (stockClass l q) l ty cs), fields)
      needsTag (_, q) = case stockClass loc q of
        StockEnum -> True
        StockOrd -> length cs > 1
        StockEq -> length cs > 1 && all nullary cs
        _ -> False
  in (if any needsTag ds then tagDecls loc ty hd cs else [], map make ds)

deriveDecl :: TypeEnv -> Decl -> ([Decl], [DerivedInstance])
deriveDecl _ (DData _ _ _ _ []) = ([], [])
deriveDecl _ (DNewtype _ _ _ _ []) = ([], [])
deriveDecl te (DData loc ty vs cs ds) = deriveType te loc ty vs cs ds
deriveDecl te (DNewtype loc ty vs c ds) = deriveType te loc ty vs [c] ds
deriveDecl _ _ = ([], [])

-- Bool and tuples have wired-in constructors. Give them stock Prelude
-- instances through the same path. Tuple arities come from program syntax.
deriveBuiltins :: TypeEnv -> [Decl] -> [([Decl], [DerivedInstance])]
deriveBuiltins te ds =
  let classes = foldr (\d acc -> case d of { DClass _ _ nm _ _ -> nm : acc; _ -> acc }) [] ds
      requests names = map (\nm -> (noLoc, preludeName nm))
                         (filter (\nm -> elemStr (qualName "FastPrelude" nm) classes) names)
      stock = requests ["Eq", "Ord", "Show", "Bounded"]
      enumeration = stock ++ requests ["Enum"]
      boolean = deriveType te noLoc "Bool" [] [ConDecl noLoc "False" [], ConDecl noLoc "True" []] enumeration
      tuple n =
        let nm = tupleConName n
            vs = map (\i -> strAppend "$t" (showInt i)) [1..n]
        in deriveType te noLoc nm vs [ConDecl noLoc nm (map (PTVar noLoc) vs)] (if n == 0 then enumeration else stock)
      arities = foldr (\nm acc -> case getTupleArity nm of { Just n -> n : acc; Nothing -> acc }) [] (collectDeclsDeps ds)
  in if null enumeration then [] else boolean : map tuple arities
