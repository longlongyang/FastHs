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

data CheckCtx = CheckCtx {
  ccInLoop   :: Bool,
  ccInRegion :: Bool,
  ccAllowRet :: Bool
  }

mirAllocPrims :: [String]
mirAllocPrims =
  [ "fast.strAppend", "fast.showInt", "fast.strAlloc", "fast.readFile", "fast.newRef" ]

checkMirProgram :: Int -> MProg -> Either String ()
checkMirProgram maxFrame prog = do
  let layouts = mpLayouts prog
      funs    = mpFuns prog
      funMap  = [ (mfName f, f) | f <- funs ]
  mapM_ (checkLayout layouts) (zip [0..] layouts)
  case lookup (mpMain prog) funMap of
    Nothing -> Left ("internal error: MIR verification failed: entry function '" ++ mpMain prog ++ "' not found")
    Just _  -> return ()
  mapM_ (checkFun maxFrame layouts funMap) funs

checkLayout :: [Layout] -> (Int, Layout) -> Either String ()
checkLayout layouts (idx, Layout nm cons _) =
  mapM_ (\(_, fs) -> mapM_ checkFieldTy fs) cons
  where
    nLay = length layouts
    checkFieldTy (MData i) | i < 0 || i >= nLay || lyBoxed (layouts !! i) =
      Left ("internal error: MIR verification failed: layout L" ++ show idx ++ " (" ++ nm ++ ") invalid value layout L" ++ show i)
    checkFieldTy (MBox i) | i < 0 || i >= nLay || not (lyBoxed (layouts !! i)) =
      Left ("internal error: MIR verification failed: layout L" ++ show idx ++ " (" ++ nm ++ ") invalid boxed layout L" ++ show i)
    checkFieldTy (MRef t) = do
      checkFieldTy t
      if not (isRegionFree layouts t)
        then Left ("internal error: MIR verification failed: Ref contents must be region-free in L" ++ show idx)
        else Right ()
    checkFieldTy _ = Right ()

checkFun :: Int -> [Layout] -> [(String, MFun)] -> MFun -> Either String ()
checkFun maxFrame layouts funMap fn = do
  let failFn msg = Left ("internal error: MIR verification failed in " ++ mfName fn ++ ": " ++ msg)
  checkValidMTy failFn layouts (mfRet fn)
  let pnames = map mvName (mfParams fn)
  if length (nub pnames) /= length pnames
    then failFn "duplicate parameter name"
    else Right ()
  mapM_ (\p -> do
           checkValidMTy failFn layouts (mvTy p)
           case (isScalarMTy (mvTy p), mvSt p) of
             (True, SParamVal)  -> Right ()
             (False, SParamRef) -> Right ()
             _ -> failFn ("invalid parameter storage for " ++ mvName p)) (mfParams fn)
  let bytes = funFrameBytes layouts fn
  if bytes > maxFrame
    then Left ("stack frame of " ++ mfName fn ++ " needs " ++ show bytes
               ++ " bytes, which exceeds the stack frame limit " ++ show maxFrame)
    else Right ()
  let init0 = Def [ (mvName p, p) | p <- mfParams fn ]
      ctx0  = CheckCtx False (mfInRegion fn) True
  finalSt <- checkStmts failFn layouts funMap (mfRet fn) ctx0 init0 (mfBody fn)
  case finalSt of
    Top   -> Right ()
    Def _ -> failFn "missing return or trap on some execution path"

checkValidMTy :: (String -> Either String ()) -> [Layout] -> MTy -> Either String ()
checkValidMTy failFn layouts mty =
  let nLay = length layouts
  in case mty of
       MData i
         | i < 0 || i >= nLay      -> failFn ("invalid layout index L" ++ show i)
         | lyBoxed (layouts !! i)  -> failFn ("MData references boxed layout L" ++ show i)
         | otherwise               -> Right ()
       MBox i
         | i < 0 || i >= nLay          -> failFn ("invalid boxed layout index L" ++ show i)
         | not (lyBoxed (layouts !! i)) -> failFn ("MBox references unboxed layout L" ++ show i)
         | otherwise                   -> Right ()
       MRef t -> do
         checkValidMTy failFn layouts t
         if not (isRegionFree layouts t)
           then failFn "Ref contents must be region-free"
           else Right ()
       _ -> Right ()

