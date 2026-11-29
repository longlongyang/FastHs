module FastHs.MirCheck(
  checkMirProgram,
  selfTestMirCheck,
  ) where
import Data.List(isInfixOf, nub)
import MicroHs.Error(mhsError)
import FastHs.Ty
import FastHs.Mir

data InitState
  = Top
  | Def [(String, MVar)]

checkMirProgram :: Int -> MProg -> Either String ()
checkMirProgram maxFrame prog = do
  let layouts = mpLayouts prog
      funs    = mpFuns prog
      funMap  = [ (mfName f, f) | f <- funs ]
  -- R7: validate layouts contain only valid first-order MTys (no pointers)
  mapM_ (checkLayout (length layouts)) (zip [0..] layouts)
  case lookup (mpMain prog) funMap of
    Nothing -> Left ("internal error: MIR verification failed: entry function '" ++ mpMain prog ++ "' not found")
    Just _  -> return ()
  mapM_ (checkFun maxFrame layouts funMap) funs

checkLayout :: Int -> (Int, Layout) -> Either String ()
checkLayout nLay (idx, Layout nm cons) =
  mapM_ (\(_, fs) -> mapM_ checkMTy fs) cons
  where
    checkMTy (MData i) | i < 0 || i >= nLay =
      Left ("internal error: MIR verification failed: layout L" ++ show idx ++ " (" ++ nm ++ ") references invalid layout L" ++ show i)
    checkMTy _ = Right ()

checkFun :: Int -> [Layout] -> [(String, MFun)] -> MFun -> Either String ()
checkFun maxFrame layouts funMap fn = do
  let failFn msg = Left ("internal error: MIR verification failed in " ++ mfName fn ++ ": " ++ msg)
      nLay = length layouts
  -- Check return type validity (R7)
  case mfRet fn of
    MData i | i < 0 || i >= nLay -> failFn ("invalid return layout L" ++ show i)
    _ -> Right ()
  -- Check params (R2 + uniqueness + R7)
  let pnames = map mvName (mfParams fn)
  if length (nub pnames) /= length pnames
    then failFn "duplicate parameter name"
    else Right ()
  mapM_ (\p -> do
           checkValidMTy failFn nLay (mvTy p)
           case (isScalarMTy (mvTy p), mvSt p) of
             (True, SParamVal)  -> Right ()
             (False, SParamRef) -> Right ()
             _ -> failFn ("invalid parameter storage for " ++ mvName p)) (mfParams fn)
  -- R6: Frame capacity check (must hold even at -O0)
  let bytes = funFrameBytes layouts fn
  if bytes > maxFrame
    then Left ("stack frame of " ++ mfName fn ++ " needs " ++ show bytes
               ++ " bytes, which exceeds the stack frame limit " ++ show maxFrame)
    else Right ()
  -- R1, R2, R3, R4, R5, R7 over statements
  let init0 = Def [ (mvName p, p) | p <- mfParams fn ]
  finalSt <- checkStmts failFn layouts funMap (mfRet fn) False init0 (mfBody fn)
  case finalSt of
    Top -> Right ()
    Def _ -> failFn "missing return or trap on some execution path"

checkValidMTy :: (String -> Either String ()) -> Int -> MTy -> Either String ()
checkValidMTy failFn nLay (MData i)
  | i < 0 || i >= nLay = failFn ("invalid layout index L" ++ show i)
checkValidMTy _ _ _ = Right ()

checkVarStorage :: (String -> Either String ()) -> MVar -> Either String ()
checkVarStorage failFn v =
  case (isScalarMTy (mvTy v), mvSt v) of
    (True, SReg)       -> Right ()
    (True, SParamVal)  -> Right ()
    (False, SSlot)     -> Right ()
    (False, SParamRef) -> Right ()
    _ -> failFn ("storage class mismatch for variable '" ++ mvName v ++ "'")

