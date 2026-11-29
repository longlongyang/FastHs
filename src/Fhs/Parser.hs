module Fhs.Parser where
import Fhs.Util
import Fhs.Lexer
import Fhs.Syntax

peekLoc :: [Token] -> SLoc
peekLoc (Token l _ : _) = l
peekLoc []              = noLoc

tokDesc :: [Token] -> Str
tokDesc []             = "end of input"
tokDesc (Token _ k : _) = showTokKind k

parseErr :: [Token] -> Str -> a
parseErr ts msg = dieLoc (peekLoc ts) (strConcat [msg, " (got ", tokDesc ts, ")"])

skipSemis :: [Token] -> [Token]
skipSemis (Token _ TkSemi : ts) = skipSemis ts
skipSemis ts                    = ts

expectSemiOrEnd :: [Token] -> [Token]
expectSemiOrEnd (Token _ TkSemi : ts)      = skipSemis ts
expectSemiOrEnd ts@(Token _ TkRBrace : _)  = ts
expectSemiOrEnd ts                         = parseErr ts "expected ';' or '}'"

expectLBrace :: [Token] -> [Token]
expectLBrace (Token _ TkLBrace : ts) = ts
expectLBrace ts                      = parseErr ts "expected '{'"

expectRBrace :: [Token] -> [Token]
expectRBrace (Token _ TkRBrace : ts) = ts
expectRBrace ts                      = parseErr ts "expected '}'"

expectRParen :: [Token] -> [Token]
expectRParen (Token _ TkRParen : ts) = ts
expectRParen ts                      = parseErr ts "expected ')'"

expectRBrack :: [Token] -> [Token]
expectRBrack (Token _ TkRBrack : ts) = ts
expectRBrack ts                      = parseErr ts "expected ']'"

skipBalancedParens :: [Token] -> [Token]
skipBalancedParens (Token _ TkLParen : ts) =
  let go _ [] = die "unterminated '('"
      go d (Token _ TkLParen : rest) = go (d + 1) rest
      go d (Token _ TkRParen : rest) = if d == 1 then rest else go (d - 1) rest
      go d (_ : rest)                = go d rest
  in go 1 ts
skipBalancedParens ts = ts

parseModName :: [Token] -> (Str, [Token])
parseModName (Token _ (TkCon c) : ts)    = (c, ts)
parseModName (Token _ (TkQCon m c) : ts) = (qualName m c, ts)
parseModName ts                          = parseErr ts "expected module name"

-- =========================================================================
-- Module and Imports
-- =========================================================================

parseModule :: [Token] -> Module
parseModule ts =
  let loc0 = peekLoc ts
  in case ts of
       (Token l TkModule : rest) ->
         let (mname, rest1) = parseModName rest
             rest2 = case rest1 of
                       (Token _ TkLParen : _) -> skipBalancedParens rest1
                       _                      -> rest1
             rest3 = case rest2 of
                       (Token _ TkWhere : r) -> r
                       _                     -> parseErr rest2 "expected 'where' in module header"
             (imps, decls, rest4) = parseModuleBody rest3
         in checkEOF rest4 (Module l mname imps decls)
       _ ->
         let (imps, decls, rest1) = parseModuleBody ts
         in checkEOF rest1 (Module loc0 "Main" imps decls)

checkEOF :: [Token] -> Module -> Module
checkEOF (Token _ TkEOF : _) m = m
checkEOF []                  m = m
checkEOF ts                  _ = parseErr ts "unexpected token after module body"

parseModuleBody :: [Token] -> ([ImportDecl], [Decl], [Token])
parseModuleBody ts =
  let ts1 = skipSemis (expectLBrace ts)
      (imps, ts2) = parseImports ts1 []
      (decls, ts3) = parseDecls ts2 []
      ts4 = expectRBrace ts3
  in (imps, decls, ts4)

parseImports :: [Token] -> [ImportDecl] -> ([ImportDecl], [Token])
parseImports ts acc =
  let ts1 = skipSemis ts
  in case ts1 of
       (Token loc TkImport : rest) ->
         let (imp, rest1) = parseImport loc rest
         in parseImports (expectSemiOrEnd rest1) (imp : acc)
       _ -> (reverse acc, ts1)

parseImport :: SLoc -> [Token] -> (ImportDecl, [Token])
parseImport loc ts =
  let (isQual, ts1) =
        case ts of
          (Token _ (TkVar s) : r) -> if strEq s "qualified" then (True, r) else (False, ts)
          _                       -> (False, ts)
      (mname, ts2) = parseModName ts1
      (alias, ts3) =
        case ts2 of
          (Token _ (TkVar s) : r) ->
            if strEq s "as"
            then let (al, r1) = parseModName r in (Just al, r1)
            else (Nothing, ts2)
          _ -> (Nothing, ts2)
      (isHiding, ts4) =
        case ts3 of
          (Token _ (TkVar s) : r) -> if strEq s "hiding" then (True, r) else (False, ts3)
          _                       -> (False, ts3)
      (isEmptyList, ts5) =
        case ts4 of
          (Token _ TkLParen : Token _ TkRParen : r) -> (True, r)
          (Token _ TkLParen : _)                    -> (False, skipBalancedParens ts4)
          _                                         -> (False, ts4)
  in (ImportDecl loc isQual mname alias isHiding isEmptyList, ts5)

-- =========================================================================
-- Declarations
-- =========================================================================

parseDeclBlock :: [Token] -> ([Decl], [Token])
parseDeclBlock ts =
  let ts1 = skipSemis (expectLBrace ts)
      (ds, ts2) = parseDecls ts1 []
  in (ds, expectRBrace ts2)

