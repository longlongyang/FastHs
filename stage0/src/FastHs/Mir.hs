module FastHs.Mir(
  Storage(..),
  MVar(..),
  Operand(..),
  Rhs(..),
  Stmt(..),
  MFun(..),
  MProg(..),
  operandMTy,
  rhsOperands,
  collectLocals,
  funFrameBytes,
  lowerProgram,
  showMProg,
  ) where
import Data.List(intercalate)
import MicroHs.Error(mhsError)
import MicroHs.State
import FastHs.Ty
import FastHs.Spec

data Storage
  = SReg
  | SSlot
  | SParamVal
  | SParamRef
  deriving (Eq, Show)

data MVar = MVar {
  mvName :: String,
  mvTy   :: MTy,
  mvSt   :: Storage
  } deriving (Eq, Show)

data Operand
  = OVar MVar
  | OInt Integer
  | OBool Bool
  | OUnit
  | OStr String
  deriving (Eq, Show)

data Rhs
  = RAtom Operand
  | RPrim String [Operand]
  | RCall String [Operand]
  | RCon Int Int [Operand]
  | RAlloc Int Int [Operand]
  | RConstCell Int Int
  | RField Operand Int Int
  | RTag Operand
  deriving (Eq, Show)

data Stmt
  = SSet MVar Rhs
  | SIf Operand [Stmt] [Stmt]
  | SSwitch Operand [(Int, [Stmt])] [Stmt]
  | SLoop [Stmt]
  | SContinue
  | SRegion Operand MVar [Stmt]
  | SReturn Operand
  | STrap String
  | SPanic Operand
  | SExit Operand
  deriving (Eq, Show)

data MFun = MFun {
  mfName     :: String,
  mfParams   :: [MVar],
  mfRet      :: MTy,
  mfInRegion :: Bool,
  mfBody     :: [Stmt]
  } deriving (Eq, Show)

data MProg = MProg {
  mpLayouts :: [Layout],
  mpFuns    :: [MFun],
  mpMain    :: String
  } deriving (Eq, Show)

operandMTy :: Operand -> MTy
operandMTy (OVar v)  = mvTy v
operandMTy (OInt _)  = MInt
operandMTy (OBool _) = MBool
operandMTy OUnit     = MUnit
operandMTy (OStr _)  = MStr

rhsOperands :: Rhs -> [Operand]
rhsOperands (RAtom op)        = [op]
rhsOperands (RPrim _ ops)     = ops
rhsOperands (RCall _ ops)     = ops
rhsOperands (RCon _ _ ops)    = ops
rhsOperands (RAlloc _ _ ops)  = ops
rhsOperands (RConstCell _ _)  = []
rhsOperands (RField op _ _)   = [op]
rhsOperands (RTag op)         = [op]

collectLocals :: [Stmt] -> [MVar]
collectLocals = dedup . goStmts
  where
    goStmts = concatMap go
    go (SSet v _)          = [v | mvSt v == SReg || mvSt v == SSlot]
    go (SIf _ t e)         = goStmts t ++ goStmts e
    go (SSwitch _ as d)    = concatMap (goStmts . snd) as ++ goStmts d
    go (SLoop ss)          = goStmts ss
    go SContinue           = []
    go (SRegion _ dst ss)  = [dst | mvSt dst == SReg || mvSt dst == SSlot] ++ goStmts ss
    go (SReturn _)         = []
    go (STrap _)           = []
    go (SPanic _)          = []
    go (SExit _)           = []
    dedup [] = []
    dedup (v:vs) = v : dedup (filter (\u -> mvName u /= mvName v) vs)

funFrameBytes :: [Layout] -> MFun -> Int
funFrameBytes layouts fn =
  sum [ mtySize layouts (mvTy v) | v <- collectLocals (mfBody fn) ]

-- Lowering from first-order IR to MIR
type LowerM a = State Int a

data Dest = DVar MVar | DRet
type LoopInfo = Maybe (String, [MVar])

lowerProgram :: FProg -> MProg
lowerProgram prog =
  MProg {
    mpLayouts = fpLayouts prog,
    mpFuns    = map lowerFun (fpFuns prog),
    mpMain    = fpMain prog
    }