checkOperand :: (String -> Either String ()) -> Int -> [(String, MVar)] -> Operand -> Either String ()
checkOperand failFn nLay env (OVar v) = do
  checkValidMTy failFn nLay (mvTy v)
  checkVarStorage failFn v
  case lookup (mvName v) env of
    Nothing -> failFn ("read of uninitialized variable '" ++ mvName v ++ "'")
    Just v0 ->
      if mvTy v0 /= mvTy v || mvSt v0 /= mvSt v
      then failFn ("variable '" ++ mvName v ++ "' used with inconsistent type/storage")
      else Right ()
checkOperand _ _ _ _ = Right ()

mergeInit :: InitState -> InitState -> InitState
mergeInit Top s = s
mergeInit s Top = s
mergeInit (Def m1) (Def m2) =
  Def [ x | x@(k, v1) <- m1, Just v2 <- [lookup k m2], v1 == v2 ]

checkStmts :: (String -> Either String ()) -> [Layout] -> [(String, MFun)] -> MTy -> Bool -> InitState -> [Stmt] -> Either String InitState
checkStmts _ _ _ _ _ st [] = Right st
checkStmts failFn layouts funMap retTy inLoop st (s:ss) =
  case st of
    Top -> failFn "unreachable statement after terminator" >>= const (Right Top)
    Def env -> do
      st' <- checkStmt failFn layouts funMap retTy inLoop env s
      checkStmts failFn layouts funMap retTy inLoop st' ss

checkStmt :: (String -> Either String ()) -> [Layout] -> [(String, MFun)] -> MTy -> Bool -> [(String, MVar)] -> Stmt -> Either String InitState
checkStmt failFn layouts funMap retTy inLoop env stmt =
  let nLay = length layouts
  in case stmt of
       SSet dst rhs -> do
         -- R2: destination must be writable local (SReg/SSlot), never a parameter
         checkValidMTy failFn nLay (mvTy dst)
         checkVarStorage failFn dst
         case mvSt dst of
           SParamVal -> failFn ("cannot write to parameter '" ++ mvName dst ++ "'")
           SParamRef -> failFn ("cannot write to borrowed aggregate parameter '" ++ mvName dst ++ "'")
           SReg      -> Right ()
           SSlot     -> Right ()
         -- R3: all rhs operands must be initialized
         let ops = rhsOperands rhs
         mapM_ (checkOperand failFn nLay env) ops
         -- R5: no aliasing when writing aggregate slot
         if not (isScalarMTy (mvTy dst)) && any (\op -> case op of { OVar v -> mvName v == mvName dst; _ -> False }) ops
           then failFn ("aggregate destination '" ++ mvName dst ++ "' aliases rhs operand")
           else Right ()
         -- R1 & R7: type-check rhs against destination
         checkRhs failFn layouts funMap dst rhs
         -- Consistency if variable already exists in env
         case lookup (mvName dst) env of
           Just v0 | mvTy v0 /= mvTy dst || mvSt v0 /= mvSt dst ->
             failFn ("variable '" ++ mvName dst ++ "' redefined with different type/storage")
           _ -> Right ()
         Right (Def ((mvName dst, dst) : filter ((/= mvName dst) . fst) env))

       SIf cond t e -> do
         checkOperand failFn nLay env cond
         if operandMTy cond /= MBool
           then failFn ("SIf condition must have type bool, got " ++ showMTy (operandMTy cond))
           else Right ()
         stT <- checkStmts failFn layouts funMap retTy inLoop (Def env) t
         stE <- checkStmts failFn layouts funMap retTy inLoop (Def env) e
         Right (mergeInit stT stE)

       SSwitch scr alts def -> do
         checkOperand failFn nLay env scr
         if operandMTy scr /= MInt
           then failFn ("SSwitch scrutinee must have type i64, got " ++ showMTy (operandMTy scr))
           else Right ()
         let tags = map fst alts
         if length (nub tags) /= length tags || any (< 0) tags
           then failFn "SSwitch has duplicate or negative tags"
           else Right ()
         altStates <- mapM (\(_, ss) -> checkStmts failFn layouts funMap retTy inLoop (Def env) ss) alts
         defState  <- checkStmts failFn layouts funMap retTy inLoop (Def env) def
         Right (foldl mergeInit defState altStates)

       SLoop body -> do
         stBody <- checkStmts failFn layouts funMap retTy True (Def env) body
         case stBody of
           Top   -> Right Top
           Def _ -> failFn "loop body falls through without return, trap, or continue" >> Right Top

       SContinue ->
         if inLoop
         then Right Top
         else failFn "continue outside loop" >> Right Top

       SReturn op -> do
         checkOperand failFn nLay env op
         if operandMTy op /= retTy
           then failFn ("return type mismatch: expected " ++ showMTy retTy ++ ", got " ++ showMTy (operandMTy op)) >> Right Top
           else Right Top

       STrap _ ->
         Right Top

