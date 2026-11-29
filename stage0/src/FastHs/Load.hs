module FastHs.Load(
  LoadedModule(..),
  loadProgram,
  getFastHsDir,
  ) where
import Control.Exception(evaluate)
import Data.Char(isUpper, isAlphaNum)
import Data.List(isSuffixOf, partition)
import Data.Maybe(fromMaybe)
import System.Directory(doesFileExist)
import System.Environment(lookupEnv)
import System.FilePath((</>), takeDirectory)
import MicroHs.Error(mhsError, mhsErrorLoc)
import MicroHs.Expr
import MicroHs.Flags(defaultFlags)
import MicroHs.Ident
import MicroHs.Parse(parseDie, pTop)
import MicroHs.TypeCheck(TModule(..), GlobTables, emptyGlobTables, typeCheck)

data LoadedModule = LoadedModule {
  lmName   :: IdentModule,
  lmModule :: TModule [EDef],
  lmIsUser :: Bool
  }

data LoadState = LoadState {
  lsDone    :: [LoadedModule],
  lsWorking :: [IdentModule],
  lsGlob    :: GlobTables
  }

getFastHsDir :: IO FilePath
getFastHsDir = fromMaybe "." <$> lookupEnv "FASTHS_DIR"

loadProgram :: [FilePath] -> String -> IO ([LoadedModule], IdentModule)
loadProgram incDirs target = do
  fastDir <- getFastHsDir
  let fastLibDir = fastDir </> "fastlib"
      mhsLibDir  = fastDir </> "lib"
      (isFile, mainDir) =
        if isFileTarget target
        then (True, let d = takeDirectory target in if null d then "." else d)
        else (False, ".")
      userDirs = incDirs ++ [mainDir]
      sysDirs  = [fastLibDir, mhsLibDir]
      st0 = LoadState [] [] emptyGlobTables
  (mainName, st1) <-
    if isFile
    then loadFromFile userDirs sysDirs target True st0
    else do
      let mn = mkIdentSLoc (SLoc "command-line" 0 0) target
      st' <- loadModule userDirs sysDirs mn st0
      return (mn, st')
  return (reverse (lsDone st1), mainName)

isFileTarget :: String -> Bool
isFileTarget s = ".hs" `isSuffixOf` s || not (validModName s)

validModName :: String -> Bool
validModName (c:cs) = isUpper c && all (\x -> isAlphaNum x || x == '.' || x == '_' || x == '\'') cs
validModName _ = False

modToRelPath :: IdentModule -> FilePath
modToRelPath mn = map (\c -> if c == '.' then '/' else c) (unIdent mn) ++ ".hs"

findModuleFile :: [FilePath] -> [FilePath] -> IdentModule -> IO (FilePath, Bool)
findModuleFile userDirs sysDirs mn = do
  let rel = modToRelPath mn
  mu <- findInDirs userDirs rel
  case mu of
    Just p -> return (p, True)
    Nothing -> do
      ms <- findInDirs sysDirs rel
      case ms of
        Just p -> return (p, False)
        Nothing -> mhsErrorLoc (getSLoc mn) $ "module not found: " ++ showIdent mn

findInDirs :: [FilePath] -> FilePath -> IO (Maybe FilePath)
findInDirs [] _ = return Nothing
findInDirs (d:ds) rel = do
  let p = d </> rel
  ex <- doesFileExist p
  if ex then return (Just p) else findInDirs ds rel

loadModule :: [FilePath] -> [FilePath] -> IdentModule -> LoadState -> IO LoadState
loadModule userDirs sysDirs mn st
  | any (\m -> lmName m == mn) (lsDone st) = return st
  | mn `elem` lsWorking st = mhsErrorLoc (getSLoc mn) $ "cyclic module import: " ++ showIdent mn
  | otherwise = do
      (path, isUser) <- findModuleFile userDirs sysDirs mn
      (mnn, st') <- loadFromFile userDirs sysDirs path isUser st
      if mnn /= mn
        then mhsErrorLoc (getSLoc mnn) $ "module name does not match file: expected " ++ showIdent mn ++ ", got " ++ showIdent mnn
        else return st'

loadFromFile :: [FilePath] -> [FilePath] -> FilePath -> Bool -> LoadState -> IO (IdentModule, LoadState)
loadFromFile userDirs sysDirs path isUser st = do
  ex <- doesFileExist path
  if not ex
    then mhsError $ "file not found: " ++ path
    else do
      src <- readFile path
      let EModule mnn es ds0 = parseDie pTop path src
      if any (\m -> lmName m == mnn) (lsDone st)
        then return (mnn, st)
        else if mnn `elem` lsWorking st
          then mhsErrorLoc (getSLoc mnn) $ "cyclic module import: " ++ showIdent mnn
          else do
            let ds1 = rewritePrelude ds0
                ds2 = if isUser then checkAndPrepareUserDefs ds1 else ds1
                specs = [ s | Import s <- ds2 ]
            mapM_ checkImportSpec specs
            let stWork = st { lsWorking = mnn : lsWorking st }
            stDeps <- foldlM (\s (ImportSpec _ _ m _ _) -> loadModule userDirs sysDirs m s) stWork specs
            let imps = [ (s, lookupMod m (lsDone stDeps)) | s@(ImportSpec _ _ m _ _) <- specs ]
                (tm, glob', _, _) = typeCheck defaultFlags (lsGlob stDeps) ImpNormal imps (EModule mnn es ds2)
            _ <- evaluate (length (show (tBindingsOf tm)))
            let lm = LoadedModule mnn tm isUser
                stDone = stDeps {
                  lsDone    = lm : lsDone stDeps,
                  lsWorking = filter (/= mnn) (lsWorking stDeps),
                  lsGlob    = glob'
                  }
            return (mnn, stDone)

lookupMod :: IdentModule -> [LoadedModule] -> TModule [EDef]
lookupMod m [] = mhsError $ "internal error: imported module not loaded: " ++ showIdent m
lookupMod m (lm:lms)
  | lmName lm == m = lmModule lm
  | otherwise      = lookupMod m lms

checkImportSpec :: ImportSpec -> IO ()
checkImportSpec (ImportSpec ImpBoot _ m _ _) =
  mhsErrorLoc (getSLoc m) $ "hs-boot modules are not supported: " ++ showIdent m
checkImportSpec _ = return ()

rewritePrelude :: [EDef] -> [EDef]
rewritePrelude ds = ps' ++ nps
  where
    (ps, nps) = partition isImportPrelude ds
    isImportPrelude (Import (ImportSpec _ _ i _ _)) = unIdent i == "Prelude"
    isImportPrelude _ = False
    ps' =
      case ps of
        [] -> [Import (ImportSpec ImpNormal False (mkIdent "FastPrelude") Nothing Nothing)]
        [Import (ImportSpec ImpNormal True _ Nothing (Just (False, [])))] -> []
        Import (ImportSpec _ _ i _ _) : _ ->
          mhsErrorLoc (getSLoc i) "FastHs has no standard Prelude; use FastPrelude"
        _ -> []

checkAndPrepareUserDefs :: [EDef] -> [EDef]
checkAndPrepareUserDefs = map checkDef
  where
    checkConstr (Constr _ _ c _ (Right _)) =
      mhsErrorLoc (getSLoc c) "record syntax is not supported (use positional constructor fields)"
    checkConstr _ = ()

    checkConstrs cs = foldr (\c r -> checkConstr c `seq` r) () cs

    checkDef (Data lhs cs []) =
      checkConstrs cs `seq` Data lhs cs [Deriving DerNone []]
    checkDef d@(Data lhs cs ds)
      | doNotDerive ds = checkConstrs cs `seq` d
      | otherwise = mhsErrorLoc (getSLoc lhs) "deriving is not supported"
    checkDef (Newtype lhs c []) =
      checkConstr c `seq` Newtype lhs c [Deriving DerNone []]
    checkDef d@(Newtype lhs c ds)
      | doNotDerive ds = checkConstr c `seq` d
      | otherwise = mhsErrorLoc (getSLoc lhs) "deriving is not supported"
    checkDef (StandDeriving _ _ c) =
      mhsErrorLoc (getSLoc c) "deriving is not supported"
    checkDef (Class _ lhs _ _) =
      mhsErrorLoc (getSLoc lhs) "type classes are not supported"
    checkDef (Instance c _ _) =
      mhsErrorLoc (getSLoc c) "type classes are not supported"
    checkDef (ForImp _ _ _ i _) =
      mhsErrorLoc (getSLoc i) "foreign declarations are not supported"
    checkDef (ForExp _ _ e _) =
      mhsErrorLoc (getSLoc e) "foreign declarations are not supported"
    checkDef (Pattern lhs _ _) =
      mhsErrorLoc (getSLoc lhs) "pattern synonyms are not supported"
    checkDef d@(Fcn _ eqns) =
      checkEqns eqns `seq` d
    checkDef d@(PatBind p e) =
      checkExpr p `seq` checkExpr e `seq` d
    checkDef d = d

    checkEqns = foldr (\e r -> checkEqn e `seq` r) ()
    checkEqn (Eqn ps alts) =
      foldr (\p r -> checkExpr p `seq` r) (checkAlts alts) ps
    checkAlts (EAlts as bs) =
      foldr (\(ss, e) r -> foldr (\s r' -> checkStmt s `seq` r') (checkExpr e `seq` r) ss)
            (foldr (\b r -> checkDef b `seq` r) () bs)
            as
    checkStmt (SBind p e) = checkExpr p `seq` checkExpr e
    checkStmt (SThen e)   = checkExpr e
    checkStmt (SLet bs)   = foldr (\b r -> checkDef b `seq` r) () bs
    checkStmt (SRec ss)   = foldr (\s r -> checkStmt s `seq` r) () ss

    checkExpr (ELit loc (LStr _))    = mhsErrorLoc loc "string literals are not supported (they need heap-allocated lists)"
    checkExpr (ELit loc (LChar _))   = mhsErrorLoc loc "char literals are not supported"
    checkExpr (ELit loc (LDouble _)) = mhsErrorLoc loc "floating-point literals are not supported"
    checkExpr (ELit loc (LFloat _))  = mhsErrorLoc loc "floating-point literals are not supported"
    checkExpr (ELit loc (LRat _))    = mhsErrorLoc loc "floating-point literals are not supported"
    checkExpr (ELit loc (LBStr _))   = mhsErrorLoc loc "bytestring literals are not supported"
    checkExpr e@(EListish _)         = mhsErrorLoc (getSLoc e) "lists are not supported (recursive data needs region allocation)"
    checkExpr (EApp a b)             = checkExpr a `seq` checkExpr b
    checkExpr (EOper a ops)          = checkExpr a `seq` foldr (\(_, b) r -> checkExpr b `seq` r) () ops
    checkExpr (ELam _ eqns)          = checkEqns eqns
    checkExpr (ECase e arms)         = checkExpr e `seq` foldr (\(p, a) r -> checkExpr p `seq` checkAlts a `seq` r) () arms
    checkExpr (ELet bs e)            = foldr (\b r -> checkDef b `seq` r) (checkExpr e) bs
    checkExpr (ETuple es)            = foldr (\e r -> checkExpr e `seq` r) () es
    checkExpr (EParen e)             = checkExpr e
    checkExpr (EDo _ ss)             = foldr (\s r -> checkStmt s `seq` r) () ss
    checkExpr (ESectL e _)           = checkExpr e
    checkExpr (ESectR _ e)           = checkExpr e
    checkExpr (EIf c t e)            = checkExpr c `seq` checkExpr t `seq` checkExpr e
    checkExpr (EMultiIf alts)        = checkAlts alts
    checkExpr (ESign e _)            = checkExpr e
    checkExpr (ENegApp e)            = checkExpr e
    checkExpr (EAt _ p)              = checkExpr p
    checkExpr (EViewPat e p)         = checkExpr e `seq` checkExpr p
    checkExpr (ELazy _ p)            = checkExpr p
    checkExpr (EOr ps)               = foldr (\p r -> checkExpr p `seq` r) () ps
    checkExpr _                      = ()

foldlM :: Monad m => (b -> a -> m b) -> b -> [a] -> m b
foldlM _ z [] = return z
foldlM f z (x:xs) = do
  z' <- f z x
  foldlM f z' xs
