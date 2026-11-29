module Fhs.LLVM where
import Fhs.Util
import Fhs.StrMap
import Fhs.Types
import Fhs.Mir

-- =========================================================================
-- Streaming LLVM IR Emitter (writes directly to fd, function by function)
-- =========================================================================

-- EmitState layouts curRet nextTmp nextLbl msgMap msgList strMap strList cellMap cellList terminated loopHead
data EmitState = EmitState
  [Layout]
  MTy
  Int
  Int
  (StrMap Str)
  [(Str, Str)]
  (StrMap (Str, Int))
  [(Str, (Str, Int))]
  (StrMap Str)
  [(Int, Int, Str)]
  Bool
  (Maybe Str)

esLayouts :: EmitState -> [Layout]
esLayouts (EmitState ls _ _ _ _ _ _ _ _ _ _ _) = ls

esCurRet :: EmitState -> MTy
esCurRet (EmitState _ r _ _ _ _ _ _ _ _ _ _) = r

esTerminated :: EmitState -> Bool
esTerminated (EmitState _ _ _ _ _ _ _ _ _ _ t _) = t

esLoopHead :: EmitState -> Maybe Str
esLoopHead (EmitState _ _ _ _ _ _ _ _ _ _ _ lh) = lh

setCurFun :: MTy -> EmitState -> EmitState
setCurFun ret (EmitState ls _ _ nl mm ml sm sl cm cl _ _) =
  EmitState ls ret 0 nl mm ml sm sl cm cl False Nothing

setTerminated :: Bool -> EmitState -> EmitState
setTerminated t (EmitState ls r nt nl mm ml sm sl cm cl _ lh) =
  EmitState ls r nt nl mm ml sm sl cm cl t lh

setLoopHead :: Maybe Str -> Bool -> EmitState -> EmitState
setLoopHead lh t (EmitState ls r nt nl mm ml sm sl cm cl _ _) =
  EmitState ls r nt nl mm ml sm sl cm cl t lh

freshTmp :: EmitState -> (Str, EmitState)
freshTmp (EmitState ls r nt nl mm ml sm sl cm cl t lh) =
  (strAppend "%t" (showInt nt), EmitState ls r (nt + 1) nl mm ml sm sl cm cl t lh)

freshLabel :: Str -> EmitState -> (Str, EmitState)
freshLabel pfx (EmitState ls r nt nl mm ml sm sl cm cl t lh) =
  (strConcat [pfx, "_", showInt nl], EmitState ls r nt (nl + 1) mm ml sm sl cm cl t lh)

internMsg :: Str -> EmitState -> (Str, EmitState)
internMsg msg st@(EmitState ls r nt nl mm ml sm sl cm cl t lh) =
  case smLookup msg mm of
    Just sym -> (sym, st)
    Nothing ->
      let idx = smSize mm
          sym = strAppend "@.msg" (showInt idx)
      in (sym, EmitState ls r nt nl (smInsert msg sym mm) ((msg, sym) : ml) sm sl cm cl t lh)

internStrLit :: Str -> EmitState -> ((Str, Int), EmitState)
internStrLit s st@(EmitState ls r nt nl mm ml sm sl cm cl t lh) =
  if strNull s then (("@.empty_str", 0), st)
  else case smLookup s sm of
         Just res -> (res, st)
         Nothing ->
           let idx = smSize sm
               sym = strAppend "@.str" (showInt idx)
               len = strLen s
               val = (sym, len)
           in (val, EmitState ls r nt nl mm ml (smInsert s val sm) ((s, val) : sl) cm cl t lh)

internConstCell :: Int -> Int -> EmitState -> (Str, EmitState)
internConstCell layIdx tag st@(EmitState ls r nt nl mm ml sm sl cm cl t lh) =
  let key = strConcat [showInt layIdx, "#", showInt tag]
  in case smLookup key cm of
       Just sym -> (sym, st)
       Nothing ->
         let sym = strConcat ["@.cell_L", showInt layIdx, "_", showInt tag]
         in (sym, EmitState ls r nt nl mm ml sm sl (smInsert key sym cm) ((layIdx, tag, sym) : cl) t lh)

-- =========================================================================
-- Type & Escaping Helpers
-- =========================================================================

llTy :: MTy -> Str
llTy MInt      = "i64"
llTy (MFloat F32) = "float"
llTy (MFloat F64) = "double"
llTy MBool     = "i1"
llTy MUnit     = "i8"
llTy MStr      = "{ ptr, i64 }"
llTy (MData i) = strAppend "%L" (showInt i)
llTy (MList _) = "%fast.list"
llTy (MBox _)  = "ptr"
llTy (MRef _)  = "ptr"

llZeroVal :: MTy -> Str
llZeroVal MInt      = "i64 0"
llZeroVal (MFloat w) = strAppend (llTy (MFloat w)) " 0.0"
llZeroVal MBool     = "i1 false"
llZeroVal MUnit     = "i8 0"
llZeroVal MStr      = "{ ptr, i64 } zeroinitializer"
llZeroVal (MData i) = strConcat ["%L", showInt i, " zeroinitializer"]
llZeroVal (MList _) = "%fast.list zeroinitializer"
llZeroVal (MBox _)  = "ptr null"
llZeroVal (MRef _)  = "ptr null"

hexDigitChar :: Int -> Char
hexDigitChar d =
  if d < 10 then '0' + d else 'A' + (d - 10)

llEscape :: Str -> (Int, Str)
llEscape s =
  let n = strLen s
      go i acc =
        if i >= n
        then (n + 1, strFromChars (reverse ('0' : '0' : '\\' : acc)))
        else
          let b = strAt s i
          in if b >= 32 && b <= 126 && b /= 34 && b /= 92
             then go (i + 1) (b : acc)
             else
               let hi = hexDigitChar ((b `quot` 16) `rem` 16)
                   lo = hexDigitChar (b `rem` 16)
               in go (i + 1) (lo : hi : '\\' : acc)
  in go 0 []

varPtr :: MVar -> Str
varPtr v =
  case mvSt v of
    SParamRef -> strAppend "%p_" (sanitizeId (mvName v))
    _         -> strAppend "%slot_" (sanitizeId (mvName v))

paramArg :: MVar -> Str
paramArg p =
  case mvSt p of
    SParamRef -> strAppend "ptr %p_" (sanitizeId (mvName p))
    SParamVal -> strConcat [llTy (mvTy p), " %p_", sanitizeId (mvName p)]
    _         -> die (strAppend "internal error: non-param in mfParams: " (mvName p))

fieldGepIdx :: [Layout] -> Int -> Int -> Int -> Int
fieldGepIdx layouts layIdx tag fIdx =
  let Layout _ cons _ = nth layouts layIdx
      go k acc =
        if k >= tag then acc
        else let (_, fs) = nth cons k
             in go (k + 1) (acc + length fs)
  in 1 + go 0 0 + fIdx

emitLn :: Int -> Str -> IO ()
emitLn fd s = hPutStrLn fd (strAppend "  " s)

emitLbl :: Int -> Str -> IO ()
emitLbl fd lbl = hPutStrLn fd (strAppend lbl ":")

-- =========================================================================
-- Top-Level Module Emission
-- =========================================================================

emitLLVMToFile :: Str -> Str -> MProg -> IO ()
emitLLVMToFile rtDir path prog = do
  fd <- openOut path
  emitLLVMToFd rtDir fd prog
  hClose fd