parseDecls :: [Token] -> [Decl] -> ([Decl], [Token])
parseDecls ts acc =
  let ts1 = skipSemis ts
  in case ts1 of
       (Token _ TkRBrace : _) -> (reverse acc, ts1)
       (Token _ TkEOF : _)    -> (reverse acc, ts1)
       []                     -> (reverse acc, ts1)
       _ ->
         let (d, ts2) = parseDecl ts1
         in parseDecls (expectSemiOrEnd ts2) (d : acc)

parseDecl :: [Token] -> (Decl, [Token])
parseDecl ts =
  case ts of
    (Token loc TkClass    : r) -> parseClassOrInstance True loc r
    (Token loc TkInstance : r) -> parseClassOrInstance False loc r
    (Token loc TkForeign  : _) -> dieLoc loc "foreign declarations are not supported"
    (Token loc TkDefault  : _) -> dieLoc loc "default declarations are not supported"
    (Token loc TkInfix    : r) -> parseFixityDecl loc AssocNone r
    (Token loc TkInfixl   : r) -> parseFixityDecl loc AssocLeft r
    (Token loc TkInfixr   : r) -> parseFixityDecl loc AssocRight r
    (Token loc TkType     : r) -> parseTypeDecl loc r
    (Token loc TkData     : r) -> parseDataDecl loc r
    (Token loc TkNewtype  : r) -> parseNewtypeDecl loc r
    _                          -> parseValOrSigDecl ts

parseClassOrInstance :: Bool -> SLoc -> [Token] -> (Decl, [Token])
parseClassOrInstance isClass loc ts =
  let (ctx, hd, rest) = parseQualifiedType ts
      (members, end) = case rest of
                         (Token _ TkWhere : r) -> parseDeclBlock r
                         _                     -> ([], rest)
  in case hd of
       PTApp _ (PTCon _ cls) arg ->
         if isClass then
           case (cls, arg) of
             (QName Nothing nm, PTVar _ v) -> (DClass loc ctx nm v members, end)
             _ -> dieLoc loc "expected class C a with a single type parameter"
         else (DInstance loc ctx cls arg members, end)
       _ -> dieLoc loc "expected a single-parameter class or instance head"

parseFixityDecl :: SLoc -> Assoc -> [Token] -> (Decl, [Token])
parseFixityDecl loc assoc ts =
  let (prec, ts1) =
        case ts of
          (Token _ (TkInt p) : r) ->
            if p < 0 || p > 9 then dieLoc loc "fixity precedence must be between 0 and 9"
            else (p, r)
          _ -> (9, ts)
      (ops, ts2) = parseFixityOps ts1 []
  in (DFixity loc assoc prec ops, ts2)

parseFixityOps :: [Token] -> [Str] -> ([Str], [Token])
parseFixityOps ts acc =
  let (op, ts1) = parseFixityOp ts
      acc1 = op : acc
  in case ts1 of
       (Token _ TkComma : r) -> parseFixityOps r acc1
       _                     -> (reverse acc1, ts1)

parseFixityOp :: [Token] -> (Str, [Token])
parseFixityOp (Token _ (TkSym s) : r)    = (s, r)
parseFixityOp (Token _ (TkConSym s) : r) = (s, r)
parseFixityOp (Token _ TkBacktick : Token _ (TkVar s) : Token _ TkBacktick : r) = (s, r)
parseFixityOp (Token _ TkBacktick : Token _ (TkCon s) : Token _ TkBacktick : r) = (s, r)
parseFixityOp ts = parseErr ts "expected operator in fixity declaration"

parseTyVars :: [Token] -> [Str] -> ([Str], [Token])
parseTyVars (Token _ (TkVar v) : r) acc = parseTyVars r (v : acc)
parseTyVars ts                      acc = (reverse acc, ts)

parseTypeDecl :: SLoc -> [Token] -> (Decl, [Token])
parseTypeDecl loc (Token _ (TkCon nm) : r) =
  let (vs, r1) = parseTyVars r []
  in case r1 of
       (Token _ TkEq : r2) ->
         let (ty, r3) = parseType r2
         in (DType loc nm vs ty, r3)
       _ -> parseErr r1 "expected '=' in type synonym declaration"
parseTypeDecl _ ts = parseErr ts "expected type constructor name after 'type'"

parseDataDecl :: SLoc -> [Token] -> (Decl, [Token])
parseDataDecl loc (Token _ (TkCon nm) : r) =
  let (vs, r1) = parseTyVars r []
      (cons, r2) =
        case r1 of
          (Token _ TkEq : rEq) -> parseConDecls rEq []
          _                    -> ([], r1)
      (ds, r3) = parseOptDeriving r2
  in (DData loc nm vs cons ds, r3)
parseDataDecl _ ts = parseErr ts "expected type constructor name after 'data'"

parseConDecls :: [Token] -> [ConDecl] -> ([ConDecl], [Token])
parseConDecls ts acc =
  let (c, ts1) = parseConDecl ts
      acc1 = c : acc
  in case ts1 of
       (Token _ TkPipe : r) -> parseConDecls r acc1
       _                    -> (reverse acc1, ts1)

parseConDecl :: [Token] -> (ConDecl, [Token])
parseConDecl (Token loc (TkCon nm) : r) =
  case r of
    (Token l TkLBrace : _) -> dieLoc l "record syntax is not supported"
    _ ->
      let (fields, r1) = parseConFields r []
      in (ConDecl loc nm fields, r1)
parseConDecl ts = parseErr ts "expected data constructor name"

parseConFields :: [Token] -> [PType] -> ([PType], [Token])
parseConFields ts acc =
  let ts1 = case ts of
              (Token _ (TkSym s) : r) -> if strEq s "!" then r else ts
              _                       -> ts
  in if canStartTypeAtom ts1
     then let (t, ts2) = parseTypeAtom ts1
          in parseConFields ts2 (t : acc)
     else (reverse acc, ts)

