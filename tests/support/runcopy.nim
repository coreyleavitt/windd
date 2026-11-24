## The executor over a fake queue, for tests that do not care which arm: one
## call that makes the queue, runs `copy` at an explicit shape, checks the shell
## left nothing outstanding or enrolled, and closes the queue (RFC-0003 s13).
## Mem completes inside `start`, so the Inline arm is the default; a test whose
## endpoints pend passes a Scripted queue through `copyOver`.

import windd/[alignedbuf, endpoint, engine, plan, shape, stop]
import completions, shapes

export shape

proc copyOver*(q: FakeCompletions; p: CopyPlan; src: Ended[rSrc]; dst: Ended[rDst];
               shape: Shape; taps: Taps; stop: StopSignal;
               alloc: BufAlloc = newAlignedBuf): Outcome =
  ## `copy` on `q`, then the shell's own exit check and the queue closed.
  result = copy(p, src, dst, shape, Completions(q), taps, stop, alloc)
  doAssert Completions(q).outstanding == 0, "records left outstanding"
  doAssert q.tableSize == 0, "records left in the queue's table"
  Completions(q).close()

proc copyInline*(p: CopyPlan; src: Ended[rSrc]; dst: Ended[rDst]; obs: Observer;
                 stop: StopSignal; alloc: BufAlloc = newAlignedBuf;
                 shape = depthOne): Outcome =
  ## The step loop's old call shape over an Inline queue: `obs` is the confirmed tap.
  copyOver(newInlineCompletions(), p, src, dst, shape, onConfirmed(obs), stop, alloc)