checkRhs :: (String -> Either String ()) -> [Layout] -> [(String, MFun)] -> MVar -> Rhs -> Either String ()
checkRhs failFn layouts funMap dst rhs =
  case rhs of
    RAtom op ->
      if operandMTy op == mvTy dst
      then Right ()
      else failFn ("RAtom type mismatch for '" ++ mvName dst ++ "'")
    RPrim p ops -> do
      let argTys = map operandMTy ops
      -- R7: primitives only accept scalar operands
      if any (not . isScalarMTy) argTys
        then failFn ("aggregate reference cannot be passed to primitive '" ++ p ++ "'")
        else Right ()
      case primSig p of
        Nothing -> failFn ("unknown primitive '" ++ p ++ "'")
        Just (expArgs, expRet) ->
          if argTys /= expArgs || mvTy dst /= expRet
          then failFn ("primitive '" ++ p ++ "' type mismatch")
          else Right ()
    RCall callee ops ->
      case lookup callee funMap of
        Nothing -> failFn ("call to unknown MIR function '" ++ callee ++ "'")
        Just cfn ->
          let expArgs = map mvTy (mfParams cfn)
              gotArgs = map operandMTy ops
          in if gotArgs /= expArgs || mfRet cfn /= mvTy dst
             then failFn ("call to '" ++ callee ++ "' type/arity mismatch")
             else Right ()
    RCon layIdx tag ops ->
      if layIdx < 0 || layIdx >= length layouts
      then failFn ("RCon invalid layout L" ++ show layIdx)
      else
        let Layout _ cons = layouts !! layIdx
        in if tag < 0 || tag >= length cons
           then failFn ("RCon invalid tag " ++ show tag ++ " for L" ++ show layIdx)
           else
             let (_, fTys) = cons !! tag
             in if mvTy dst /= MData layIdx || map operandMTy ops /= fTys
                then failFn ("RCon type/arity mismatch for L" ++ show layIdx ++ "#" ++ show tag)
                else Right ()
    RField op tag fIdx ->
      case operandMTy op of
        MData layIdx | layIdx >= 0 && layIdx < length layouts ->
          let Layout _ cons = layouts !! layIdx
          in if tag < 0 || tag >= length cons
             then failFn ("RField invalid tag " ++ show tag)
             else
               let (_, fTys) = cons !! tag
               in if fIdx < 0 || fIdx >= length fTys
                  then failFn ("RField invalid field index " ++ show fIdx)
                  else if mvTy dst /= fTys !! fIdx
                       then failFn "RField destination type mismatch"
                       else Right ()
        _ -> failFn "RField scrutinee must be aggregate MData"
    RTag op ->
      case operandMTy op of
        MData layIdx | layIdx >= 0 && layIdx < length layouts ->
          if mvTy dst /= MInt
          then failFn "RTag destination must be i64"
          else Right ()
        _ -> failFn "RTag scrutinee must be aggregate MData"