parseNewtypeDecl :: SLoc -> [Token] -> (Decl, [Token])
parseNewtypeDecl loc (Token _ (TkCon nm) : r) =
  let (vs, r1) = parseTyVars r []
  in case r1 of
       (Token _ TkEq : Token cloc (TkCon cnm) : r2) ->
         case r2 of
           (Token l TkLBrace : _) -> dieLoc l "record syntax is not supported"
           _ ->
             let r2' = case r2 of
                         (Token _ (TkSym s) : rr) -> if strEq s "!" then rr else r2
                         _                        -> r2
                 (fty, r3) = parseTypeAtom r2'
                 (ds, r4) = parseOptDeriving r3
             in (DNewtype loc nm vs (ConDecl cloc cnm [fty]) ds, r4)
       _ -> parseErr r1 "expected '= Con Type' in newtype declaration"
parseNewtypeDecl _ ts = parseErr ts "expected type constructor name after 'newtype'"

parseOptDeriving :: [Token] -> (Deriving, [Token])
parseOptDeriving (Token _ TkDeriving : ts) =
  let name (Token l (TkCon c) : r) = ((l, QName Nothing c), r)
      name (Token l (TkQCon m c) : r) = ((l, QName (Just m) c), r)
      name r = parseErr r "expected class name in deriving clause"
      names r acc =
        case name r of
          (entry, Token _ TkComma : more) -> names more (entry : acc)
          (entry, end) -> (reverse (entry : acc), expectRParen end)
  in case ts of
       Token _ TkLParen : Token _ TkRParen : r -> ([], r)
       Token _ TkLParen : r -> names r []
       _ -> case name ts of { (entry, r) -> ([entry], r) }
parseOptDeriving ts = ([], ts)

-- Try to parse a var name (x or (op))
tryParseVarName :: [Token] -> Maybe (SLoc, Str, [Token])
tryParseVarName (Token loc (TkVar v) : r) = Just (loc, v, r)
tryParseVarName (Token loc TkLParen : Token _ (TkSym s) : Token _ TkRParen : r) = Just (loc, s, r)
tryParseVarName _ = Nothing

-- Try to parse an unqualified varop (sym or `var`)
tryParseVarOp :: [Token] -> Maybe (SLoc, Str, [Token])
tryParseVarOp (Token loc (TkSym s) : r) = Just (loc, s, r)
tryParseVarOp (Token loc TkBacktick : Token _ (TkVar s) : Token _ TkBacktick : r) = Just (loc, s, r)
tryParseVarOp _ = Nothing

-- Check whether next token is a conop (: or `Con`)
isConOpNext :: [Token] -> Bool
isConOpNext (Token _ (TkConSym _) : _)                                = True
isConOpNext (Token _ (TkQConSym _ _) : _)                             = True
isConOpNext (Token _ TkBacktick : Token _ (TkCon _) : _)              = True
isConOpNext (Token _ TkBacktick : Token _ (TkQCon _ _) : _)           = True
isConOpNext _                                                         = False

parseSigNames :: [Str] -> [Token] -> ([Str], [Token])
parseSigNames acc (Token _ TkComma : r) =
  case tryParseVarName r of
    Just (_, v, r1) -> parseSigNames (v : acc) r1
    Nothing         -> parseErr r "expected variable name in type signature"
parseSigNames acc (Token _ TkDColon : r) = (reverse acc, r)
parseSigNames _ ts = parseErr ts "expected '::' or ',' in type signature"

parseValOrSigDecl :: [Token] -> (Decl, [Token])
parseValOrSigDecl ts =
  let loc0 = peekLoc ts
  in case tryParseVarName ts of
       Just (vloc, v, r1) ->
         case r1 of
           (Token _ TkDColon : rTy) ->
             let (ctx, ty, rEnd) = parseQualifiedType rTy
             in (DSig vloc [v] ctx ty, rEnd)
           (Token _ TkComma : _) ->
             let (nms, rTy) = parseSigNames [v] r1
                 (ctx, ty, rEnd) = parseQualifiedType rTy
             in (DSig vloc nms ctx ty, rEnd)
           (Token _ TkEq : _) ->
             let (rhs, rEnd) = parseRhs True r1
             in (DEqn vloc v [] rhs, rEnd)
           (Token _ TkPipe : _) ->
             let (rhs, rEnd) = parseRhs True r1
             in (DEqn vloc v [] rhs, rEnd)
           (Token _ TkAt : _) ->
             parsePatOrInfixEqn ts
           _ ->
             if isConOpNext r1
             then parsePatOrInfixEqn ts
             else case tryParseVarOp r1 of
                    Just (oloc, op, r2) ->
                      let (p2, r3) = parsePat r2
                          (rhs, r4) = parseRhs True r3
                      in (DEqn oloc op [PVar vloc v, p2] rhs, r4)
                    Nothing ->
                      let (pats, r2) = parseArgPats r1 []
                          (rhs, r3)  = parseRhs True r2
                      in (DEqn vloc v pats rhs, r3)
       Nothing ->
         parsePatOrInfixEqn ts

parsePatOrInfixEqn :: [Token] -> (Decl, [Token])
parsePatOrInfixEqn ts =
  case ts of
    (Token loc TkLParen : r) ->
      case r of
        (Token _ TkRParen : _) -> parsePatOrInfixEqnStd ts
        _ ->
          let (p1, r1) = parsePat r
          in case tryParseVarOp r1 of
               Just (oloc, op, r2) ->
                 -- Parenthesized infix function LHS: (f . g) x = ...
                 let (p2, r3) = parsePat r2
                     r4 = expectRParen r3
                     (extraPats, r5) = parseArgPats r4 []
                     (rhs, r6) = parseRhs True r5
                 in (DEqn oloc op (p1 : p2 : extraPats) rhs, r6)
               Nothing ->
                 -- Finish parenthesized pattern and check for outer infix varop or '='
                 let (lhs0, r2) =
                       case r1 of
                         (Token _ TkRParen : rr) -> (PParen loc p1, rr)
                         (Token _ TkDColon : rr) ->
                           let (ty, rr1) = parseType rr
                           in (PSig loc p1 ty, expectRParen rr1)
                         (Token _ TkComma : rr) ->
                           let (ps, rr1) = parsePatList rr [p1]
                           in (PTuple loc ps, expectRParen rr1)
                         _ -> parseErr r1 "expected ')' or ',' in pattern"
                     (cops, r3) = parsePatOps r2 []
                     lhs = if null cops then lhs0 else PInfixChain loc lhs0 cops
                 in finishPatOrInfixEqn loc lhs r3
    _ -> parsePatOrInfixEqnStd ts