emitLLVMToFd :: Str -> Int -> MProg -> IO ()
emitLLVMToFd rtDir fd (MProg layouts funs mainFn) = do
  emitHeader fd
  when (any (\ly -> case listElement ly of { Just _ -> True; Nothing -> False }) layouts) $
    readFile (pathJoin rtDir "list.ll") >>= hPutStr fd
  mapM_ (\(i, ly) -> hPutStrLn fd (emitLayoutDef i ly)) (zipIdx layouts)
  hPutStrLn fd ""
  let st0 = EmitState layouts MUnit 0 0 smEmpty [] smEmpty [] smEmpty [] False Nothing
  st1 <- emitAllFuns fd funs st0
  let EmitState _ _ _ _ _ msgList _ strList _ cellList _ _ = st1
  mapM_ (\(msg, sym) -> hPutStrLn fd (emitBytesDef sym msg)) (reverse msgList)
  mapM_ (\(s, (sym, _)) -> when (not (strEq sym "@.empty_str")) $ hPutStrLn fd (emitBytesDef sym s)) (reverse strList)
  mapM_ (\(layIdx, tag, sym) -> hPutStrLn fd (emitConstCellDef layouts layIdx tag sym)) (reverse cellList)
  hPutStrLn fd ""
  hPutStrLn fd "define i32 @fast_main(i32 %argc, ptr %argv) {"
  hPutStrLn fd "entry:"
  hPutStrLn fd "  call void @fast_rt_init(i32 %argc, ptr %argv)"
  hPutStrLn fd (strConcat ["  %_main_res = call i8 @", mainFn, "(i8 0)"])
  hPutStrLn fd "  call void @fast_rt_flush()"
  hPutStrLn fd "  ret i32 0"
  hPutStrLn fd "}"

emitHeader :: Int -> IO ()
emitHeader fd =
  mapM_ (hPutStrLn fd)
    [ "; Generated by FastHs v0.2 (self-hosted, strict, region-based, no-malloc, no-GC Haskell dialect)"
    , "declare void @fast_rt_init(i32, ptr)"
    , "declare void @fast_rt_region_enter(i64)"
    , "declare void @fast_rt_region_exit()"
    , "declare ptr @fast_rt_alloc(i64)"
    , "declare void @fast_rt_print_int(i64)"
    , "declare i64 @fast_rt_read_int()"
    , "declare i64 @fast_rt_decimal_bits(i64, ptr, i64)"
    , "declare float @fast_rt_f32_parse(ptr, i64)"
    , "declare double @fast_rt_f64_parse(ptr, i64)"
    , "declare float @fast_rt_f32_read()"
    , "declare double @fast_rt_f64_read()"
    , "declare void @fast_rt_f32_print(float)"
    , "declare void @fast_rt_f64_print(double)"
    , "declare void @fast_rt_f32_show(ptr, float)"
    , "declare void @fast_rt_f64_show(ptr, double)"
    , "declare i64 @fast_rt_f32_truncate(float)"
    , "declare i64 @fast_rt_f64_truncate(double)"
    , "declare float @llvm.fabs.f32(float)"
    , "declare double @llvm.fabs.f64(double)"
    , "declare void @fast_rt_put_str(i64, ptr, i64)"
    , "declare void @fast_rt_put_int(i64, i64)"
    , "declare void @fast_rt_put_char(i64, i64)"
    , "declare void @fast_rt_flush()"
    , "declare i64 @fast_rt_open_out(ptr, i64)"
    , "declare void @fast_rt_close(i64)"
    , "declare i8 @fast_rt_file_exists(ptr, i64)"
    , "declare void @fast_rt_read_file(ptr, ptr, i64)"
    , "declare i64 @fast_rt_str_at(ptr, i64, i64)"
    , "declare void @fast_rt_str_slice(ptr, ptr, i64, i64, i64)"
    , "declare i8 @fast_rt_str_eq(ptr, i64, ptr, i64)"
    , "declare i64 @fast_rt_str_cmp(ptr, i64, ptr, i64)"
    , "declare void @fast_rt_str_append(ptr, ptr, i64, ptr, i64)"
    , "declare void @fast_rt_show_int(ptr, i64)"
    , "declare void @fast_rt_str_alloc(ptr, i64)"
    , "declare void @fast_rt_str_poke(ptr, i64, i64, i64)"
    , "declare void @fast_rt_str_copy(ptr, i64, i64, ptr, i64)"
    , "declare i64 @fast_rt_arg_count()"
    , "declare i64 @fast_rt_host_platform()"
    , "declare void @fast_rt_arg_at(ptr, i64)"
    , "declare i8 @fast_rt_env_has(ptr, i64)"
    , "declare void @fast_rt_env_get(ptr, ptr, i64)"
    , "declare void @fast_rt_proc_reset()"
    , "declare void @fast_rt_proc_arg(ptr, i64)"
    , "declare i64 @fast_rt_proc_run()"
    , "declare void @fast_rt_exit(i64) noreturn"
    , "declare void @fast_rt_panic(ptr) noreturn"
    , "declare void @fast_rt_panic_str(ptr, i64) noreturn"
    , ""
    , "@.empty_str = private unnamed_addr constant [1 x i8] c\"\\00\""
    , ""
    ]

emitLayoutDef :: Int -> Layout -> Str
emitLayoutDef idx ly@(Layout nm cons _) =
  let allFields = concatMap snd cons
      elems = case listElement ly of { Just et -> [llTy et, "%fast.list"]; Nothing -> "i64" : map llTy allFields }
  in strConcat ["%L", showInt idx, " = type { ", strJoin ", " elems, " } ; ", nm]

emitConstCellDef :: [Layout] -> Int -> Int -> Str -> Str
emitConstCellDef layouts layIdx tag sym =
  let Layout _ cons _ = nth layouts layIdx
      allFields = concatMap snd cons
      elems = strAppend "i64 " (showInt tag) : map llZeroVal allFields
  in strConcat [sym, " = private constant %L", showInt layIdx, " { ", strJoin ", " elems, " }"]

emitBytesDef :: Str -> Str -> Str
emitBytesDef sym s =
  let (len, esc) = llEscape s
  in strConcat [sym, " = private unnamed_addr constant [", showInt len, " x i8] c\"", esc, "\""]

emitAllFuns :: Int -> [MFun] -> EmitState -> IO EmitState
emitAllFuns _  []     st = return st
emitAllFuns fd (f:fs) st = do
  st1 <- emitFun fd f st
  emitAllFuns fd fs st1

emitFun :: Int -> MFun -> EmitState -> IO EmitState
emitFun fd (MFun name params ret _ body) st0 = do
  let st1 = setCurFun ret st0
      isScalarRet = isScalarMTy ret
      retStr = if isScalarRet then llTy ret else "void"
      pStrs  = (if isScalarRet then [] else ["ptr %out"]) ++ map paramArg params
  hPutStrLn fd (strConcat ["define internal ", retStr, " @", name, "(", strJoin ", " pStrs, ") {"])
  emitLbl fd "entry"
  mapM_ (\p -> case mvSt p of
                 SParamVal -> emitLn fd (strConcat ["%slot_", sanitizeId (mvName p), " = alloca ", llTy (mvTy p)])
                 _         -> return ()) params
  let locals = collectLocals body
  mapM_ (\v -> emitLn fd (strConcat ["%slot_", sanitizeId (mvName v), " = alloca ", llTy (mvTy v)])) locals
  mapM_ (\p -> case mvSt p of
                 SParamVal -> emitLn fd (strConcat ["store ", llTy (mvTy p), " %p_", sanitizeId (mvName p),
                                                    ", ptr %slot_", sanitizeId (mvName p)])
                 _         -> return ()) params
  st2 <- emitStmts fd body st1
  when (not (esTerminated st2)) $ emitLn fd "unreachable"
  hPutStrLn fd "}"
  hPutStrLn fd ""
  return st2