checkVarStorage :: (String -> Either String ()) -> MVar -> Either String ()
checkVarStorage failFn v =
  case (isScalarMTy (mvTy v), mvSt v) of
    (True, SReg)       -> Right ()
    (True, SParamVal)  -> Right ()
    (False, SSlot)     -> Right ()
    (False, SParamRef) -> Right ()
    _ -> failFn ("storage class mismatch for variable '" ++ mvName v ++ "'")

checkOperand :: (String -> Either String ()) -> [Layout] -> [(String, MVar)] -> Operand -> Either String ()
checkOperand failFn layouts env (OVar v) = do
  checkValidMTy failFn layouts (mvTy v)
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

checkStmts :: (String -> Either String ()) -> [Layout] -> [(String, MFun)] -> MTy -> CheckCtx -> InitState -> [Stmt] -> Either String InitState
checkStmts _ _ _ _ _ st [] = Right st
checkStmts failFn layouts funMap retTy ctx st (s:ss) =
  case st of
    Top -> failFn "unreachable statement after terminator" >>= const (Right Top)
    Def env -> do
      st' <- checkStmt failFn layouts funMap retTy ctx env s
      checkStmts failFn layouts funMap retTy ctx st' ss

checkStmt :: (String -> Either String ()) -> [Layout] -> [(String, MFun)] -> MTy -> CheckCtx -> [(String, MVar)] -> Stmt -> Either String InitState
checkStmt failFn layouts funMap retTy ctx env stmt =
  case stmt of
    SSet dst rhs -> do
      checkValidMTy failFn layouts (mvTy dst)
      checkVarStorage failFn dst
      case mvSt dst of
        SParamVal -> failFn ("cannot write to parameter '" ++ mvName dst ++ "'")
        SParamRef -> failFn ("cannot write to borrowed aggregate parameter '" ++ mvName dst ++ "'")
        SReg      -> Right ()
        SSlot     -> Right ()
      let ops = rhsOperands rhs
      mapM_ (checkOperand failFn layouts env) ops
      if not (isScalarMTy (mvTy dst)) && any (\op -> case op of { OVar v -> mvName v == mvName dst; _ -> False }) ops
        then failFn ("aggregate destination '" ++ mvName dst ++ "' aliases rhs operand")
        else Right ()
      checkRhs failFn layouts funMap ctx dst rhs
      case lookup (mvName dst) env of
        Just v0 | mvTy v0 /= mvTy dst || mvSt v0 /= mvSt dst ->
          failFn ("variable '" ++ mvName dst ++ "' redefined with different type/storage")
        _ -> Right ()
      Right (Def ((mvName dst, dst) : filter ((/= mvName dst) . fst) env))

    SIf cond t e -> do
      checkOperand failFn layouts env cond
      if operandMTy cond /= MBool
        then failFn ("SIf condition must have type bool, got " ++ showMTy (operandMTy cond))
        else Right ()
      stT <- checkStmts failFn layouts funMap retTy ctx (Def env) t
      stE <- checkStmts failFn layouts funMap retTy ctx (Def env) e
      Right (mergeInit stT stE)

    SSwitch scr alts def -> do
      checkOperand failFn layouts env scr
      if operandMTy scr /= MInt
        then failFn ("SSwitch scrutinee must have type i64, got " ++ showMTy (operandMTy scr))
        else Right ()
      let tags = map fst alts
      if length (nub tags) /= length tags || any (< 0) tags
        then failFn "SSwitch has duplicate or negative tags"
        else Right ()
      altStates <- mapM (\(_, ss) -> checkStmts failFn layouts funMap retTy ctx (Def env) ss) alts
      defState  <- checkStmts failFn layouts funMap retTy ctx (Def env) def
      Right (foldl mergeInit defState altStates)

    SLoop body -> do
      stBody <- checkStmts failFn layouts funMap retTy (ctx { ccInLoop = True }) (Def env) body
      case stBody of
        Top   -> Right Top
        Def _ -> failFn "loop body falls through without return, trap, or continue" >> Right Top

    SContinue ->
      if ccInLoop ctx
      then Right Top
      else failFn "continue outside loop" >> Right Top

    SRegion cap dst body -> do
      checkOperand failFn layouts env cap
      if operandMTy cap /= MInt
        then failFn ("SRegion capacity must have type i64, got " ++ showMTy (operandMTy cap))
        else Right ()
      checkValidMTy failFn layouts (mvTy dst)
      checkVarStorage failFn dst
      case mvSt dst of
        SParamVal -> failFn ("cannot write SRegion result to parameter '" ++ mvName dst ++ "'")
        SParamRef -> failFn ("cannot write SRegion result to parameter '" ++ mvName dst ++ "'")
        _         -> Right ()
      -- R9: region result must be region-free
      if not (isRegionFree layouts (mvTy dst))
        then failFn ("value of type " ++ showMTy (mvTy dst) ++ " escapes region")
        else Right ()
      -- Body runs with inRegion=True, no SReturn, no SContinue
      let bodyCtx = CheckCtx False True False
      stBody <- checkStmts failFn layouts funMap retTy bodyCtx (Def env) body
      case stBody of
        Top -> Right Top
        Def envBody ->
          case lookup (mvName dst) envBody of
            Nothing -> failFn ("SRegion body fails to initialize result '" ++ mvName dst ++ "'") >> Right Top
            Just v1
              | v1 /= dst -> failFn ("SRegion result '" ++ mvName dst ++ "' type/storage mismatch") >> Right Top
              | otherwise ->
                  -- R9: all locals defined inside SRegion go out of scope; only dst survives
                  Right (Def ((mvName dst, dst) : filter ((/= mvName dst) . fst) env))

    SReturn op -> do
      if not (ccAllowRet ctx)
        then failFn "return is not allowed inside SRegion" >> Right Top
        else do
          checkOperand failFn layouts env op
          if operandMTy op /= retTy
            then failFn ("return type mismatch: expected " ++ showMTy retTy ++ ", got " ++ showMTy (operandMTy op)) >> Right Top
            else Right Top

    STrap _ -> Right Top

    SPanic op -> do
      checkOperand failFn layouts env op
      if operandMTy op /= MStr
        then failFn ("SPanic message must have type str, got " ++ showMTy (operandMTy op)) >> Right Top
        else Right Top

    SExit op -> do
      checkOperand failFn layouts env op
      if operandMTy op /= MInt
        then failFn ("SExit code must have type i64, got " ++ showMTy (operandMTy op)) >> Right Top
        else Right Top