parsePatOrInfixEqnStd :: [Token] -> (Decl, [Token])
parsePatOrInfixEqnStd ts =
  let loc0 = peekLoc ts
      (p1, r1) = parsePat ts
  in finishPatOrInfixEqn loc0 p1 r1

finishPatOrInfixEqn :: SLoc -> Pat -> [Token] -> (Decl, [Token])
finishPatOrInfixEqn loc0 p1 r1 =
  case tryParseVarOp r1 of
    Just (oloc, op, r2) ->
      let (p2, r3) = parsePat r2
          (rhs, r4) = parseRhs True r3
      in (DEqn oloc op [p1, p2] rhs, r4)
    Nothing ->
      let (rhs, r2) = parseRhs True r1
      in (DPatBind loc0 p1 rhs, r2)

parseArgPats :: [Token] -> [Pat] -> ([Pat], [Token])
parseArgPats ts acc =
  case ts of
    (Token _ TkEq   : _) -> (reverse acc, ts)
    (Token _ TkPipe : _) -> (reverse acc, ts)
    _ ->
      if canStartAPat ts
      then let (p, ts1) = parseAPat ts
           in parseArgPats ts1 (p : acc)
      else (reverse acc, ts)

-- parseRhs isEq: True for '=' (Decl), False for '->' (Case Alt)
parseRhs :: Bool -> [Token] -> (Rhs, [Token])
parseRhs isEq ts =
  let loc = peekLoc ts
      (grhss, ts1) =
        case ts of
          (Token _ TkPipe : _) -> parseGuardedRhss isEq ts []
          _ ->
            let tsSep = expectRhsSep isEq ts
                (e, ts2) = parseExpr tsSep
            in ([GuardedRhs loc [] e], ts2)
      (wheres, ts2) =
        case ts1 of
          (Token _ TkWhere : r) -> parseDeclBlock r
          _                     -> ([], ts1)
  in (Rhs loc grhss wheres, ts2)

expectRhsSep :: Bool -> [Token] -> [Token]
expectRhsSep True  (Token _ TkEq     : r) = r
expectRhsSep False (Token _ TkRArrow : r) = r
expectRhsSep True  ts                     = parseErr ts "expected '='"
expectRhsSep False ts                     = parseErr ts "expected '->'"

parseGuardedRhss :: Bool -> [Token] -> [GuardedRhs] -> ([GuardedRhs], [Token])
parseGuardedRhss isEq (Token loc TkPipe : r) acc =
  let (gs, r1) = parseGuardConds r []
      r2 = expectRhsSep isEq r1
      (body, r3) = parseExpr r2
  in parseGuardedRhss isEq r3 (GuardedRhs loc gs body : acc)
parseGuardedRhss _ ts acc = (reverse acc, ts)

parseGuardConds :: [Token] -> [Expr] -> ([Expr], [Token])
parseGuardConds ts acc =
  let (e, ts1) = parseExpr ts
      acc1 = e : acc
  in case ts1 of
       (Token _ TkComma : r) -> parseGuardConds r acc1
       _                     -> (reverse acc1, ts1)

-- =========================================================================
-- Types
-- =========================================================================

canStartTypeAtom :: [Token] -> Bool
canStartTypeAtom (Token _ (TkVar _)    : _) = True
canStartTypeAtom (Token _ (TkCon _)    : _) = True
canStartTypeAtom (Token _ (TkQCon _ _) : _) = True
canStartTypeAtom (Token _ TkLParen     : _) = True
canStartTypeAtom (Token _ TkLBrack     : _) = True
canStartTypeAtom _                          = False

parseQualifiedType :: [Token] -> ([PConstraint], PType, [Token])
parseQualifiedType ts =
  let (ty, rest) = parseType ts
      constraint (PTApp l (PTCon _ cls) (PTVar _ v)) = PConstraint l cls v
      constraint t = dieLoc (ptypeLoc t) "expected a constraint of the form C a"
  in case rest of
       (Token _ TkDArrow : r) ->
         let ctx = case ty of
                     PTTuple _ items -> map constraint items
                     _               -> [constraint ty]
             (body, end) = parseType r
         in (ctx, body, end)
       _ -> ([], ty, rest)

parseType :: [Token] -> (PType, [Token])
parseType ts =
  let (t1, ts1) = parseTypeApp ts
  in case ts1 of
       (Token loc TkRArrow : r) ->
         let (t2, ts2) = parseType r
         in (PTFun loc t1 t2, ts2)
       _ -> (t1, ts1)

parseTypeApp :: [Token] -> (PType, [Token])
parseTypeApp ts =
  let (t0, ts1) = parseTypeAtom ts
  in parseTypeAppRest t0 ts1

parseTypeAppRest :: PType -> [Token] -> (PType, [Token])
parseTypeAppRest acc ts =
  if canStartTypeAtom ts
  then let loc = peekLoc ts
           (arg, ts1) = parseTypeAtom ts
       in parseTypeAppRest (PTApp loc acc arg) ts1
  else (acc, ts)