-- =========================================================================
-- Statement & Operand Emission
-- =========================================================================

emitStmts :: Int -> [MStmt] -> EmitState -> IO EmitState
emitStmts _  []     st = return st
emitStmts fd (s:ss) st =
  if esTerminated st then return st
  else do
    st1 <- emitStmt fd s st
    emitStmts fd ss st1

loadScalar :: Int -> Operand -> EmitState -> IO (Str, EmitState)
loadScalar _  (OInt k)  st = return (showInt k, st)
loadScalar _ (OFloat w k) st =
  return (strConcat ["bitcast (i", showInt (fpBits w), " ", showInt k, " to ", llTy (MFloat w), ")"], st)
loadScalar _  (OBool b) st = return (if b then "true" else "false", st)
loadScalar _  OUnit     st = return ("0", st)
loadScalar _  (OStr s)  st =
  let ((sym, len), st1) = internStrLit s st
  in return (strConcat ["{ ptr ", sym, ", i64 ", showInt len, " }"], st1)
loadScalar fd (OVar v)  st = do
  let (t, st1) = freshTmp st
  emitLn fd (strConcat [t, " = load ", llTy (mvTy v), ", ptr ", varPtr v])
  return (t, st1)

loadStrParts :: Int -> Operand -> EmitState -> IO (Str, Str, EmitState)
loadStrParts _ (OStr s) st =
  let ((sym, len), st1) = internStrLit s st
  in return (sym, showInt len, st1)
loadStrParts fd (OVar v) st = do
  (sv, st1) <- loadScalar fd (OVar v) st
  let (p, st2) = freshTmp st1
      (l, st3) = freshTmp st2
  emitLn fd (strConcat [p, " = extractvalue { ptr, i64 } ", sv, ", 0"])
  emitLn fd (strConcat [l, " = extractvalue { ptr, i64 } ", sv, ", 1"])
  return (p, l, st3)
loadStrParts _ _ _ = die "internal error: expected Str operand"

emitStmt :: Int -> MStmt -> EmitState -> IO EmitState
emitStmt fd stmt st =
  case stmt of
    SSet dst rhs -> emitSet fd dst rhs st

    SIf cond tStmts eStmts -> do
      (cv, st1) <- loadScalar fd cond st
      let (lThen, st2) = freshLabel "then" st1
          (lElse, st3) = freshLabel "else" st2
          (lJoin, st4) = freshLabel "endif" st3
      emitLn fd (strConcat ["br i1 ", cv, ", label %", lThen, ", label %", lElse])
      emitLbl fd lThen
      stT <- emitStmts fd tStmts (setTerminated False st4)
      let tTerm = esTerminated stT
      when (not tTerm) $ emitLn fd (strAppend "br label %" lJoin)
      emitLbl fd lElse
      stE <- emitStmts fd eStmts (setTerminated False stT)
      let eTerm = esTerminated stE
      when (not eTerm) $ emitLn fd (strAppend "br label %" lJoin)
      if tTerm && eTerm
        then return (setTerminated True stE)
        else do
          emitLbl fd lJoin
          return (setTerminated False stE)

    SSwitch scr alts defStmts -> do
      (sv, st1) <- loadScalar fd scr st
      let (lDef,  st2) = freshLabel "sw_def" st1
          (lJoin, st3) = freshLabel "sw_end" st2
          mkLbls []             s acc = (reverse acc, s)
          mkLbls ((tag, ss):rs) s acc =
            let (l, s1) = freshLabel (strAppend "sw_c" (showInt tag)) s
            in mkLbls rs s1 ((tag, l, ss) : acc)
          (altLbls, st4) = mkLbls alts st3 []
          tableEntries = strConcat (map (\(tag, l, _) -> strConcat ["\n    i64 ", showInt tag, ", label %", l]) altLbls)
      emitLn fd (strConcat ["switch i64 ", sv, ", label %", lDef, " [", tableEntries, "\n  ]"])
      (allAltTerm, st5) <- emitSwitchAlts fd lJoin altLbls True st4
      emitLbl fd lDef
      stD <- emitStmts fd defStmts (setTerminated False st5)
      let dTerm = esTerminated stD
      when (not dTerm) $ emitLn fd (strAppend "br label %" lJoin)
      if dTerm && allAltTerm
        then return (setTerminated True stD)
        else do
          emitLbl fd lJoin
          return (setTerminated False stD)

    SLoop body -> do
      let (lHead, st1) = freshLabel "loop_head" st
          oldHead = esLoopHead st1
      emitLn fd (strAppend "br label %" lHead)
      emitLbl fd lHead
      st2 <- emitStmts fd body (setLoopHead (Just lHead) False st1)
      return (setLoopHead oldHead True st2)

    SContinue ->
      case esLoopHead st of
        Just lHead -> do
          emitLn fd (strAppend "br label %" lHead)
          return (setTerminated True st)
        Nothing -> die "internal error: SContinue outside SLoop in LLVM emitter"

    SRegion cap _dst body -> do
      (cv, st1) <- loadScalar fd cap st
      emitLn fd (strConcat ["call void @fast_rt_region_enter(i64 ", cv, ")"])
      let oldHead = esLoopHead st1
      st2 <- emitStmts fd body (setLoopHead Nothing False st1)
      let term = esTerminated st2
      when (not term) $ emitLn fd "call void @fast_rt_region_exit()"
      return (setLoopHead oldHead term st2)

    SReturn op -> do
      let retTy = esCurRet st
      if isScalarMTy retTy then do
        (val, st1) <- loadScalar fd op st
        emitLn fd (strConcat ["ret ", llTy retTy, " ", val])
        return (setTerminated True st1)
      else case op of
             OVar v -> do
               let (val, st1) = freshTmp st
               emitLn fd (strConcat [val, " = load ", llTy retTy, ", ptr ", varPtr v])
               emitLn fd (strConcat ["store ", llTy retTy, " ", val, ", ptr %out"])
               emitLn fd "ret void"
               return (setTerminated True st1)
             _ -> die "internal error: non-variable aggregate return"

    STrap msg -> do
      let (sym, st1) = internMsg msg st
      emitLn fd (strConcat ["call void @fast_rt_panic(ptr ", sym, ")"])
      emitLn fd "unreachable"
      return (setTerminated True st1)

    SPanic op -> do
      (p, l, st1) <- loadStrParts fd op st
      emitLn fd (strConcat ["call void @fast_rt_panic_str(ptr ", p, ", i64 ", l, ")"])
      emitLn fd "unreachable"
      return (setTerminated True st1)

    SExit op -> do
      (c, st1) <- loadScalar fd op st
      emitLn fd (strConcat ["call void @fast_rt_exit(i64 ", c, ")"])
      emitLn fd "unreachable"
      return (setTerminated True st1)

emitSwitchAlts :: Int -> Str -> [(Int, Str, [MStmt])] -> Bool -> EmitState -> IO (Bool, EmitState)
emitSwitchAlts _  _     []               allT st = return (allT, st)
emitSwitchAlts fd lJoin ((_, l, ss):rs)  allT st = do
  emitLbl fd l
  st1 <- emitStmts fd ss (setTerminated False st)
  let t = esTerminated st1
  when (not t) $ emitLn fd (strAppend "br label %" lJoin)
  emitSwitchAlts fd lJoin rs (allT && t) st1

