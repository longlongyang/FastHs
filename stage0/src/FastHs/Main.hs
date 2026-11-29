module FastHs.Main(main) where
import Control.Monad(when)
import Data.List(isPrefixOf, isSuffixOf)
import Data.Maybe(fromMaybe)
import System.Environment(getArgs)
import System.Exit(ExitCode(..))
import System.FilePath((</>), dropExtension)
import System.Process(system)
import MicroHs.Error(mhsError, reportErrors)
import MicroHs.Expr(EDef(Fcn))
import MicroHs.Ident(unIdent)
import MicroHs.State(evalState)
import MicroHs.TypeCheck(TModule(..))
import FastHs.Load
import FastHs.Ty(showTy)
import FastHs.Core
import FastHs.Spec
import FastHs.Mir
import FastHs.MirCheck
import FastHs.LLVM

data Opts = Opts {
  optIncDirs  :: [FilePath],
  optOut      :: Maybe FilePath,
  optLevel    :: Int,
  optOnlyLL   :: Bool,
  optMaxFrame :: Int,
  optPoolSize :: Maybe Integer,
  optDumpTC   :: Bool,
  optDumpCore :: Bool,
  optDumpFirst:: Bool,
  optDumpMir  :: Bool,
  optSelfTest :: Bool,
  optTarget   :: Maybe String
  }

defaultOpts :: Opts
defaultOpts = Opts {
  optIncDirs  = [],
  optOut      = Nothing,
  optLevel    = 2,
  optOnlyLL   = False,
  optMaxFrame = 65536,
  optPoolSize = Nothing,
  optDumpTC   = False,
  optDumpCore = False,
  optDumpFirst= False,
  optDumpMir  = False,
  optSelfTest = False,
  optTarget   = Nothing
  }

parseArgs :: [String] -> Opts -> Opts
parseArgs [] o = o
parseArgs ("-o":p:rest) o = parseArgs rest o { optOut = Just p }
parseArgs ("-O0":rest) o = parseArgs rest o { optLevel = 0 }
parseArgs ("-O1":rest) o = parseArgs rest o { optLevel = 1 }
parseArgs ("-O2":rest) o = parseArgs rest o { optLevel = 2 }
parseArgs ("-S":rest) o = parseArgs rest o { optOnlyLL = True }
parseArgs ("--dump-tc":rest) o = parseArgs rest o { optDumpTC = True }
parseArgs ("--dump-core":rest) o = parseArgs rest o { optDumpCore = True }
parseArgs ("--dump-first":rest) o = parseArgs rest o { optDumpFirst = True }
parseArgs ("--dump-mir":rest) o = parseArgs rest o { optDumpMir = True }
parseArgs ("--selftest-mircheck":rest) o = parseArgs rest o { optSelfTest = True }
parseArgs (a:rest) o
  | "-i" `isPrefixOf` a =
      let d = drop 2 a
      in if null d then parseArgs rest o
         else parseArgs rest o { optIncDirs = optIncDirs o ++ [d] }
  | "-o" `isPrefixOf` a =
      parseArgs rest o { optOut = Just (drop 2 a) }
  | "--max-frame=" `isPrefixOf` a =
      parseArgs rest o { optMaxFrame = read (drop 12 a) }
  | "--pool=" `isPrefixOf` a =
      parseArgs rest o { optPoolSize = Just (read (drop 7 a)) }
  | "-" `isPrefixOf` a =
      mhsError $ "unknown option: " ++ a
  | otherwise =
      case optTarget o of
        Nothing -> parseArgs rest o { optTarget = Just a }
        Just _  -> mhsError $ "multiple input files: " ++ a

usage :: String
usage = "usage: fhs [-iDIR]... [-o OUT] [-O0|-O1|-O2] [-S] [--max-frame=N] [--pool=BYTES] [--dump-tc|--dump-core|--dump-first|--dump-mir] [--selftest-mircheck] FILE.hs|Module"

shellQuote :: String -> String
shellQuote s = "'" ++ concatMap (\c -> if c == '\'' then "'\\''" else [c]) s ++ "'"

main :: IO ()
main = reportErrors $ do
  args <- getArgs
  let opts = parseArgs args defaultOpts
  if optSelfTest opts
    then selfTestMirCheck
    else case optTarget opts of
      Nothing -> mhsError usage
      Just target -> compilePipeline opts target

compilePipeline :: Opts -> String -> IO ()
compilePipeline opts target = do
  (mods, mainName) <- loadProgram (optIncDirs opts) target
  when (optDumpTC opts) $ do
    putStrLn $ "=== main module: " ++ show mainName ++ " ==="
    mapM_ dumpMod mods
  let tbl = buildTables mods
  when (optDumpCore opts) $ do
    let userFcns = [ f | lm <- mods, lmIsUser lm, Fcn f _ <- tBindingsOf (lmModule lm) ]
        cores = evalState (mapM (\f -> do { r <- getGlobalCore tbl f; return (f, r) }) userFcns) initCoreState
    mapM_ dumpCore cores
  let fprog = specializeProgram tbl mainName
  when (optDumpFirst opts) $
    putStr (showFProg fprog)
  let mprog = lowerProgram fprog
  when (optDumpMir opts) $
    putStr (showMProg mprog)
  case checkMirProgram (optMaxFrame opts) mprog of
    Left err -> mhsError err
    Right () -> return ()
  let llText = emitLLVM mprog
      outArg = fromMaybe "a.out" (optOut opts)
      (llPath, binPath) =
        if ".ll" `isSuffixOf` outArg
        then (outArg, dropExtension outArg)
        else (outArg ++ ".ll", outArg)
  writeFile llPath llText
  when (not (optOnlyLL opts)) $ do
    fastDir <- getFastHsDir
    let rtPath = fastDir </> "fastrt" </> "fastrt.c"
        poolFlag = case optPoolSize opts of
                     Nothing -> ""
                     Just sz -> " -DFAST_POOL_SIZE=" ++ show sz ++ "ULL"
        cmd = "clang -O" ++ show (optLevel opts)
              ++ " -Wno-override-module -fno-stack-protector -fno-builtin"
              ++ poolFlag ++ " "
              ++ shellQuote llPath ++ " " ++ shellQuote rtPath
              ++ " -o " ++ shellQuote binPath
    rc <- system cmd
    case rc of
      ExitSuccess   -> return ()
      ExitFailure r -> mhsError ("clang failed with exit code " ++ show r ++ ": " ++ cmd)
  where
    dumpMod lm = when (lmIsUser lm) $ do
      putStrLn $ "--- module " ++ show (lmName lm) ++ " ---"
      mapM_ (putStrLn . show) (tBindingsOf (lmModule lm))
    dumpCore (f, ((tvs, ty), e)) = do
      putStrLn $ unIdent f ++ " :: " ++ (if null tvs then "" else "forall " ++ unwords (map unIdent tvs) ++ ". ") ++ showTy ty
      putStrLn $ "  = " ++ showCoreExp 4 e
      putStrLn ""
