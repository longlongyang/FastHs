module Fhs.Syntax where
import Fhs.Util

data QName = QName (Maybe Str) Str

qnameMod :: QName -> Maybe Str
qnameMod (QName m _) = m

qnameBase :: QName -> Str
qnameBase (QName _ s) = s

showQName :: QName -> Str
showQName (QName Nothing  s) = s
showQName (QName (Just m) s) = strConcat [m, ".", s]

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

qnameEq :: QName -> QName -> Bool
qnameEq (QName m1 s1) (QName m2 s2) =
  strEq s1 s2 &&
  case (m1, m2) of
    (Nothing, Nothing) -> True
    (Just a,  Just b)  -> strEq a b
    _                  -> False

data Assoc = AssocLeft | AssocRight | AssocNone

showAssoc :: Assoc -> Str
showAssoc AssocLeft  = "infixl"
showAssoc AssocRight = "infixr"
showAssoc AssocNone  = "infix"

data Module = Module SLoc Str [ImportDecl] [Decl]

-- ImportDecl loc isQualified modName alias isHiding isEmptyList
-- (emptyList == True specifically marks `import M ()` such as `import qualified Prelude()`)
data ImportDecl = ImportDecl SLoc Bool Str (Maybe Str) Bool Bool

data ConDecl = ConDecl SLoc Str [PType]

data PConstraint = PConstraint SLoc QName Str

type Deriving = [(SLoc, QName)]

data Decl
  = DFixity SLoc Assoc Int [Str]
  | DType SLoc Str [Str] PType
  | DData SLoc Str [Str] [ConDecl] Deriving
  | DNewtype SLoc Str [Str] ConDecl Deriving
  | DClass SLoc [PConstraint] Str Str [Decl]
  | DInstance SLoc [PConstraint] QName PType [Decl]
  | DSig SLoc [Str] [PConstraint] PType
  | DEqn SLoc Str [Pat] Rhs
  | DPatBind SLoc Pat Rhs

data Rhs = Rhs SLoc [GuardedRhs] [Decl]

data GuardedRhs = GuardedRhs SLoc [Expr] Expr

data PType
  = PTVar SLoc Str
  | PTCon SLoc QName
  | PTApp SLoc PType PType
  | PTFun SLoc PType PType
  | PTList SLoc PType
  | PTTuple SLoc [PType]

data Pat
  = PWild SLoc
  | PVar SLoc Str
  | PInt SLoc Int
  | PFloat SLoc Str
  | PChar SLoc Int
  | PStr SLoc Str
  | PCon SLoc QName [Pat]
  | PInfixChain SLoc Pat [(SLoc, QName, Pat)]
  | PInfix SLoc Pat QName Pat
  | PAs SLoc Str Pat
  | PTuple SLoc [Pat]
  | PList SLoc [Pat]
  | PParen SLoc Pat
  | PSig SLoc Pat PType

data Expr
  = EVar SLoc QName
  | ECon SLoc QName
  | EInt SLoc Int
  | EFloat SLoc Str
  | EChar SLoc Int
  | EStr SLoc Str
  | EPrim SLoc Str
  | EApp SLoc Expr Expr
  | ELam SLoc [Pat] Expr
  | ELet SLoc [Decl] Expr
  | EIf SLoc Expr Expr Expr
  | ECase SLoc Expr [Alt]
  | EDo SLoc [Stmt]
  | ETuple SLoc [Expr]
  | EList SLoc [Expr]
  | EEnumFromTo SLoc Expr Expr
  | EEnumFromThenTo SLoc Expr Expr Expr
  | EInfixChain SLoc Bool Expr [(SLoc, QName, Expr)]
  | ENeg SLoc Expr
  | ESectL SLoc Expr QName
  | ESectR SLoc QName Expr
  | ESig SLoc Expr PType
  | EParen SLoc Expr

data Alt = Alt SLoc Pat [GuardedRhs] [Decl]

data Stmt
  = SBind SLoc Pat Expr
  | SLet SLoc [Decl]
  | SExpr SLoc Expr

patLoc :: Pat -> SLoc
patLoc (PWild l)            = l
patLoc (PVar l _)           = l
patLoc (PInt l _)           = l
patLoc (PFloat l _)         = l
patLoc (PChar l _)          = l
patLoc (PStr l _)           = l
patLoc (PCon l _ _)         = l
patLoc (PInfixChain l _ _)  = l
patLoc (PInfix l _ _ _)     = l
patLoc (PAs l _ _)          = l
patLoc (PTuple l _)         = l
patLoc (PList l _)          = l
patLoc (PParen l _)         = l
patLoc (PSig l _ _)         = l

exprLoc :: Expr -> SLoc
exprLoc (EVar l _)              = l
exprLoc (ECon l _)              = l
exprLoc (EInt l _)              = l
exprLoc (EFloat l _)            = l
exprLoc (EChar l _)             = l
exprLoc (EStr l _)              = l
exprLoc (EPrim l _)             = l
exprLoc (EApp l _ _)            = l
exprLoc (ELam l _ _)            = l
exprLoc (ELet l _ _)            = l
exprLoc (EIf l _ _ _)           = l
exprLoc (ECase l _ _)           = l
exprLoc (EDo l _)               = l
exprLoc (ETuple l _)            = l
exprLoc (EList l _)             = l
exprLoc (EEnumFromTo l _ _)     = l
exprLoc (EEnumFromThenTo l _ _ _) = l
exprLoc (EInfixChain l _ _ _)   = l
exprLoc (ENeg l _)              = l
exprLoc (ESectL l _ _)          = l
exprLoc (ESectR l _ _)          = l
exprLoc (ESig l _ _)            = l
exprLoc (EParen l _)            = l