-- =========================================================================
-- RHS, Aggregate Fields, Calls, and Primitives Emission
-- =========================================================================

emitStoreFields :: Int -> Str -> Int -> Int -> [Operand] -> EmitState -> IO EmitState
emitStoreFields fd basePtr layIdx tag ops st0 = do
  let sty = strAppend "%L" (showInt layIdx)
      (tp, st1) = freshTmp st0
  emitLn fd (strConcat ["store ", sty, " zeroinitializer, ptr ", basePtr])
  emitLn fd (strConcat [tp, " = getelementptr inbounds ", sty, ", ptr ", basePtr, ", i32 0, i32 0"])
  emitLn fd (strConcat ["store i64 ", showInt tag, ", ptr ", tp])
  emitStoreFieldList fd basePtr layIdx tag sty (zipIdx ops) st1

emitStoreFieldList :: Int -> Str -> Int -> Int -> Str -> [(Int, Operand)] -> EmitState -> IO EmitState
emitStoreFieldList _  _       _      _   _   []              st = return st
emitStoreFieldList fd basePtr layIdx tag sty ((fIdx, op):rs) st = do
  let ft   = operandMTy op
      gIdx = fieldGepIdx (esLayouts st) layIdx tag fIdx
      (fp, st1) = freshTmp st
  emitLn fd (strConcat [fp, " = getelementptr inbounds ", sty, ", ptr ", basePtr, ", i32 0, i32 ", showInt gIdx])
  st2 <- emitStoreAnyOp fd ft op fp st1
  emitStoreFieldList fd basePtr layIdx tag sty rs st2

emitStoreAnyOp :: Int -> MTy -> Operand -> Str -> EmitState -> IO EmitState
emitStoreAnyOp fd ty op targetPtr st =
  if isScalarMTy ty then do
    (val, st1) <- loadScalar fd op st
    emitLn fd (strConcat ["store ", llTy ty, " ", val, ", ptr ", targetPtr])
    return st1
  else case op of
         OVar v -> do
           let (val, st1) = freshTmp st
           emitLn fd (strConcat [val, " = load ", llTy ty, ", ptr ", varPtr v])
           emitLn fd (strConcat ["store ", llTy ty, " ", val, ", ptr ", targetPtr])
           return st1
         _ -> die "internal error: aggregate operand must be variable"

loadAdtPtr :: Int -> MVar -> EmitState -> IO (Int, Str, EmitState)
loadAdtPtr fd v st =
  case mvTy v of
    MData layIdx -> return (layIdx, varPtr v, st)
    MBox  layIdx -> do
      let (p, st1) = freshTmp st
      emitLn fd (strConcat [p, " = load ptr, ptr ", varPtr v])
      return (layIdx, p, st1)
    _ -> die "internal error: loadAdtPtr on non-ADT"

emitCallArgs :: Int -> [Operand] -> EmitState -> IO ([Str], EmitState)
emitCallArgs fd ops0 st0 =
  let go []       st acc = return (reverse acc, st)
      go (op:ops) st acc =
        if isScalarMTy (operandMTy op) then do
          (val, st1) <- loadScalar fd op st
          go ops st1 (strConcat [llTy (operandMTy op), " ", val] : acc)
        else case op of
               OVar v -> go ops st (strAppend "ptr " (varPtr v) : acc)
               _      -> die "internal error: non-variable aggregate call argument"
  in go ops0 st0 []

-- Let LLVM compute the actual ABI stride, including padding in aggregate elements.
llvmStride :: Str -> Str
llvmStride ty = strConcat ["ptrtoint (ptr getelementptr (", ty, ", ptr null, i64 1) to i64)"]

listElemTy :: EmitState -> Int -> MTy
listElemTy st i =
  case listElement (nth (esLayouts st) i) of
    Just et -> et
    Nothing -> die "internal error: invalid list layout"

emitSet :: Int -> MVar -> MRhs -> EmitState -> IO EmitState
emitSet fd dst@(MVar _ (MList _) _) (RConstCell _ _) st = do
  emitLn fd (strAppend "store %fast.list zeroinitializer, ptr " (varPtr dst))
  return st
emitSet fd dst@(MVar _ (MList i) _) (RAlloc _ _ [x, xs]) st = do
  let ty = strAppend "%L" (showInt i)
      (cell, st1) = freshTmp st
      (tailPtr, st2) = freshTmp st1
  emitLn fd (strConcat [cell, " = call ptr @fast_rt_alloc(i64 ", llvmStride ty, ")"])
  st3 <- emitStoreAnyOp fd (operandMTy x) x cell st2
  emitLn fd (strConcat [tailPtr, " = getelementptr inbounds ", ty, ", ptr ", cell, ", i32 0, i32 1"])
  st4 <- emitStoreAnyOp fd (operandMTy xs) xs tailPtr st3
  storeInstr fd dst (strConcat ["insertvalue %fast.list zeroinitializer, ptr ", cell, ", 0"]) st4
emitSet fd dst (RTag op@(OVar (MVar _ (MList _) _))) st = do
  (xs, st1) <- loadScalar fd op st
  let (base, st2) = freshTmp st1
      (nonempty, st3) = freshTmp st2
  emitLn fd (strConcat [base, " = extractvalue %fast.list ", xs, ", 0"])
  emitLn fd (strConcat [nonempty, " = icmp ne ptr ", base, ", null"])
  storeInstr fd dst (strConcat ["zext i1 ", nonempty, " to i64"]) st3
emitSet fd dst (RField op@(OVar (MVar _ (MList i) _)) _ field) st = do
  (xs, st1) <- loadScalar fd op st
  if field == 0 then do
    let et = llTy (mvTy dst)
        (slot, st2) = freshTmp st1
    emitLn fd (strConcat [slot, " = extractvalue %fast.list ", xs, ", 0"])
    storeInstr fd dst (strConcat ["load ", et, ", ptr ", slot]) st2
  else
    let offset = strConcat ["ptrtoint (ptr getelementptr (%L", showInt i, ", ptr null, i32 0, i32 1) to i64)"]
        stride = llvmStride (llTy (listElemTy st i))
    in storeInstr fd dst (strConcat ["call %fast.list @fh_list_tail(%fast.list ", xs, ", i64 ", stride, ", i64 ", offset, ")"]) st1
