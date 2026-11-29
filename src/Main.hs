module Main where
import Fhs.Util
import Fhs.Lexer
import Fhs.Layout
import Fhs.Syntax
import Fhs.Parser

-- Opts: (incDirs, outPath, optLevel, onlyLL, maxFrame, poolSize, dumpToks, dumpAst, dumpCore, dumpFirst, dumpMir, selfTest, target)
data Opts = Opts [Str] (Maybe Str) Int Bool Int (Maybe Int) Bool Bool Bool Bool Bool Bool (Maybe Str)

defaultOpts :: Opts
defaultOpts = Opts [] Nothing 2 False 65536 Nothing False False False False False False Nothing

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

main :: IO ()
main = withRegion (512 * 1024 * 1024) $ do
  args <- getArgs
  let Opts _ _ _ _ _ _ dTok dAst _ _ _ _ tgt = parseArgs args defaultOpts
  case tgt of
    Nothing -> die "usage: fhs [-iDIR]... [-o OUT] [-O0|-O1|-O2] [-S] [--max-frame=N] [--pool=BYTES] [--dump-tokens|--dump-ast|--dump-core|--dump-first|--dump-mir] [--selftest-mircheck] FILE.hs|Module"
    Just path -> do
      src <- readFile path
      let toks = applyLayout (lexSource path src)
      when dTok $ mapM_ (\t -> putStrLn (showToken t)) toks
      if dAst
        then do
          let m = parseModule toks
          putStrLn (showModuleSummary m)
        else
          putStrLn (strConcat ["lexed ", showInt (length toks), " tokens from ", path])
