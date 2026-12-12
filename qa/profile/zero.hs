module Zero where

-- One state update per event, using wrapping machine integers.
step :: Int -> Int -> Int
step state event = state * 33 + event

foreign export ccall "qa_step" step :: Int -> Int -> Int

main :: IO ()
main = return ()
