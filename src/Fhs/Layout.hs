module Fhs.Layout where
import Fhs.Util
import Fhs.Lexer

-- Layout frame: (kind, col, parenDepth, ifDepth)
-- kind: 0 = Explicit '{', 1 = Module, 2 = Where, 3 = Let, 4 = Do, 5 = Of
data LFrame = LFrame Int Int Int Int

isImplicit :: LFrame -> Bool
isImplicit (LFrame k _ _ _) = k /= 0

frameKind :: LFrame -> Int
frameKind (LFrame k _ _ _) = k

frameCol :: LFrame -> Int
frameCol (LFrame _ c _ _) = c

framePDepth :: LFrame -> Int
framePDepth (LFrame _ _ p _) = p

frameIDepth :: LFrame -> Int
frameIDepth (LFrame _ _ _ i) = i

topImplCol :: Int -> [LFrame] -> Int
topImplCol _ [] = 0
topImplCol pd (f:fs) =
  if isImplicit f && framePDepth f == pd then frameCol f else 0

-- Close implicit blocks at current parenDepth with col < frameCol
popDedent :: SLoc -> Int -> Int -> [LFrame] -> [Token] -> ([LFrame], [Token])
popDedent loc c pd (f:fs) acc =
  if isImplicit f && framePDepth f == pd && c < frameCol f
  then popDedent loc c pd fs (Token loc TkRBrace : acc)
  else (f:fs, acc)
popDedent _ _ _ [] acc = ([], acc)

-- Close implicit Do/Of/Let blocks at current parenDepth with col <= frameCol (for 'where')
popForWhere :: SLoc -> Int -> Int -> [LFrame] -> [Token] -> ([LFrame], [Token])
popForWhere loc c pd (f:fs) acc =
  let k = frameKind f
  in if isImplicit f && framePDepth f == pd && (k == 3 || k == 4 || k == 5) && c <= frameCol f
     then popForWhere loc c pd fs (Token loc TkRBrace : acc)
     else (f:fs, acc)
popForWhere _ _ _ [] acc = ([], acc)

-- Check whether an implicit Let frame exists at current parenDepth above any explicit '{'
hasImplLet :: Int -> [LFrame] -> Bool
hasImplLet _ [] = False
hasImplLet pd (f:fs) =
  if not (isImplicit f) || framePDepth f /= pd then False
  else if frameKind f == 3 then True
  else hasImplLet pd fs

-- Close implicit blocks up to and including nearest Let (kind == 3) at current parenDepth
popUntilLet :: SLoc -> Int -> [LFrame] -> [Token] -> ([LFrame], [Token])
popUntilLet _ _ [] acc = ([], acc)
popUntilLet loc pd (f:fs) acc =
  if not (isImplicit f) || framePDepth f /= pd then (f:fs, acc)
  else if frameKind f == 3
       then (fs, Token loc TkRBrace : acc)
       else popUntilLet loc pd fs (Token loc TkRBrace : acc)

-- Close implicit blocks at current parenDepth (for ), ], ,)
popAtPDepth :: SLoc -> Int -> [LFrame] -> [Token] -> ([LFrame], [Token])
popAtPDepth _ _ [] acc = ([], acc)
popAtPDepth loc pd (f:fs) acc =
  if isImplicit f && frameKind f /= 1 && framePDepth f == pd
  then popAtPDepth loc pd fs (Token loc TkRBrace : acc)
  else (f:fs, acc)

-- Close implicit blocks at current (parenDepth, ifDepth) for then/else
popAtIfDepth :: SLoc -> Int -> Int -> [LFrame] -> [Token] -> ([LFrame], [Token])
popAtIfDepth _ _ _ [] acc = ([], acc)
popAtIfDepth loc pd idp (f:fs) acc =
  if isImplicit f && frameKind f /= 1 && framePDepth f == pd && frameIDepth f == idp
  then popAtIfDepth loc pd idp fs (Token loc TkRBrace : acc)
  else (f:fs, acc)

-- Close implicit blocks inside an explicit '}' until matching Explicit frame
popToExplicit :: SLoc -> [LFrame] -> [Token] -> ([LFrame], [Token])
popToExplicit _ [] acc = ([], acc)
popToExplicit loc (f:fs) acc =
  if isImplicit f
  then popToExplicit loc fs (Token loc TkRBrace : acc)
  else (fs, acc)

-- Close all remaining implicit blocks at EOF
popAllImplicit :: SLoc -> [LFrame] -> [Token] -> ([LFrame], [Token])
popAllImplicit _ [] acc = ([], acc)
popAllImplicit loc (f:fs) acc =
  if isImplicit f
  then popAllImplicit loc fs (Token loc TkRBrace : acc)
  else (f:fs, acc)

noSemiBefore :: TokKind -> Bool
noSemiBefore TkIn     = True
noSemiBefore TkThen   = True
noSemiBefore TkElse   = True
noSemiBefore TkWhere  = True
noSemiBefore TkRParen = True
noSemiBefore TkRBrack = True
noSemiBefore TkRBrace = True
noSemiBefore TkComma  = True
noSemiBefore _        = False