emitSet fd dst rhs st =
  case rhs of
    RAtom op -> emitStoreAnyOp fd (mvTy dst) op (varPtr dst) st

    RPrim p ops -> emitPrim fd dst p ops st

    RCall callee ops -> do
      (argStrs, st1) <- emitCallArgs fd ops st
      if isScalarMTy (mvTy dst) then do
        let (t, st2) = freshTmp st1
        emitLn fd (strConcat [t, " = call ", llTy (mvTy dst), " @", callee, "(", strJoin ", " argStrs, ")"])
        emitLn fd (strConcat ["store ", llTy (mvTy dst), " ", t, ", ptr ", varPtr dst])
        return st2
      else do
        emitLn fd (strConcat ["call void @", callee, "(", strJoin ", " (strAppend "ptr " (varPtr dst) : argStrs), ")"])
        return st1

    RCon layIdx tag ops ->
      emitStoreFields fd (varPtr dst) layIdx tag ops st

    RAlloc layIdx tag ops -> do
      let sty = strAppend "%L" (showInt layIdx)
          (szp,  st1) = freshTmp st
          (sz,   st2) = freshTmp st1
          (cell, st3) = freshTmp st2
      emitLn fd (strConcat [szp, " = getelementptr ", sty, ", ptr null, i32 1"])
      emitLn fd (strConcat [sz, " = ptrtoint ptr ", szp, " to i64"])
      emitLn fd (strConcat [cell, " = call ptr @fast_rt_alloc(i64 ", sz, ")"])
      st4 <- emitStoreFields fd cell layIdx tag ops st3
      emitLn fd (strConcat ["store ptr ", cell, ", ptr ", varPtr dst])
      return st4

    RConstCell layIdx tag -> do
      let (sym, st1) = internConstCell layIdx tag st
      emitLn fd (strConcat ["store ptr ", sym, ", ptr ", varPtr dst])
      return st1

    RTag op ->
      case op of
        OVar v -> do
          (layIdx, basePtr, st1) <- loadAdtPtr fd v st
          let sty = strAppend "%L" (showInt layIdx)
              (tp, st2) = freshTmp st1
              (tv, st3) = freshTmp st2
          emitLn fd (strConcat [tp, " = getelementptr inbounds ", sty, ", ptr ", basePtr, ", i32 0, i32 0"])
          emitLn fd (strConcat [tv, " = load i64, ptr ", tp])
          emitLn fd (strConcat ["store i64 ", tv, ", ptr ", varPtr dst])
          return st3
        _ -> die "internal error: RTag on non-variable"

    RField op tag fIdx ->
      case op of
        OVar v -> do
          (layIdx, basePtr, st1) <- loadAdtPtr fd v st
          let sty  = strAppend "%L" (showInt layIdx)
              gIdx = fieldGepIdx (esLayouts st1) layIdx tag fIdx
              (fp, st2) = freshTmp st1
              (fv, st3) = freshTmp st2
          emitLn fd (strConcat [fp, " = getelementptr inbounds ", sty, ", ptr ", basePtr, ", i32 0, i32 ", showInt gIdx])
          emitLn fd (strConcat [fv, " = load ", llTy (mvTy dst), ", ptr ", fp])
          emitLn fd (strConcat ["store ", llTy (mvTy dst), " ", fv, ", ptr ", varPtr dst])
          return st3
        _ -> die "internal error: RField on non-variable"

emitPrim :: Int -> MVar -> Str -> [Operand] -> EmitState -> IO EmitState
emitPrim fd dst p ops st =
  if strEq p "+" then case ops of { [a, b] -> emitBinArith fd dst "add" a b st; _ -> badPrim p }
  else if strEq p "-" then case ops of { [a, b] -> emitBinArith fd dst "sub" a b st; _ -> badPrim p }
  else if strEq p "*" then case ops of { [a, b] -> emitBinArith fd dst "mul" a b st; _ -> badPrim p }
  else if strEq p "neg" then
    case ops of
      [a] -> do
        (va, st1) <- loadScalar fd a st
        let (t, st2) = freshTmp st1
        emitLn fd (strConcat [t, " = sub i64 0, ", va])
        emitLn fd (strConcat ["store i64 ", t, ", ptr ", varPtr dst])
        return st2
      _ -> badPrim p
  else if strEq p "==" then case ops of { [a, b] -> emitCmp fd dst "eq" a b st; _ -> badPrim p }
  else if strEq p "/=" then case ops of { [a, b] -> emitCmp fd dst "ne" a b st; _ -> badPrim p }
  else if strEq p "<"  then case ops of { [a, b] -> emitCmp fd dst "slt" a b st; _ -> badPrim p }
  else if strEq p "<=" then case ops of { [a, b] -> emitCmp fd dst "sle" a b st; _ -> badPrim p }
  else if strEq p ">"  then case ops of { [a, b] -> emitCmp fd dst "sgt" a b st; _ -> badPrim p }
  else if strEq p ">=" then case ops of { [a, b] -> emitCmp fd dst "sge" a b st; _ -> badPrim p }
  else if strEq p "quot" then case ops of { [a, b] -> emitQuot fd dst a b st; _ -> badPrim p }
  else if strEq p "rem"  then case ops of { [a, b] -> emitRem fd dst a b st; _ -> badPrim p }
  else if strEq p "fast.andI" then case ops of { [a, b] -> emitBinArith fd dst "and" a b st; _ -> badPrim p }
  else if strEq p "fast.orI"  then case ops of { [a, b] -> emitBinArith fd dst "or" a b st; _ -> badPrim p }
  else if strEq p "fast.xorI" then case ops of { [a, b] -> emitBinArith fd dst "xor" a b st; _ -> badPrim p }
  else if strEq p "fast.shlI" then case ops of { [a, b] -> emitShift fd dst "shl" a b st; _ -> badPrim p }
  else if strEq p "fast.shrI" then case ops of { [a, b] -> emitShift fd dst "lshr" a b st; _ -> badPrim p }
  else if strEq p "fast.decimalBits" then
    case ops of
      [width, s] -> do
        (bits, st1) <- loadScalar fd width st
        (ptr, len, st2) <- loadStrParts fd s st1
        storeInstr fd dst (strConcat ["call i64 @fast_rt_decimal_bits(i64 ", bits, ", ptr ", ptr, ", i64 ", len, ")"]) st2
      _ -> badPrim p
  else case floatPrim p of
         Just (w, op) -> emitFloatPrim fd dst w op ops st
         Nothing -> emitRtPrim fd dst p ops st

storeInstr :: Int -> MVar -> Str -> EmitState -> IO EmitState
storeInstr fd dst instr st = do
  let (t, st1) = freshTmp st
  emitLn fd (strConcat [t, " = ", instr])
  emitLn fd (strConcat ["store ", llTy (mvTy dst), " ", t, ", ptr ", varPtr dst])
  return st1

emitFloatPrim :: Int -> MVar -> FPWidth -> FPOp -> [Operand] -> EmitState -> IO EmitState
emitFloatPrim fd dst w op ops st =
  let ty = llTy (MFloat w)
      rt = strConcat ["@fast_rt_", showMTy (MFloat w), "_"]
      unary prefix suffix a = do
        (v, s) <- loadScalar fd a st
        storeInstr fd dst (strConcat [prefix, v, suffix]) s
      binary instr a b = do
        (x, s1) <- loadScalar fd a st
        (y, s2) <- loadScalar fd b s1
        storeInstr fd dst (strConcat [instr, " ", ty, " ", x, ", ", y]) s2
  in case (op, ops) of
       (FPBinary instr, [a, b]) -> binary instr a b
       (FPCompare predName, [a, b]) -> binary (strAppend "fcmp " predName) a b
       (FPNeg, [a]) -> unary (strConcat ["fneg ", ty, " "]) "" a
       (FPAbs, [a]) -> unary (strConcat ["call ", ty, " @llvm.fabs.", showMTy (MFloat w), "(", ty, " "]) ")" a
       (FPFromInt, [a]) -> unary "sitofp i64 " (strAppend " to " ty) a
       (FPConvert, [a]) ->
         let cast = case w of { F32 -> "fptrunc double "; F64 -> "fpext float " }
         in unary cast (strAppend " to " ty) a
       (FPTruncate, [a]) -> unary (strConcat ["call i64 ", rt, "truncate(", ty, " "]) ")" a
       (FPParse, [a]) -> do
         (ptr, len, s) <- loadStrParts fd a st
         storeInstr fd dst (strConcat ["call ", ty, " ", rt, "parse(ptr ", ptr, ", i64 ", len, ")"]) s
       (FPRead, [_]) -> storeInstr fd dst (strConcat ["call ", ty, " ", rt, "read()"]) st
       (FPPrint, [a, _]) -> do
         (v, s) <- loadScalar fd a st
         emitLn fd (strConcat ["call void ", rt, "print(", ty, " ", v, ")"])
         emitLn fd (strAppend "store i8 0, ptr " (varPtr dst))
         return s
       (FPShow, [a]) -> do
         (v, s) <- loadScalar fd a st
         emitLn fd (strConcat ["call void ", rt, "show(ptr ", varPtr dst, ", ", ty, " ", v, ")"])
         return s
       _ -> die "internal error: invalid floating-point primitive operands"

