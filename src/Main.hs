module Main where
import Fhs.Util
import Fhs.StrMap
import Fhs.Lexer
import Fhs.Layout
import Fhs.Syntax
import Fhs.Parser
import Fhs.Loader
import Fhs.Rename
import Fhs.Types
import Fhs.Desugar
import Fhs.Infer
import Fhs.Spec
import Fhs.Mir
import Fhs.MirCheck
import Fhs.LLVM

-- Opts: (incDirs, outPath, optLevel, onlyLL, maxFrame, poolSize, dumpToks, dumpAst, dumpCore, dumpFirst, dumpMir, selfTest, target)
data Opts = Opts [Str] (Maybe Str) Int Bool Int (Maybe Int) Bool Bool Bool Bool Bool Bool (Maybe Str)

defaultOpts :: Opts
defaultOpts = Opts [] Nothing 2 False 65536 Nothing False False False False False False Nothing

usage :: Str
usage = "usage: fhs [-iDIR]... [-o OUT] [-O0|-O1|-O2] [-S] [--max-frame=N] [--pool=BYTES] [--dump-tokens|--dump-ast|--dump-core|--dump-first|--dump-mir] [--selftest-mircheck] FILE.hs|Module"

parseArgs :: [Str] -> Opts -> Opts
parseArgs [] o = o
parseArgs (a : rest) o@(Opts incs out lvl onlyLL mf pool dTok dAst dCore dFirst dMir st tgt) =
  if strEq a "-o" then
    case rest of
      (p : rest2) -> parseArgs rest2 (Opts incs (Just p) lvl onlyLL mf pool dTok dAst dCore dFirst dMir st tgt)
      []          -> die "missing argument after -o"
  else if strEq a "-O0" then parseArgs rest (Opts incs out 0 onlyLL mf pool dTok dAst dCore dFirst dMir st tgt)
  else if strEq a "-O1" then parseArgs rest (Opts incs out 1 onlyLL mf pool dTok dAst dCore dFirst dMir st tgt)
  else if strEq a "-O2" then parseArgs rest (Opts incs out 2 onlyLL mf pool dTok dAst dCore dFirst dMir st tgt)
  else if strEq a "-S"  then parseArgs rest (Opts incs out lvl True mf pool dTok dAst dCore dFirst dMir st tgt)
  else if strEq a "--dump-tokens" then parseArgs rest (Opts incs out lvl onlyLL mf pool True dAst dCore dFirst dMir st tgt)
  else if strEq a "--dump-ast"    then parseArgs rest (Opts incs out lvl onlyLL mf pool dTok True dCore dFirst dMir st tgt)
  else if strEq a "--dump-core"   then parseArgs rest (Opts incs out lvl onlyLL mf pool dTok dAst True dFirst dMir st tgt)
  else if strEq a "--dump-first"  then parseArgs rest (Opts incs out lvl onlyLL mf pool dTok dAst dCore True dMir st tgt)
  else if strEq a "--dump-mir"    then parseArgs rest (Opts incs out lvl onlyLL mf pool dTok dAst dCore dFirst True st tgt)
  else if strEq a "--selftest-mircheck" then parseArgs rest (Opts incs out lvl onlyLL mf pool dTok dAst dCore dFirst dMir True tgt)
  else if strStartsWith "-i" a then
    let d = strDrop 2 a
    in if strNull d then parseArgs rest o
       else parseArgs rest (Opts (incs ++ [d]) out lvl onlyLL mf pool dTok dAst dCore dFirst dMir st tgt)
  else if strStartsWith "-o" a then
    parseArgs rest (Opts incs (Just (strDrop 2 a)) lvl onlyLL mf pool dTok dAst dCore dFirst dMir st tgt)
  else if strStartsWith "--max-frame=" a then
    case parseIntStr (strDrop 12 a) of
      Just n  -> parseArgs rest (Opts incs out lvl onlyLL n pool dTok dAst dCore dFirst dMir st tgt)
      Nothing -> die (strAppend "invalid --max-frame value: " a)
  else if strStartsWith "--pool=" a then
    case parseIntStr (strDrop 7 a) of
      Just n  -> parseArgs rest (Opts incs out lvl onlyLL mf (Just n) dTok dAst dCore dFirst dMir st tgt)
      Nothing -> die (strAppend "invalid --pool value: " a)
  else if strStartsWith "-" a then
    die (strAppend "unknown option: " a)
  else
    case tgt of
      Nothing -> parseArgs rest (Opts incs out lvl onlyLL mf pool dTok dAst dCore dFirst dMir st (Just a))
      Just _  -> die (strAppend "multiple input files: " a)

-- The runtime supplies the host at execution time, so all hosts emit the same IR.
primHostPlatform :: World -> Int
primHostPlatform = _primitive "fast.hostPlatform"