checkRhs :: (String -> Either String ()) -> [Layout] -> [(String, MFun)] -> CheckCtx -> MVar -> Rhs -> Either String ()
checkRhs failFn layouts funMap ctx dst rhs =
  case rhs of
    RAtom op ->
      if operandMTy op == mvTy dst
      then Right ()
      else failFn ("RAtom type mismatch for '" ++ mvName dst ++ "'")

    RPrim p ops -> do
      -- R8: allocating primitives require active region
      if p `elem` mirAllocPrims && not (ccInRegion ctx)
        then failFn ("allocation outside of any region in primitive '" ++ p ++ "'")
        else Right ()
      checkPrimRhs failFn layouts dst p (map operandMTy ops)

    RCall callee ops ->
      case lookup callee funMap of
        Nothing -> failFn ("call to unknown MIR function '" ++ callee ++ "'")
        Just cfn -> do
          -- R8: calling a region-requiring function requires active region
          if mfInRegion cfn && not (ccInRegion ctx)
            then failFn ("call to region-allocating function '" ++ callee ++ "' outside of any region")
            else Right ()
          let expArgs = map mvTy (mfParams cfn)
              gotArgs = map operandMTy ops
          if gotArgs /= expArgs || mfRet cfn /= mvTy dst
            then failFn ("call to '" ++ callee ++ "' type/arity mismatch")
            else Right ()

    RCon layIdx tag ops ->
      if layIdx < 0 || layIdx >= length layouts
      then failFn ("RCon invalid layout L" ++ show layIdx)
      else
        let Layout _ cons boxed = layouts !! layIdx
        in if boxed
           then failFn ("RCon used on boxed layout L" ++ show layIdx)
           else if tag < 0 || tag >= length cons
                then failFn ("RCon invalid tag " ++ show tag ++ " for L" ++ show layIdx)
                else
                  let (_, fTys) = cons !! tag
                  in if mvTy dst /= MData layIdx || map operandMTy ops /= fTys
                     then failFn ("RCon type/arity mismatch for L" ++ show layIdx ++ "#" ++ show tag)
                     else Right ()

    RAlloc layIdx tag ops -> do
      -- R8: region allocation requires active region
      if not (ccInRegion ctx)
        then failFn "allocation outside of any region"
        else Right ()
      if layIdx < 0 || layIdx >= length layouts
        then failFn ("RAlloc invalid layout L" ++ show layIdx)
        else
          let Layout _ cons boxed = layouts !! layIdx
          in if not boxed
             then failFn ("RAlloc used on non-boxed layout L" ++ show layIdx)
             else if tag < 0 || tag >= length cons
                  then failFn ("RAlloc invalid tag " ++ show tag ++ " for L" ++ show layIdx)
                  else
                    let (_, fTys) = cons !! tag
                    in if mvTy dst /= MBox layIdx || map operandMTy ops /= fTys
                       then failFn ("RAlloc type/arity mismatch for L" ++ show layIdx ++ "#" ++ show tag)
                       else Right ()

    RConstCell layIdx tag ->
      if layIdx < 0 || layIdx >= length layouts
      then failFn ("RConstCell invalid layout L" ++ show layIdx)
      else
        let Layout _ cons boxed = layouts !! layIdx
        in if not boxed
           then failFn ("RConstCell used on non-boxed layout L" ++ show layIdx)
           else if tag < 0 || tag >= length cons
                then failFn ("RConstCell invalid tag " ++ show tag ++ " for L" ++ show layIdx)
                else
                  let (_, fTys) = cons !! tag
                  in if not (null fTys) || mvTy dst /= MBox layIdx
                     then failFn ("RConstCell requires nullary boxed constructor for L" ++ show layIdx ++ "#" ++ show tag)
                     else Right ()

    RField op tag fIdx ->
      let checkLay layIdx expectedBoxed =
            if layIdx < 0 || layIdx >= length layouts
            then failFn ("RField invalid layout L" ++ show layIdx)
            else
              let Layout _ cons boxed = layouts !! layIdx
              in if boxed /= expectedBoxed
                 then failFn "RField boxedness mismatch"
                 else if tag < 0 || tag >= length cons
                      then failFn ("RField invalid tag " ++ show tag)
                      else
                        let (_, fTys) = cons !! tag
                        in if fIdx < 0 || fIdx >= length fTys
                           then failFn ("RField invalid field index " ++ show fIdx)
                           else if mvTy dst /= fTys !! fIdx
                                then failFn "RField destination type mismatch"
                                else Right ()
      in case operandMTy op of
           MData layIdx -> checkLay layIdx False
           MBox  layIdx -> checkLay layIdx True
           _            -> failFn "RField scrutinee must be MData or MBox"

    RTag op ->
      case operandMTy op of
        MData layIdx | layIdx >= 0 && layIdx < length layouts ->
          if mvTy dst /= MInt then failFn "RTag destination must be i64" else Right ()
        MBox layIdx | layIdx >= 0 && layIdx < length layouts ->
          if mvTy dst /= MInt then failFn "RTag destination must be i64" else Right ()
        _ -> failFn "RTag scrutinee must be MData or MBox"

