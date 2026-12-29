import Lean

/-!
# Checked kernel insertion

Every declaration the translator produces goes through `addChecked`, which calls the Lean
kernel's type checker synchronously (`Environment.addDeclCore` with `doCheck := true`, i.e.
`lean_add_decl`). It refuses to run when `debug.skipKernelTC` is set, and it never uses
`addDeclWithoutChecking`.
-/

open Lean

namespace Rocq2Lean

/-! ## Diagnosis traces

Diagnosis only; nothing here changes a translation. `ROCQ2LEAN_TRACE_ATTEMPTS` switches the attempt
traces on; `ROCQ2LEAN_TRACEFILE` sends every trace line, with a time stamp, to that file instead of
standard error. Call sites build their text only when tracing is on: `if ← tracing then traceLine …`. -/

/-- A trace line, at once in ROCQ2LEAN_TRACEFILE if set (`onlyFile`: nothing without the file). -/
def traceNow (m : String) (onlyFile : Bool := false) : IO Unit := do
  if let some f ← IO.getEnv "ROCQ2LEAN_TRACEFILE" then
    let h ← IO.FS.Handle.mk f .append
    h.putStrLn s!"{← IO.monoMsNow} {m}"
  else unless onlyFile do IO.eprintln m

/-- Are the attempt traces on (ROCQ2LEAN_TRACE_ATTEMPTS)? -/
def tracing : IO Bool := return (← IO.getEnv "ROCQ2LEAN_TRACE_ATTEMPTS").isSome

/-- A trace line with its line breaks replaced by spaces. -/
def traceLine (m : String) : IO Unit := traceNow (m.replace "\n" " ")

/-- Outcome of submitting one declaration to the Lean kernel. -/
inductive KernelResult where
  | accepted
  | rejected (msg : String)
  deriving Repr, Inhabited

/-- Kernel check in a fresh task: the kernel's step counter starts at 0 for each check. -/
def addDeclFresh (env : Environment) (maxHb maxRec : USize) (decl : Declaration) : IO (Except Kernel.Exception Environment) := do
  if (← IO.getEnv "ROCQ2LEAN_KERNEL_TASK") == some "0" then
    return env.addDeclCore maxHb maxRec decl none (doCheck := true)
  IO.wait (Task.spawn (prio := .dedicated) fun _ => env.addDeclCore maxHb maxRec decl none (doCheck := true))

/-! ### the attempts on one declaration often end at the same terms
The kernel's answer depends only on the environment, the declaration and the fixed limits. The last answers are
kept; the same declaration (compared as a whole) in the same environment (the same object) gets the same answer.
`ROCQ2LEAN_NO_CHECK_REUSE=1`: off. `ROCQ2LEAN_TEST_CHECK_REUSE=1`: checked again all the same, a different answer is reported. -/

unsafe def sameObjImpl {α : Type} (a b : α) : Bool := ptrAddrUnsafe a == ptrAddrUnsafe b
@[implemented_by sameObjImpl] opaque sameObj {α : Type} (a b : α) : Bool

/-! ### a limited kernel budget first (`ROCQ2LEAN_KERNEL_FIRST`, thousands of steps; unset: off)
An attempt with two unequal types makes the kernel unfold both without end before it refuses; the next form is
then often accepted at once. So a declaration is translated first with a small kernel budget. A check stopped by
it is no refusal: when the declaration ends refused, or accepted only at a weaker stage (relaxed levels, levels
at 0) than the one where a check was stopped, it is translated again with the full budget (`translateSource`). -/
initialize kernelFirst : Nat ← return (((← IO.getEnv "ROCQ2LEAN_KERNEL_FIRST").bind String.toNat?).getD 0) * 1000
/-- the limit in force (0: none) -/
initialize kernelCap : IO.Ref Nat ← IO.mkRef 0
/-- stage of the present attempt: 0 strict, 1 relaxed, 2 levels at 0 -/
initialize kernelStage : IO.Ref Nat ← IO.mkRef 0
/-- strongest stage at which a check was stopped by the limit (9: none) -/
initialize capHit : IO.Ref Nat ← IO.mkRef 9

/-- is the budget for the comparison at a cast in force; did it run out for the present declaration -/
initialize castLimited : IO.Ref Bool ← IO.mkRef false
initialize castRepeat : IO.Ref Bool ← IO.mkRef false
initialize castStop : IO.Ref Bool ← IO.mkRef false
initialize castBudgetOff : Bool ← return (← IO.getEnv "ROCQ2LEAN_NO_CAST_BUDGET") == some "1"
initialize castCheckBudgetOff : Bool ← return (← IO.getEnv "ROCQ2LEAN_NO_CAST_CHECK_BUDGET") == some "1"

