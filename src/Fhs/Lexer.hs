module Fhs.Lexer where
import Fhs.Util

data TokKind
  = TkVar Str
  | TkCon Str
  | TkSym Str
  | TkConSym Str
  | TkQVar Str Str
  | TkQCon Str Str
  | TkQSym Str Str
  | TkQConSym Str Str
  | TkInt Int
  | TkFloat Str
  | TkChar Int
  | TkStr Str
  | TkCase
  | TkClass
  | TkData
  | TkDefault
  | TkDeriving
  | TkDo
  | TkElse
  | TkForeign
  | TkIf
  | TkImport
  | TkIn
  | TkInfix
  | TkInfixl
  | TkInfixr
  | TkInstance
  | TkLet
  | TkModule
  | TkNewtype
  | TkOf
  | TkThen
  | TkType
  | TkWhere
  | TkPrimitive
  | TkUnderscore
  | TkDColon
  | TkEq
  | TkBackslash
  | TkPipe
  | TkLArrow
  | TkRArrow
  | TkDArrow
  | TkAt
  | TkTilde
  | TkDotDot
  | TkLParen
  | TkRParen
  | TkLBrack
  | TkRBrack
  | TkLBrace
  | TkRBrace
  | TkComma
  | TkSemi
  | TkBacktick
  | TkEOF

data Token = Token SLoc TokKind

tokLoc :: Token -> SLoc
tokLoc (Token l _) = l

tokKind :: Token -> TokKind
tokKind (Token _ k) = k

showTokKind :: TokKind -> Str
showTokKind (TkVar s)       = strConcat ["Var(", s, ")"]
showTokKind (TkCon s)       = strConcat ["Con(", s, ")"]
showTokKind (TkSym s)       = strConcat ["Sym(", s, ")"]
showTokKind (TkConSym s)    = strConcat ["ConSym(", s, ")"]
showTokKind (TkQVar m s)    = strConcat ["QVar(", m, ".", s, ")"]
showTokKind (TkQCon m s)    = strConcat ["QCon(", m, ".", s, ")"]
showTokKind (TkQSym m s)    = strConcat ["QSym(", m, ".", s, ")"]
showTokKind (TkQConSym m s) = strConcat ["QConSym(", m, ".", s, ")"]
showTokKind (TkInt n)       = strConcat ["Int(", showInt n, ")"]
showTokKind (TkFloat s)     = strConcat ["Float(", s, ")"]
showTokKind (TkChar n)      = strConcat ["Char(", showInt n, ")"]
showTokKind (TkStr s)       = strConcat ["Str(", showInt (strLen s), ":\"", s, "\")"]
showTokKind TkCase          = "Kw(case)"
showTokKind TkClass         = "Kw(class)"
showTokKind TkData          = "Kw(data)"
showTokKind TkDefault       = "Kw(default)"
showTokKind TkDeriving      = "Kw(deriving)"
showTokKind TkDo            = "Kw(do)"
showTokKind TkElse          = "Kw(else)"
showTokKind TkForeign       = "Kw(foreign)"
showTokKind TkIf            = "Kw(if)"
showTokKind TkImport        = "Kw(import)"
showTokKind TkIn            = "Kw(in)"
showTokKind TkInfix         = "Kw(infix)"
showTokKind TkInfixl        = "Kw(infixl)"
showTokKind TkInfixr        = "Kw(infixr)"
showTokKind TkInstance      = "Kw(instance)"
showTokKind TkLet           = "Kw(let)"
showTokKind TkModule        = "Kw(module)"
showTokKind TkNewtype       = "Kw(newtype)"
showTokKind TkOf            = "Kw(of)"
showTokKind TkThen          = "Kw(then)"
showTokKind TkType          = "Kw(type)"
showTokKind TkWhere         = "Kw(where)"
showTokKind TkPrimitive     = "Kw(_primitive)"
showTokKind TkUnderscore    = "Kw(_)"
showTokKind TkDColon        = "::"
showTokKind TkEq            = "="
showTokKind TkBackslash     = "\\"
showTokKind TkPipe          = "|"
showTokKind TkLArrow        = "<-"
showTokKind TkRArrow        = "->"
showTokKind TkDArrow        = "=>"
showTokKind TkAt            = "@"
showTokKind TkTilde         = "~"
showTokKind TkDotDot        = ".."
showTokKind TkLParen        = "("
showTokKind TkRParen        = ")"
showTokKind TkLBrack        = "["
showTokKind TkRBrack        = "]"
showTokKind TkLBrace        = "{"
showTokKind TkRBrace        = "}"
showTokKind TkComma         = ","
showTokKind TkSemi          = ";"
showTokKind TkBacktick      = "`"
showTokKind TkEOF           = "EOF"

