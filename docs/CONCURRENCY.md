**English** | [简体中文](CONCURRENCY.zh-CN.md)

# Scoped concurrency

Import `Control.Concurrent` and use the operations inside `withRegion`. The owning thread prepares inputs, allocates the result and waits for all work before returning. Programs without parallel sites do not link the thread pool. See the [complete examples](../tests/ok/parallel.hs) and [channel loops](../tests/ok/channel.hs).

```haskell
module Main where

import Control.Concurrent

main :: IO ()
main = withRegion (1024 * 1024) $ do
  let xs = parMap 4 (\x -> x * x) [1..1000]
      total = parFoldMap 4 1024 100000 (+) 0 (\i -> i * i)
      (a, b) = parPair (\_ -> sum xs) (\_ -> last xs)
  printInt a
  printInt b
  printInt total
```

| Operation | Semantics |
|---|---|
| `parGenerate workers n f` | Compute indices in `[0,n)` exactly once and store in index order. A nonpositive count yields an empty list. |
| `parMap workers f xs` | Map in input order. Borrow forward and reverse packed lists directly. Pack a linked list once on the caller. |
| `parPair left right` | Run `left ()` and `right ()` once each. Explicit thunks defer strict evaluation. Results may have different types. |
| `parFoldMap workers grain n combine z f` | Fold fixed groups of `grain` indices from `z`, then left-fold partials in order from `z`. Only the partials are materialized. |
| `withChannel produce consume` | Run a producer on one helper and the consumer on the caller. Return the consumer's result after both finish. |

`workers` is in 1..64 including the caller. The runtime caps participation at the item count and calls the range directly for one participant. Use positive `grain`, an associative operation and its identity. Floating-point addition can round differently if the grain changes. Scheduling does not change grouping.

## Channels and safety

```haskell
withChannel :: ((Int -> IO Bool) -> IO ()) -> (IO (Maybe Int) -> IO a) -> IO a
```

A 1,024-slot FIFO supports the full 64-bit `Int` domain. Send waits for space and returns `False` on observing an early consumer exit. Success means enqueued. Receive waits for data and returns persistent `Nothing` after the producer returns and the queue drains. Stop an unbounded producer on `False`. Both sides must terminate. Waiting progresses from a short spin to yielding and sleeping. There is no asynchronous cancellation, detached `forkIO` or STM.

MirCheck R11 checks the specialized call graph at every optimization level. Callbacks may borrow immutable lists, strings and ADTs. Results must be region-free, including tuples and value ADTs. Workers cannot capture even a nested `Ref`, mutate a buffer, allocate in a region, enter another scope, perform ordinary I/O or call foreign code. Channel callbacks can sequence their own endpoint operations. The owner is the only thread allowed to enter the FastHs runtime from external C code. A trap is process-fatal. Only the first reporter flushes buffered output.

Each lifted worker has an explicit index and captures. LLVM emits a direct `fastcc` call per item inside one native callback per nonempty range. A lazy pool reserves an initial range for each participant, then distributes disjoint ranges by atomic fetch-add. The same mutex publishes the stack capture record and joins all helpers before the owner may reuse storage. The pool persists between scopes and joins its threads on normal exit. No general-purpose heap allocation is requested per task. Native libraries manage thread resources, including a 16 MiB stack reservation per helper. Deep recursion can still exhaust a stack.

Each channel cursor has one writer. A release store publishes a slot and an acquire load precedes its consumption. Publishing the read cursor in the reverse direction permits slot reuse. The close bit shares a word with its cursor so EOF cannot overtake the last item.

## GHC regressions

[FastHs behavioral ports](../tests/ok/ghc_concurrent.hs) run at both optimization levels. The links pin the upstream tests to a single revision.

| GHC source | FastHs assertion and differences |
|---|---|
| [conc001](https://github.com/ghc/ghc/blob/00958be20d0dbe88d9d35917d201a22223daa619/testsuite/tests/concurrent/should_run/conc001.hs) | A single integer message determines the length of a borrowed greeting. The original transfers a string via an MVar. |
| [conc002](https://github.com/ghc/ghc/blob/00958be20d0dbe88d9d35917d201a22223daa619/testsuite/tests/concurrent/should_run/conc002.hs) | Check each streamed character through the newline and print the verified prefix after joining. |
| [conc006](https://github.com/ghc/ghc/blob/00958be20d0dbe88d9d35917d201a22223daa619/testsuite/tests/concurrent/should_run/conc006.hs) | Both workers read the same strict input and return 50005000. Lazy black-hole blocking is specific to GHC. |
| [setnumcapabilities001](https://github.com/ghc/ghc/blob/00958be20d0dbe88d9d35917d201a22223daa619/testsuite/tests/concurrent/should_run/setnumcapabilities001.hs) | Solve 12-queens with 8, 1 and 3 participants. Verify 14200 solutions. Change counts between scopes, using bit masks for the board. |

## Validation

Run `make bootstrap-check test` or `./bootstrap/build.ps1 -Check -Test`. The [native harness](../tests/parallel_runtime.c) requires a four-way rendezvous and tests 512 launches, exact range coverage, FIFO ordering and cursor wrap. Linux CI runs it under ASan/UBSan and TSan separately. These regression checks cover the observed executions. Other schedules remain possible.

Run `python3 bench/parallel.py` to compare whole-process medians including startup and shutdown, checking every checksum against a serial loop. It also measures one million channel messages. Set `RUNS` and `COUNT` to vary the sample count and compute workload. Small tasks can cost more to dispatch than to execute serially.