checkPrimRhs :: (String -> Either String ()) -> [Layout] -> MVar -> String -> [MTy] -> Either String ()
checkPrimRhs failFn layouts dst p argTys =
  case p of
    -- Polymorphic Ref primitives (R10: element type must be region-free)
    "fast.newRef" ->
      case argTys of
        [et, MUnit] ->
          if mvTy dst /= MRef et
          then failFn "fast.newRef destination type mismatch"
          else if not (isRegionFree layouts et)
               then failFn "Ref contents must be region-free"
               else Right ()
        _ -> failFn "fast.newRef type mismatch"
    "fast.readRef" ->
      case argTys of
        [MRef et, MUnit] ->
          if mvTy dst /= et
          then failFn "fast.readRef destination type mismatch"
          else if not (isRegionFree layouts et)
               then failFn "Ref contents must be region-free"
               else Right ()
        _ -> failFn "fast.readRef type mismatch"
    "fast.writeRef" ->
      case argTys of
        [MRef et, vt, MUnit] ->
          if vt /= et || mvTy dst /= MUnit
          then failFn "fast.writeRef type mismatch"
          else if not (isRegionFree layouts et)
               then failFn "Ref contents must be region-free"
               else Right ()
        _ -> failFn "fast.writeRef type mismatch"
    _ -> do
      if any (not . isScalarMTy) argTys
        then failFn ("aggregate reference cannot be passed to primitive '" ++ p ++ "'")
        else Right ()
      case primSig p of
        Nothing -> failFn ("unknown primitive '" ++ p ++ "'")
        Just (expArgs, expRet) ->
          if argTys /= expArgs || mvTy dst /= expRet
          then failFn ("primitive '" ++ p ++ "' type mismatch")
          else Right ()