showToken :: Token -> Str
showToken (Token (SLoc _ l c) k) =
  strConcat [showInt l, ":", showInt c, " ", showTokKind k]

isIdStart :: Char -> Bool
isIdStart c = isLower c || c == '_'

isIdCont :: Char -> Bool
isIdCont c = isAlphaNum c || c == '_' || c == '\''

isSymChar :: Char -> Bool
isSymChar c =
  c == '!' || c == '#' || c == '$' || c == '%' || c == '&' ||
  c == '*' || c == '+' || c == '.' || c == '/' || c == '<' ||
  c == '=' || c == '>' || c == '?' || c == '@' || c == '\\' ||
  c == '^' || c == '|' || c == '-' || c == '~' || c == ':'

isHexDigit :: Char -> Bool
isHexDigit c = isDigit c || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')

hexVal :: Char -> Int
hexVal c =
  if isDigit c then c - '0'
  else if c >= 'a' && c <= 'f' then 10 + (c - 'a')
  else 10 + (c - 'A')

classifyIdent :: Str -> TokKind
classifyIdent s =
  if strEq s "case"          then TkCase
  else if strEq s "class"    then TkClass
  else if strEq s "data"     then TkData
  else if strEq s "default"  then TkDefault
  else if strEq s "deriving" then TkDeriving
  else if strEq s "do"       then TkDo
  else if strEq s "else"     then TkElse
  else if strEq s "foreign"  then TkForeign
  else if strEq s "if"       then TkIf
  else if strEq s "import"   then TkImport
  else if strEq s "in"       then TkIn
  else if strEq s "infix"    then TkInfix
  else if strEq s "infixl"   then TkInfixl
  else if strEq s "infixr"   then TkInfixr
  else if strEq s "instance" then TkInstance
  else if strEq s "let"      then TkLet
  else if strEq s "module"   then TkModule
  else if strEq s "newtype"  then TkNewtype
  else if strEq s "of"       then TkOf
  else if strEq s "then"     then TkThen
  else if strEq s "type"     then TkType
  else if strEq s "where"    then TkWhere
  else if strEq s "_primitive" then TkPrimitive
  else if strEq s "_"        then TkUnderscore
  else TkVar s

isKeyword :: Str -> Bool
isKeyword s =
  case classifyIdent s of
    TkVar _ -> False
    _       -> True

classifySym :: Str -> TokKind
classifySym s =
  if strEq s "::" then TkDColon
  else if strEq s "="  then TkEq
  else if strEq s "\\" then TkBackslash
  else if strEq s "|"  then TkPipe
  else if strEq s "<-" then TkLArrow
  else if strEq s "->" then TkRArrow
  else if strEq s "=>" then TkDArrow
  else if strEq s "@"  then TkAt
  else if strEq s "~"  then TkTilde
  else if strEq s ".." then TkDotDot
  else if strAt s 0 == ':' then TkConSym s
  else TkSym s

scanIdentEnd :: Str -> Int -> Int -> Int
scanIdentEnd src n i =
  if i < n && isIdCont (strAt src i)
  then scanIdentEnd src n (i + 1)
  else i

scanSymEnd :: Str -> Int -> Int -> Int
scanSymEnd src n i =
  if i < n && isSymChar (strAt src i)
  then scanSymEnd src n (i + 1)
  else i