parseTypeAtom :: [Token] -> (PType, [Token])
parseTypeAtom (Token loc (TkVar v) : r)    = (PTVar loc v, r)
parseTypeAtom (Token loc (TkCon c) : r)    = (PTCon loc (QName Nothing c), r)
parseTypeAtom (Token loc (TkQCon m c) : r) = (PTCon loc (QName (Just m) c), r)
parseTypeAtom (Token loc TkLBrack : Token _ TkRBrack : r) =
  (PTCon loc (QName Nothing "[]"), r)
parseTypeAtom (Token loc TkLBrack : r) =
  let (t, r1) = parseType r
  in (PTList loc t, expectRBrack r1)
parseTypeAtom (Token loc TkLParen : r) =
  case r of
    (Token _ TkRParen : r1) -> (PTTuple loc [], r1)
    (Token _ TkRArrow : Token _ TkRParen : r1) -> (PTCon loc (QName Nothing "->"), r1)
    (Token _ TkComma : _) ->
      let (k, r1) = countCommas r 0
      in (PTCon loc (QName Nothing (tupleConName (k + 1))), expectRParen r1)
    _ ->
      let (t1, r1) = parseType r
      in case r1 of
           (Token _ TkRParen : r2) -> (t1, r2)
           (Token _ TkComma : r2) ->
             let (tsRest, r3) = parseTypeTupleRest r2 [t1]
             in (PTTuple loc tsRest, expectRParen r3)
           _ -> parseErr r1 "expected ')' or ',' in type"
parseTypeAtom ts = parseErr ts "expected type"

countCommas :: [Token] -> Int -> (Int, [Token])
countCommas (Token _ TkComma : r) k = countCommas r (k + 1)
countCommas ts                    k = (k, ts)

parseTypeTupleRest :: [Token] -> [PType] -> ([PType], [Token])
parseTypeTupleRest ts acc =
  let (t, ts1) = parseType ts
      acc1 = t : acc
  in case ts1 of
       (Token _ TkComma : r) -> parseTypeTupleRest r acc1
       _                     -> (reverse acc1, ts1)

-- =========================================================================
-- Patterns
-- =========================================================================

canStartAPat :: [Token] -> Bool
canStartAPat (Token _ TkUnderscore : _) = True
canStartAPat (Token _ (TkVar _)    : _) = True
canStartAPat (Token _ (TkInt _)    : _) = True
canStartAPat (Token _ (TkFloat _)  : _) = True
canStartAPat (Token _ (TkChar _)   : _) = True
canStartAPat (Token _ (TkStr _)    : _) = True
canStartAPat (Token _ (TkCon _)    : _) = True
canStartAPat (Token _ (TkQCon _ _) : _) = True
canStartAPat (Token _ TkLParen     : _) = True
canStartAPat (Token _ TkLBrack     : _) = True
canStartAPat (Token _ TkTilde      : _) = True
canStartAPat _                          = False

tryParseConOp :: [Token] -> Maybe (SLoc, QName, [Token])
tryParseConOp (Token loc (TkConSym s) : r)    = Just (loc, QName Nothing s, r)
tryParseConOp (Token loc (TkQConSym m s) : r) = Just (loc, QName (Just m) s, r)
tryParseConOp (Token loc TkBacktick : Token _ (TkCon c) : Token _ TkBacktick : r) =
  Just (loc, QName Nothing c, r)
tryParseConOp (Token loc TkBacktick : Token _ (TkQCon m c) : Token _ TkBacktick : r) =
  Just (loc, QName (Just m) c, r)
tryParseConOp _ = Nothing

parsePat :: [Token] -> (Pat, [Token])
parsePat ts =
  let loc = peekLoc ts
      (p0, ts1) = parseConPat ts
      (ops, ts2) = parsePatOps ts1 []
  in if null ops then (p0, ts2)
     else (PInfixChain loc p0 ops, ts2)

parsePatOps :: [Token] -> [(SLoc, QName, Pat)] -> ([(SLoc, QName, Pat)], [Token])
parsePatOps ts acc =
  case tryParseConOp ts of
    Just (oloc, qop, r) ->
      let (p, r1) = parseConPat r
      in parsePatOps r1 ((oloc, qop, p) : acc)
    Nothing -> (reverse acc, ts)

parseConPat :: [Token] -> (Pat, [Token])
parseConPat (Token loc (TkCon c) : r) =
  case r of
    (Token l TkLBrace : _) -> dieLoc l "record syntax is not supported"
    _ ->
      let (args, r1) = parseConPatArgs r []
      in (PCon loc (QName Nothing c) args, r1)
parseConPat (Token loc (TkQCon m c) : r) =
  case r of
    (Token l TkLBrace : _) -> dieLoc l "record syntax is not supported"
    _ ->
      let (args, r1) = parseConPatArgs r []
      in (PCon loc (QName (Just m) c) args, r1)
parseConPat (Token loc (TkSym s) : Token _ (TkInt n) : r) =
  if strEq s "-" then (PInt loc (negate n), r)
  else parseErr (Token loc (TkSym s) : r) "unexpected symbol in pattern"
parseConPat (Token loc (TkSym s) : Token _ (TkFloat num) : r) =
  if strEq s "-" then (PFloat loc (strAppend "-" num), r) else dieLoc loc "expected '-' in numeric pattern"
parseConPat ts = parseAPat ts

parseConPatArgs :: [Token] -> [Pat] -> ([Pat], [Token])
parseConPatArgs ts acc =
  if canStartAPat ts
  then let (p, ts1) = parseAPat ts
       in parseConPatArgs ts1 (p : acc)
  else (reverse acc, ts)

parseAPat :: [Token] -> (Pat, [Token])
parseAPat (Token loc TkUnderscore : r) = (PWild loc, r)
parseAPat (Token loc (TkVar v) : Token _ TkAt : r) =
  let (p, r1) = parseAPat r
  in (PAs loc v p, r1)