primSig :: String -> Maybe ([MTy], MTy)
primSig "+"             = Just ([MInt, MInt], MInt)
primSig "-"             = Just ([MInt, MInt], MInt)
primSig "*"             = Just ([MInt, MInt], MInt)
primSig "quot"          = Just ([MInt, MInt], MInt)
primSig "rem"           = Just ([MInt, MInt], MInt)
primSig "neg"           = Just ([MInt], MInt)
primSig "=="            = Just ([MInt, MInt], MBool)
primSig "/="            = Just ([MInt, MInt], MBool)
primSig "<"             = Just ([MInt, MInt], MBool)
primSig "<="            = Just ([MInt, MInt], MBool)
primSig ">"             = Just ([MInt, MInt], MBool)
primSig ">="            = Just ([MInt, MInt], MBool)
primSig "fast.printInt" = Just ([MInt, MUnit], MUnit)
primSig "fast.readInt"  = Just ([MUnit], MInt)
primSig _               = Nothing

-- Built-in self-test for --selftest-mircheck
selfTestMirCheck :: IO ()
selfTestMirCheck = do
  let pairLayout = Layout "Pair" [("Pair", [MInt, MInt])]
      p0 = MVar "p0" MInt SParamVal
      x0 = MVar "x0" MInt SReg
      u0 = MVar "u0" MInt SReg
      a0 = MVar "a0" (MData 0) SSlot
      pa = MVar "pa" (MData 0) SParamRef

      -- Case 1 (R2): writing to parameter
      progR2 = MProg [] [MFun "bad_r2" [p0] MInt [SSet p0 (RAtom (OInt 1)), SReturn (OVar p0)]] "bad_r2"
      -- Case 2 (R3): read before set (uninitialized)
      progR3 = MProg [] [MFun "bad_r3" [] MInt [SReturn (OVar u0)]] "bad_r3"
      -- Case 3 (R4): missing return
      progR4 = MProg [] [MFun "bad_r4" [] MInt [SSet x0 (RAtom (OInt 1))]] "bad_r4"
      -- Case 4 (R5): aggregate dest aliases rhs operand
      idAgg = MFun "idAgg" [pa] (MData 0) [SReturn (OVar pa)]
      badR5 = MFun "bad_r5" [] (MData 0)
                [ SSet a0 (RCon 0 0 [OInt 1, OInt 2])
                , SSet a0 (RCall "idAgg" [OVar a0])
                , SReturn (OVar a0)
                ]
      progR5 = MProg [pairLayout] [idAgg, badR5] "bad_r5"
      -- Case 5 (R6): stack frame exceeds limit
      progR6 = MProg [pairLayout]
                 [MFun "bad_r6" [] (MData 0)
                   [ SSet a0 (RCon 0 0 [OInt 1, OInt 2])
                   , SReturn (OVar a0)
                   ]] "bad_r6"

      tests =
        [ ("R2 write-to-param",     checkMirProgram 65536 progR2, "cannot write to parameter")
        , ("R3 uninitialized-read", checkMirProgram 65536 progR3, "uninitialized")
        , ("R4 missing-return",     checkMirProgram 65536 progR4, "missing return")
        , ("R5 aggregate-aliasing", checkMirProgram 65536 progR5, "aliases")
        , ("R6 frame-limit",        checkMirProgram 8     progR6, "exceeds the stack frame limit")
        ]
  mapM_ runOne tests
  putStrLn "mircheck selftest: 5/5 rejected as expected"
  where
    runOne (name, res, expect) =
      case res of
        Right () -> mhsError ("mircheck selftest FAILED (" ++ name ++ "): unexpectedly accepted")
        Left msg ->
          if expect `isInfixOf` msg
          then return ()
          else mhsError ("mircheck selftest FAILED (" ++ name ++ "): expected '" ++ expect ++ "', got: " ++ msg)