badPrim :: Str -> a
badPrim p = die (strAppend "internal error: unsupported primitive in LLVM backend: " p)

emitRtPrim :: Int -> MVar -> Str -> [Operand] -> EmitState -> IO EmitState
emitRtPrim fd dst p [hint, OVar xs, x] st | strEq p "fast.listSnoc" = do
  (cap, st1) <- loadScalar fd hint st
  let (slot, st2) = freshTmp st1
      stride = llvmStride (llTy (operandMTy x))
  emitLn fd (strConcat [slot, " = call ptr @fh_list_snoc(ptr ", varPtr dst, ", ptr ", varPtr xs, ", i64 ", stride, ", i64 ", cap, ")"])
  emitStoreAnyOp fd (operandMTy x) x slot st2
emitRtPrim fd dst p [OVar xs@(MVar _ (MList i) _)] st | strEq p "fast.listReverse" = do
  let stride = llvmStride (llTy (listElemTy st i))
  emitLn fd (strConcat ["call void @fast_rt_list_reverse(ptr ", varPtr dst, ", ptr ", varPtr xs, ", i64 ", stride, ")"])
  return st
emitRtPrim fd dst p [xs, i] st | strEq p "fast.packedAt" = do
  (view, st1) <- loadScalar fd xs st
  (index, st2) <- loadScalar fd i st1
  let et = llTy (mvTy dst)
      (slot, st3) = freshTmp st2
  emitLn fd (strConcat [slot, " = call ptr @fh_packed_at(%fast.list ", view, ", i64 ", index, ", i64 ", llvmStride et, ")"])
  storeInstr fd dst (strConcat ["load ", et, ", ptr ", slot]) st3
emitRtPrim fd dst p [xs] st | strEq p "fast.listSpan" = do
  (view, st1) <- loadScalar fd xs st
  let (span, st2) = freshTmp st1
  emitLn fd (strConcat [span, " = extractvalue %fast.list ", view, ", 1"])
  storeInstr fd dst (strConcat ["ashr i64 ", span, ", 1"]) st2
emitRtPrim fd dst p ops st =
  if strEq p "fast.strLen" then
    case ops of
      [s] -> do
        (_, l, st1) <- loadStrParts fd s st
        emitLn fd (strConcat ["store i64 ", l, ", ptr ", varPtr dst])
        return st1
      _ -> badPrim p
  else if strEq p "fast.strAt" then
    case ops of
      [s, idx] -> do
        (sp, sl, st1) <- loadStrParts fd s st
        (vi, st2)     <- loadScalar fd idx st1
        let (t, st3) = freshTmp st2
        emitLn fd (strConcat [t, " = call i64 @fast_rt_str_at(ptr ", sp, ", i64 ", sl, ", i64 ", vi, ")"])
        emitLn fd (strConcat ["store i64 ", t, ", ptr ", varPtr dst])
        return st3
      _ -> badPrim p
  else if strEq p "fast.strSlice" then
    case ops of
      [s, off, len] -> do
        (sp, sl, st1) <- loadStrParts fd s st
        (vo, st2)     <- loadScalar fd off st1
        (vl, st3)     <- loadScalar fd len st2
        emitLn fd (strConcat ["call void @fast_rt_str_slice(ptr ", varPtr dst, ", ptr ", sp, ", i64 ", sl, ", i64 ", vo, ", i64 ", vl, ")"])
        return st3
      _ -> badPrim p
  else if strEq p "fast.strEq" then
    case ops of
      [a, b] -> do
        (ap, al, st1) <- loadStrParts fd a st
        (bp, bl, st2) <- loadStrParts fd b st1
        let (r8, st3) = freshTmp st2
            (r1, st4) = freshTmp st3
        emitLn fd (strConcat [r8, " = call i8 @fast_rt_str_eq(ptr ", ap, ", i64 ", al, ", ptr ", bp, ", i64 ", bl, ")"])
        emitLn fd (strConcat [r1, " = icmp ne i8 ", r8, ", 0"])
        emitLn fd (strConcat ["store i1 ", r1, ", ptr ", varPtr dst])
        return st4
      _ -> badPrim p
  else if strEq p "fast.strCmp" then
    case ops of
      [a, b] -> do
        (ap, al, st1) <- loadStrParts fd a st
        (bp, bl, st2) <- loadStrParts fd b st1
        let (t, st3) = freshTmp st2
        emitLn fd (strConcat [t, " = call i64 @fast_rt_str_cmp(ptr ", ap, ", i64 ", al, ", ptr ", bp, ", i64 ", bl, ")"])
        emitLn fd (strConcat ["store i64 ", t, ", ptr ", varPtr dst])
        return st3
      _ -> badPrim p
  else if strEq p "fast.strAppend" then
    case ops of
      [a, b] -> do
        (ap, al, st1) <- loadStrParts fd a st
        (bp, bl, st2) <- loadStrParts fd b st1
        emitLn fd (strConcat ["call void @fast_rt_str_append(ptr ", varPtr dst, ", ptr ", ap, ", i64 ", al, ", ptr ", bp, ", i64 ", bl, ")"])
        return st2
      _ -> badPrim p
  else if strEq p "fast.showInt" then
    case ops of
      [n] -> do
        (vn, st1) <- loadScalar fd n st
        emitLn fd (strConcat ["call void @fast_rt_show_int(ptr ", varPtr dst, ", i64 ", vn, ")"])
        return st1
      _ -> badPrim p
  else if strEq p "fast.strAlloc" then
    case ops of
      [n] -> do
        (vn, st1) <- loadScalar fd n st
        emitLn fd (strConcat ["call void @fast_rt_str_alloc(ptr ", varPtr dst, ", i64 ", vn, ")"])
        return st1
      _ -> badPrim p
  else if strEq p "fast.strPoke" then
    case ops of
      [s, idx, ch] -> do
        (sv, st1) <- loadScalar fd s st
        let (sp, st2) = freshTmp st1
            (sl, st3) = freshTmp st2
        emitLn fd (strConcat [sp, " = extractvalue { ptr, i64 } ", sv, ", 0"])
        emitLn fd (strConcat [sl, " = extractvalue { ptr, i64 } ", sv, ", 1"])
        (vi, st4) <- loadScalar fd idx st3
        (vc, st5) <- loadScalar fd ch st4
        emitLn fd (strConcat ["call void @fast_rt_str_poke(ptr ", sp, ", i64 ", sl, ", i64 ", vi, ", i64 ", vc, ")"])
        emitLn fd (strConcat ["store { ptr, i64 } ", sv, ", ptr ", varPtr dst])
        return st5
      _ -> badPrim p
  else if strEq p "fast.strCopy" then
    case ops of
      [d, off, s] -> do
        (dv, st1) <- loadScalar fd d st
        let (dp, st2) = freshTmp st1
            (dl, st3) = freshTmp st2
        emitLn fd (strConcat [dp, " = extractvalue { ptr, i64 } ", dv, ", 0"])
        emitLn fd (strConcat [dl, " = extractvalue { ptr, i64 } ", dv, ", 1"])
        (vo, st4)     <- loadScalar fd off st3
        (sp, sl, st5) <- loadStrParts fd s st4
        emitLn fd (strConcat ["call void @fast_rt_str_copy(ptr ", dp, ", i64 ", dl, ", i64 ", vo, ", ptr ", sp, ", i64 ", sl, ")"])
        emitLn fd (strConcat ["store { ptr, i64 } ", dv, ", ptr ", varPtr dst])
        return st5
      _ -> badPrim p
  else emitIoAndRefPrim fd dst p ops st

