module Fhs.Loader where
import Fhs.Util
import Fhs.StrMap
import Fhs.CPP
import Fhs.Lexer
import Fhs.Layout
import Fhs.Syntax
import Fhs.Parser

modNameToRelPaths :: Str -> (Str, Str)
modNameToRelPaths m =
  let n = strLen m
      go i acc =
        if i < 0 then
          let base = strFromChars acc
          in (strAppend base ".hs", strAppend base ".lhs")
        else let c = strAt m i
                 c' = if c == '.' then '/' else c
             in go (i - 1) (c' : acc)
  in go (n - 1) []

findModFile :: [Str] -> Str -> IO (Maybe Str)
findModFile dirs mname =
  let (relHs, relLhs) = modNameToRelPaths mname
      go []     = return Nothing
      go (d:ds) = do
        let pHs = pathJoin d relHs
        exHs <- fileExists pHs
        if exHs then return (Just pHs)
        else do
          let pLhs = pathJoin d relLhs
          exLhs <- fileExists pLhs
          if exLhs then return (Just pLhs) else go ds
  in go dirs

isBlankLine :: Str -> Bool
isBlankLine s =
  let n = strLen s
      go i = if i >= n then True
             else let c = strAt s i
                  in if c == ' ' || c == '\t' || c == '\r' then go (i + 1) else False
  in go 0

stripCR :: Str -> Str
stripCR s =
  let n = strLen s
  in if n > 0 && strAt s (n - 1) == '\r' then strSlice s 0 (n - 1) else s

-- Haskell 2010 Ch. 10.4 Literate Haskell (.lhs) preprocessor.
-- Supports both Bird-track ('>') and LaTeX (\begin{code}...\end{code}) styles,
-- preserving exact line numbers and column offsets.
unlitSource :: Str -> Str -> Str
unlitSource path raw =
  let ls = lines raw
      -- prevKind: 0 = blank, 1 = narrative, 2 = bird code
      go [] _ inLatex acc =
        if inLatex then die (strAppend path ": unterminated \\begin{code} block")
        else strJoin "\n" (reverse acc)
      go (l0:rest) prevKind inLatex acc =
        let l = stripCR l0
        in if inLatex then
             if strEq (trimSpaces l) "\\end{code}"
             then go rest 0 False ("" : acc)
             else go rest 0 True (l : acc)
           else if strEq (trimSpaces l) "\\begin{code}" then
             go rest 0 True ("" : acc)
           else if strLen l > 0 && strAt l 0 == '>' then
             if prevKind == 1
             then die (strAppend path ": literate program line '>' must be separated from narrative by a blank line")
             else let codeLine = strAppend " " (strDrop 1 l)
                  in go rest 2 False (codeLine : acc)
           else if isBlankLine l then
             go rest 0 False ("" : acc)
           else
             if prevKind == 2
             then die (strAppend path ": literate narrative line must be separated from '>' code by a blank line")
             else go rest 1 False ("" : acc)
      trimSpaces s =
        let n = strLen s
            skipL i = if i < n && (strAt s i == ' ' || strAt s i == '\t') then skipL (i + 1) else i
            skipR i = if i > 0 && (strAt s (i - 1) == ' ' || strAt s (i - 1) == '\t') then skipR (i - 1) else i
            a = skipL 0
            b = skipR n
        in if a >= b then "" else strSlice s a (b - a)
  in go ls 0 False []

parseFile :: StrMap Str -> Str -> IO Module
parseFile cppDefs path = do
  rawSrc0 <- readFile path
  let rawSrc = if strEndsWith ".lhs" path then unlitSource path rawSrc0 else rawSrc0
  src <- preprocessSource cppDefs path rawSrc
  let toks = applyLayout (lexSource path src)
  return (parseModule toks)

isEmptyImportList :: ImportList -> Bool
isEmptyImportList (ImpOnly []) = True
isEmptyImportList _            = False

-- Inject implicit FastPrelude unless `import qualified Prelude()`,
-- explicit `import Prelude ...`, or explicit `import FastPrelude ...`.
normalizeImports :: Module -> Module
normalizeImports (Module loc mname exps imps decls) =
  let hasEmptyPrelude =
        any (\(ImportDecl _ isQual im _ il) -> strEq im "Prelude" && isQual && isEmptyImportList il) imps
      hasStdPrelude =
        any (\(ImportDecl _ isQual im _ il) -> strEq im "Prelude" && not (isQual && isEmptyImportList il)) imps
      hasFastPrelude =
        any (\(ImportDecl _ _ im _ _) -> strEq im "FastPrelude") imps
      -- Drop empty `import qualified Prelude()` (no-prelude sentinel)
      keptImps = filter (\(ImportDecl _ isQual im _ il) -> not (strEq im "Prelude" && isQual && isEmptyImportList il)) imps
      finalImps =
        if strEq mname "FastPrelude" || strEq mname "Prelude" || hasEmptyPrelude || hasStdPrelude || hasFastPrelude
        then keptImps
        else ImportDecl loc False "FastPrelude" Nothing ImpAll : keptImps
  in Module loc mname exps finalImps decls

-- Load root target (file path or module name) and all transitive imports in topological order
-- (dependencies first, root module last).
loadProgram :: StrMap Str -> [Str] -> Str -> Str -> IO (Str, [Module])
loadProgram cppDefs incDirs fastHsDir target = do
  isDirect <-
    if strEndsWith ".hs" target || strEndsWith ".lhs" target then return True
    else fileExists target
  let libDir = pathJoin fastHsDir "lib"
  (rootMod0, searchDirs) <-
    if isDirect
    then do
      ex <- fileExists target
      when (not ex) $ die (strAppend "file not found: " target)
      m <- parseFile cppDefs target
      let dirs = nubStr (incDirs ++ [takeDir target, libDir])
      return (m, dirs)
    else do
      let dirs = nubStr (incDirs ++ [".", libDir])
      mp <- findModFile dirs target
      case mp of
        Nothing -> die (strAppend "module not found: " target)
        Just p  -> do
          m <- parseFile cppDefs p
          return (m, dirs)
  let rootMod@(Module _ rootName _ _ _) = normalizeImports rootMod0
  (_, order) <- loadDeps cppDefs searchDirs (smInsert rootName () smEmpty) [] rootMod
  return (rootName, reverse order)

loadDeps :: StrMap Str -> [Str] -> StrMap () -> [Module] -> Module -> IO (StrMap (), [Module])
loadDeps cppDefs dirs seen order m@(Module _ _ _ imps _) = do
  (seen1, order1) <- loadImpList cppDefs dirs seen order imps
  return (seen1, m : order1)

loadImpList :: StrMap Str -> [Str] -> StrMap () -> [Module] -> [ImportDecl] -> IO (StrMap (), [Module])
loadImpList cppDefs dirs seen order imps = loadImpListPre smEmpty cppDefs dirs seen order imps

loadDepsPre :: StrMap Module -> StrMap Str -> [Str] -> StrMap () -> [Module] -> Module -> IO (StrMap (), [Module])
loadDepsPre preMap cppDefs dirs seen order m@(Module _ _ _ imps _) = do
  (seen1, order1) <- loadImpListPre preMap cppDefs dirs seen order imps
  return (seen1, m : order1)

loadImpListPre :: StrMap Module -> StrMap Str -> [Str] -> StrMap () -> [Module] -> [ImportDecl] -> IO (StrMap (), [Module])
loadImpListPre _ _ _ seen order [] = return (seen, order)
loadImpListPre preMap cppDefs dirs seen order (ImportDecl iloc _ im _ _ : rest) =
  if smMember im seen then loadImpListPre preMap cppDefs dirs seen order rest
  else case smLookup im preMap of
    Just m -> do
      (seen1, order1) <- loadDepsPre preMap cppDefs dirs (smInsert im () seen) order m
      loadImpListPre preMap cppDefs dirs seen1 order1 rest
    Nothing -> do
      mp <- findModFile dirs im
      case mp of
        Nothing -> dieLoc iloc (strAppend "module not found: " im)
        Just p  -> do
          m0 <- parseFile cppDefs p
          let m@(Module _ parsedName _ _ _) = normalizeImports m0
          when (not (strEq parsedName im)) $
            dieLoc iloc (strConcat ["module name mismatch: expected ", im, ", got ", parsedName])
          (seen1, order1) <- loadDepsPre preMap cppDefs dirs (smInsert im () seen) order m
          loadImpListPre preMap cppDefs dirs seen1 order1 rest

-- Load target module plus preloaded files (used by fhsi :load so arbitrary filenames work).
loadProgramWithPreloads :: StrMap Str -> [Str] -> Str -> [Str] -> Str -> IO (Str, [Module], [Str])
loadProgramWithPreloads cppDefs incDirs fastHsDir preloads target = do
  let libDir = pathJoin fastHsDir "lib"
      parsePreloads [] ds acc = return (ds, reverse acc)
      parsePreloads (p:ps) ds acc = do
        ex <- fileExists p
        when (not ex) $ die (strAppend "file not found: " p)
        m0 <- parseFile cppDefs p
        let m = normalizeImports m0
        parsePreloads ps (ds ++ [takeDir p]) (m : acc)
  (preDirs, preMods) <- parsePreloads preloads [] []
  let preNames = map (\(Module _ nm _ _ _) -> nm) preMods
      preMap   = foldl (\mp m@(Module _ nm _ _ _) -> smInsert nm m mp) smEmpty preMods
  ex <- fileExists target
  when (not ex) $ die (strAppend "file not found: " target)
  rootMod0 <- parseFile cppDefs target
  let dirs = nubStr (incDirs ++ preDirs ++ [".", takeDir target, libDir])
      Module rloc rootName rexps rimps rdecls = normalizeImports rootMod0
      extraImps = map (\nm -> ImportDecl rloc False nm Nothing ImpAll) preNames
      rootMod = Module rloc rootName rexps (rimps ++ extraImps) rdecls
  (_, order) <- loadDepsPre preMap cppDefs dirs (smInsert rootName () smEmpty) [] rootMod
  return (rootName, reverse order, preNames)