parseAPat (Token loc (TkVar v) : r) = (PVar loc v, r)
parseAPat (Token loc (TkInt n) : r) = (PInt loc n, r)
parseAPat (Token loc (TkFloat s) : r) = (PFloat loc s, r)
parseAPat (Token loc (TkChar n) : r) = (PChar loc n, r)
parseAPat (Token loc (TkStr _) : _) = dieLoc loc "string literal patterns are not supported"
parseAPat (Token loc (TkCon c) : r) =
  case r of
    (Token l TkLBrace : _) -> dieLoc l "record syntax is not supported"
    _                      -> (PCon loc (QName Nothing c) [], r)
parseAPat (Token loc (TkQCon m c) : r) =
  case r of
    (Token l TkLBrace : _) -> dieLoc l "record syntax is not supported"
    _                      -> (PCon loc (QName (Just m) c) [], r)
parseAPat (Token loc TkTilde : _) = dieLoc loc "irrefutable patterns (~) are not supported"
parseAPat (Token loc TkLBrack : Token _ TkRBrack : r) = (PList loc [], r)
parseAPat (Token loc TkLBrack : r) =
  let (ps, r1) = parsePatList r []
  in (PList loc ps, expectRBrack r1)
parseAPat (Token loc TkLParen : Token _ TkRParen : r) = (PTuple loc [], r)
parseAPat (Token loc TkLParen : r) =
  let (p1, r1) = parsePat r
  in case r1 of
       (Token _ TkRParen : r2) -> (PParen loc p1, r2)
       (Token _ TkDColon : r2) ->
         let (ty, r3) = parseType r2
         in (PSig loc p1 ty, expectRParen r3)
       (Token _ TkComma : r2) ->
         let (ps, r3) = parsePatList r2 [p1]
         in (PTuple loc ps, expectRParen r3)
       _ -> parseErr r1 "expected ')' or ',' in pattern"
parseAPat ts = parseErr ts "expected pattern"

parsePatList :: [Token] -> [Pat] -> ([Pat], [Token])
parsePatList ts acc =
  let (p, ts1) = parsePat ts
      acc1 = p : acc
  in case ts1 of
       (Token _ TkComma : r) -> parsePatList r acc1
       _                     -> (reverse acc1, ts1)

-- =========================================================================
-- Expressions
-- =========================================================================

canStartAExpr :: [Token] -> Bool
canStartAExpr (Token _ (TkVar _)    : _) = True
canStartAExpr (Token _ (TkQVar _ _) : _) = True
canStartAExpr (Token _ (TkCon _)    : _) = True
canStartAExpr (Token _ (TkQCon _ _) : _) = True
canStartAExpr (Token _ (TkInt _)    : _) = True
canStartAExpr (Token _ (TkFloat _)  : _) = True
canStartAExpr (Token _ (TkChar _)   : _) = True
canStartAExpr (Token _ (TkStr _)    : _) = True
canStartAExpr (Token _ TkPrimitive  : _) = True
canStartAExpr (Token _ TkLParen     : _) = True
canStartAExpr (Token _ TkLBrack     : _) = True
canStartAExpr _                          = False

tryParseInfixOp :: [Token] -> Maybe (SLoc, QName, [Token])
tryParseInfixOp (Token loc (TkSym s) : r)       = Just (loc, QName Nothing s, r)
tryParseInfixOp (Token loc (TkConSym s) : r)    = Just (loc, QName Nothing s, r)
tryParseInfixOp (Token loc (TkQSym m s) : r)    = Just (loc, QName (Just m) s, r)
tryParseInfixOp (Token loc (TkQConSym m s) : r) = Just (loc, QName (Just m) s, r)
tryParseInfixOp (Token loc TkBacktick : Token _ (TkVar v) : Token _ TkBacktick : r) =
  Just (loc, QName Nothing v, r)
tryParseInfixOp (Token loc TkBacktick : Token _ (TkQVar m v) : Token _ TkBacktick : r) =
  Just (loc, QName (Just m) v, r)
tryParseInfixOp (Token loc TkBacktick : Token _ (TkCon c) : Token _ TkBacktick : r) =
  Just (loc, QName Nothing c, r)
tryParseInfixOp (Token loc TkBacktick : Token _ (TkQCon m c) : Token _ TkBacktick : r) =
  Just (loc, QName (Just m) c, r)
tryParseInfixOp _ = Nothing

isRParenNext :: [Token] -> Bool
isRParenNext (Token _ TkRParen : _) = True
isRParenNext _                      = False

parseExpr :: [Token] -> (Expr, [Token])
parseExpr ts =
  let (e, ts1) = parseInfixExpr ts
  in case ts1 of
       (Token loc TkDColon : r) ->
         let (ty, ts2) = parseType r
         in (ESig loc e ty, ts2)
       _ -> (e, ts1)

parseInfixExpr :: [Token] -> (Expr, [Token])
parseInfixExpr ts =
  let loc = peekLoc ts
      (hasNeg, ts0) =
        case ts of
          (Token _ (TkSym s) : r) -> if strEq s "-" then (True, r) else (False, ts)
          _                       -> (False, ts)
      (e0, ts1) = parsePrefixExpr ts0
      (ops, ts2) = parseInfixOps ts1 []
  in if null ops
     then if hasNeg then (ENeg loc e0, ts2) else (e0, ts2)
     else (EInfixChain loc hasNeg e0 ops, ts2)

parseInfixOps :: [Token] -> [(SLoc, QName, Expr)] -> ([(SLoc, QName, Expr)], [Token])
parseInfixOps ts acc =
  case tryParseInfixOp ts of
    Just (oloc, qop, r) ->
      if isRParenNext r
      then (reverse acc, ts)   -- leave trailing op for left section (e op)
      else let (rhs, r1) = parsePrefixExpr r
           in parseInfixOps r1 ((oloc, qop, rhs) : acc)
    Nothing -> (reverse acc, ts)

