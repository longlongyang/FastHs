module Fhs.Loader where
import Fhs.Util
import Fhs.StrMap
import Fhs.Lexer
import Fhs.Layout
import Fhs.Syntax
import Fhs.Parser

modNameToRelPath :: Str -> Str
modNameToRelPath m =
  let n = strLen m
      go i acc =
        if i < 0 then strAppend (strFromChars acc) ".hs"
        else let c = strAt m i
                 c' = if c == '.' then '/' else c
             in go (i - 1) (c' : acc)
  in go (n - 1) []

findModFile :: [Str] -> Str -> IO (Maybe Str)
findModFile dirs mname =
  let rel = modNameToRelPath mname
      go []     = return Nothing
      go (d:ds) = do
        let p = pathJoin d rel
        ex <- fileExists p
        if ex then return (Just p) else go ds
  in go dirs

parseFile :: Str -> IO Module
parseFile path = do
  src <- readFile path
  let toks = applyLayout (lexSource path src)
  return (parseModule toks)

-- Validate imports and inject implicit FastPrelude unless `import qualified Prelude()`
checkNoBadPrelude :: [ImportDecl] -> Bool
checkNoBadPrelude [] = True
checkNoBadPrelude (ImportDecl iloc isQual im _ _ isEmpty : rest) =
  if strEq im "Prelude" && not (isQual && isEmpty)
  then dieLoc iloc "FastHs has no standard Prelude; use FastPrelude"
  else checkNoBadPrelude rest

normalizeImports :: Module -> Module
normalizeImports (Module loc mname imps decls) =
  if not (checkNoBadPrelude imps)
  then Module loc mname imps decls
  else
    let hasEmptyPrelude =
          any (\(ImportDecl _ isQual im _ _ isEmpty) -> strEq im "Prelude" && isQual && isEmpty) imps
        hasFastPrelude =
          any (\(ImportDecl _ _ im _ _ _) -> strEq im "FastPrelude") imps
        -- Drop empty `import qualified Prelude()` after checking
        keptImps = filter (\(ImportDecl _ _ im _ _ _) -> not (strEq im "Prelude")) imps
        finalImps =
          if strEq mname "FastPrelude" || hasEmptyPrelude || hasFastPrelude
          then keptImps
          else ImportDecl loc False "FastPrelude" Nothing False False : keptImps
    in Module loc mname finalImps decls

-- Load root target (file path or module name) and all transitive imports in topological order
-- (dependencies first, root module last).
loadProgram :: [Str] -> Str -> Str -> IO (Str, [Module])
loadProgram incDirs fastHsDir target = do
  isDirect <-
    if strEndsWith ".hs" target then return True
    else fileExists target
  let libDir = pathJoin fastHsDir "lib"
  (rootMod0, searchDirs) <-
    if isDirect
    then do
      ex <- fileExists target
      when (not ex) $ die (strAppend "file not found: " target)
      m <- parseFile target
      let dirs = nubStr (incDirs ++ [takeDir target, libDir])
      return (m, dirs)
    else do
      let dirs = nubStr (incDirs ++ [".", libDir])
      mp <- findModFile dirs target
      case mp of
        Nothing -> die (strAppend "module not found: " target)
        Just p  -> do
          m <- parseFile p
          return (m, dirs)
  let rootMod@(Module _ rootName _ _) = normalizeImports rootMod0
  (_, order) <- loadDeps searchDirs (smInsert rootName () smEmpty) smEmpty [] rootMod
  return (rootName, reverse order)

loadDeps :: [Str] -> StrMap () -> StrMap () -> [Module] -> Module -> IO (StrMap (), [Module])
loadDeps dirs visiting loaded order m@(Module _ mname imps _) = do
  (loaded1, order1) <- loadImpList dirs visiting loaded order imps
  return (smInsert mname () loaded1, m : order1)

loadImpList :: [Str] -> StrMap () -> StrMap () -> [Module] -> [ImportDecl] -> IO (StrMap (), [Module])
loadImpList _ _ loaded order [] = return (loaded, order)
loadImpList dirs visiting loaded order (ImportDecl iloc _ im _ _ isEmpty : rest) =
  if isEmpty then loadImpList dirs visiting loaded order rest
  else if smMember im loaded then loadImpList dirs visiting loaded order rest
  else if smMember im visiting then dieLoc iloc (strAppend "cyclic module import: " im)
  else do
    mp <- findModFile dirs im
    case mp of
      Nothing -> dieLoc iloc (strAppend "module not found: " im)
      Just p  -> do
        m0 <- parseFile p
        let m@(Module _ parsedName _ _) = normalizeImports m0
        when (not (strEq parsedName im)) $
          dieLoc iloc (strConcat ["module name mismatch: expected ", im, ", got ", parsedName])
        (loaded1, order1) <- loadDeps dirs (smInsert im () visiting) loaded order m
        loadImpList dirs visiting loaded1 order1 rest