applyLayout :: [Token] -> [Token]
applyLayout [] = []
applyLayout toks@(Token loc0 k0 : _) =
  let initPending =
        case k0 of
          TkModule -> 0
          TkLBrace -> 0
          _        -> 1   -- implicit module body block
      -- State: (toks, prevLine, pendingKind, stack, pDepth, iDepth, outAcc)
      go [] _ _ stk _ _ acc =
        let (_, acc1) = popAllImplicit loc0 stk acc
        in reverse acc1

      go ts@(tok@(Token loc@(SLoc _ line col) kind) : rest) prevLine pend stk pd idp acc =
        if pend /= 0
        then
          case kind of
            TkLBrace ->
              go rest line 0 (LFrame 0 0 pd idp : stk) pd idp (tok : acc)
            TkEOF ->
              let acc1 = Token loc TkRBrace : Token loc TkLBrace : acc
              in go ts prevLine 0 stk pd idp acc1
            _ ->
              let encCol = topImplCol pd stk
              in if col <= encCol
                 then
                   -- Empty layout block; re-process tok with pend = 0
                   let acc1 = Token loc TkRBrace : Token loc TkLBrace : acc
                   in go ts prevLine 0 stk pd idp acc1
                 else
                   -- Open new implicit layout block at col and emit tok without dedent/semi
                   let stk1 = LFrame pend col pd idp : stk
                       acc1 = Token loc TkLBrace : acc
                   in emitTok tok rest line stk1 pd idp acc1
        else
          case kind of
            TkEOF ->
              let (_, acc1) = popAllImplicit loc stk acc
              in reverse (tok : acc1)
            TkIn ->
              let (stk1, acc1) =
                    if hasImplLet pd stk
                    then popUntilLet loc pd stk acc
                    else (stk, acc)
              in go rest line 0 stk1 pd idp (tok : acc1)
            _ ->
              let (stk1, acc1) =
                    if line > prevLine
                    then
                      let (sA, aA) = popDedent loc col pd stk acc
                          (sB, aB) =
                            case kind of
                              TkWhere -> popForWhere loc col pd sA aA
                              _       -> (sA, aA)
                      in case sB of
                           (topF : _) ->
                             if isImplicit topF && framePDepth topF == pd && col == frameCol topF && not (noSemiBefore kind)
                             then (sB, Token loc TkSemi : aB)
                             else (sB, aB)
                           [] -> (sB, aB)
                    else (stk, acc)
              in emitTok tok rest line stk1 pd idp acc1

      emitTok tok@(Token loc kind) rest line stk pd idp acc =
        case kind of
          TkIn ->
            let (stk1, acc1) =
                  if hasImplLet pd stk
                  then popUntilLet loc pd stk acc
                  else (stk, acc)
            in go rest line 0 stk1 pd idp (tok : acc1)
          TkRParen ->
            let (stk1, acc1) = popAtPDepth loc pd stk acc
                pd1 = if pd > 0 then pd - 1 else 0
            in go rest line 0 stk1 pd1 idp (tok : acc1)
          TkRBrack ->
            let (stk1, acc1) = popAtPDepth loc pd stk acc
                pd1 = if pd > 0 then pd - 1 else 0
            in go rest line 0 stk1 pd1 idp (tok : acc1)
          TkComma ->
            let (stk1, acc1) = if pd > 0 then popAtPDepth loc pd stk acc else (stk, acc)
            in go rest line 0 stk1 pd idp (tok : acc1)
          TkThen ->
            let (stk1, acc1) = popAtIfDepth loc pd idp stk acc
            in go rest line 0 stk1 pd idp (tok : acc1)
          TkElse ->
            let (stk1, acc1) = popAtIfDepth loc pd idp stk acc
                idp1 = if idp > 0 then idp - 1 else 0
            in go rest line 0 stk1 pd idp1 (tok : acc1)
          TkRBrace ->
            let (stk1, acc1) = popToExplicit loc stk acc
            in go rest line 0 stk1 pd idp (tok : acc1)
          TkLParen ->
            go rest line 0 stk (pd + 1) idp (tok : acc)
          TkLBrack ->
            go rest line 0 stk (pd + 1) idp (tok : acc)
          TkLBrace ->
            go rest line 0 (LFrame 0 0 pd idp : stk) pd idp (tok : acc)
          TkIf ->
            go rest line 0 stk pd (idp + 1) (tok : acc)
          TkWhere ->
            go rest line 2 stk pd idp (tok : acc)
          TkLet ->
            go rest line 3 stk pd idp (tok : acc)
          TkDo ->
            go rest line 4 stk pd idp (tok : acc)
          TkOf ->
            go rest line 5 stk pd idp (tok : acc)
          _ ->
            go rest line 0 stk pd idp (tok : acc)
  in go toks 0 initPending [] 0 0 []
