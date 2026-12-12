module Main where
import Fhs.Util
import Fhs.StrMap
import Fhs.CPP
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
import Fhs.Repl
import Fhs.Version (fastHsVersion, versionRequested)

data ReplMode
  = ReplNone
  | ReplEval
  | ReplCheck
  | ReplType Str
  | ReplKind Str
  | ReplInfo Str
  | ReplBrowse Str

-- Opts: (incDirs, cppDefs, linkExtras, outPath, optLevel, onlyLL, maxFrame, poolSize, dumpToks, dumpAst, dumpCore, dumpFirst, dumpMir, warnAll, selfTest, replMode, replLoads, replRegion, target, safe)
data Opts = Opts [Str] [(Str, Str)] [Str] (Maybe Str) Int Bool Int (Maybe Int) Bool Bool Bool Bool Bool Bool Bool ReplMode [Str] Int (Maybe Str) Bool

defaultOpts :: Opts
defaultOpts = Opts [] [] [] Nothing 2 False 65536 Nothing False False False False False False False ReplNone [] 268435456 Nothing False

usage :: Str
usage = "usage: fhs [--safe] [-iDIR]... [-DNAME[=VAL]]... [-lLIB]... [-LDIR]... [-o OUT] [-O0|-O1|-O2] [-march=native|x86-64|x86-64-v3|x86-64-v4] [-S] [-Wall] [--max-frame=N] [--pool=BYTES] [--dump-tokens|--dump-ast|--dump-core|--dump-first|--dump-mir] [--selftest-mircheck] FILE.hs|FILE.lhs|Module [EXTRA.c|EXTRA.o]..."

isLinkExtraFile :: Str -> Bool
isLinkExtraFile s =
  strEndsWith ".c" s || strEndsWith ".o" s || strEndsWith ".a" s || strEndsWith ".so" s || strEndsWith ".dylib" s

parseDefArg :: Str -> (Str, Str)
parseDefArg s =
  let eq = strIndexOf '=' s
  in if eq < 0 then (s, "1") else (strTake eq s, strDrop (eq + 1) s)

