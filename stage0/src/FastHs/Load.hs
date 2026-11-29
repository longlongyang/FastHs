module FastHs.Load(
  LoadedModule(..),
  loadProgram,
  getFastHsDir,
  ) where
import Control.Exception(evaluate)
import Data.Char(isUpper, isAlphaNum, ord)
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

data ModOrigin = OrgUser | OrgFastLib | OrgMhsLib
  deriving (Eq, Show)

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
      st0 = LoadState [] [] emptyGlobTables
  (mainName, st1) <-
    if isFile
    then loadFromFile userDirs fastLibDir mhsLibDir target OrgUser st0
    else do
      let mn = mkIdentSLoc (SLoc "command-line" 0 0) target
      st' <- loadModule userDirs fastLibDir mhsLibDir mn st0
      return (mn, st')
  return (reverse (lsDone st1), mainName)

isFileTarget :: String -> Bool
isFileTarget s = ".hs" `isSuffixOf` s || not (validModName s)

validModName :: String -> Bool
validModName (c:cs) = isUpper c && all (\x -> isAlphaNum x || x == '.' || x == '_' || x == '\'') cs
validModName _ = False

modToRelPath :: IdentModule -> FilePath
modToRelPath mn = map (\c -> if c == '.' then '/' else c) (unIdent mn) ++ ".hs"

findModuleFile :: [FilePath] -> FilePath -> FilePath -> IdentModule -> IO (FilePath, ModOrigin)
findModuleFile userDirs fastLibDir mhsLibDir mn = do
  let rel = modToRelPath mn
  mu <- findInDirs userDirs rel
  case mu of
    Just p -> return (p, OrgUser)
    Nothing -> do
      mf <- findInDirs [fastLibDir] rel
      case mf of
        Just p -> return (p, OrgFastLib)
        Nothing -> do
          mm <- findInDirs [mhsLibDir] rel
          case mm of
            Just p -> return (p, OrgMhsLib)
            Nothing -> mhsErrorLoc (getSLoc mn) $ "module not found: " ++ showIdent mn

findInDirs :: [FilePath] -> FilePath -> IO (Maybe FilePath)
findInDirs [] _ = return Nothing
findInDirs (d:ds) rel = do
  let p = d </> rel
  ex <- doesFileExist p
  if ex then return (Just p) else findInDirs ds rel

loadModule :: [FilePath] -> FilePath -> FilePath -> IdentModule -> LoadState -> IO LoadState
loadModule userDirs fastLibDir mhsLibDir mn st
  | any (\m -> lmName m == mn) (lsDone st) = return st
  | mn `elem` lsWorking st = mhsErrorLoc (getSLoc mn) $ "cyclic module import: " ++ showIdent mn
  | otherwise = do
      (path, org) <- findModuleFile userDirs fastLibDir mhsLibDir mn
      (mnn, st') <- loadFromFile userDirs fastLibDir mhsLibDir path org st
      if mnn /= mn
        then mhsErrorLoc (getSLoc mnn) $ "module name does not match file: expected " ++ showIdent mn ++ ", got " ++ showIdent mnn
        else return st'

loadFromFile :: [FilePath] -> FilePath -> FilePath -> FilePath -> ModOrigin -> LoadState -> IO (IdentModule, LoadState)
loadFromFile userDirs fastLibDir mhsLibDir path org st = do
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
                ds2 = case org of
                        OrgUser    -> checkAndPrepareUserDefs ds1
                        OrgFastLib -> rewriteFastLibDefs ds1
                        OrgMhsLib  -> ds1
                specs = [ s | Import s <- ds2 ]
            mapM_ checkImportSpec specs
            let stWork = st { lsWorking = mnn : lsWorking st }
            stDeps <- foldlM (\s (ImportSpec _ _ m _ _) -> loadModule userDirs fastLibDir mhsLibDir m s) stWork specs
            let imps = [ (s, lookupMod m (lsDone stDeps)) | s@(ImportSpec _ _ m _ _) <- specs ]
                (tm, glob', _, _) = typeCheck defaultFlags (lsGlob stDeps) ImpNormal imps (EModule mnn es ds2)
            _ <- evaluate (length (show (tBindingsOf tm)))
            let lm = LoadedModule mnn tm (org == OrgUser)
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

-- Rewrite char literals to integer literals in fastlib modules (Char = Int)
rewriteFastLibDefs :: [EDef] -> [EDef]
rewriteFastLibDefs = map rwDef
  where
    rwDef (Fcn f eqns)  = Fcn f (map rwEqn eqns)
    rwDef (PatBind p e) = PatBind (rwExpr False p) (rwExpr False e)
    rwDef d             = d
    rwEqn (Eqn ps alts) = Eqn (map (rwExpr False) ps) (rwAlts False alts)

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
    checkDef (Fcn f eqns) =
      Fcn f (map (\ (Eqn ps alts) -> Eqn (map (rwExpr True) ps) (rwAlts True alts)) eqns)
    checkDef (PatBind p e) =
      PatBind (rwExpr True p) (rwExpr True e)
    checkDef d = d

rwAlts :: Bool -> EAlts -> EAlts
rwAlts strict (EAlts as bs) =
  EAlts [ (map (rwStmt strict) ss, rwExpr strict e) | (ss, e) <- as ]
        (map (rwLocalDef strict) bs)

rwLocalDef :: Bool -> EDef -> EDef
rwLocalDef strict (Fcn f eqns)  = Fcn f [ Eqn (map (rwExpr strict) ps) (rwAlts strict alts) | Eqn ps alts <- eqns ]
rwLocalDef strict (PatBind p e) = PatBind (rwExpr strict p) (rwExpr strict e)
rwLocalDef _      d             = d

rwStmt :: Bool -> EStmt -> EStmt
rwStmt strict (SBind p e) = SBind (rwExpr strict p) (rwExpr strict e)
rwStmt strict (SThen e)   = SThen (rwExpr strict e)
rwStmt strict (SLet bs)   = SLet (map (rwLocalDef strict) bs)
rwStmt strict (SRec ss)   = SRec (map (rwStmt strict) ss)

rwExpr :: Bool -> Expr -> Expr
rwExpr strict expr =
  case expr of
    ELit loc (LChar c)   -> ELit loc (LInteger (toInteger (ord c)))
    ELit loc (LDouble _) | strict -> mhsErrorLoc loc "floating-point literals are not supported"
    ELit loc (LFloat _)  | strict -> mhsErrorLoc loc "floating-point literals are not supported"
    ELit loc (LRat _)    | strict -> mhsErrorLoc loc "floating-point literals are not supported"
    ELit loc (LBStr _)   | strict -> mhsErrorLoc loc "bytestring literals are not supported"
    EListish lish ->
      case lish of
        LCompr _ _        -> mhsErrorLoc (getSLoc expr) "list comprehensions are not supported"
        LFrom _           -> mhsErrorLoc (getSLoc expr) "infinite list enumerations are not supported"
        LFromThen _ _     -> mhsErrorLoc (getSLoc expr) "infinite list enumerations are not supported"
        LList es          -> EListish (LList (map (rwExpr strict) es))
        LFromTo a b       -> EListish (LFromTo (rwExpr strict a) (rwExpr strict b))
        LFromThenTo a b c -> EListish (LFromThenTo (rwExpr strict a) (rwExpr strict b) (rwExpr strict c))
    EApp a b       -> EApp (rwExpr strict a) (rwExpr strict b)
    EOper a ops    -> EOper (rwExpr strict a) [ (op, rwExpr strict b) | (op, b) <- ops ]
    ELam l eqns    -> ELam l [ Eqn (map (rwExpr strict) ps) (rwAlts strict alts) | Eqn ps alts <- eqns ]
    ECase e arms   -> ECase (rwExpr strict e) [ (rwExpr strict p, rwAlts strict alts) | (p, alts) <- arms ]
    ELet bs e      -> ELet (map (rwLocalDef strict) bs) (rwExpr strict e)
    ETuple es      -> ETuple (map (rwExpr strict) es)
    EParen e       -> EParen (rwExpr strict e)
    EDo m ss       -> EDo m (map (rwStmt strict) ss)
    ESectL e op    -> ESectL (rwExpr strict e) op
    ESectR op e    -> ESectR op (rwExpr strict e)
    EIf c t e      -> EIf (rwExpr strict c) (rwExpr strict t) (rwExpr strict e)
    EMultiIf alts  -> EMultiIf (rwAlts strict alts)
    ESign e t      -> ESign (rwExpr strict e) t
    ENegApp e      -> ENegApp (rwExpr strict e)
    EAt v p        -> EAt v (rwExpr strict p)
    EViewPat e p   -> EViewPat (rwExpr strict e) (rwExpr strict p)
    ELazy b p      -> ELazy b (rwExpr strict p)
    EOr ps         -> EOr (map (rwExpr strict) ps)
    other          -> other

foldlM :: Monad m => (b -> a -> m b) -> b -> [a] -> m b
foldlM _ z [] = return z
foldlM f z (x:xs) = do
  z' <- f z x
  foldlM f z' xs