primSig :: String -> Maybe ([MTy], MTy)
primSig "+"               = Just ([MInt, MInt], MInt)
primSig "-"               = Just ([MInt, MInt], MInt)
primSig "*"               = Just ([MInt, MInt], MInt)
primSig "quot"            = Just ([MInt, MInt], MInt)
primSig "rem"             = Just ([MInt, MInt], MInt)
primSig "neg"             = Just ([MInt], MInt)
primSig "=="              = Just ([MInt, MInt], MBool)
primSig "/="              = Just ([MInt, MInt], MBool)
primSig "<"               = Just ([MInt, MInt], MBool)
primSig "<="              = Just ([MInt, MInt], MBool)
primSig ">"               = Just ([MInt, MInt], MBool)
primSig ">="              = Just ([MInt, MInt], MBool)
primSig "fast.andI"       = Just ([MInt, MInt], MInt)
primSig "fast.orI"        = Just ([MInt, MInt], MInt)
primSig "fast.xorI"       = Just ([MInt, MInt], MInt)
primSig "fast.shlI"       = Just ([MInt, MInt], MInt)
primSig "fast.shrI"       = Just ([MInt, MInt], MInt)
primSig "fast.strLen"     = Just ([MStr], MInt)
primSig "fast.strAt"      = Just ([MStr, MInt], MInt)
primSig "fast.strSlice"   = Just ([MStr, MInt, MInt], MStr)
primSig "fast.strEq"      = Just ([MStr, MStr], MBool)
primSig "fast.strCmp"     = Just ([MStr, MStr], MInt)
primSig "fast.strAppend"  = Just ([MStr, MStr], MStr)
primSig "fast.showInt"    = Just ([MInt], MStr)
primSig "fast.strAlloc"   = Just ([MInt], MStr)
primSig "fast.strPoke"    = Just ([MStr, MInt, MInt], MStr)
primSig "fast.strCopy"    = Just ([MStr, MInt, MStr], MStr)
primSig "fast.printInt"   = Just ([MInt, MUnit], MUnit)
primSig "fast.readInt"    = Just ([MUnit], MInt)
primSig "fast.putStr"     = Just ([MInt, MStr, MUnit], MUnit)
primSig "fast.putInt"     = Just ([MInt, MInt, MUnit], MUnit)
primSig "fast.putChar"    = Just ([MInt, MInt, MUnit], MUnit)
primSig "fast.flush"      = Just ([MUnit], MUnit)
primSig "fast.openOut"    = Just ([MStr, MUnit], MInt)
primSig "fast.close"      = Just ([MInt, MUnit], MUnit)
primSig "fast.fileExists" = Just ([MStr, MUnit], MBool)
primSig "fast.readFile"   = Just ([MStr, MUnit], MStr)
primSig "fast.argCount"   = Just ([MUnit], MInt)
primSig "fast.argAt"      = Just ([MInt, MUnit], MStr)
primSig "fast.envHas"     = Just ([MStr, MUnit], MBool)
primSig "fast.envGet"     = Just ([MStr, MUnit], MStr)
primSig "fast.procReset"  = Just ([MUnit], MUnit)
primSig "fast.procArg"    = Just ([MStr, MUnit], MUnit)
primSig "fast.procRun"    = Just ([MUnit], MInt)
primSig _                 = Nothing