hasTailSelfCall :: String -> FExp -> Bool
hasTailSelfCall self e =
  case e of
    FCall fn _      -> fn == self
    FLet _ _ b      -> hasTailSelfCall self b
    FIf _ t f       -> hasTailSelfCall self t || hasTailSelfCall self f
    FCase _ alts md -> any (\(_, _, b) -> hasTailSelfCall self b) alts || maybe False (hasTailSelfCall self) md
    _               -> False

lowerFun :: FFun -> MFun
lowerFun fn =
  let params = [ MVar n t (if isScalarMTy t then SParamVal else SParamRef) | (n, t) <- ffParams fn ]
      canLoop = all (isScalarMTy . mvTy) params && hasTailSelfCall (ffName fn) (ffBody fn)
      body =
        if canLoop
        then
          let loopVars = [ MVar ("lp_" ++ mvName p) (mvTy p) SReg | p <- params ]
              initStmts = [ SSet lv (RAtom (OVar p)) | (lv, p) <- zip loopVars params ]
              vmap0 = [ (mvName p, lv) | (p, lv) <- zip params loopVars ]
              loopBody = evalState (lowerExp (Just (ffName fn, loopVars)) (ffRet fn) vmap0 DRet (ffBody fn)) 0
          in initStmts ++ [SLoop loopBody]
        else
          let vmap0 = [ (mvName p, p) | p <- params ]
          in evalState (lowerExp Nothing (ffRet fn) vmap0 DRet (ffBody fn)) 0
  in MFun {
       mfName     = ffName fn,
       mfParams   = params,
       mfRet      = ffRet fn,
       mfInRegion = ffInRegion fn,
       mfBody     = body
       }

freshMVar :: String -> MTy -> Storage -> LowerM MVar
freshMVar pfx ty st = do
  n <- get
  put (n + 1)
  return (MVar (pfx ++ "_" ++ show n) ty st)

localStorage :: MTy -> Storage
localStorage t = if isScalarMTy t then SReg else SSlot

lookupMVar :: [(String, MVar)] -> String -> MVar
lookupMVar vmap n =
  case lookup n vmap of
    Just v  -> v
    Nothing -> mhsError ("internal error: unbound variable in MIR lowering: " ++ n)

lowerAtom :: [(String, MVar)] -> Atom -> Operand
lowerAtom vmap (AVar (n, _)) = OVar (lookupMVar vmap n)
lowerAtom _    (AInt k)      = OInt k
lowerAtom _    (ABool b)     = OBool b
lowerAtom _    AUnit         = OUnit
lowerAtom _    (AStr s)      = OStr s

stmtsTerminate :: [Stmt] -> Bool
stmtsTerminate [] = False
stmtsTerminate ss = stmtTerminates (last ss)

stmtTerminates :: Stmt -> Bool
stmtTerminates (SReturn _)       = True
stmtTerminates (STrap _)         = True
stmtTerminates (SPanic _)        = True
stmtTerminates (SExit _)         = True
stmtTerminates SContinue         = True
stmtTerminates (SLoop _)         = True
stmtTerminates (SRegion _ _ ss)  = stmtsTerminate ss
stmtTerminates (SIf _ t e)       = stmtsTerminate t && stmtsTerminate e
stmtTerminates (SSwitch _ as d)  = all (stmtsTerminate . snd) as && stmtsTerminate d
stmtTerminates (SSet _ _)        = False

emitRhs :: MTy -> Dest -> Rhs -> LowerM [Stmt]
emitRhs _     (DVar v) rhs = return [SSet v rhs]
emitRhs retTy DRet     rhs = do
  tmp <- freshMVar "ret" retTy (localStorage retTy)
  return [SSet tmp rhs, SReturn (OVar tmp)]