parseArgs :: [Str] -> Opts -> Opts
parseArgs [] o = o
parseArgs (a : rest) o@(Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe) =
  if strEq a "--safe" then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt True)
  else if strEq a "-o" then
    case rest of
      (p : rest2) -> parseArgs rest2 (Opts incs defs extras (Just p) lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
      []          -> die "missing argument after -o"
  else if strEq a "-O0" then parseArgs rest (Opts incs defs extras out 0 onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
  else if strEq a "-O1" then parseArgs rest (Opts incs defs extras out 1 onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
  else if strEq a "-O2" then parseArgs rest (Opts incs defs extras out 2 onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
  else if strEq a "-S"  then parseArgs rest (Opts incs defs extras out lvl True mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
  else if strEq a "-Wall" then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir True st rMode rLoads rReg tgt safe)
  else if strEq a "--dump-tokens" then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool True dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
  else if strEq a "--dump-ast"    then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok True dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
  else if strEq a "--dump-core"   then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst True dFirst dMir wAll st rMode rLoads rReg tgt safe)
  else if strEq a "--dump-first"  then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore True dMir wAll st rMode rLoads rReg tgt safe)
  else if strEq a "--dump-mir"    then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst True wAll st rMode rLoads rReg tgt safe)
  else if strEq a "--selftest-mircheck" then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll True rMode rLoads rReg tgt safe)
  else if strEq a "--repl-eval"  then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st ReplEval rLoads rReg tgt safe)
  else if strEq a "--repl-check" then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st ReplCheck rLoads rReg tgt safe)
  else if strStartsWith "--repl-type=" a then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st (ReplType (strDrop 12 a)) rLoads rReg tgt safe)
  else if strStartsWith "--repl-kind=" a then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st (ReplKind (strDrop 12 a)) rLoads rReg tgt safe)
  else if strStartsWith "--repl-info=" a then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st (ReplInfo (strDrop 12 a)) rLoads rReg tgt safe)
  else if strStartsWith "--repl-browse=" a then parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st (ReplBrowse (strDrop 14 a)) rLoads rReg tgt safe)
  else if strStartsWith "--repl-load=" a then
    let p = strDrop 12 a
    in parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode (rLoads ++ [p]) rReg tgt safe)
  else if strStartsWith "--repl-region=" a then
    case parseIntStr (strDrop 14 a) of
      Just n  -> parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads n tgt safe)
      Nothing -> die (strAppend "invalid --repl-region value: " a)
  else if strStartsWith "-i" a then
    let d = strDrop 2 a
    in if strNull d then parseArgs rest o
       else parseArgs rest (Opts (incs ++ [d]) defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
  else if strStartsWith "-D" a then
    let d = strDrop 2 a
    in if strNull d then parseArgs rest o
       else parseArgs rest (Opts incs (defs ++ [parseDefArg d]) extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
  else if strStartsWith "-march=" a then
    if not (elemStr a ["-march=native","-march=x86-64","-march=x86-64-v3","-march=x86-64-v4"])
       then die (strAppend "unsupported CPU target: " a)
    else if any (strStartsWith "-march=") extras then die "multiple CPU targets"
    else parseArgs rest (Opts incs defs (a : extras) out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
  else if strStartsWith "-l" a || strStartsWith "-L" a || strStartsWith "-Wl," a then
    parseArgs rest (Opts incs defs (extras ++ [a]) out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
  else if strStartsWith "-o" a then
    parseArgs rest (Opts incs defs extras (Just (strDrop 2 a)) lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
  else if strStartsWith "--max-frame=" a then
    case parseIntStr (strDrop 12 a) of
      Just n  -> parseArgs rest (Opts incs defs extras out lvl onlyLL n pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
      Nothing -> die (strAppend "invalid --max-frame value: " a)
  else if strStartsWith "--pool=" a then
    case parseIntStr (strDrop 7 a) of
      Just n  -> parseArgs rest (Opts incs defs extras out lvl onlyLL mf (Just n) dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
      Nothing -> die (strAppend "invalid --pool value: " a)
  else if strStartsWith "-" a then
    die (strAppend "unknown option: " a)
  else if isLinkExtraFile a then
    parseArgs rest (Opts incs defs (extras ++ [a]) out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg tgt safe)
  else
    case tgt of
      Nothing -> parseArgs rest (Opts incs defs extras out lvl onlyLL mf pool dTok dAst dCore dFirst dMir wAll st rMode rLoads rReg (Just a) safe)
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
            && orI (ord (strAt arg (n - 3))) 32 == ord 'e' && orI (ord (strAt arg (n - 2))) 32 == ord 'x'
            && orI (ord (strAt arg (n - 1))) 32 == ord 'e'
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

hostCppDefs :: Int -> [(Str, Str)]
hostCppDefs host =
  if host == 2 then [("mingw32_HOST_OS", "1"), ("_WIN32", "1")]
  else if host == 1 then [("darwin_HOST_OS", "1"), ("__APPLE__", "1")]
  else [("linux_HOST_OS", "1"), ("__linux__", "1")]

winAutoLibs :: StrMap () -> [Str]
winAutoLibs calls =
  let needWs2 = smMember "WSAStartup" calls || smMember "closesocket" calls
      needBcr = smMember "BCryptGenRandom" calls
  in (if needWs2 then ["-lws2_32"] else []) ++ (if needBcr then ["-lbcrypt"] else [])

foreign import ccall "fhs_target_x64" fhsTargetX64 :: Int -> Int
foreign import ccall "fhs_ensure_msvc_env" fhsEnsureMsvcEnv :: IO ()

discoverFastHsDir :: Bool -> IO Str
discoverFastHsDir windows = do
  mDir <- getEnv "FASTHS_DIR"
  case mDir of
    Just d | not (strNull d) -> return (hostPath windows d)
    _ -> do
      arg0 <- IO (\w -> if primArgCount w > 0 then primArgAt 0 w else "")
      let p0 = hostPath windows arg0
          parent = takeDir (takeDir p0)
      hasParent <- if strNull p0 || strEq parent "." then return False
                   else fileExists (pathJoin parent "lib/FastPrelude.hs")
      if hasParent then return parent else return "."

linkAndEmit :: Int -> Bool -> Str -> Str -> Int -> Bool -> Maybe Int -> [Str] -> Maybe Str -> MProg -> IO Str
linkAndEmit host windows fastHsDir rtDir lvl onlyLL mPool extras out mprog = do
  let outArg = case out of { Just p -> path p; Nothing -> if windows then "a.exe" else "a.out" }
      path = hostPath windows
      (llPath, binPath) = outputPaths windows outArg
      x64 = fhsTargetX64 0 == 1
      width = if lvl < 2 then 0
              else if elemStr "-march=x86-64-v4" extras then 8
              else if elemStr "-march=x86-64-v3" extras then 4
              else if elemStr "-march=x86-64" extras || not x64 then 2
              else if elemStr "-march=native" extras then 4
              else 1
  when (not x64 && any (strStartsWith "-march=x86-64") extras) $
    die "x86-64 target requires an x86-64 host"
  calls <- emitLLVMToFile width rtDir llPath mprog
  if not onlyLL then do
    cc <- getEnv "CLANG"
    let rtSrc = pathJoin rtDir "fastrt.c"
        rtObj = pathJoin rtDir "fastrt.o"
        winDefaultClang = "C:/Program Files/LLVM/bin/clang.exe"
        clang0 = case cc of { Just c -> c; Nothing -> "clang" }
    let sites = parallelSites (mpFuns mprog)
        views = smMember "fast.fileView" calls || smMember "fast.fileWindow" calls ||
                any (\(mode, _) -> parReadsWindows mode) sites
    useObj <- case mPool of
                Nothing -> if views then return False else fileExists rtObj
                _       -> return False
    let kuda = smMember "fast_kuda_begin" calls
        archive = pathJoin fastHsDir "build/libkuda.a"
        custom = elemStr "-lkuda" extras || any (strEndsWith "libkuda.a") extras
        threaded = not (null sites)
        parObj = pathJoin rtDir "parallel.o"
    when (kuda && not custom) $ do
      when (host /= 0) $ die "Control.KUDA currently requires Linux or WSL2"
      built <- fileExists archive
      when (not built) $ die "Control.KUDA requires the optional library. Run make kuda in the FastHs directory."
    useParObj <- if threaded then fileExists parObj else return False
    let rtPath = if useObj then rtObj else rtSrc
        poolArgs =
          case mPool of
            Just sz -> [strConcat ["-DFAST_POOL_SIZE=", showInt sz, "ULL"]]
            Nothing -> []
        autoLibs = if windows then winAutoLibs calls
                   else if kuda then (if custom then [] else [archive]) ++ ["-ldl", "-lm", "-pthread"]
                   else []
        parallelArgs = if threaded then [if useParObj then parObj else pathJoin rtDir "parallel.c"] ++
                                         (if windows then [] else ["-pthread"])
                       else []
        mkClangArgs ccBin =
          [ccBin, strAppend "-O" (showInt lvl), "-Wno-override-module", "-fno-stack-protector", "-fno-builtin",
           "-ffunction-sections", "-fdata-sections"]
          ++ linkFlags host mPool ++ poolArgs ++ (if views then ["-DFAST_FILE_VIEWS"] else [])
          ++ [llPath, rtPath] ++ parallelArgs ++ extras ++ autoLibs ++ ["-o", binPath]
        clangArgs0 = mkClangArgs clang0
    if windows then fhsEnsureMsvcEnv else return ()
    rc0 <- system clangArgs0
    (rc, clangArgs) <-
      if rc0 == 127 && windows && (case cc of { Nothing -> True; _ -> False }) then do
        hasWinClang <- fileExists winDefaultClang
        if hasWinClang then do
          let ca1 = mkClangArgs winDefaultClang
          rc1 <- system ca1
          return (rc1, ca1)
        else return (rc0, clangArgs0)
      else return (rc0, clangArgs0)
    if rc /= 0 then
      die (strConcat ["clang failed with exit code ", showInt rc, ": ", strJoin " " clangArgs])
    else return binPath
  else return llPath

compilePipeline :: Opts -> Str -> IO ()
compilePipeline (Opts incs defs extras out lvl onlyLL mf mPool dTok dAst dCore dFirst dMir wAll _ rMode rLoads rReg _ safe) input = do
  when safe $ do
    case rMode of
      ReplNone -> return ()
      _ -> die "--safe requires ordinary compilation"
    when (dTok || dAst || not (null defs) || any (\a -> not (strStartsWith "-march=" a)) extras) $
      die "--safe rejects parser-only modes, CPP overrides and external link inputs"
  host <- IO primHostPlatform
  let windows = host == 2
      path = hostPath windows
      target = path input
      cppDefs = initCppDefs (hostCppDefs host ++ defs)
  if dTok || dAst then do
    rawSrc0 <- readFile target
    let rawSrc = if strEndsWith ".lhs" target then unlitSource target rawSrc0 else rawSrc0
    src <- preprocessSource cppDefs target rawSrc
    let toks = applyLayout (lexSource target src)
    if dTok then mapM_ (\t -> putStrLn (showToken t)) toks else return ()
    if dAst then putStrLn (showModuleSummary (parseModule toks)) else return ()
  else do
    fastHsDir <- discoverFastHsDir windows
    let libPrefix = strAppend (pathJoin fastHsDir "lib") "/"
        rtDir = pathJoin fastHsDir "rt"
    case rMode of
      ReplNone -> do
        (mainMod, mods) <- loadProgram safe cppDefs (map path incs) fastHsDir target
        let rmods = renameProgram mods
            tbl   = buildTables rmods
            cprog = inferAllGlobals libPrefix tbl
            mainId = qualName mainMod "main"
        if wAll then mapM_ ePutStrLn (checkPatternWarnings tbl mainMod rmods) else return ()
        if dCore then do
          putStrLn (strConcat ["core: ", mainMod, " (", showInt (length rmods), " modules, ", showInt (smSize (cpGlobals cprog)), " globals)"])
          case lookupGlobalCore cprog mainId of
            Just (Scheme tvs _ ty, e) ->
              putStrLn (strConcat [mainId, " :: ", if null tvs then "" else strConcat ["forall ", strJoin " " tvs, ". "], showTy ty, "\n", showCoreExp e])
            Nothing ->
              putStrLn (strConcat ["(no main defined in ", mainMod, ")"])
        else return ()
        let fprog = specializeProgram cprog mainMod
        if dFirst then putStr (showFProg fprog) else return ()
        let mprog = lowerProgram fprog
        if dMir then putStr (showMProg mprog) else return ()
        case checkMirProgram mf mprog of
          Left err -> die err
          Right () -> return ()
        when safe $
          case checkSafeProgram mprog of
            Left err -> die err
            Right () -> return ()
        _ <- linkAndEmit host windows fastHsDir rtDir lvl onlyLL mPool extras out mprog
        return ()
      _ -> do
        (mainMod, mods, loadedMods) <- loadProgramWithPreloads cppDefs (map path incs) fastHsDir (map path rLoads) target
        let (rmods, expMap, scopes) = renameProgramWithScopes mods
            tbl = buildTables rmods
        case rMode of
          ReplKind q ->
            runReplKind q rmods scopes tbl mainMod
          ReplCheck -> do
            let cprog = inferAllGlobals libPrefix tbl
                _ = smSize (cpGlobals cprog)
            if wAll then mapM_ ePutStrLn (checkPatternWarnings (cpTables cprog) mainMod rmods) else return ()
          ReplType label -> do
            let cprog = inferAllGlobals libPrefix tbl
            runReplType label mainMod cprog
          ReplInfo nm -> do
            let cprog = inferAllGlobals libPrefix tbl
            runReplInfo nm scopes (cpTables cprog) mainMod
          ReplBrowse m -> do
            let cprog = inferAllGlobals libPrefix tbl
            runReplBrowse m loadedMods expMap (cpTables cprog) mainMod
          ReplEval -> do
            let cprog0 = inferAllGlobals libPrefix tbl
            if wAll then mapM_ ePutStrLn (checkPatternWarnings (cpTables cprog0) mainMod rmods) else return ()
            let (cprog1, kindStr) = prepareReplEval rReg mainMod cprog0
                fprog = specializeProgramEntry cprog1 (qualName mainMod "_fhsi_main_")
                mprog = lowerProgram fprog
            case checkMirProgram mf mprog of
              Left err -> die err
              Right () -> return ()
            binPath <- linkAndEmit host windows fastHsDir rtDir lvl onlyLL mPool extras out mprog
            writeFile (strAppend binPath ".kind") kindStr
          ReplNone -> return ()

main :: IO ()
main = withRegion (3 * 1024 * 1024 * 1024) $ do
  args <- getArgs
  if versionRequested args
    then putStrLn (strAppend "fhs " fastHsVersion)
    else runCompiler args

runCompiler :: [Str] -> IO ()
runCompiler args = do
  let opts@(Opts _ _ _ _ _ _ _ _ _ _ _ _ _ _ selfTest _ _ _ tgt safe) = parseArgs args defaultOpts
  when (safe && selfTest) $ die "--safe requires ordinary compilation"
  if selfTest
    then selfTestMirCheck
    else case tgt of
      Nothing     -> die usage
      Just target -> compilePipeline opts target