hostPath :: Bool -> Str -> Str
hostPath windows path =
  if windows && strIndexOf '\\' path >= 0
  then strFromChars (map (\c -> if c == '\\' then '/' else c) (strToChars path))
  else path

outputPaths :: Bool -> Str -> (Str, Str)
outputPaths windows arg =
  let ll = strEndsWith ".ll" arg
      n = strLen arg
      exe = windows && n >= 4 && strAt arg (n - 4) == '.'
            && orI (strAt arg (n - 3)) 32 == 'e' && orI (strAt arg (n - 2)) 32 == 'x'
            && orI (strAt arg (n - 1)) 32 == 'e'
      base = if ll || exe then dropExt arg else arg
  in (if ll then arg else strAppend base ".ll",
      if windows && not exe then strAppend base ".exe" else if ll then base else arg)

linkFlags :: Int -> Maybe Int -> [Str]
linkFlags host pool =
  if host == 1 then ["-Wl,-dead_strip", "-Wl,-stack_size,0x10000000"]
  else if host == 2 then ["-fms-runtime-lib=dll", "-Wl,/nodefaultlib:libcmt", "-Xlinker", "/OPT:REF", "-Xlinker", "/STACK:268435456"]
  else ["-Wl,--gc-sections"] ++
       (case pool of
          Just sz -> if host == 0 && sz >= 2147483648 then ["-mcmodel=medium", "-no-pie"] else []
          Nothing -> [])

compilePipeline :: Opts -> Str -> IO ()
compilePipeline (Opts incs out lvl onlyLL mf mPool dTok dAst dCore dFirst dMir _ _) input = do
  host <- IO primHostPlatform
  let windows = host == 2
      path = hostPath windows
      target = path input
  if dTok || dAst then do
    src <- readFile target
    let toks = applyLayout (lexSource target src)
    when dTok $ mapM_ (\t -> putStrLn (showToken t)) toks
    when dAst $ putStrLn (showModuleSummary (parseModule toks))
  else do
    mDir <- getEnv "FASTHS_DIR"
    let fastHsDir = case mDir of { Just d -> path d; Nothing -> "." }
    (mainMod, mods) <- loadProgram (map path incs) fastHsDir target
    let rmods = renameProgram mods
        tbl   = buildTables rmods
        cprog = inferAllGlobals tbl
        mainId = qualName mainMod "main"
    when dCore $ do
      putStrLn (strConcat ["core: ", mainMod, " (", showInt (length rmods), " modules, ", showInt (smSize (cpGlobals cprog)), " globals)"])
      case lookupGlobalCore cprog mainId of
        Just (Scheme tvs _ ty, e) ->
          putStrLn (strConcat [mainId, " :: ", if null tvs then "" else strConcat ["forall ", strJoin " " tvs, ". "], showTy ty, "\n", showCoreExp e])
        Nothing ->
          putStrLn (strConcat ["(no main defined in ", mainMod, ")"])
    let fprog = specializeProgram cprog mainMod
    when dFirst $ putStr (showFProg fprog)
    let mprog = lowerProgram fprog
    when dMir $ putStr (showMProg mprog)
    case checkMirProgram mf mprog of
      Left err -> die err
      Right () -> return ()
    let outArg = case out of { Just p -> path p; Nothing -> if windows then "a.exe" else "a.out" }
        (llPath, binPath) = outputPaths windows outArg
    let rtDir = pathJoin fastHsDir "rt"
    emitLLVMToFile rtDir llPath mprog
    when (not onlyLL) $ do
      cc <- getEnv "CLANG"
      let rtPath = pathJoin rtDir "fastrt.c"
          clang = case cc of { Just c -> c; Nothing -> "clang" }
          poolArgs =
            case mPool of
              Just sz -> [strConcat ["-DFAST_POOL_SIZE=", showInt sz, "ULL"]]
              Nothing -> []
          clangArgs =
            [clang, strAppend "-O" (showInt lvl), "-Wno-override-module", "-fno-stack-protector", "-fno-builtin",
             "-ffunction-sections", "-fdata-sections"]
            ++ linkFlags host mPool ++ poolArgs ++ [llPath, rtPath, "-o", binPath]
      rc <- system clangArgs
      when (rc /= 0) $
        die (strConcat ["clang failed with exit code ", showInt rc, ": ", strJoin " " clangArgs])

main :: IO ()
main = withRegion (3 * 1024 * 1024 * 1024) $ do
  args <- getArgs
  let opts@(Opts _ _ _ _ _ _ _ _ _ _ _ selfTest tgt) = parseArgs args defaultOpts
  if selfTest
    then selfTestMirCheck
    else case tgt of
      Nothing     -> die usage
      Just target -> compilePipeline opts target