lowerExp :: LoopInfo -> MTy -> [(String, MVar)] -> Dest -> FExp -> LowerM [Stmt]
lowerExp loopInfo retTy vmap dest fexp =
  case fexp of
    FAtom a ->
      let op = lowerAtom vmap a
      in case dest of
           DVar v -> return [SSet v (RAtom op)]
           DRet   -> return [SReturn op]
    FCall fn args ->
      case (dest, loopInfo) of
        (DRet, Just (selfName, loopVars)) | fn == selfName -> do
          let ops = map (lowerAtom vmap) args
          tmps <- mapM (\lv -> freshMVar "tco" (mvTy lv) SReg) loopVars
          let evalTmps   = [ SSet t (RAtom op) | (t, op) <- zip tmps ops ]
              updateVars = [ SSet lv (RAtom (OVar t)) | (lv, t) <- zip loopVars tmps ]
          return (evalTmps ++ updateVars ++ [SContinue])
        _ ->
          emitRhs retTy dest (RCall fn (map (lowerAtom vmap) args))
    FPrim p args ->
      emitRhs retTy dest (RPrim p (map (lowerAtom vmap) args))
    FCon (MData layIdx) tag args ->
      emitRhs retTy dest (RCon layIdx tag (map (lowerAtom vmap) args))
    FCon t _ _ ->
      mhsError ("internal error: FCon with non-data type " ++ showMTy t)
    FAlloc (MBox layIdx) tag args ->
      emitRhs retTy dest (RAlloc layIdx tag (map (lowerAtom vmap) args))
    FAlloc t _ _ ->
      mhsError ("internal error: FAlloc with non-boxed type " ++ showMTy t)
    FConstCell (MBox layIdx) tag ->
      emitRhs retTy dest (RConstCell layIdx tag)
    FConstCell t _ ->
      mhsError ("internal error: FConstCell with non-boxed type " ++ showMTy t)
    FRegion cap body ->
      let opCap = lowerAtom vmap cap
      in case dest of
           DVar v -> do
             bs <- lowerExp Nothing retTy vmap (DVar v) body
             return [SRegion opCap v bs]
           DRet -> do
             tmp <- freshMVar "reg_ret" retTy (localStorage retTy)
             bs  <- lowerExp Nothing retTy vmap (DVar tmp) body
             if stmtsTerminate bs
               then return [SRegion opCap tmp bs]
               else return [SRegion opCap tmp bs, SReturn (OVar tmp)]
    FLet (vn, vt) rhs body -> do
      let mv = MVar vn vt (localStorage vt)
      s1 <- lowerExp loopInfo retTy vmap (DVar mv) rhs
      if stmtsTerminate s1
        then return s1
        else do
          s2 <- lowerExp loopInfo retTy ((vn, mv) : vmap) dest body
          return (s1 ++ s2)
    FIf c t e -> do
      st <- lowerExp loopInfo retTy vmap dest t
      se <- lowerExp loopInfo retTy vmap dest e
      return [SIf (lowerAtom vmap c) st se]
    FCase a alts mdef -> do
      let opA = lowerAtom vmap a
      tagVar <- freshMVar "tag" MInt SReg
      alts' <- mapM (lowerAlt loopInfo retTy vmap dest opA) alts
      defStmts <- case mdef of
                    Just d  -> lowerExp loopInfo retTy vmap dest d
                    Nothing -> return [STrap "impossible constructor tag"]
      return [SSet tagVar (RTag opA), SSwitch (OVar tagVar) alts' defStmts]
    FTrap msg ->
      return [STrap msg]
    FPanic a ->
      return [SPanic (lowerAtom vmap a)]
    FExit a ->
      return [SExit (lowerAtom vmap a)]

lowerAlt :: LoopInfo -> MTy -> [(String, MVar)] -> Dest -> Operand -> (Int, [FVar], FExp) -> LowerM (Int, [Stmt])
lowerAlt loopInfo retTy vmap dest opA (tag, fvars, body) = do
  let mvs = [ MVar fn ft (localStorage ft) | (fn, ft) <- fvars ]
      extracts = [ SSet mv (RField opA tag idx) | (idx, mv) <- zip [0 :: Int ..] mvs ]
      vmap' = [ (mvName mv, mv) | mv <- mvs ] ++ vmap
  bodyStmts <- lowerExp loopInfo retTy vmap' dest body
  return (tag, extracts ++ bodyStmts)

-- Pretty-printer for --dump-mir
showStorage :: Storage -> String
showStorage SReg      = "reg"
showStorage SSlot     = "slot"
showStorage SParamVal = "param_val"
showStorage SParamRef = "param_ref"

showMVar :: MVar -> String
showMVar v = mvName v ++ ":" ++ showMTy (mvTy v) ++ "@" ++ showStorage (mvSt v)

showOperand :: Operand -> String
showOperand (OVar v)  = mvName v
showOperand (OInt k)  = show k
showOperand (OBool b) = if b then "true" else "false"
showOperand OUnit     = "()"
showOperand (OStr s)  = show s

showRhs :: Rhs -> String
showRhs (RAtom op)        = showOperand op
showRhs (RPrim p ops)     = "prim[" ++ p ++ "](" ++ intercalate ", " (map showOperand ops) ++ ")"
showRhs (RCall f ops)     = "call " ++ f ++ "(" ++ intercalate ", " (map showOperand ops) ++ ")"
showRhs (RCon l tag ops)  = "con L" ++ show l ++ "#" ++ show tag ++ "(" ++ intercalate ", " (map showOperand ops) ++ ")"
showRhs (RAlloc l tag ops)= "alloc L" ++ show l ++ "#" ++ show tag ++ "(" ++ intercalate ", " (map showOperand ops) ++ ")"
showRhs (RConstCell l t)  = "const_cell L" ++ show l ++ "#" ++ show t
showRhs (RField op t idx) = "field(" ++ showOperand op ++ ", tag=" ++ show t ++ ", idx=" ++ show idx ++ ")"
showRhs (RTag op)         = "tag(" ++ showOperand op ++ ")"

showStmts :: Int -> [Stmt] -> String
showStmts ind = concatMap (showStmt ind)

showStmt :: Int -> Stmt -> String
showStmt ind stmt =
  let pad = replicate ind ' '
  in case stmt of
       SSet v rhs -> pad ++ showMVar v ++ " = " ++ showRhs rhs ++ "\n"
       SIf c t e ->
         pad ++ "if " ++ showOperand c ++ " {\n"
         ++ showStmts (ind + 2) t
         ++ pad ++ "} else {\n"
         ++ showStmts (ind + 2) e
         ++ pad ++ "}\n"
       SSwitch s alts def ->
         pad ++ "switch " ++ showOperand s ++ " {\n"
         ++ concat [ replicate (ind + 2) ' ' ++ "case " ++ show tag ++ ":\n" ++ showStmts (ind + 4) ss
                   | (tag, ss) <- alts ]
         ++ replicate (ind + 2) ' ' ++ "default:\n" ++ showStmts (ind + 4) def
         ++ pad ++ "}\n"
       SLoop ss ->
         pad ++ "loop {\n"
         ++ showStmts (ind + 2) ss
         ++ pad ++ "}\n"
       SContinue -> pad ++ "continue\n"
       SRegion cap dst ss ->
         pad ++ showMVar dst ++ " = region(" ++ showOperand cap ++ ") {\n"
         ++ showStmts (ind + 2) ss
         ++ pad ++ "}\n"
       SReturn op -> pad ++ "return " ++ showOperand op ++ "\n"
       STrap msg  -> pad ++ "trap " ++ show msg ++ "\n"
       SPanic op  -> pad ++ "panic " ++ showOperand op ++ "\n"
       SExit op   -> pad ++ "exit " ++ showOperand op ++ "\n"

showMProg :: MProg -> String
showMProg prog =
  "=== MIR Layouts ===\n"
  ++ concat [ "L" ++ show i ++ (if lyBoxed ly then " [boxed] " else " [val] ")
              ++ "(" ++ lyName ly ++ ", " ++ show (layoutSize (mpLayouts prog) i) ++ " bytes) = "
              ++ intercalate " | " [ c ++ "(" ++ intercalate ", " (map showMTy fs) ++ ")" | (c, fs) <- lyCons ly ]
              ++ "\n"
            | (i, ly) <- zip [0 :: Int ..] (mpLayouts prog) ]
  ++ "\n=== MIR Entry: " ++ mpMain prog ++ " ===\n\n"
  ++ concatMap (showMFun (mpLayouts prog)) (mpFuns prog)

showMFun :: [Layout] -> MFun -> String
showMFun layouts fn =
  "fn " ++ mfName fn ++ (if mfInRegion fn then " [region]" else "")
  ++ "(" ++ intercalate ", " (map showMVar (mfParams fn))
  ++ ") -> " ++ showMTy (mfRet fn)
  ++ "  [frame=" ++ show (funFrameBytes layouts fn) ++ " bytes] {\n"
  ++ showStmts 2 (mfBody fn)
  ++ "}\n\n"