ptypeLoc :: PType -> SLoc
ptypeLoc (PTVar l _)   = l
ptypeLoc (PTCon l _)   = l
ptypeLoc (PTApp l _ _) = l
ptypeLoc (PTFun l _ _) = l
ptypeLoc (PTList l _)  = l
ptypeLoc (PTTuple l _) = l

-- Compact AST dumper for --dump-ast
showPType :: PType -> Str
showPType (PTVar _ v)    = v
showPType (PTCon _ q)    = showQName q
showPType (PTApp _ a b)  = strConcat ["(", showPType a, " ", showPType b, ")"]
showPType (PTFun _ a b)  = strConcat ["(", showPType a, " -> ", showPType b, ")"]
showPType (PTList _ a)   = strConcat ["[", showPType a, "]"]
showPType (PTTuple _ ts) = strConcat ["(", strJoin ", " (map showPType ts), ")"]

showPat :: Pat -> Str
showPat (PWild _)            = "_"
showPat (PVar _ v)           = v
showPat (PInt _ n)           = showInt n
showPat (PFloat _ s)         = s
showPat (PChar _ n)          = showInt n
showPat (PStr _ s)           = strConcat ["\"", s, "\""]
showPat (PCon _ q ps)        = if null ps then showQName q else strConcat ["(", showQName q, " ", strJoin " " (map showPat ps), ")"]
showPat (PInfixChain _ p ops) =
  strConcat ["(", showPat p, strConcat (map (\(_, q, r) -> strConcat [" ", showQName q, " ", showPat r]) ops), ")"]
showPat (PInfix _ l q r)     = strConcat ["(", showPat l, " ", showQName q, " ", showPat r, ")"]
showPat (PAs _ v p)          = strConcat [v, "@", showPat p]
showPat (PTuple _ ps)        = strConcat ["(", strJoin ", " (map showPat ps), ")"]
showPat (PList _ ps)         = strConcat ["[", strJoin ", " (map showPat ps), "]"]
showPat (PParen _ p)         = strConcat ["(", showPat p, ")"]
showPat (PSig _ p t)         = strConcat ["(", showPat p, " :: ", showPType t, ")"]

showDeclSummary :: Decl -> Str
showDeclSummary (DFixity _ a p ops) =
  strConcat [showAssoc a, " ", showInt p, " ", strJoin ", " ops]
showDeclSummary (DType _ nm vs ty) =
  strConcat ["type ", nm, if null vs then "" else strAppend " " (strJoin " " vs), " = ", showPType ty]
showDeclSummary (DData _ nm vs cs ds) =
  strConcat ["data ", nm, if null vs then "" else strAppend " " (strJoin " " vs),
             " = ", strJoin " | " (map (\(ConDecl _ c ts) -> strConcat [c, if null ts then "" else strAppend " " (strJoin " " (map showPType ts))]) cs), showDeriving ds]
showDeclSummary (DNewtype _ nm vs (ConDecl _ c ts) ds) =
  strConcat ["newtype ", nm, if null vs then "" else strAppend " " (strJoin " " vs),
             " = ", c, if null ts then "" else strAppend " " (strJoin " " (map showPType ts)), showDeriving ds]
showDeclSummary (DClass _ ctx nm v ds) =
  strConcat ["class ", showContext ctx, nm, " ", v, showMembers ds]
showDeclSummary (DInstance _ ctx cls ty ds) =
  strConcat ["instance ", showContext ctx, showQName cls, " ", showPType ty, showMembers ds]
showDeclSummary (DSig _ nms ctx ty) =
  strConcat [strJoin ", " nms, " :: ", showContext ctx, showPType ty]
showDeclSummary (DEqn _ nm ps _) =
  strConcat ["eqn ", nm, if null ps then "" else strAppend " " (strJoin " " (map showPat ps)), " = ..."]
showDeclSummary (DPatBind _ p _) =
  strConcat ["patbind ", showPat p, " = ..."]

showDeriving :: Deriving -> Str
showDeriving [] = ""
showDeriving ds = strConcat [" deriving (", strJoin ", " (map (\(_, q) -> showQName q) ds), ")"]

showContext :: [PConstraint] -> Str
showContext [] = ""
showContext cs = strConcat ["(", strJoin ", " (map (\(PConstraint _ q v) -> strConcat [showQName q, " ", v]) cs), ") => "]

showMembers :: [Decl] -> Str
showMembers ds = strConcat [" where { ", strJoin "; " (map showDeclSummary ds), " }"]

showImport :: ImportDecl -> Str
showImport (ImportDecl _ q m a h e) =
  strConcat [ "import "
            , if q then "qualified " else ""
            , m
            , case a of { Nothing -> ""; Just al -> strAppend " as " al }
            , if h then " hiding" else ""
            , if e then " ()" else ""
            ]

showModuleSummary :: Module -> Str
showModuleSummary (Module _ m imps decls) =
  strConcat [ "module ", m, " (", showInt (length imps), " imports, ", showInt (length decls), " decls)\n"
            , strJoin "\n" (map (\i -> strAppend "  " (showImport i)) imps)
            , if null imps then "" else "\n"
            , strJoin "\n" (map (\d -> strAppend "  " (showDeclSummary d)) decls)
            ]
