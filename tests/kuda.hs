module TestKUDA where

import AI.LLM
import Control.Concurrent
import Control.KUDA

emit :: Str -> Tensor -> IO ()
emit key t = do
  xs <- download t
  putStrLn (strConcat [key, " ", strFromChars (show xs)])

checks :: IO ()
checks = do
  g <- usingGPU
  putStrLn (if g then "cuda" else "cpu")
  a <- upload 2 3 [1, 2, 3, 4, 5, 6]
  b <- upload 3 2 [2, 3, 4, 5, 6, 7]
  matmul a b >>= emit "ab"
  matmulT a a >>= emit "aat"
  matmulLeftT a a >>= emit "ata"
  multiply a a >>= emit "square"
  add a a >>= emit "double"
  sigmoidMul a a >>= emit "sigmoid"
  x <- upload 2 2 [0.7, -1.2, 0.5, 0.9]
  u <- upload 2 2 [1.3, -0.4, -0.1, 0.3]
  v <- upload 2 2 [-0.8, 0.5, 0.7, 1.1]
  dy <- upload 2 2 [1.1, 0.4, -0.5, 0.3]
  gamma <- upload 1 2 [1.1, 0.7]
  rmsNorm x gamma >>= emit "rms"
  rmsBackward x gamma dy >>= emit "drms"
  (dg, du) <- siluBackward x u dy
  siluMul x u >>= emit "silu"
  emit "dg" dg
  emit "du" du
  (out, tape) <- attend x u v
  emit "attention" out
  (dq, dk, dv) <- attentionGrad tape dy
  emit "dq" dq
  emit "dk" dk
  emit "dv" dv
  targets <- upload 2 1 [1, 0]
  (loss, grad) <- crossEntropy x targets
  putStrLn (strAppend "loss " (showFloat loss))
  emit "grad" grad
  p <- parameter x
  update 1 0.01 p grad
  emit "adam" (value p)
  extreme <- upload 2 2 [1000, -1000, 0, 0]
  metrics extreme targets >>= emit "extreme"
  -- Both facilities can submit work from the owner, in either order.
  let z = sum (parGenerate 2 99 (\i -> i))
  when (z /= 4851) (panic "CPU reduction failed")
  large <- uniform 129 129 10 1.0
  out2 <- matmul large large
  synchronize
  saveWeights "build/kuda-test.fhk" [out2, a]
  dest <- zerosLike out2
  a2 <- zerosLike a
  loadWeights "build/kuda-test.fhk" [dest, a2]
  emit "restore" a2
  trimCache

failure :: Str -> IO ()
failure key = do
  a <- zeros 2 2
  if key == "expired" then do
    dead <- withFrame (zeros 2 2)
    _ <- zeros 2 2
    emit "stale" dead
  else if key == "shape" then do
    b <- zeros 1 3
    matmul a b >>= emit "bad"
  else if key == "labels" then do
    labels <- upload 2 1 [0, 2]
    evaluate a labels >>= report "bad"
  else if key == "alias" then matmulInto a a a
  else if key == "upload" then upload 1 2 [1] >>= emit "bad"
  else if key == "checkpoint" then loadWeights "build/kuda-test.fhk" [a]
  else zeros 999999999999 999999999999 >>= emit "bad"

main :: IO ()
main = withRegion (8 * 1024 * 1024) $ do
  args <- getArgs
  case args of
    [] -> withKUDA checks
    [key] -> withKUDA (failure key)
    _ -> panic "unexpected arguments"