skipLineComment :: Str -> Int -> Int -> Int -> Int -> (Int, Int, Int)
skipLineComment src n i line col =
  if i >= n then (i, line, col)
  else if strAt src i == '\n' then (i + 1, line + 1, 1)
  else skipLineComment src n (i + 1) line (col + 1)

skipBlockComment :: Str -> Str -> Int -> Int -> Int -> Int -> Int -> SLoc -> (Int, Int, Int)
skipBlockComment file src n i line col depth startLoc =
  if i >= n then dieLoc startLoc "unterminated block comment"
  else
    let c = strAt src i
    in if c == '{' && i + 1 < n && strAt src (i + 1) == '-'
       then skipBlockComment file src n (i + 2) line (col + 2) (depth + 1) startLoc
       else if c == '-' && i + 1 < n && strAt src (i + 1) == '}'
            then if depth == 1
                 then (i + 2, line, col + 2)
                 else skipBlockComment file src n (i + 2) line (col + 2) (depth - 1) startLoc
            else if c == '\n'
                 then skipBlockComment file src n (i + 1) (line + 1) 1 depth startLoc
                 else skipBlockComment file src n (i + 1) line (col + 1) depth startLoc

scanEscape :: SLoc -> Str -> Int -> Int -> Int -> Int -> (Char, Int, Int, Int)
scanEscape loc src n i line col =
  if i >= n then dieLoc loc "unterminated escape sequence"
  else
    let c = strAt src i
    in if c == 'n'  then ('\n', i + 1, line, col + 1)
       else if c == 't'  then ('\t', i + 1, line, col + 1)
       else if c == 'r'  then ('\r', i + 1, line, col + 1)
       else if c == 'v'  then ('\v', i + 1, line, col + 1)
       else if c == 'f'  then ('\f', i + 1, line, col + 1)
       else if c == 'a'  then (7,    i + 1, line, col + 1)
       else if c == 'b'  then (8,    i + 1, line, col + 1)
       else if c == '\\' then ('\\', i + 1, line, col + 1)
       else if c == '"'  then ('"',  i + 1, line, col + 1)
       else if c == '\'' then ('\'', i + 1, line, col + 1)
       else if c == '0'  then (0,    i + 1, line, col + 1)
       else if c == 'x' then
         let goHex j acc cnt =
               if j < n && isHexDigit (strAt src j)
               then goHex (j + 1) (acc * 16 + hexVal (strAt src j)) (cnt + 1)
               else (acc, j, cnt)
         in case goHex (i + 1) 0 0 of
              (val, j, cnt) ->
                if cnt == 0 then dieLoc loc "invalid hex escape"
                else (val, j, line, col + (j - i))
       else if isDigit c then
         let goDec j acc =
               if j < n && isDigit (strAt src j)
               then goDec (j + 1) (acc * 10 + (strAt src j - '0'))
               else (acc, j)
         in case goDec i 0 of
              (val, j) -> (val, j, line, col + (j - i))
       else dieLoc loc (strConcat ["unsupported escape sequence: \\", strFromChars [c]])

scanString :: SLoc -> Str -> Int -> Int -> Int -> Int -> [Char] -> (Str, Int, Int, Int)
scanString loc src n i line col acc =
  if i >= n then dieLoc loc "unterminated string literal"
  else
    let c = strAt src i
    in if c == '"'
       then (strFromChars (reverse acc), i + 1, line, col + 1)
       else if c == '\n'
            then dieLoc loc "unterminated string literal at newline"
            else if c == '\\'
                 then
                   if i + 1 < n && isSpace (strAt src (i + 1))
                   then
                     -- String gap \ ... \
                     let skipGap j ln cl =
                           if j >= n then dieLoc loc "unterminated string gap"
                           else let g = strAt src j
                                in if g == '\\' then scanString loc src n (j + 1) ln (cl + 1) acc
                                   else if g == '\n' then skipGap (j + 1) (ln + 1) 1
                                   else if isSpace g then skipGap (j + 1) ln (cl + 1)
                                   else dieLoc loc "invalid character in string gap"
                     in skipGap (i + 1) line (col + 1)
                   else if i + 1 < n && strAt src (i + 1) == '&'
                        then scanString loc src n (i + 2) line (col + 2) acc
                        else case scanEscape loc src n (i + 1) line (col + 1) of
                               (ch, i1, ln1, cl1) -> scanString loc src n i1 ln1 cl1 (ch : acc)
                 else scanString loc src n (i + 1) line (col + 1) (c : acc)