emitIoAndRefPrim :: Int -> MVar -> Str -> [Operand] -> EmitState -> IO EmitState
emitIoAndRefPrim fd dst p ops st =
  if strEq p "fast.printInt" then
    case ops of
      [n, _] -> do
        (vn, st1) <- loadScalar fd n st
        emitLn fd (strConcat ["call void @fast_rt_print_int(i64 ", vn, ")"])
        emitLn fd (strAppend "store i8 0, ptr " (varPtr dst))
        return st1
      _ -> badPrim p
  else if strEq p "fast.readInt" then
    case ops of
      [_] -> do
        let (t, st1) = freshTmp st
        emitLn fd (strAppend t " = call i64 @fast_rt_read_int()")
        emitLn fd (strConcat ["store i64 ", t, ", ptr ", varPtr dst])
        return st1
      _ -> badPrim p
  else if strEq p "fast.putStr" then
    case ops of
      [fh, s, _] -> do
        (vfd, st1)    <- loadScalar fd fh st
        (sp, sl, st2) <- loadStrParts fd s st1
        emitLn fd (strConcat ["call void @fast_rt_put_str(i64 ", vfd, ", ptr ", sp, ", i64 ", sl, ")"])
        emitLn fd (strAppend "store i8 0, ptr " (varPtr dst))
        return st2
      _ -> badPrim p
  else if strEq p "fast.putInt" then
    case ops of
      [fh, n, _] -> do
        (vfd, st1) <- loadScalar fd fh st
        (vn,  st2) <- loadScalar fd n st1
        emitLn fd (strConcat ["call void @fast_rt_put_int(i64 ", vfd, ", i64 ", vn, ")"])
        emitLn fd (strAppend "store i8 0, ptr " (varPtr dst))
        return st2
      _ -> badPrim p
  else if strEq p "fast.putChar" then
    case ops of
      [fh, c, _] -> do
        (vfd, st1) <- loadScalar fd fh st
        (vc,  st2) <- loadScalar fd c st1
        emitLn fd (strConcat ["call void @fast_rt_put_char(i64 ", vfd, ", i64 ", vc, ")"])
        emitLn fd (strAppend "store i8 0, ptr " (varPtr dst))
        return st2
      _ -> badPrim p
  else if strEq p "fast.flush" then
    case ops of
      [_] -> do
        emitLn fd "call void @fast_rt_flush()"
        emitLn fd (strAppend "store i8 0, ptr " (varPtr dst))
        return st
      _ -> badPrim p
  else if strEq p "fast.openOut" then
    case ops of
      [s, _] -> do
        (sp, sl, st1) <- loadStrParts fd s st
        let (t, st2) = freshTmp st1
        emitLn fd (strConcat [t, " = call i64 @fast_rt_open_out(ptr ", sp, ", i64 ", sl, ")"])
        emitLn fd (strConcat ["store i64 ", t, ", ptr ", varPtr dst])
        return st2
      _ -> badPrim p
  else if strEq p "fast.close" then
    case ops of
      [fh, _] -> do
        (vfd, st1) <- loadScalar fd fh st
        emitLn fd (strConcat ["call void @fast_rt_close(i64 ", vfd, ")"])
        emitLn fd (strAppend "store i8 0, ptr " (varPtr dst))
        return st1
      _ -> badPrim p
  else if strEq p "fast.fileExists" then
    case ops of
      [s, _] -> do
        (sp, sl, st1) <- loadStrParts fd s st
        let (r8, st2) = freshTmp st1
            (r1, st3) = freshTmp st2
        emitLn fd (strConcat [r8, " = call i8 @fast_rt_file_exists(ptr ", sp, ", i64 ", sl, ")"])
        emitLn fd (strConcat [r1, " = icmp ne i8 ", r8, ", 0"])
        emitLn fd (strConcat ["store i1 ", r1, ", ptr ", varPtr dst])
        return st3
      _ -> badPrim p
  else if strEq p "fast.readFile" then
    case ops of
      [s, _] -> do
        (sp, sl, st1) <- loadStrParts fd s st
        emitLn fd (strConcat ["call void @fast_rt_read_file(ptr ", varPtr dst, ", ptr ", sp, ", i64 ", sl, ")"])
        return st1
      _ -> badPrim p
  else if strEq p "fast.argCount" || strEq p "fast.hostPlatform" then
    case ops of
      [_] -> do
        let (t, st1) = freshTmp st
        let fn = if strEq p "fast.argCount" then "@fast_rt_arg_count()" else "@fast_rt_host_platform()"
        emitLn fd (strConcat [t, " = call i64 ", fn])
        emitLn fd (strConcat ["store i64 ", t, ", ptr ", varPtr dst])
        return st1
      _ -> badPrim p
  else if strEq p "fast.argAt" then
    case ops of
      [idx, _] -> do
        (vi, st1) <- loadScalar fd idx st
        emitLn fd (strConcat ["call void @fast_rt_arg_at(ptr ", varPtr dst, ", i64 ", vi, ")"])
        return st1
      _ -> badPrim p
  else if strEq p "fast.envHas" then
    case ops of
      [s, _] -> do
        (sp, sl, st1) <- loadStrParts fd s st
        let (r8, st2) = freshTmp st1
            (r1, st3) = freshTmp st2
        emitLn fd (strConcat [r8, " = call i8 @fast_rt_env_has(ptr ", sp, ", i64 ", sl, ")"])
        emitLn fd (strConcat [r1, " = icmp ne i8 ", r8, ", 0"])
        emitLn fd (strConcat ["store i1 ", r1, ", ptr ", varPtr dst])
        return st3
      _ -> badPrim p
  else if strEq p "fast.envGet" then
    case ops of
      [s, _] -> do
        (sp, sl, st1) <- loadStrParts fd s st
        emitLn fd (strConcat ["call void @fast_rt_env_get(ptr ", varPtr dst, ", ptr ", sp, ", i64 ", sl, ")"])
        return st1
      _ -> badPrim p
  else if strEq p "fast.procReset" then
    case ops of
      [_] -> do
        emitLn fd "call void @fast_rt_proc_reset()"
        emitLn fd (strAppend "store i8 0, ptr " (varPtr dst))
        return st
      _ -> badPrim p
  else if strEq p "fast.procArg" then
    case ops of
      [s, _] -> do
        (sp, sl, st1) <- loadStrParts fd s st
        emitLn fd (strConcat ["call void @fast_rt_proc_arg(ptr ", sp, ", i64 ", sl, ")"])
        emitLn fd (strAppend "store i8 0, ptr " (varPtr dst))
        return st1
      _ -> badPrim p
  else if strEq p "fast.procRun" then
    case ops of
      [_] -> do
        let (t, st1) = freshTmp st
        emitLn fd (strAppend t " = call i64 @fast_rt_proc_run()")
        emitLn fd (strConcat ["store i64 ", t, ", ptr ", varPtr dst])
        return st1
      _ -> badPrim p
  else if strEq p "fast.newRef" then
    case ops of
      [valOp, _] -> do
        let elemTy = operandMTy valOp
            etStr  = llTy elemTy
            (szp, st1) = freshTmp st
            (sz,  st2) = freshTmp st1
            (ptr, st3) = freshTmp st2
        emitLn fd (strConcat [szp, " = getelementptr ", etStr, ", ptr null, i32 1"])
        emitLn fd (strConcat [sz, " = ptrtoint ptr ", szp, " to i64"])
        emitLn fd (strConcat [ptr, " = call ptr @fast_rt_alloc(i64 ", sz, ")"])
        st4 <- emitStoreAnyOp fd elemTy valOp ptr st3
        emitLn fd (strConcat ["store ptr ", ptr, ", ptr ", varPtr dst])
        return st4
      _ -> badPrim p
  else if strEq p "fast.readRef" then
    case ops of
      [refOp, _] -> do
        (rp, st1) <- loadScalar fd refOp st
        let elemTy = mvTy dst
            (val, st2) = freshTmp st1
        emitLn fd (strConcat [val, " = load ", llTy elemTy, ", ptr ", rp])
        emitLn fd (strConcat ["store ", llTy elemTy, " ", val, ", ptr ", varPtr dst])
        return st2
      _ -> badPrim p
  else if strEq p "fast.writeRef" then
    case ops of
      [refOp, valOp, _] -> do
        (rp, st1) <- loadScalar fd refOp st
        st2 <- emitStoreAnyOp fd (operandMTy valOp) valOp rp st1
        emitLn fd (strAppend "store i8 0, ptr " (varPtr dst))
        return st2
      _ -> badPrim p
  else badPrim p