parsePrefixExpr :: [Token] -> (Expr, [Token])
parsePrefixExpr (Token loc TkBackslash : r) =
  let (ps, r1) = parseLamPats r []
      r2 = case r1 of
             (Token _ TkRArrow : rr) -> rr
             _                       -> parseErr r1 "expected '->' in lambda"
      (body, r3) = parseExpr r2
  in (ELam loc ps body, r3)
parsePrefixExpr (Token loc TkLet : r) =
  let (ds, r1) = parseDeclBlock r
      r2 = case r1 of
             (Token _ TkIn : rr) -> rr
             _                   -> parseErr r1 "expected 'in' after let block"
      (body, r3) = parseExpr r2
  in (ELet loc ds body, r3)
parsePrefixExpr (Token loc TkIf : r) =
  let (c, r1) = parseExpr r
      r2 = case r1 of
             (Token _ TkThen : rr) -> rr
             _                     -> parseErr r1 "expected 'then' in if expression"
      (t, r3) = parseExpr r2
      r4 = case r3 of
             (Token _ TkElse : rr) -> rr
             _                     -> parseErr r3 "expected 'else' in if expression"
      (f, r5) = parseExpr r4
  in (EIf loc c t f, r5)
parsePrefixExpr (Token loc TkCase : r) =
  let (scrut, r1) = parseExpr r
      r2 = case r1 of
             (Token _ TkOf : rr) -> rr
             _                   -> parseErr r1 "expected 'of' in case expression"
      r3 = skipSemis (expectLBrace r2)
      (alts, r4) = parseAlts r3 []
      r5 = expectRBrace r4
  in (ECase loc scrut alts, r5)
parsePrefixExpr (Token loc TkDo : r) =
  let r1 = skipSemis (expectLBrace r)
      (stmts, r2) = parseStmts r1 []
      r3 = expectRBrace r2
  in (EDo loc stmts, r3)
parsePrefixExpr ts@(Token loc (TkSym s) : r) =
  if strEq s "-"
  then let (e, r1) = parsePrefixExpr r
       in (ENeg loc e, r1)
  else parseAppExpr ts
parsePrefixExpr ts = parseAppExpr ts

parseLamPats :: [Token] -> [Pat] -> ([Pat], [Token])
parseLamPats ts acc =
  case ts of
    (Token _ TkRArrow : _) ->
      if null acc then parseErr ts "expected at least one pattern in lambda"
      else (reverse acc, ts)
    _ ->
      let (p, ts1) = parseAPat ts
      in parseLamPats ts1 (p : acc)

parseAlts :: [Token] -> [Alt] -> ([Alt], [Token])
parseAlts ts acc =
  let ts1 = skipSemis ts
  in case ts1 of
       (Token _ TkRBrace : _) -> (reverse acc, ts1)
       (Token _ TkEOF : _)    -> (reverse acc, ts1)
       []                     -> (reverse acc, ts1)
       _ ->
         let loc = peekLoc ts1
             (p, ts2) = parsePat ts1
             (Rhs _ grhss wheres, ts3) = parseRhs False ts2
             alt = Alt loc p grhss wheres
         in parseAlts (expectSemiOrEnd ts3) (alt : acc)

-- Lookahead inside a do statement: is there a '<-' at bracket depth 0 before statement end or block keyword?
isBindStmt :: [Token] -> Bool
isBindStmt ts =
  let go _ [] = False
      go d (Token _ k : r) =
        if d == 0 then
          case k of
            TkLArrow    -> True
            TkSemi      -> False
            TkRBrace    -> False
            TkEOF       -> False
            TkDo        -> False
            TkCase      -> False
            TkIf        -> False
            TkLet       -> False
            TkBackslash -> False
            TkOf        -> False
            TkLParen    -> go 1 r
            TkLBrack    -> go 1 r
            TkLBrace    -> go 1 r
            _           -> go 0 r
        else
          case k of
            TkLParen -> go (d + 1) r
            TkLBrack -> go (d + 1) r
            TkLBrace -> go (d + 1) r
            TkRParen -> go (d - 1) r
            TkRBrack -> go (d - 1) r
            TkRBrace -> go (d - 1) r
            TkEOF    -> False
            _        -> go d r
  in go 0 ts

parseStmts :: [Token] -> [Stmt] -> ([Stmt], [Token])
parseStmts ts acc =
  let ts1 = skipSemis ts
  in case ts1 of
       (Token _ TkRBrace : _) -> (reverse acc, ts1)
       (Token _ TkEOF : _)    -> (reverse acc, ts1)
       []                     -> (reverse acc, ts1)
       (Token loc TkLet : r) ->
         let (ds, r1) = parseDeclBlock r
         in case r1 of
              (Token _ TkIn : r2) ->
                let (body, r3) = parseExpr r2
                in parseStmts (expectSemiOrEnd r3) (SExpr loc (ELet loc ds body) : acc)
              _ ->
                parseStmts (expectSemiOrEnd r1) (SLet loc ds : acc)
       _ ->
         let loc = peekLoc ts1
         in if isBindStmt ts1
            then let (p, ts2) = parsePat ts1
                     ts3 = case ts2 of
                             (Token _ TkLArrow : r) -> r
                             _                      -> parseErr ts2 "expected '<-' in do binding"
                     (e, ts4) = parseExpr ts3
                 in parseStmts (expectSemiOrEnd ts4) (SBind loc p e : acc)
            else let (e, ts2) = parseExpr ts1
                 in parseStmts (expectSemiOrEnd ts2) (SExpr loc e : acc)

parseAppExpr :: [Token] -> (Expr, [Token])
parseAppExpr ts =
  let (e0, ts1) = parseAExpr ts
  in parseAppRest e0 ts1

parseAppRest :: Expr -> [Token] -> (Expr, [Token])
parseAppRest acc ts =
  case ts of
    (Token l TkLBrace : _) -> dieLoc l "record syntax is not supported"
    _ ->
      if canStartAExpr ts
      then let loc = peekLoc ts
               (arg, ts1) = parseAExpr ts
           in parseAppRest (EApp loc acc arg) ts1
      else (acc, ts)