scanChar :: SLoc -> Str -> Int -> Int -> Int -> Int -> (Int, Int, Int, Int)
scanChar loc src n i line col =
  if i >= n then dieLoc loc "unterminated char literal"
  else
    let c = strAt src i
        (ch, i1, ln1, cl1) =
          if c == '\\'
          then scanEscape loc src n (i + 1) line (col + 1)
          else (c, i + 1, line, col + 1)
    in if i1 < n && strAt src i1 == '\''
       then (ch, i1 + 1, ln1, cl1 + 1)
       else dieLoc loc "unterminated char literal"

scanNumber :: SLoc -> Str -> Int -> Int -> (TokKind, Int)
scanNumber loc src n i =
  if i + 1 < n && strAt src i == '0' && (strAt src (i + 1) == 'x' || strAt src (i + 1) == 'X')
  then
    let goHex j acc cnt =
          if j < n && isHexDigit (strAt src j)
          then goHex (j + 1) (acc * 16 + hexVal (strAt src j)) (cnt + 1)
          else (acc, j, cnt)
    in case goHex (i + 2) 0 0 of
         (val, j, cnt) ->
           if cnt == 0 then dieLoc loc "invalid hex integer literal"
           else (TkInt val, j)
  else
    let digits j = if j < n && isDigit (strAt src j) then digits (j + 1) else j
        whole = digits i
        frac = if whole + 1 < n && strAt src whole == '.' && isDigit (strAt src (whole + 1))
               then digits (whole + 1) else whole
        floating end = (TkFloat (strSlice src i (end - i)), end)
        integer j acc = if j == whole then acc else integer (j + 1) (acc * 10 + (strAt src j - '0'))
    in if frac < n && (strAt src frac == 'e' || strAt src frac == 'E') then
         let j = frac + 1
             start = if j < n && (strAt src j == '+' || strAt src j == '-') then j + 1 else j
             end = digits start
         in if start == end then dieLoc loc "expected digits in floating-point exponent" else floating end
       else if frac /= whole then floating frac
       else (TkInt (integer i 0), whole)

-- Scan possibly qualified ConId chain: A, A.B, A.B.x, A.B.Con, A.B.+
scanQualCon :: Str -> Int -> Int -> Int -> Str -> (TokKind, Int, Int)
scanQualCon src n i col modPrefix =
  let j = scanIdentEnd src n i
      seg = strSlice src i (j - i)
      col1 = col + (j - i)
      fullMod = if strNull modPrefix then seg else strConcat [modPrefix, ".", seg]
  in if j + 1 < n && strAt src j == '.'
     then
       let nxt = strAt src (j + 1)
       in if isUpper nxt
          then scanQualCon src n (j + 1) (col1 + 1) fullMod
          else if isIdStart nxt
               then
                 let k = scanIdentEnd src n (j + 1)
                     nm = strSlice src (j + 1) (k - (j + 1))
                 in if isKeyword nm
                    then (if strNull modPrefix then TkCon seg else TkQCon modPrefix seg, j, col1)
                    else (TkQVar fullMod nm, k, col1 + 1 + (k - (j + 1)))
               else if isSymChar nxt
                    then
                      let k = scanSymEnd src n (j + 1)
                          sym = strSlice src (j + 1) (k - (j + 1))
                      in if strAt sym 0 == ':'
                         then (TkQConSym fullMod sym, k, col1 + 1 + (k - (j + 1)))
                         else (TkQSym fullMod sym, k, col1 + 1 + (k - (j + 1)))
                    else
                      (if strNull modPrefix then TkCon seg else TkQCon modPrefix seg, j, col1)
     else
       (if strNull modPrefix then TkCon seg else TkQCon modPrefix seg, j, col1)