structure KernelMemo where
  cap : Nat
  env : Environment
  decl : Declaration
  res : Except Kernel.Exception Environment

initialize kernelMemo : IO.Ref (Array KernelMemo) ← IO.mkRef #[]
initialize memoOff : Bool ← return (← IO.getEnv "ROCQ2LEAN_NO_CHECK_REUSE") == some "1"
initialize memoCheck : Bool ← return (← IO.getEnv "ROCQ2LEAN_TEST_CHECK_REUSE") == some "1"

def sameDecl : Declaration → Declaration → Bool
  | .defnDecl a, .defnDecl b => a.name == b.name && a.levelParams == b.levelParams && a.safety == b.safety &&
      a.hints == b.hints && a.type == b.type && a.value == b.value
  | .thmDecl a, .thmDecl b => a.name == b.name && a.levelParams == b.levelParams && a.type == b.type && a.value == b.value
  | .opaqueDecl a, .opaqueDecl b => a.name == b.name && a.levelParams == b.levelParams && a.isUnsafe == b.isUnsafe &&
      a.type == b.type && a.value == b.value
  | _, _ => false

def addDeclMemo (env : Environment) (maxHb maxRec : USize) (decl : Declaration) : IO (Except Kernel.Exception Environment) := do
  let cap ← kernelCap.get
  let limited := cap > 0 && cap < maxHb.toNat
  let maxHb := if limited then cap.toUSize else maxHb
  let stopped := fun (r : Except Kernel.Exception Environment) => match r with | .error .deterministicTimeout => limited | _ => false
  let note : IO Unit := do
    let s ← kernelStage.get
    capHit.modify (min s)
  if memoOff then
    let r ← addDeclFresh env maxHb maxRec decl
    if stopped r then note
    return r
  -- (an answer of the kernel holds under every limit; a stopped check only under the same one)
  if let some h := (← kernelMemo.get).find? fun h => (h.cap == 0 || h.cap == cap) && sameObj h.env env && sameDecl h.decl decl then
    if h.cap != 0 then note
    if memoCheck then
      let ok := fun (r : Except Kernel.Exception Environment) => match r with | .ok _ => true | .error _ => false
      let again := ok (← addDeclFresh env maxHb maxRec decl)
      IO.eprintln s!"KERNEL {if again == ok h.res then "same" else "DIFFERENT"} {decl.getNames}"
    return h.res
  let res ← addDeclFresh env maxHb maxRec decl
  if stopped res then note
  let cap := if stopped res then cap else 0
  kernelMemo.modify fun a =>
    let a := a.filter fun h => sameObj h.env env
    (if a.size ≥ 8 then a.extract 1 a.size else a).push { cap, env, decl, res }
  return res

/-- Submit `decl` to the Lean kernel and, if it is accepted, install the extended environment. -/
def addChecked (decl : Declaration) : CoreM KernelResult := do
  let opts ← getOptions
  if debug.skipKernelTC.get opts then
    throwError "rocq2lean: refusing to add declarations while debug.skipKernelTC is enabled"
  let env ← getEnv
  traceNow s!"KERNEL {decl.getNames}" true
  let res ← addDeclMemo env (Core.getMaxHeartbeats opts).toUSize (maxRecDepth.get opts).toUSize decl
  traceNow s!"KERNEL DONE {match res with | .ok _ => true | .error _ => false}" true
  match res with
  | .ok env' =>
    setEnv env'
    return .accepted
  | .error ex =>
    return .rejected (← (ex.toMessageData opts).toString)

/-- Submit `decl` to the Lean kernel *without* installing it: used to validate a side condition
(e.g. that a declaration is well typed for every value of a defaulted universe level). -/
def checkOnly (decl : Declaration) : CoreM KernelResult := do
  let opts ← getOptions
  if debug.skipKernelTC.get opts then
    throwError "rocq2lean: refusing to check declarations while debug.skipKernelTC is enabled"
  match ← addDeclMemo (← getEnv) (Core.getMaxHeartbeats opts).toUSize (maxRecDepth.get opts).toUSize decl with
  | .ok _ => return .accepted
  | .error ex => return .rejected (← (ex.toMessageData opts).toString)

end Rocq2Lean