parseAExpr :: [Token] -> (Expr, [Token])
parseAExpr (Token loc (TkVar v) : r)       = checkNoRec (EVar loc (QName Nothing v)) r
parseAExpr (Token loc (TkQVar m v) : r)    = checkNoRec (EVar loc (QName (Just m) v)) r
parseAExpr (Token loc (TkCon c) : r)       = checkNoRec (ECon loc (QName Nothing c)) r
parseAExpr (Token loc (TkQCon m c) : r)    = checkNoRec (ECon loc (QName (Just m) c)) r
parseAExpr (Token loc (TkInt n) : r)       = (EInt loc n, r)
parseAExpr (Token loc (TkFloat s) : r)     = (EFloat loc s, r)
parseAExpr (Token loc (TkChar n) : r)      = (EChar loc n, r)
parseAExpr (Token loc (TkStr s) : r)       = (EStr loc s, r)
parseAExpr (Token loc TkPrimitive : Token _ (TkStr p) : r) = (EPrim loc p, r)
parseAExpr (Token loc TkPrimitive : ts)    = parseErr ts "expected string literal after '_primitive'"
parseAExpr (Token loc TkLParen : r)        = parseParenExpr loc r
parseAExpr (Token loc TkLBrack : r)        = parseBracketExpr loc r
parseAExpr ts                              = parseErr ts "expected expression"

checkNoRec :: Expr -> [Token] -> (Expr, [Token])
checkNoRec _ (Token l TkLBrace : _) = dieLoc l "record syntax is not supported"
checkNoRec e ts                     = (e, ts)

isOpSymName :: QName -> Bool
isOpSymName (QName _ s) = not (isConName s)

isMinusTok :: [Token] -> Bool
isMinusTok (Token _ (TkSym s) : _) = strEq s "-"
isMinusTok _                       = False

parseParenExpr :: SLoc -> [Token] -> (Expr, [Token])
parseParenExpr loc (Token _ TkRParen : r) = (ETuple loc [], r)
parseParenExpr loc r@(Token _ TkComma : _) =
  let (k, r1) = countCommas r 0
  in (ECon loc (QName Nothing (tupleConName (k + 1))), expectRParen r1)
parseParenExpr loc r =
  case tryParseInfixOp r of
    Just (oloc, qop, Token _ TkRParen : rEnd) ->
      -- Parenthesized operator: (+), (:), (`f`)
      if isOpSymName qop then (EVar oloc qop, rEnd) else (ECon oloc qop, rEnd)
    Just (_, qop, rArg) ->
      if isMinusTok r
      then
        -- (- e) is unary negation, NOT a right section!
        parseParenInner loc r
      else
        -- Right section (+ e), (: xs), (`quot` 2)
        let (e, r1) = parseInfixExpr rArg
        in (ESectR loc qop e, expectRParen r1)
    Nothing ->
      parseParenInner loc r

parseParenInner :: SLoc -> [Token] -> (Expr, [Token])
parseParenInner loc r =
  let (e1, r1) = parseExpr r
  in case r1 of
       (Token _ TkRParen : r2) -> (EParen loc e1, r2)
       (Token _ TkComma : r2) ->
         let (es, r3) = parseExprList r2 [e1]
         in (ETuple loc es, expectRParen r3)
       _ ->
         case tryParseInfixOp r1 of
           Just (_, qop, Token _ TkRParen : r2) -> (ESectL loc e1 qop, r2)
           _ -> parseErr r1 "expected ')', ',', or operator in parenthesized expression"

parseExprList :: [Token] -> [Expr] -> ([Expr], [Token])
parseExprList ts acc =
  let (e, ts1) = parseExpr ts
      acc1 = e : acc
  in case ts1 of
       (Token _ TkComma : r) -> parseExprList r acc1
       _                     -> (reverse acc1, ts1)

-- At the start of a list item, Red.. is a constructor and range delimiter.
-- In operator position the same spelling can be a qualified (.) operator.
parseRangeStart :: [Token] -> (Expr, [Token])
parseRangeStart ts@(Token loc (TkQSym name op) : r) =
  if strEq op "." then (ECon loc (splitCanonQName name), Token loc TkDotDot : r)
  else parseExpr ts
parseRangeStart ts = parseExpr ts

parseBracketExpr :: SLoc -> [Token] -> (Expr, [Token])
parseBracketExpr loc (Token _ TkRBrack : r) = (EList loc [], r)
parseBracketExpr loc r =
  let (e1, r1) = parseRangeStart r
  in case r1 of
       (Token _ TkRBrack : r2) -> (EList loc [e1], r2)
       (Token l TkPipe : _)    -> dieLoc l "list comprehensions are not supported"
       (Token _ TkDotDot : Token l TkRBrack : _) ->
         dieLoc l "infinite list ranges are not supported"
       (Token _ TkDotDot : r2) ->
         let (e2, r3) = parseExpr r2
         in (EEnumFromTo loc e1 e2, expectRBrack r3)
       (Token _ TkComma : r2) ->
         let (e2, r3) = parseRangeStart r2
         in case r3 of
              (Token _ TkDotDot : Token l TkRBrack : _) ->
                dieLoc l "infinite list ranges are not supported"
              (Token _ TkDotDot : r4) ->
                let (e3, r5) = parseExpr r4
                in (EEnumFromThenTo loc e1 e2 e3, expectRBrack r5)
              (Token _ TkRBrack : r4) -> (EList loc [e1, e2], r4)
              (Token _ TkComma : r4) ->
                let (es, r5) = parseExprList r4 [e2, e1]
                in (EList loc es, expectRBrack r5)
              _ -> parseErr r3 "expected ',', '..', or ']' in list literal"
       _ -> parseErr r1 "expected ',', '..', or ']' in list literal"