lexSource :: Str -> Str -> [Token]
lexSource file src =
  let n = strLen src
      go i line col acc =
        if i >= n
        then reverse (Token (SLoc file line col) TkEOF : acc)
        else
          let c = strAt src i
              loc = SLoc file line col
          in if c == ' ' || c == '\r' || c == '\v' || c == '\f'
             then go (i + 1) line (col + 1) acc
             else if c == '\t'
                  then let nextCol = (((col - 1) `quot` 8) + 1) * 8 + 1
                       in go (i + 1) line nextCol acc
                  else if c == '\n'
                       then go (i + 1) (line + 1) 1 acc
                       else if c == '{' && i + 1 < n && strAt src (i + 1) == '-'
                            then case skipBlockComment file src n (i + 2) line (col + 2) 1 loc of
                                   (i1, ln1, cl1) -> go i1 ln1 cl1 acc
                            else if c == '-' && i + 1 < n && strAt src (i + 1) == '-'
                                 then
                                   let j = scanSymEnd src n i
                                       sym = strSlice src i (j - i)
                                       allDash k = if k >= strLen sym then True
                                                   else if strAt sym k == '-' then allDash (k + 1)
                                                   else False
                                   in if allDash 0
                                      then case skipLineComment src n j line (col + (j - i)) of
                                             (i1, ln1, cl1) -> go i1 ln1 cl1 acc
                                      else go j line (col + (j - i)) (Token loc (classifySym sym) : acc)
                                 else if c == '(' then go (i + 1) line (col + 1) (Token loc TkLParen : acc)
                                 else if c == ')' then go (i + 1) line (col + 1) (Token loc TkRParen : acc)
                                 else if c == '[' then go (i + 1) line (col + 1) (Token loc TkLBrack : acc)
                                 else if c == ']' then go (i + 1) line (col + 1) (Token loc TkRBrack : acc)
                                 else if c == '{' then go (i + 1) line (col + 1) (Token loc TkLBrace : acc)
                                 else if c == '}' then go (i + 1) line (col + 1) (Token loc TkRBrace : acc)
                                 else if c == ',' then go (i + 1) line (col + 1) (Token loc TkComma : acc)
                                 else if c == ';' then go (i + 1) line (col + 1) (Token loc TkSemi : acc)
                                 else if c == '`' then go (i + 1) line (col + 1) (Token loc TkBacktick : acc)
                                 else if c == '"'
                                      then case scanString loc src n (i + 1) line (col + 1) [] of
                                             (s, i1, ln1, cl1) -> go i1 ln1 cl1 (Token loc (TkStr s) : acc)
                                 else if c == '\''
                                      then case scanChar loc src n (i + 1) line (col + 1) of
                                             (ch, i1, ln1, cl1) -> go i1 ln1 cl1 (Token loc (TkChar ch) : acc)
                                 else if isDigit c
                                      then case scanNumber loc src n i of
                                             (tk, j) -> go j line (col + (j - i)) (Token loc tk : acc)
                                 else if isUpper c
                                      then case scanQualCon src n i col "" of
                                             (tk, j, cl1) -> go j line cl1 (Token loc tk : acc)
                                 else if isIdStart c
                                      then
                                        let j = scanIdentEnd src n (i + 1)
                                            nm = strSlice src i (j - i)
                                        in go j line (col + (j - i)) (Token loc (classifyIdent nm) : acc)
                                 else if isSymChar c
                                      then
                                        let j = scanSymEnd src n (i + 1)
                                            sym = strSlice src i (j - i)
                                        in go j line (col + (j - i)) (Token loc (classifySym sym) : acc)
                                 else dieLoc loc (strConcat ["unexpected character: ", showInt c])
  in go 0 1 1 []