-- Built-in self-test for --selftest-mircheck (7 negative cases: R2, R3, R4, R5, R6, R8, R9)
selfTestMirCheck :: IO ()
selfTestMirCheck = do
  let pairLayout = Layout "Pair" [("Pair", [MInt, MInt])] False
      listLayout = Layout "ListInt" [("Nil", []), ("Cons", [MInt, MBox 0])] True
      p0 = MVar "p0" MInt SParamVal
      x0 = MVar "x0" MInt SReg
      u0 = MVar "u0" MInt SReg
      a0 = MVar "a0" (MData 0) SSlot
      pa = MVar "pa" (MData 0) SParamRef
      l0 = MVar "l0" (MBox 0) SReg
      l1 = MVar "l1" (MBox 0) SReg

      -- Case 1 (R2): writing to parameter
      progR2 = MProg [] [MFun "bad_r2" [p0] MInt False [SSet p0 (RAtom (OInt 1)), SReturn (OVar p0)]] "bad_r2"
      -- Case 2 (R3): read before set (uninitialized)
      progR3 = MProg [] [MFun "bad_r3" [] MInt False [SReturn (OVar u0)]] "bad_r3"
      -- Case 3 (R4): missing return
      progR4 = MProg [] [MFun "bad_r4" [] MInt False [SSet x0 (RAtom (OInt 1))]] "bad_r4"
      -- Case 4 (R5): aggregate dest aliases rhs operand
      idAgg = MFun "idAgg" [pa] (MData 0) False [SReturn (OVar pa)]
      badR5 = MFun "bad_r5" [] (MData 0) False
                [ SSet a0 (RCon 0 0 [OInt 1, OInt 2])
                , SSet a0 (RCall "idAgg" [OVar a0])
                , SReturn (OVar a0)
                ]
      progR5 = MProg [pairLayout] [idAgg, badR5] "bad_r5"
      -- Case 5 (R6): stack frame exceeds limit
      progR6 = MProg [pairLayout]
                 [MFun "bad_r6" [] (MData 0) False
                   [ SSet a0 (RCon 0 0 [OInt 1, OInt 2])
                   , SReturn (OVar a0)
                   ]] "bad_r6"
      -- Case 6 (R8): allocation outside any region
      progR8 = MProg [listLayout]
                 [MFun "bad_r8" [] (MBox 0) False
                   [ SSet l0 (RConstCell 0 0)
                   , SSet l1 (RAlloc 0 1 [OInt 1, OVar l0])
                   , SReturn (OVar l1)
                   ]] "bad_r8"
      -- Case 7 (R9): boxed value escaping SRegion
      progR9 = MProg [listLayout]
                 [MFun "bad_r9" [] (MBox 0) False
                   [ SRegion (OInt 1024) l1
                       [ SSet l0 (RConstCell 0 0)
                       , SSet l1 (RAlloc 0 1 [OInt 1, OVar l0])
                       ]
                   , SReturn (OVar l1)
                   ]] "bad_r9"

      tests =
        [ ("R2 write-to-param",     checkMirProgram 65536 progR2, "cannot write to parameter")
        , ("R3 uninitialized-read", checkMirProgram 65536 progR3, "uninitialized")
        , ("R4 missing-return",     checkMirProgram 65536 progR4, "missing return")
        , ("R5 aggregate-aliasing", checkMirProgram 65536 progR5, "aliases")
        , ("R6 frame-limit",        checkMirProgram 8     progR6, "exceeds the stack frame limit")
        , ("R8 alloc-outside",      checkMirProgram 65536 progR8, "allocation outside of any region")
        , ("R9 region-escape",      checkMirProgram 65536 progR9, "escapes region")
        ]
  mapM_ runOne tests
  putStrLn "mircheck selftest: 7/7 rejected as expected"
  where
    runOne (name, res, expect) =
      case res of
        Right () -> mhsError ("mircheck selftest FAILED (" ++ name ++ "): unexpectedly accepted")
        Left msg ->
          if expect `isInfixOf` msg
          then return ()
          else mhsError ("mircheck selftest FAILED (" ++ name ++ "): expected '" ++ expect ++ "', got: " ++ msg)