emitBinArith :: Int -> MVar -> Str -> Operand -> Operand -> EmitState -> IO EmitState
emitBinArith fd dst op a b st = do
  (va, st1) <- loadScalar fd a st
  (vb, st2) <- loadScalar fd b st1
  let (t, st3) = freshTmp st2
  emitLn fd (strConcat [t, " = ", op, " i64 ", va, ", ", vb])
  emitLn fd (strConcat ["store i64 ", t, ", ptr ", varPtr dst])
  return st3

emitShift :: Int -> MVar -> Str -> Operand -> Operand -> EmitState -> IO EmitState
emitShift fd dst op a b st = do
  (va, st1) <- loadScalar fd a st
  (vb, st2) <- loadScalar fd b st1
  let (m, st3) = freshTmp st2
      (t, st4) = freshTmp st3
  emitLn fd (strConcat [m, " = and i64 ", vb, ", 63"])
  emitLn fd (strConcat [t, " = ", op, " i64 ", va, ", ", m])
  emitLn fd (strConcat ["store i64 ", t, ", ptr ", varPtr dst])
  return st4

emitCmp :: Int -> MVar -> Str -> Operand -> Operand -> EmitState -> IO EmitState
emitCmp fd dst predName a b st = do
  (va, st1) <- loadScalar fd a st
  (vb, st2) <- loadScalar fd b st1
  let (t, st3) = freshTmp st2
  emitLn fd (strConcat [t, " = icmp ", predName, " i64 ", va, ", ", vb])
  emitLn fd (strConcat ["store i1 ", t, ", ptr ", varPtr dst])
  return st3

emitQuot :: Int -> MVar -> Operand -> Operand -> EmitState -> IO EmitState
emitQuot fd dst a b st = do
  (va, st1) <- loadScalar fd a st
  (vb, st2) <- loadScalar fd b st1
  let (isZero, st3)  = freshTmp st2
      (lDz,    st4)  = freshLabel "quot_dz" st3
      (lChk,   st5)  = freshLabel "quot_chk" st4
      (lOvf,   st6)  = freshLabel "quot_ovf" st5
      (lOk,    st7)  = freshLabel "quot_ok" st6
      (msgDz,  st8)  = internMsg "divide by zero" st7
      (msgOvf, st9)  = internMsg "arithmetic overflow" st8
      (isMin,  st10) = freshTmp st9
      (isNeg1, st11) = freshTmp st10
      (isOvf,  st12) = freshTmp st11
      (q,      st13) = freshTmp st12
  emitLn fd (strConcat [isZero, " = icmp eq i64 ", vb, ", 0"])
  emitLn fd (strConcat ["br i1 ", isZero, ", label %", lDz, ", label %", lChk])
  emitLbl fd lDz
  emitLn fd (strConcat ["call void @fast_rt_panic(ptr ", msgDz, ")"])
  emitLn fd "unreachable"
  emitLbl fd lChk
  emitLn fd (strConcat [isMin, " = icmp eq i64 ", va, ", -9223372036854775808"])
  emitLn fd (strConcat [isNeg1, " = icmp eq i64 ", vb, ", -1"])
  emitLn fd (strConcat [isOvf, " = and i1 ", isMin, ", ", isNeg1])
  emitLn fd (strConcat ["br i1 ", isOvf, ", label %", lOvf, ", label %", lOk])
  emitLbl fd lOvf
  emitLn fd (strConcat ["call void @fast_rt_panic(ptr ", msgOvf, ")"])
  emitLn fd "unreachable"
  emitLbl fd lOk
  emitLn fd (strConcat [q, " = sdiv i64 ", va, ", ", vb])
  emitLn fd (strConcat ["store i64 ", q, ", ptr ", varPtr dst])
  return st13

emitRem :: Int -> MVar -> Operand -> Operand -> EmitState -> IO EmitState
emitRem fd dst a b st = do
  (va, st1) <- loadScalar fd a st
  (vb, st2) <- loadScalar fd b st1
  let (isZero, st3) = freshTmp st2
      (lDz,    st4) = freshLabel "rem_dz" st3
      (lChk,   st5) = freshLabel "rem_chk" st4
      (lNeg1,  st6) = freshLabel "rem_neg1" st5
      (lDo,    st7) = freshLabel "rem_do" st6
      (lDone,  st8) = freshLabel "rem_done" st7
      (msgDz,  st9) = internMsg "divide by zero" st8
      (isNeg1, st10) = freshTmp st9
      (r,      st11) = freshTmp st10
  emitLn fd (strConcat [isZero, " = icmp eq i64 ", vb, ", 0"])
  emitLn fd (strConcat ["br i1 ", isZero, ", label %", lDz, ", label %", lChk])
  emitLbl fd lDz
  emitLn fd (strConcat ["call void @fast_rt_panic(ptr ", msgDz, ")"])
  emitLn fd "unreachable"
  emitLbl fd lChk
  emitLn fd (strConcat [isNeg1, " = icmp eq i64 ", vb, ", -1"])
  emitLn fd (strConcat ["br i1 ", isNeg1, ", label %", lNeg1, ", label %", lDo])
  emitLbl fd lNeg1
  emitLn fd (strAppend "store i64 0, ptr " (varPtr dst))
  emitLn fd (strAppend "br label %" lDone)
  emitLbl fd lDo
  emitLn fd (strConcat [r, " = srem i64 ", va, ", ", vb])
  emitLn fd (strConcat ["store i64 ", r, ", ptr ", varPtr dst])
  emitLn fd (strAppend "br label %" lDone)
  emitLbl fd lDone
  return st11
