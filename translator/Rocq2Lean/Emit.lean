import Lean
import Rocq2Lean.IR
import Rocq2Lean.Kernel
import Rocq2Lean.Translate
import Rocq2Lean.Split
import Rocq2Lean.Bootstrap
import Rocq2Lean.QualitySource

/-!
# Declaration emission

Processes the exported declarations in dependency order. Each one ends in exactly one status:

* `BOOTSTRAP_RESOLVED` — realised by a verified bootstrap rule;
* `TRANSLATED_AND_CHECKED` — translated and accepted by the Lean kernel (`addChecked`);
* `BLOCKED_SOURCE_BODY` — opaque body unavailable, or a genuine source assumption;
* `BLOCKED_DEPENDENCY` — a dependency did not succeed (the dependency path is recorded);
* `UNSUPPORTED_FEATURE`, `TRANSLATION_FAILED`, `EXPORT_VALIDATION_FAILED`, `KERNEL_REJECTED`,
  `AUDIT_REJECTED` — see `docs/SUPPORT_PROFILE.md`.

Nothing is ever added as an axiom, and a failed declaration is never replaced.
-/

namespace Rocq2Lean

open Lean Meta

structure DeclResult where
  source : String
  kind : String
  status : String
  rule : String := ""
  target : Option Name := none
  targetKind : String := ""
  message : String := ""
  path : List String := []
  blockedBy : Array String := #[]
  /-- Accepted target type and value, for the independent structural audit. -/
  targetType : Option Expr := none
  targetValue : Option Expr := none
  /-- Accepted constructor names and types (generated inductives). -/
  targetCtors : Array (Name × Expr) := #[]
  /-- Auxiliary Prop representation of a complete shared-q0 family; never another source root. -/
  qualityProp : Option Json := none
  /-- Universe parameters (generalized source global levels). -/
  levelParams : List Name := []
  /-- Number of parameters (generated inductives). -/
  numParams : Nat := 0
  /-- Universe solving: diagnostics, number of defaulted levels, references checked (rule R3). -/
  levelDiagnostics : Array String := #[]
  levelDefaults : Nat := 0
  universeChecks : Nat := 0
  /-- Defaulted (residual) universe levels: the fresh parameters standing for them and the
  declaration's type/value with those parameters, which the kernel accepted (justification). -/
  residualParams : List Name := []
  residualDefaults : List Level := []
  /-- Generated inductives with level parameters: whether the source is template polymorphic, and
  for each template level the parameter (regular order) whose sort binds it (R5). -/
  isTemplate : Bool := false
  /-- Own source levels solved rather than generalized, with their solutions (R2S/R2B). -/
  bodyLevels : Array (String × Level) := #[]
  /-- Source levels of the universe parameters, in parameter order (R3 at references). -/
  paramLevels : Array String := #[]
  primitiveRecord : Bool := false
  /-- Inductive declarations: reference levels left unconstrained by typing, set to their least
  R3-admissible value 0 (R3″; every universe argument is R3-checked). -/
  minimalLevels : Nat := 0
  templateParams : Array (String × Nat) := #[]
  templateSort : Bool := false
  residualType : Option Expr := none
  residualValue : Option Expr := none
  /-- R6: number of universe variables of a universe-polymorphic source constant; they are the
  first universe parameters, `v_0 … v_{k-1}`. -/
  polyParams : Nat := 0
  polyLevelInterp : Array Level := #[]
  typeLift : Option Nat := none
  typeLiftCoercions : Nat := 0
  sourceComputed : Array String := #[]
  /-- R2⁺: accepted on the retry with fact-reduced source universes. -/
  factReduced : Bool := false
  /-- R3G: source levels of referenced declarations that occur in the type only implicitly (through
  the reference) and that typing leaves free: universe parameters `u_l`, like explicit type levels. -/
  implicitLevels : Array String := #[]
  /-- R2F-c: own (explicit type and implicit) levels read through the fact interpretation
  `ι l = max (u_l, ι m + k …)` over the native facts among them (as R2F for inductives). -/
  levelInterp : Array (String × Level) := #[]
  /-- R8: motive levels translated as sort levels (`Type@{l} ↦ Sort u_l`, admitting Prop). -/
  admittingLevels : Array String := #[]
  /-- Accepted in the cumulativity tier (R3↑ lifting, R2B-P Prop offset), after the strict rules
  rejected the declaration. -/
  cumulativity : Bool := false
  /-- R2B-P: proof-local levels whose native `Set < m` was checked as `Set ≤ m`, with their solutions;
  each must be a valid Rocq instance of the source declaration (verify: Rocq kernel re-check). -/
  r2bpLevels : Array (String × Level) := #[]
  /-- R2B-P levels that occur in the declaration's type (a specialization of the source statement). -/
  r2bpInType : Array String := #[]
  /-- R2B-S: levels of the declaration's own result sort solved with `Set < l` read as `Set ≤ l`
  (a type definition at the level of its value), with their solutions. -/
  sortLevels : Array (String × Level) := #[]
  /-- R2B-V: the result sort is the sort of the value (its lowered levels are `sortLevels`). -/
  resultSortInherited : Bool := false
  /-- R-SPLIT (docs/LEVEL_SPLIT.md): source levels translated through the split view — each level, the
  parameter binders (positions) whose sorts it was, and their copies (one universe parameter each). -/
  levelSplit : Array (String × Array Nat × Array String) := #[]
  /-- R3G-F (docs/RESULT_SORT_LEVELS.md): implicit levels of an inductive block taken from references in
  its constructor fields at a level that is result-sort-only in the referenced declaration. -/
  resultSortImplicit : Array String := #[]
  /-- R-CARRIER P2 (docs/CARRIER_LEVELS.md): implicit levels named per free class — each source level
  and its copies (universe parameters `u_<l>__c<k>`, each standing for an argument `a ≤ l`). -/
  levelCopies : Array (String × Array String) := #[]
  /-- M6: constants δ-inlined in the body (`Set`-motive constants used at a `Prop` family). -/
  deltaInlined : Array String := #[]
  /-- R3↓: accepted with references instantiated below shared levels (cumulativity tier). -/
  universeLowered : Bool := false
  /-- Statement mode, pending validation: the leaf key of each hypothesis binder of the pending
  artifact (`RocqPending.*`), in order. -/
  pendingHyps : Array String := #[]
  /-- D9: the row's statement is available as the axiom `RocqPremise.*`. -/
  globalPrem : Bool := false
  /-- D9: the row reaches a `RocqPremise.*` axiom through its source dependencies. -/
  usesPrem : Bool := false
  /-- P0: the declaration belongs to the protected public interface bound in the contract. -/
  protectedIface : Bool := false
  /-- M6: a non-template inductive with plain universe parameters (`u_l` for each level, no R2F
  fact interpretation; tried first, the more general translation). -/
  plainLevels : Bool := false
  /-- Coherence by unification for blocks (docs/COHERENCE_READINGS.md §6): plain parameters, with the
  arity's final sort read through the R2F interpretation. -/
  sortInterp : Bool := false
  /-- Rule P: the number of binders under which the value is lifted by `PULift` (none: no lift). -/
  propLift : Option Nat := none
  /-- Rule P, term level: the number of `PULift.up`/`PULift.down` coercions inserted. -/
  propLiftCoercions : Nat := 0
  /-- Rule P, statements: the head-δ chain δβ-inlined to state a lifted codomain as its proposition. -/
  propLiftUnfold : Array String := #[]
  /-- Rule T (docs/COINDUCTIVE.md): a non-recursive coinductive block translated as an inductive. -/
  coinductiveAsInductive : Bool := false
  /-- Rule Q-a: the levels that occurred only as sort arguments of phantom checks (lowered per occurrence). -/
  phantomLowered : Array String := #[]
  /-- Timing (entry 14): the declaration's translation time and its attempts (tier, ms, status). -/
  timeMs : Nat := 0
  tierTimes : Array (String × Nat × String) := #[]
  /-- R3G for fields (discovery pass only): implicit levels found only in constructor fields. -/
  fieldImplicit : Array String := #[]
  /-- Assembly (docs/ASSEMBLY.md): the row's assembly state (empty outside assembly), a note, the
  pending artifact an assembled row replaces, and — for a proof task whose verified proof template
  was instantiated — the final theorem `Rocq.<leaf>` with its template, type and value. -/
  assembly : String := ""
  assemblyNote : String := ""
  assembledFrom : Option Name := none
  proofTarget : Option Name := none
  proofTemplate : Option Name := none
  proofType : Option Expr := none
  proofValue : Option Expr := none
  /-- Assembly: a row carried over unchanged from the validated report (its JSON). -/
  verbatim : Option Json := none
  /-- Assembly, proof tasks: `PROOF_ASSEMBLED`, `PROOF_NOT_SUPPLIED`, `ASSEMBLY_TRANSPORT_REQUIRED`,
  `OPAQUE_BINDING_PENDING` or `PROOF_VERIFIED_STATEMENT_PENDING`. -/
  proofState : String := ""
  /-- B (docs/TERMINATION.md): a row the translator generated for a declaration (its termination
  obligation's statement, its unfolding equation): the source declaration and the kind. -/
  synthesizedFrom : String := ""
  syntheticKind : String := ""
  /-- Rows generated together with this one (emitted before it). -/
  synthetic : Array DeclResult := #[]
  deriving Inhabited

def DeclResult.ok (r : DeclResult) : Bool :=
  r.status == "TRANSLATED_AND_CHECKED" || r.status == "BOOTSTRAP_RESOLVED"

/-- Assembly: a proof task whose final theorem `Rocq.<leaf>` was assembled is available to its
dependents like an accepted declaration. -/
def DeclResult.available (r : DeclResult) : Bool := r.ok || r.proofTarget.isSome

/-- An attempt that added its declaration: translated, or (statement mode) kernel-checked as a pending
validation artifact; the retry ladders stop there. -/
def DeclResult.accepted (r : DeclResult) : Bool := r.ok || r.status == "PENDING_KERNEL_CHECKED"

/-- A finished row of any kind: accepted, or (statement mode) its statement kernel-checked, with or
without pending hypotheses. The fallback stages of `translateSource` stop there. -/
def DeclResult.good (r : DeclResult) : Bool :=
  r.accepted || r.status == "STATEMENT_KERNEL_CHECKED" || r.status == "STATEMENT_PENDING_KERNEL_CHECKED"

/-- D18: all level expressions of `es`. -/
def levelExprs (es : Array Expr) : Std.HashSet Level := Id.run do
  let mut seen : Std.HashSet Expr := {}
  let mut out : Std.HashSet Level := {}
  let mut todo := es
  while !todo.isEmpty do
    let x := todo.back!
    todo := todo.pop
    if seen.contains x then continue
    seen := seen.insert x
    match x with
    | .sort l => out := out.insert l
    | .const _ ls => out := out.insertMany ls
    | .app f a => todo := (todo.push f).push a
    | .lam _ t b _ | .forallE _ t b _ => todo := (todo.push t).push b
    | .letE _ t v b _ => todo := ((todo.push t).push v).push b
    | .mdata _ b | .proj _ _ b => todo := todo.push b
    | _ => pure ()
  return out

/-- D31b: the parameters in the upper level of a wrapper. -/
def collectPULiftParams (t : Expr) : Array Name := Id.run do
  let mut out : Array Name := #[]
  let mut todo := #[t]
  let mut seen : Std.HashSet Expr := {}
  while !todo.isEmpty do
    let e := todo.back!
    todo := todo.pop
    if seen.contains e then continue
    seen := seen.insert e
    match e with
    | .const ``PULift (u :: _) => for p in (Lean.collectLevelParams {} (.sort u)).params do unless out.contains p do out := out.push p
    | .app f a => todo := todo.push f |>.push a
    | .lam _ a b _ | .forallE _ a b _ => todo := todo.push a |>.push b
    | .letE _ a v b _ => todo := todo.push a |>.push v |>.push b
    | .mdata _ a | .proj _ _ a => todo := todo.push a
    | _ => pure ()
  return out

/-- D18: the parameters (source levels) that can be dropped: each occurs in the same level expressions, with the same offsets, as
a parameter that is kept. Nothing is dropped if some expression has no normal form (`imax`). -/
def jointParams (f : IR.UniverseFacts) (es : Array Expr) (globals : Array String) : Array (String × String) := Id.run do
  if globals.size < 2 then return #[]
  let mut sig : Std.HashMap Name (Array (Nat × Nat)) := {}
  let mut i := 0
  for l in levelExprs es do
    if !l.hasParam then continue
    i := i + 1
    let some (_, ps) := levelNF l | return #[]
    for (p, k) in ps do sig := sig.insert p ((sig.getD p #[]).push (i, k))
  let mut classes : Array (Array String) := #[]
  for g in globals do
    let some sg := sig[levelParamName g]? | continue
    match classes.findIdx? (fun c => sig[levelParamName c[0]!]? == some sg) with
    | some j => classes := classes.modify j (·.push g)
    | none => classes := classes.push #[g]
  let mut out := #[]
  for c in classes do
    if c.size < 2 then continue
    let above (g : String) : Nat := (c.filter fun q => q != g && (f.rel q g == "le" || f.rel q g == "lt")).size
    let keep := (c.find? f.forceOwn.contains).getD (c.foldl (fun b g => if above g > above b then g else b) c[0]!)
    out := out ++ (c.filter (· != keep)).map (·, keep)
  return out

/-- D18: `e` with the parameters renamed by `to`, levels simplified. -/
def mergeParams (to : Name → Option Level) (e : Expr) : Expr :=
  let go (l : Level) : Level := (l.substParams to).normalize
  e.replace fun
    | .sort l => some (.sort (go l))
    | .const n ls => some (.const n (ls.map go))
    | _ => none

/-- D18: the declaration with its joint parameters dropped. -/
def joinParams (f : IR.UniverseFacts) (ok : Bool) (lparams : List Name) (globals implicitLevels : Array String)
    (interp : Array (String × Level)) (ty val : Expr) :
    List Name × Array String × Array String × Array (String × Level) × Expr × Expr × Array String :=
  let es := match ty with | .sort l => if l.hasParam then #[ty, val] else #[ty] | _ => #[ty]
  let joined := if ok then jointParams f es globals else #[]
  if joined.isEmpty then (lparams, globals, implicitLevels, interp, ty, val, #[]) else
  let to (l : Name) : Option Level := (joined.find? fun (q, _) => levelParamName q == l).map fun (_, k) => .param (levelParamName k)
  let gone (g : String) : Bool := joined.any (·.1 == g)
  (lparams.filter fun l => (to l).isNone, globals.filter (!gone ·), implicitLevels.filter (!gone ·),
    interp.map (fun (l, x) => (l, (x.substParams to).normalize)), mergeParams to ty, mergeParams to val, #[s!"JOINT_PARAMS: {joined} joined with a parameter they always occur with"])

/-- Source checking flags that the pilot accepts: everything checked, no impredicative Set, no UIP. -/
def relaxedFlags (native : Json) : Array String := Id.run do
  let flags := (native.getObjVal? "typing_flags").toOption.getD .null
  let get (k : String) : Option Bool := (flags.getObjValAs? Bool k).toOption
  let mut bad := #[]
  for k in ["check_guarded", "check_positive", "check_universes", "check_eliminations"] do
    if get k != some true then bad := bad.push k
  for k in ["impredicative_set", "allow_uip"] do
    if get k != some false then bad := bad.push k
  return bad

private def fromTransError (base : DeclResult) (e : TransError) : DeclResult :=
  { base with status := e.status, message := e.msg, path := e.path.reverse }

/-- Statement mode: a declaration that exists only as a statement (its proof is a task for the Lean
proving agent) or that needs such a proof. It is not available as a Lean term yet; whatever needs it
is pending, not failed. -/
def pendingStatus (s : String) : Bool :=
  s == "STATEMENT_KERNEL_CHECKED" || s == "STATEMENT_PENDING_KERNEL_CHECKED" || s == "PENDING_KERNEL_CHECKED" ||
  s == "OBLIGATIONS_PENDING"

/-- Dependencies that are missing, failed, or pending on proofs (statement mode). -/
private def blockedDeps (results : Std.HashMap String DeclResult) (deps : Array String) :
    Array String × Array String × Array String :=
  deps.foldl (init := (#[], #[], #[])) fun (missing, failed, pending) d =>
    match results[d]? with
    | none => (missing.push d, failed, pending)
    | some r => if r.available || r.globalPrem then (missing, failed, pending)
      else if pendingStatus r.status then (missing, failed, pending.push d) else (missing, failed.push d, pending)

/-- Global levels of an inductive block (single body): arity and constructor types, sorted. -/
def globalsOfInd (i : IR.InductiveDecl) : Array String :=
  (i.bodies.foldl (fun acc (b : IR.OneInd) => b.ctors.foldl (fun acc c => globalsOf c.type acc) (globalsOf b.type acc)) {}).toArray.qsort (· < ·)

/-- Global levels of a constant that are generalized: those of its type (sorted); proof-local
levels of the body are solved instead (R2B). -/
def globalsOf' (c : IR.ConstantDecl) : Array String :=
  (globalsOf c.type).toArray

/-- The target declaration of a constant, by target kind. -/
def mkConstDecl (name : Name) (kind : String) (lps : List Name) (ty val : Expr) : MetaM Declaration := do
  match kind with
  | "def" =>
    let h := ReducibilityHints.regular (getMaxHeight (← getEnv) val + 1)
    return .defnDecl { name, levelParams := lps, type := ty, value := val, hints := h, safety := .safe, all := [name] }
  | "theorem" => return .thmDecl { name, levelParams := lps, type := ty, value := val, all := [name] }
  | _ => return .opaqueDecl { name, levelParams := lps, type := ty, value := val, isUnsafe := false, all := [name] }

/-- Insert a declaration through the kernel (`addChecked`). Assembly (`reuse`, docs/ASSEMBLY.md):
the validated statement library is imported, so a declaration whose names it already contains is
not added again — it must be *identical* to the imported one (same kind, universe parameters, type,
value / constructors), which the kernel checked when the library was built; anything else is
rejected. A declaration with new names is kernel-checked as usual. -/
def addOrReuse (reuse : Bool) (decl : Declaration) : CoreM KernelResult := do
  unless reuse do return ← addChecked decl
  let env ← getEnv
  let differs (n : Name) : KernelResult := .rejected s!"{n} differs from the declaration of the validated library"
  let same (a b : Expr) : Bool := a == b
  match decl with
  | .defnDecl v =>
    match env.find? v.name with
    | none => addChecked decl
    | some (.defnInfo w) => return if w.levelParams == v.levelParams && same w.type v.type && same w.value v.value then .accepted else differs v.name
    | some _ => return differs v.name
  | .thmDecl v =>
    match env.find? v.name with
    | none => addChecked decl
    | some (.thmInfo w) => return if w.levelParams == v.levelParams && same w.type v.type && same w.value v.value then .accepted else differs v.name
    | some _ => return differs v.name
  | .opaqueDecl v =>
    match env.find? v.name with
    | none => addChecked decl
    | some (.opaqueInfo w) => return if w.levelParams == v.levelParams && same w.type v.type && same w.value v.value then .accepted else differs v.name
    | some _ => return differs v.name
  | .inductDecl lps np types _ =>
    let present := types.filter fun t => env.contains t.name
    if present.isEmpty then return ← addChecked decl
    unless present.length == types.length do return .rejected "an inductive block is only partly present in the validated library"
    for t in types do
      match env.find? t.name with
      | some (.inductInfo w) =>
        unless w.levelParams == lps && w.numParams == np && same w.type t.type && w.ctors == t.ctors.map (·.name) do
          return differs t.name
        for c in t.ctors do
          match env.find? c.name with
          | some (.ctorInfo cv) => unless same cv.type c.type do return differs c.name
          | _ => return differs c.name
      | _ => return differs t.name
    return .accepted
  | _ => addChecked decl

/-- Justification of defaulted universe levels (docs/UNIVERSE_TRANSLATION.md, R3'): the declaration
with each residual level as a fresh universe parameter must be accepted by the kernel, i.e. it is
well typed for *every* value of those levels, so the default `0` chooses nothing. (Assembly: the
target name exists in the imported library, so the check uses an auxiliary name.) -/
def justifyResiduals (name : Name) (kind : String) (lps resid : List Name) (gty gval : Expr) (reuse : Bool := false) :
    MetaM (Option String) := do
  if resid.isEmpty then return none
  let name := if reuse then name ++ `_rocq2lean_residual_check else name
  match ← checkOnly (← mkConstDecl name kind (lps ++ resid) gty gval) with
  | .accepted => return none
  | .rejected msg => return some s!"defaulted universe level(s) {resid} not justified: the declaration is not valid for every value ({msg})"

/-- B: a translator-generated termination-obligation leaf (`transFixWf`). -/
def isTerminationLeaf (l : String) : Bool := (l.splitOn "__rocq2lean_termination_").length == 2

/-- The type of the `j`-th leading binder of `e` (a ∀ or λ telescope). -/
def binderTypeAt? : Expr → Nat → Option Expr
  | .forallE _ t _ _, 0 | .lam _ t _ _, 0 => some t
  | .forallE _ _ b _, j + 1 | .lam _ _ b _, j + 1 => binderTypeAt? b j
  | _, _ => none

/-- `e` with the type of its `j`-th leading binder replaced by `t`. -/
def setBinderTypeAt : Expr → Nat → Expr → Expr
  | .forallE n _ b bi, 0, t => .forallE n t b bi
  | .lam n _ b bi, 0, t => .lam n t b bi
  | .forallE n d b bi, j + 1, t => .forallE n d (setBinderTypeAt b j t) bi
  | .lam n d b bi, j + 1, t => .lam n d (setBinderTypeAt b j t) bi
  | e, _, _ => e

/-! ### C: no specialization at a level the source leaves free

Independent copy in `tools/audit.py` (`check_statement_generality`). A universe argument of a
reference `c.{σ…} a₁ … aₙ` for a source level `l` of `c` that is not a level of the declaration is
*free* when the source graph does not force `l ≤ Set` and no applied argument determines it (`c`'s
parameter for `l` occurs in no applied binder's domain; a pending artifact's hypothesis binders do not
count: their levels are the translator's choice). Fixing a free level (`∀ Job : Equality.type.{0,0}`)
makes the declaration range over a smaller universe than the source's. Type arguments fixed by
sibling arguments (`@Eq A a b`) are not inspected. -/

private def binderDomains (t : Expr) (n : Nat) : Array Expr := Id.run do
  let mut out := #[]
  let mut t := t
  while out.size < n do
    match t with
    | .forallE _ d b _ => out := out.push d; t := b
    | _ => break
  return out

/-- Leading hypothesis binders (`h_<leaf>`) of a pending artifact. -/
private def hypBinderCount (n : Name) (t : Expr) : Nat := Id.run do
  unless n.toString.startsWith "RocqPending." do return 0
  let mut k := 0
  let mut t := t
  repeat
    match t with
    | .forallE x _ b _ =>
      if x.toString.startsWith "h_" then k := k + 1; t := b else break
    | _ => break
  return k

/-- D30: the type of a constant; for a global premise the statement behind its name. -/
def premiseType (env : Environment) (ci : ConstantInfo) : Expr :=
  if ci.name.getRoot != `RocqPremise then ci.type else
  match ci.type with
  | .const n us => match env.find? n with
    | some (.defnInfo v) => v.value.instantiateLevelParams v.levelParams us
    | _ => ci.type
  | _ => ci.type

private def freeLevelRef (env : Environment) (facts : IR.UniverseFacts) (own : List Name) (n : Name)
    (us : List Level) (nargs : Nat) : Option String := Id.run do
  let some ci := env.find? n | return none
  let lps := ci.levelParams
  if lps.length != us.length then return none
  let pty := premiseType env ci
  let doms := (binderDomains pty nargs).extract (hypBinderCount n pty) nargs
  for (p, σ) in lps.zip us do
    unless p.toString.startsWith "u_" do continue      -- (R6 universe variables, Lean's own constants)
    if own.contains p then continue                     -- (a level of the declaration: R3)
    -- R-CARRIER P2: a declaration that owns a copy of the level (`u_l__c<k>`, one per independent class)
    -- owns the level, as for `own.contains p` above: its arguments are R3/coherence-checked (the referenced
    -- parameter may itself be a copy of the same source level)
    let base (x : Name) : String := (x.toString.splitOn "__c").head!
    if own.any (fun q => q != p && base q == base p && (q.toString.splitOn "__c").length > 1) then continue
    -- (an argument max(q₁, …) of own parameters (or copies) whose source levels are all *equal* to the
    -- referenced level in the source graph (≤ both ways) is that level's reading, not a specialization)
    let srcOf (x : Name) : Option String := facts.ofParam (Name.mkSimple (base x))
    -- Only source-indexed generalized parameters are governed by R3G.
    -- Lean's own parameters (e.g. Eq.u_1) can share the textual prefix;
    -- their instances are fixed by the source-checked surrounding type.
    if (srcOf p).isNone then continue
    if let some lp := srcOf p then
      if let some (c, ps) := levelNF σ.normalize then
        if c == 0 && !ps.isEmpty && ps.all (fun (q, k) => k == 0 && own.contains q &&
            match srcOf q with
            | some m => entails facts m lp 0 && entails facts lp m 0
            | none => false) then continue
      -- (rule R, general form: an argument over own levels equal to the referenced level at every model
      -- of the source facts, e.g. a referenced definition's R2F reading `max (u_l, u_m, …)` with `m ≤ l`, is
      -- that level, not a specialization)
      let ownSrc : Array String := own.toArray.filterMap fun q =>
        if (q.toString.splitOn "__c").length > 1 then none else facts.ofParam q
      if (p.toString.splitOn "__c").length == 1 && σ.hasParam && equalAtModels facts (ownSrc.push lp) σ (.param p) then continue
    if !σ.hasParam then
      if let some l := facts.ofParam p then
        if entails facts l "Set" 0 then continue
    if doms.any (fun d => (collectLevelParams {} d).params.contains p) then continue
    return some s!"{n}: the level of {p} is free in the source (no applied argument determines it, the source graph does not force it) but its argument is {σ}, not {p}"
  return none

private def siblingFixed (env : Environment) (n : Name) (nargs : Nat) : Array Nat := Id.run do
  let some ci := env.find? n | return #[]
  let doms := binderDomains (premiseType env ci) nargs
  let mut out := #[]
  for j in [0:doms.size] do
    if doms[j]!.isSort && ((List.range doms.size).any fun k => j < k && doms[k]!.hasLooseBVar (k - j - 1)) then
      out := out.push j
  return out

/-- A reference `n.{us}` applied to `k` arguments. -/
abbrev LevelRef := Name × List Level × Nat

/-- State of `freeLevelPinM`: the subterms already found without a pin, the references already found
fine, and the last reference that pins a level. -/
abbrev PinState := Std.HashSet Expr × Std.HashSet LevelRef × Option LevelRef

/-- The first reference in `e` that pins a free level (`freeLevelRef`), searching each subterm once. -/
partial def freeLevelPinM (env : Environment) (facts : IR.UniverseFacts) (own : List Name) (e : Expr) :
    StateM PinState (Option String) := do
  if (← get).1.contains e then return none
  let ref (n : Name) (us : List Level) (k : Nat) : StateM PinState (Option String) := do
    if us.isEmpty || (← get).2.1.contains (n, us, k) then return none
    let r := freeLevelRef env facts own n us k
    if r.isNone then modify fun (a, b, c) => (a, b.insert (n, us, k), c) else modify fun (a, b, _) => (a, b, some (n, us, k))
    return r
  let r ← match e with
    | .app .. =>
      if e.getAppFn.isLambda then freeLevelPinM env facts own e.headBeta else do
      let f := e.getAppFn
      let args := e.getAppArgs
      let r ← match f with
        | .const n us => ref n us args.size
        | _ => freeLevelPinM env facts own f
      if r.isSome then pure r else do
      let skip := match f with
        | .const n _ => siblingFixed env n args.size
        | _ => #[]
      let mut out := none
      for i in [0:args.size] do
        if skip.contains i then continue
        if let some m ← freeLevelPinM env facts own args[i]! then
          out := some m
          break
      pure out
    | .const n us => ref n us 0
    | .forallE _ d b _ | .lam _ d b _ => do
      if let some m ← freeLevelPinM env facts own d then pure (some m) else freeLevelPinM env facts own b
    | .letE _ _ v b _ => freeLevelPinM env facts own (b.instantiate1 v)
    | .mdata _ b | .proj _ _ b => freeLevelPinM env facts own b
    | _ => pure none
  if r.isNone then modify fun (a, b) => (a.insert e, b)
  return r

def freeLevelPin (env : Environment) (facts : IR.UniverseFacts) (own : List Name) (e : Expr) : Option String :=
  (freeLevelPinM env facts own e ({}, {}, none)).1

/-- The level parameters that occur in the expressions `es`. -/
def paramsIn (es : Array Expr) : Std.HashSet Name :=
  es.foldl (init := {}) fun m d => (collectLevelParams {} d).params.foldl (·.insert ·) m

/-- Run a definitional-equality test with every definition unfolded and a large budget of its own, and
keep nothing it assigned; `false` when the budget runs out. -/
def probeDefEq (x : MetaM Bool) : MetaM Bool := do
  let s ← saveState
  let r ← tryCatchRuntimeEx (withTheReader Core.Context (fun c => { c with maxHeartbeats := 40000000, maxRecDepth := 8192 })
      (withCurrHeartbeats <| withTransparency .all x)) fun _ => pure false
  s.restore
  return r

/-- D35: is `n.{us}` definitionally equal to `n` at arbitrary levels in the places where `us` is a fixed number? -/
def sameAtAnyLevel (n : Name) (us : List Level) (nargs : Nat) : MetaM Bool := do
  let some ci := (← getEnv).find? n | return false
  unless ci.hasValue && n.getRoot == `Rocq && ci.levelParams.length == us.length do return false
  let inDoms := paramsIn (binderDomains ci.type nargs)
  let us' := (ci.levelParams.zip us).map fun (p, σ) => if σ.hasMVar || inDoms.contains p then σ else .param (p.appendAfter "_any")
  probeDefEq do
    unless ← isDefEq (← instantiateTypeLevelParams ci.toConstantVal us) (← instantiateTypeLevelParams ci.toConstantVal us') do return false
    isDefEq (mkConst n us) (mkConst n us')

/-- D37: the source levels of `n.{us}` that are fixed and not determined by an argument. -/
def fixedSources (env : Environment) (facts : IR.UniverseFacts) (n : Name) (us : List Level) (k : Nat) : Array String := Id.run do
  let some ci := env.find? n | return #[]
  let pty := premiseType env ci
  let inDoms := paramsIn ((binderDomains pty k).extract (hypBinderCount n pty) k)
  let mut out := #[]
  for (p, σ) in ci.levelParams.zip us do
    if σ.hasParam || inDoms.contains p then continue
    if let some l := facts.ofParam (Name.mkSimple (p.toString.splitOn "__c").head!) then
      unless entails facts l "Set" 0 || out.contains l do out := out.push l
  return out

/-- D37: `e` with the fixed arguments for the source levels `ls` replaced by one arbitrary level each. -/
def atAnyLevel (env : Environment) (facts : IR.UniverseFacts) (ls : Array String) (e : Expr) : Expr :=
  e.replace fun
    | .const m vs@(_ :: _) => match env.find? m with
      | some ci => if ci.levelParams.length != vs.length then none else
        some (.const m ((ci.levelParams.zip vs).map fun (p, σ) => if σ.hasParam || σ.hasMVar then σ else
          match facts.ofParam (Name.mkSimple (p.toString.splitOn "__c").head!) with
          | some l => if ls.contains l then .param (Name.mkSimple ("any_" ++ l)) else σ
          | none => σ))
      | none => none
    | _ => none

/-- D37: the closed applications in `e` that contain the reference `n.{us}`, smallest first. -/
def closedAround (e : Expr) (n : Name) (us : List Level) : Array Expr := Id.run do
  let mut out : Array Expr := #[]
  let mut seen : Std.HashSet Expr := {}
  let mut todo := #[e]
  let c := mkConst n us
  while !todo.isEmpty do
    let x := todo.back!
    todo := todo.pop
    if seen.contains x then continue
    seen := seen.insert x
    if (x.find? (· == c)).isNone then continue
    match x with
    | .app .. =>
      if !x.hasLooseBVars && !x.hasFVar then out := out.push x
      todo := todo ++ x.getAppArgs
      unless x.getAppFn.isConst do todo := todo.push x.getAppFn
    | .lam _ a b _ | .forallE _ a b _ => todo := todo.push a |>.push b
    | .letE _ a v b _ => todo := todo.push a |>.push v |>.push b
    | .mdata _ a | .proj _ _ a => todo := todo.push a
    | _ => pure ()
  return out.qsort fun a b => a.sizeWithoutSharing < b.sizeWithoutSharing

/-- D37: is `x` the same for every value of the source levels `ls`? -/
def exprAtAnyLevel (facts : IR.UniverseFacts) (ls : Array String) (x : Expr) : MetaM Bool := do
  if ls.isEmpty then return false
  let y := atAnyLevel (← getEnv) facts ls x
  if y == x then return false
  probeDefEq (isDefEq x y)

/-- D35: `freeLevelPin`, where a reference that does not depend on its fixed levels is accepted. -/
def freeLevelPinD (facts : IR.UniverseFacts) (own : List Name) (e : Expr) (known : IO.Ref (Std.HashMap LevelRef Bool)) : MetaM (Option String) := do
  let env ← getEnv
  let mut fine : Std.HashSet LevelRef := {}
  let mut e := e
  for _ in [0:600] do
    let (r, st) := (freeLevelPinM env facts own e).run ({}, fine, none)
    let some m := r | return none
    let some (n, us, k) := st.2.2 | return some m
    let ok ← match (← known.get)[(n, us, k)]? with
      | some b => pure b
      | none => do
        let b ← sameAtAnyLevel n us k
        known.modify (·.insert (n, us, k) b)
        if ← tracing then traceNow s!"SAMELEVEL {n} {b}"
        pure b
    unless ok do
      let ls := fixedSources env facts n us k
      let mut hit := false
      for x in (closedAround e n us).extract 0 8 do
        if ← exprAtAnyLevel facts ls x then
          if ← tracing then traceNow s!"SAMEEXPR {n} {ls} in {x.getAppFn.constName?}"
          e := e.replace fun z => if z == x then some (.sort .zero) else none
          hit := true
          break
      unless hit do return some m
      fine := st.2.1
      continue
    fine := st.2.1.insert (n, us, k)
  return some "too many references at fixed levels"

/-- D11': `e` with the universe arguments of the global premises left out (for analysis only, never added to Lean). -/
def maskPremises (e : Expr) : Expr :=
  e.replace fun
    | .const n (_ :: _) => if n.getRoot == `RocqPremise && (match n with | .str _ "type" => false | _ => true) then some (.const n []) else none
    | _ => none

/-- D16: `max(Set+1, u)` as `max(Set, u)`, only beside a level variable. -/
def lowerPropSort : IR.SortIR → IR.SortIR
  | .type u => if u.any (fun e => e.level matches .global _) && u.any (fun e => e.level matches .set && e.offset == 1) then
      .type (u.map fun e => if e.level matches .set && e.offset == 1 then { e with offset := 0 } else e) else .type u
  | x => x

/-- D16: the sum of the offsets over `Set`. -/
def sortSize : IR.SortIR → Nat
  | .type u => u.foldl (fun n e => if e.level matches .set then n + e.offset else n) 0
  | _ => 0

partial def lowerPropConcl : IR.Term → IR.Term
  | .prod n t b => .prod n t (lowerPropConcl b)
  | .sort x => .sort (lowerPropSort x)
  | t => t

/-- D49: `t` with every `.rel i` (i > k) lowered by one; `none` if `.rel k` occurs, or at a match/fix (binders not counted here). -/
partial def irLower (k : Nat) : IR.Term → Option IR.Term
  | .rel i => if i == k then none else if i > k then some (.rel (i - 1)) else some (.rel i)
  | .var id => some (.var id)
  | .evar e args => do return .evar e (← args.mapM (irLower k))
  | .sort x => some (.sort x)
  | .cast c kd ty => do return .cast (← irLower k c) kd (← irLower k ty)
  | .prod n ty b => do return .prod n (← irLower k ty) (← irLower (k+1) b)
  | .lam n ty b => do return .lam n (← irLower k ty) (← irLower (k+1) b)
  | .letIn n v ty b => do return .letIn n (← irLower k v) (← irLower k ty) (← irLower (k+1) b)
  | .app f args => do return .app (← irLower k f) (← args.mapM (irLower k))
  | .const c u => some (.const c u)
  | .ind i u => some (.ind i u)
  | .construct i j u => some (.construct i j u)
  | .proj i np a t => do return .proj i np a (← irLower k t)
  | .prim kd raw => some (.prim kd raw)
  | _ => none

/-- D49: unused lets removed (zeta), outside match/fix; with the number removed. -/
partial def dropDeadLets : IR.Term → IR.Term × Nat
  | .letIn n v ty b =>
    let (b', k1) := dropDeadLets b
    match irLower 0 b' with
    | some b'' => (b'', k1 + 1)
    | none =>
      let (v', k2) := dropDeadLets v
      let (ty', k3) := dropDeadLets ty
      (.letIn n v' ty' b', k1 + k2 + k3)
  | .prod n ty b => let (ty', a) := dropDeadLets ty; let (b', c) := dropDeadLets b; (.prod n ty' b', a + c)
  | .lam n ty b => let (ty', a) := dropDeadLets ty; let (b', c) := dropDeadLets b; (.lam n ty' b', a + c)
  | .cast t kd ty => let (t', a) := dropDeadLets t; let (ty', c) := dropDeadLets ty; (.cast t' kd ty', a + c)
  | .app f args =>
    let (f', a) := dropDeadLets f
    let rs := args.map dropDeadLets
    (.app f' (rs.map (·.1)), rs.foldl (fun m x => m + x.2) a)
  | t => (t, 0)

/-- C9: does `t` end (after its products) in one of the types `big`? -/
partial def endsInBig (big : Std.HashSet String) : IR.Term → Bool
  | .prod _ _ b => endsInBig big b
  | .app f _ => endsInBig big f
  | .ind i _ => big.contains i.mind
  | _ => false

/-- C9: a binder that is a family of structures. -/
partial def famBinder (big : Std.HashSet String) : IR.Term → Bool
  | .prod _ (.prod _ _ b) c => endsInBig big b || famBinder big c
  | .prod _ _ c => famBinder big c
  | _ => false

/-- C9: the number of quantified variables (at any depth) that are a type (`T : Type 0`) or of a structure type in
`Type 1` or above, whose levels are all constants. -/
def fixedBinders (env : Environment) (e : Expr) : Nat := Id.run do
  let mut n := 0
  let mut seen : Std.HashSet Expr := {}
  let mut todo := #[e]
  while !todo.isEmpty do
    let x := todo.back!
    todo := todo.pop
    if seen.contains x then continue
    seen := seen.insert x
    match x with
    | .forallE _ t b _ | .lam _ t b _ =>
      if let .sort l := t.getForallBody then
        if (collectLevelParams {} (.sort l)).params.isEmpty && Level.geq l.normalize (.succ .zero) then n := n + 1
      if let .const s ls := t.getForallBody.getAppFn then
        if !ls.isEmpty && ls.all (fun l => (collectLevelParams {} (.sort l)).params.isEmpty) then
          if let some (.inductInfo v) := env.find? s then
            if let .sort l := v.type.getForallBody then
              if Level.geq (l.instantiateParams v.levelParams ls).normalize (.succ (.succ .zero)) then n := n + 1
      todo := (todo.push t).push b
    | .app f a => todo := (todo.push f).push a
    | .letE _ t v b _ => todo := ((todo.push t).push v).push b
    | .mdata _ b | .proj _ _ b => todo := todo.push b
    | _ => pure ()
  return n

/-- D12: the source levels of each argument class, in order. -/
def classIndex (xs : Array (String × Level)) : Std.HashMap Level (Array String) :=
  xs.foldl (init := {}) fun m (l, σ) => m.alter σ fun o => some ((o.getD #[]).push l)

/-- D12: the arguments of each source level, in order. -/
def levelIndex (xs : Array (String × Level)) : Std.HashMap String (Array Level) :=
  xs.foldl (init := {}) fun m (l, σ) => m.alter l fun o => some ((o.getD #[]).push σ)

private def peelBinders (e : Expr) (k : Nat) : Expr :=
  match k, e with
  | k + 1, .forallE _ _ b _ | k + 1, .lam _ _ b _ => peelBinders b k
  | _, e => e

/-- The binder domains of a definition's type (its quantification ranges), after `k` hypotheses. -/
private def typeDomains (t : Expr) : Array Expr := Id.run do
  let mut out := #[]
  let mut t := t
  repeat
    match t with
    | .forallE _ d b _ => out := out.push d; t := b
    | _ => break
  return out

/-- The body under `k` leading `fun`s, none when there are fewer. -/
private def peelLams? : Nat → Expr → Option Expr
  | 0, e => some e
  | k + 1, .lam _ _ b _ => peelLams? k b
  | _, _ => none

/-- P3: leading hypothesis binders of the same leaf at the same type (after universe solving) are
collapsed into the first; returns the new type, value and the indices of the kept binders. -/
def collapseHyps (ty val : Expr) (names : Array String) : MetaM (Expr × Expr × Array Nat) := do
  let n := names.size
  forallBoundedTelescope ty n fun xs tb => do
    -- M58: all variables are put in at once (`instantiateLambda` goes through the whole value again for each
    -- hypothesis; field galois gal_matrix: 386 s before the kernel)
    let vb ← match peelLams? xs.size val with
      | some b => pure (b.instantiateRev xs)
      | none => instantiateLambda val xs
    let mut keep : Array Nat := #[]
    let mut dupOf : Array (Expr × Expr) := #[]
    -- M48: the normalized type of each hypothesis, computed once (it was computed again for every pair)
    let mut nt : Array Expr := #[]
    for j in [0:xs.size] do
      -- (types compared with every universe level normalized: `max a b` and `max b a` are one type, as for
      -- the audit's copy of this check)
      let normLv (e : Expr) : Expr := e.replaceLevel fun l => some l.normalize
      nt := nt.push (normLv (← instantiateMVars (← inferType xs[j]!)))
      let tj := nt[j]!.replaceFVars (dupOf.map (·.1)) (dupOf.map (·.2))
      let mut canon : Option Nat := none
      for i in keep do
        if canon.isNone && names[i]! == names[j]! then
          if nt[i]! == tj then canon := some i
      match canon with
      | some i => dupOf := dupOf.push (xs[j]!, xs[i]!)
      | none => keep := keep.push j
    if keep.size == xs.size then return (ty, val, keep)
    -- (M58: one table for both replacements, one pass; `replaceFVars` searches its array at every variable)
    let canonOf : Std.HashMap FVarId FVarId := dupOf.foldl (fun m (x, y) => m.insert x.fvarId! y.fvarId!) {}
    let rec go (k : Nat) (vars : Array Expr) (sub : Std.HashMap FVarId Expr) : MetaM (Expr × Expr) := do
      let tr (e : Expr) : Expr := e.replace fun
        | .fvar f => let g := canonOf.getD f f
                     some ((sub[g]?).getD (.fvar g))
        | e => if e.hasFVar then none else some e
      if h : k < keep.size then
        let x := xs[keep[k]]!
        let t := tr (← instantiateMVars (← inferType x))
        withLocalDeclD (← x.fvarId!.getUserName) t fun y => go (k + 1) (vars.push y) (sub.insert x.fvarId! y)
      else
        return (← mkForallFVars vars (tr tb), ← mkLambdaFVars vars (tr vb))
    termination_by keep.size - k
    let (t', v') ← go 0 #[] {}
    return (t', v', keep)

/-! ### Binder-level independence (statements; independent copy in tools/audit.py)

The quantification ranges of a statement are the sorts of its binders. The translation must keep the
binder levels as independent as the source keeps them: if, for every value of the universe
parameters, the translated level of binder level `b₁` is at most that of `b₂` (for instance the two
are identified by unification through a reference whose parameters share one level), the source must
entail `b₁ ≤ b₂`; a binder level translated to a closed level must be forced `≤ Set` by the source.
Otherwise the statement ranges over fewer types than the source (narrowing). -/

/-- The levels occurring in the binder domains of the ∀-telescope of a source statement. -/
partial def binderLevelsIR : IR.Term → Array String
  | .prod _ a b => ((globalsOf a).toArray ++ binderLevelsIR b).toList.eraseDups.toArray
  | _ => #[]

/-! ### Jointly occurring level metavariables (P2, ITERATION_LOG entry 7)

After unification, a few level metavariables may occur only together, as the summands (with equal
offsets) of one `max` in every level expression of the declaration (Lean's unifier cannot invert
`max`, so a reference's level class is left as `max ?a ?b`). The declaration then depends only on
their maximum: identifying them loses no generality (every value of the maximum is reached with
`?a = ?b`), and the class becomes one metavariable that R3G names after its source level. Nothing
else is identified; the reference-generality and binder-independence checks validate the result. -/

partial def collectLevelsOf (e : Expr) (acc : Array Level) : Array Level :=
  match e with
  | .sort l => acc.push l
  | .const _ ls => acc ++ ls.toArray
  | .app f a => collectLevelsOf a (collectLevelsOf f acc)
  | .lam _ t b _ | .forallE _ t b _ => collectLevelsOf b (collectLevelsOf t acc)
  | .letE _ t v b _ => collectLevelsOf b (collectLevelsOf v (collectLevelsOf t acc))
  | .mdata _ b | .proj _ _ b => collectLevelsOf b acc
  | _ => acc

/-- The metavariable summands `?m + k` of a level, and whether it contains `imax` (then none of its
metavariables is identified). -/
partial def mvarSummands : Level → Array (LMVarId × Nat) × Bool
  | .mvar m => (#[(m, 0)], false)
  | .succ l => let (a, b) := mvarSummands l; (a.map fun (m, k) => (m, k + 1), b)
  | .max a b => let (x, f) := mvarSummands a; let (y, g) := mvarSummands b; (x ++ y, f || g)
  | .imax a b => let (x, _) := mvarSummands a; let (y, _) := mvarSummands b; (x ++ y, true)
  | _ => (#[], false)

/-- `l` instantiated; a `max` of one metavariable with itself (after identification) is that
metavariable. -/
def instCollapse (l : Level) : MetaM Level := do
  let v ← instantiateLevelMVars l
  let n := v.normalize
  return if n.isMVar then n else v

/-- Identify the metavariables of every jointly occurring group; returns the groups identified. -/
def identifyJointMVars (es : Array Expr) : MetaM (Array (Array LMVarId)) := do
  let mut groups : Array (Array (LMVarId × Nat) × Bool) := #[]
  for e in es do
    for l in collectLevelsOf (← instantiateMVars e) #[] do
      let (g, im) := mvarSummands (← instantiateLevelMVars l)
      unless g.isEmpty do groups := groups.push (g, im)
  let setOf (g : Array (LMVarId × Nat)) : Array LMVarId := (g.map (·.1)).toList.eraseDups.toArray
  let mut done : Array LMVarId := #[]
  let mut out := #[]
  for (g, im) in groups do
    let S := setOf g
    if im || S.size < 2 || S.any done.contains then continue
    -- every expression mentioning a member mentions exactly S, each member with one common offset
    let ok := groups.all fun (g', im') =>
      let S' := setOf g'
      !(S'.any S.contains) || (!im' && S'.size == S.size && S'.all S.contains &&
        (g'.map (·.2)).toList.eraseDups.length == 1)
    if ok then
      for m in S[1:] do assignLevelMVar m (.mvar S[0]!)
      done := done ++ S
      out := out.push S
  return out

/-- A normalized level as (constant, summands `p + k`); none outside the fragment (imax, mvars). -/
partial def levelParts : Level → Option (Nat × Array (Name × Nat))
  | .zero => some (0, #[])
  | .succ l => (levelParts l).map fun (c, ps) => (c + 1, ps.map fun (p, k) => (p, k + 1))
  | .param p => some (0, #[(p, 0)])
  | .max a b => do
    let (c1, p1) ← levelParts a
    let (c2, p2) ← levelParts b
    pure (max c1 c2, p1 ++ p2)
  | _ => none

/-- `σ₁ ≤ σ₂` for every value of the parameters. -/
def levelDominated (σ₁ σ₂ : Level) : Bool :=
  match levelParts σ₁.normalize, levelParts σ₂.normalize with
  | some (c1, p1), some (c2, p2) =>
    p1.all (fun (p, k) => p2.any fun (q, k') => q == p && k ≤ k') &&
      (c1 == 0 || c1 ≤ c2 || p2.any fun (_, k') => c1 ≤ k')
  | _, _ => false

def binderIndependence (facts : IR.UniverseFacts) (binders : Array String) (σ : String → Option Level) : Option String := Id.run do
  let tr := binders.filterMap fun b => (σ b).map (b, ·)
  for (b, l) in tr do
    if !l.hasParam && !(entails facts b "Set" 0) then
      return some s!"binder level {b} would be fixed at {l} (the source does not force it to Set)"
  for (b1, l1) in tr do
    for (b2, l2) in tr do
      if b1 != b2 && levelDominated l1 l2 && !(entails facts b1 b2 0) then
        return some s!"binder levels {b1} ≤ {b2} would be forced by the translation ({l1} ≤ {l2}), not by the source"
  return none

private partial def irEndsInSort : IR.Term → Bool
  | .prod _ _ b => irEndsInSort b
  | .sort _ => true
  | _ => false

/-- R2B-V: `σ` (over the parameters `u_g`, `g ∈ globals`) is at most source level `m`: every summand
`g + k` has `g + k ≤ m` and every constant `k` has `Set + k ≤ m` in the native facts. -/
private partial def lowersTo (facts : IR.UniverseFacts) (globals : Array String) (σ : Level) (m : String) : Bool :=
  let rec go (l : Level) (k : Nat) : Bool :=
    match l with
    | .zero => entails facts "Set" m k
    | .succ l => go l (k + 1)
    | .max a b | .imax a b => go a k && go b k
    | .param p => match globals.find? (fun g => levelParamName g == p) with
      | some g => entails facts g m k
      | none => false
    | .mvar _ => false
  go σ.normalize 0

/-- R3G parameters must have an actual reference witness, as in the independent audit. -/
def implicitReferenceError (genv : GEnv) (levels : Array String)
    (interp : Array (String × Level)) (exprs : Array Expr) (backCopy : String → String) : Option String := Id.run do
  if genv.facts.relax then return none
  if levels.isEmpty then return none
  let mut seen : Std.HashSet (String × Level) := {}
  for e in exprs do
    for (n, ls) in constOccurrences e do
      if let some gs := genv.constGlobals[n]? then
        let ls := ls.drop (genv.polyByTarget[n]?.getD 0)
        if gs.size == ls.length then
          for g in gs, σ in ls do seen := seen.insert (g, σ.normalize)
  for l in levels do
    let want : Level := ((interp.find? fun p => p.1 == l).map fun p => p.2).getD (Level.param (levelParamName l))
    unless seen.contains (backCopy l, want.normalize) do
      return some s!"implicit level {l} is not the argument of a reference for that level"
  return none

initialize unsplitDeclsRef : IO.Ref (Option (Std.HashSet String)) ← IO.mkRef none

/-- M66: the levels that are never split into copies, found from the source (before: named by hand in
`ROCQ2LEAN_UNSPLIT_LEVELS`, `HB.structures.23`). A level of an inductive without parameters and indices that has
several constructors, and of no other kind of inductive. Such a type is a plain datum (`HB.structures.error_msg`:
`NoMsg | IsNotCanonicallyA (x : Type)`): two of its uses carry no operand that says they are different, so the
copies are only extra parameters that nothing determines. A record without parameters (`CSetoid`, `Equality.type`)
is a structure with a carrier; its uses are operands and their levels stay split. -/
def plainDataLevels (ds : Array IR.Decl) : Std.HashSet String := Id.run do
  let mut plain : Std.HashSet String := {}
  let mut other : Std.HashSet String := {}
  for d in ds do
    let .inductive i := d | continue
    let gs := i.bodies.foldl (fun acc b => b.ctors.foldl (fun acc c => acc ++ Split.globalsOfTerm c.type) (acc ++ Split.globalsOfTerm b.type))
      (i.params.foldl (fun acc p => acc ++ Split.globalsOfTerm p.type) #[])
    if i.npars == 0 && i.bodies.all (·.indices.isEmpty) && i.bodies.any (·.ctors.size > 1) then plain := gs.foldl (·.insert ·) plain
    else other := gs.foldl (·.insert ·) other
  return plain.fold (fun acc l => if other.contains l then acc else acc.insert l) {}

initialize plainDataRef : IO.Ref (Std.HashSet String) ← IO.mkRef {}

/-- M29: is `n` (or the declaration it was generated from) listed in `ROCQ2LEAN_UNSPLIT_DECLS_FILE`? -/
def unsplitListed (n : String) : IO Bool := do
  let set ← match ← unsplitDeclsRef.get with
    | some s => pure s
    | none => do
      let s ← match ← IO.getEnv "ROCQ2LEAN_UNSPLIT_DECLS_FILE" with
        | some f => do
          let ls ← IO.FS.lines f
          pure (ls.foldl (fun (a : Std.HashSet String) l => let l := l.trim; if l.isEmpty then a else a.insert l) {})
        | none => pure {}
      unsplitDeclsRef.set (some s); pure s
  if set.isEmpty then return false
  let base1 := (n.splitOn "__rocq2lean_")[0]!
  let base2 := if base1.endsWith ".statement" then String.ofList (base1.toList.take (base1.length - 10)) else base1
  return set.contains n || set.contains base1 || set.contains base2

/-! ### M36: work shared by the attempts on one constant
(a) Translating the type and the body (`runTrans`) reads neither `interp`, `cumul` nor `joint`: they act on the
levels afterwards. Attempts on the same constant from the same environment that agree on all the other options
get the same result from it, so its state is kept and the later attempt goes on from there.
(b) `cumul` only weakens two checks (`checkBodyLevel`, `checkUniverseObligations`). When an attempt without it was
refused and neither refusal goes away with it, the attempt with it is refused at the same place: not run. -/

unsafe def samePtrImpl {α : Type} (a b : α) : Bool := ptrAddrUnsafe a == ptrAddrUnsafe b
@[implemented_by samePtrImpl] opaque samePtr {α : Type} (a b : α) : Bool

/-- M36a: do `a` and `b` give the same translation part? The level-check rounds only change `facts` and
`declSeconds`; of `facts`, `runTrans` reads the relations, `zeroAll` (with `minAll`), `zeroSet` and `argInst`. -/
def sameForTranslation (a b : GEnv) : Bool :=
  samePtr a b || (
    a.topMinimal == b.topMinimal &&
    a.carrierSplit == b.carrierSplit &&
    a.valueSort == b.valueSort &&
    a.interfaceFallback == b.interfaceFallback &&
    a.globalPrem == b.globalPrem &&
    a.stmtMode == b.stmtMode &&
    a.reuseExisting == b.reuseExisting &&
    samePtr a.qualityTargets b.qualityTargets &&
    samePtr a.sourceCaseScopes b.sourceCaseScopes &&
    samePtr a.qualitySelect b.qualitySelect &&
    samePtr a.consts b.consts &&
    samePtr a.constLevels b.constLevels &&
    samePtr a.constGlobals b.constGlobals &&
    samePtr a.resultOnly b.resultOnly &&
    samePtr a.rsClosure b.rsClosure &&
    samePtr a.carrierSet b.carrierSet &&
    samePtr a.decoupled b.decoupled &&
    samePtr a.copyPositions b.copyPositions &&
    samePtr a.templateLevels b.templateLevels &&
    samePtr a.inds b.inds &&
    samePtr a.sortOverride b.sortOverride &&
    samePtr a.constPoly b.constPoly &&
    samePtr a.polyByTarget b.polyByTarget &&
    samePtr a.admitting b.admitting &&
    samePtr a.irBodies b.irBodies &&
    samePtr a.setMotive b.setMotive &&
    samePtr a.famInst b.famInst &&
    samePtr a.erasingPoly b.erasingPoly &&
    samePtr a.computingTypes b.computingTypes &&
    samePtr a.phantomDefs b.phantomDefs &&
    samePtr a.phantomProofs b.phantomProofs &&
    samePtr a.liftReach b.liftReach &&
    samePtr a.liftTargets b.liftTargets &&
    samePtr a.liftAtSource b.liftAtSource &&
    samePtr a.protectedNames b.protectedNames &&
    samePtr a.leafStmt b.leafStmt &&
    samePtr a.leafStmtTargets b.leafStmtTargets &&
    samePtr a.pendingDefs b.pendingDefs &&
    samePtr a.facts.relations b.facts.relations && samePtr a.facts.index b.facts.index && samePtr a.facts.near b.facts.near && samePtr a.facts.setDist b.facts.setDist &&
    samePtr a.facts.xRel b.facts.xRel && a.facts.zeroAll == b.facts.zeroAll && a.facts.minAll == b.facts.minAll &&
    a.facts.zeroSet == b.facts.zeroSet && a.facts.argInst == b.facts.argInst && a.facts.forceOwn == b.facts.forceOwn &&
    (!a.facts.zeroAll && !b.facts.zeroAll))

/-- M36a: the same constant? (a statement row's record is built anew in every round, from the same terms) -/
def sameConstant (a b : IR.ConstantDecl) : Bool :=
  samePtr a b || (a.name == b.name && a.bodyState == b.bodyState &&
    (samePtr a.type b.type || (match a.type, b.type with | .sort .prop, .sort .prop => true | _, _ => false)) &&
    (match a.body, b.body with | some x, some y => samePtr x y | none, none => true | _, _ => false) &&
    samePtr a.native b.native &&
    (match a.universes, b.universes with | .monomorphic, .monomorphic => true | _, _ => samePtr a.universes b.universes))

structure PrefixState where
  genv : GEnv
  c : IR.ConstantDecl
  env : Environment
  key : String
  state : Meta.SavedState
  gl : Std.HashMap String Level
  ownMVars : Array (String × Level)
  tyR : Except TransError Expr
  valR : Option (Except TransError Expr)
  hyps : Array (MVarId × String)
  shared : Array (LMVarId × String)
  coerce : Nat
  occ : List (LMVarId × String)
  prem : Array (Name × List Level)

structure CuState where
  genv : GEnv
  c : IR.ConstantDecl
  env : Environment
  key : String
  r : DeclResult

initialize prefixRef : IO.Ref (Array PrefixState) ← IO.mkRef #[]
initialize cuRef : IO.Ref (Array CuState) ← IO.mkRef #[]
/-- Would `cumul` have changed the refusal of the current attempt? -/
initialize cuSeen : IO.Ref Bool ← IO.mkRef false
initialize prefixOff : Bool ← return (← IO.getEnv "ROCQ2LEAN_NO_M36") == some "1"
/-- (time of the translation part of the last attempt, was it reused) -/
initialize prefixMs : IO.Ref (Nat × Bool) ← IO.mkRef (0, false)


-- Compile-time elaboration budget for this large definition; runtime tier budgets are unchanged.
set_option maxHeartbeats 1600000 in
partial def processConstantCore (genv : GEnv) (results : Std.HashMap String DeclResult) (c : IR.ConstantDecl)
    (factReduce : Bool := false) (interp : Bool := false) (admit : Bool := false) (cumul : Bool := false)
    (extraOwn : Array String := #[]) (discover : Bool := false) (lower : Bool := false) (delta : Bool := false)
    (stmt : Bool := false) (inferSort : Bool := false) (wfTerm : Bool := false) (inheritSort : Bool := false)
    (hypExact : Bool := false) (joint : Bool := false) (unify : Bool := false) (propLift : Bool := false)
    (phantom : Bool := false) (polyLift : Bool := false) (preInterp : Bool := false) :
    MetaM DeclResult := do
  refLevelOcc.set []
  let genv0 := genv
  let extraOwn := if genv.facts.forceOwn.isEmpty then extraOwn else extraOwn ++ genv.facts.forceOwn.filter (!extraOwn.contains ·)
  let genv ← if genv.globalPrem then pure { genv with premInst := some (← IO.mkRef #[]) } else pure genv
  let base : DeclResult := { source := c.name, kind := "constant", status := "" }
  let (missing, failed, pending) := blockedDeps results (c.typeDeps ++ c.bodyDeps)
  unless missing.isEmpty do
    return { base with status := "EXPORT_VALIDATION_FAILED",
                       message := s!"dependencies absent from the export: {missing}", blockedBy := missing }
  unless failed.isEmpty do
    return { base with status := "BLOCKED_DEPENDENCY", message := s!"failed dependencies: {failed}",
                       blockedBy := failed }
  -- statement mode, pending validation: a declaration needing unproved prerequisites is translated with
  -- them as hypotheses and kernel-checked as `RocqPending.<name>` (a validation artifact, never part of
  -- the accepted library); a prerequisite that is itself not validated leaves it unvalidated
  let unavailable := pending.filter fun d => !(genv.leafStmt.contains d || genv.pendingDefs.contains d || genv.inds.contains d)
  unless unavailable.isEmpty do
    return { base with status := "OBLIGATIONS_PENDING",
                       message := s!"needs pending declarations not validated: {unavailable}", blockedBy := pending }
  -- (B: a definition whose recursion needs a termination obligation is translated with it as a
  -- hypothesis, `wfTerm`, after the plain attempt asked for one)
  let hypsRef? : Option (IO.Ref (Array (MVarId × String))) ← if pending.isEmpty && !wfTerm then pure none else some <$> IO.mkRef #[]
  let bad := relaxedFlags c.native
  unless bad.isEmpty do
    return { base with status := "AUDIT_REJECTED", message := s!"source declared with relaxed checking: {bad}" }
  -- R6 (docs/UNIVERSE_TRANSLATION.md): the universe variables of a polymorphic constant become its
  -- first Lean universe parameters `v_i`; Rocq's constraints among them are not transported: the
  -- kernel checks the body for *every* value of the parameters (which may reject a body that needs
  -- a constraint, never accepts one that is ill-typed for some instance).
  let polyNames : List Name := match c.universes with
    | .polymorphic names _ => (List.range names.size).map polyParamName
    | _ => []
  let polyInterp : Except String (Array Level) := if !polyLift then .ok (polyNames.map Level.param).toArray else
    match c.universes with
    | .polymorphic names constraints => polyUniverseInterpretation names constraints interp
    | .monomorphic => .ok #[]
  -- Type transport is independent of the optional local universe model.
  -- If that model cannot represent the source context, retain the ordinary R6
  -- parameters unchanged. No model is claimed; the full context remains in
  -- reference checks and the kernel must check the target for all parameters.
  let polyLvls := match polyInterp with
    | .ok levels => levels
    | .error _ => (polyNames.map Level.param).toArray
  let polyImage := match polyInterp with
    | .ok _ => if polyLift then polyLvls else #[]
    | .error _ => #[]
  match c.bodyState, c.body with
  | "assumption", _ =>
    return { base with status := "BLOCKED_SOURCE_BODY",
                       message := "genuine source assumption; the pilot admits no source axioms" }
  | "unavailable", _ =>
    return { base with status := "BLOCKED_SOURCE_BODY", message := "body not available in the export" }
  | "unsupported_primitive", _ =>
    return { base with status := "UNSUPPORTED_FEATURE", message := "primitive or symbol constant" }
  | st, some body =>
    -- M6 (last tier): δ-inline `Set`-motive constants (`Prop ≤ Set` at a family argument)
    let (body, inlined) := if delta then inlineConsts genv.irBodies genv.setMotive body else (body, {})
    if delta && inlined.isEmpty then
      return { base with status := "UNSUPPORTED_FEATURE", message := "no Set-motive constant to inline" }
    let inlinedA := inlined.toArray.qsort (· < ·)
    -- (A′: `opaque_data` — an opaque Set/Type constant whose prepared body was exported — is
    -- translated with its body as a Lean `opaque` constant: never unfolded, as Rocq never unfolds Qed)
    unless st == "transparent" || st == "opaque_present" || st == "sealed_implementation" || st == "opaque_data" do
      return { base with status := "EXPORT_VALIDATION_FAILED", message := s!"unknown body state '{st}'" }
    let name := if hypsRef?.isSome then pendingTargetName c.name else targetName c.name
    if (← getEnv).contains name && !genv.reuseExisting then
      return { base with status := "TRANSLATION_FAILED", message := s!"target name {name} already in use" }
    -- R2S: every own global level (type and body) starts as a level metavariable; references to a
    -- declaration sharing a source level use that variable (coherence by construction). After
    -- Lean's unifier has identified the levels typing forces together, the type levels still free
    -- become universe parameters `u_l`; the others are *solved* (σ l over the parameters), and the
    -- native facts among the declaration's levels must hold for the solution (R2S/R2B obligation).
    -- Body-only levels left free default to their minimal model (R2B, justified by R3′).
    -- R3G: implicit levels found by a discovery pass (`extraOwn`) are own type levels from the start
    -- (a statement definition's levels are those of its value, the statement)
    let explicitTy := (if stmt then globalsOf body (globalsOf c.type) else globalsOf c.type).toArray
    let typeLevels := (explicitTy ++ extraOwn).toList.eraseDups.toArray.qsort (· < ·)
    -- R2B-V (docs/UNIVERSE_FAMILY_C.md §4): the levels of a type-valued definition's result sort (and
    -- only there) are not parameters; the declared result sort is the sort of the translated value
    let resultLv : Array String := if inheritSort then (globalsOf c.type).toArray.filter (onlyInResultSort c.type ·) else #[]
    -- (option `valueSort`: also when the result sort has no global level of its own, i.e. it is written
    -- with universe variables or constants; the sort is then the value's, and nothing has to be lowered)
    if inheritSort && (stmt || (resultLv.isEmpty && !genv.valueSort) || !irEndsInSort c.type) then
      return { base with status := "UNSUPPORTED_FEATURE", message := "R2B-V: not a type-valued definition with result-sort levels" }
    let typeLevels := typeLevels.filter (!resultLv.contains ·)
    -- R8: motive levels of the type (only when requested; see the translation ladder)
    let admitTy := if stmt then c.body.getD c.type else c.type
    let admitLv := if admit then (motiveLevels admitTy).filter explicitTy.contains else #[]
    let own := ((globalsOf body (globalsOf c.type)).toArray ++ extraOwn).toList.eraseDups.toArray.qsort (· < ·)
    let mut gl : Std.HashMap String Level := {}
    let mut ownMVars : Array (String × Level) := #[]
    for m in own do
      let v ← mkFreshLevelMVar
      -- D42: forced levels are fixed from the beginning
      if genv.facts.forceOwn.contains m && typeLevels.contains m then
        if let .mvar id := v then assignLevelMVar id (.param (levelParamName m))
      gl := gl.insert m v
      ownMVars := ownMVars.push (m, v)
    -- On the interpreted Type-transport attempt, decide closed proof-local
    -- minimal defaults before elaboration can force them below native bounds.
    -- This is the same R2B default used by solveLevels; public levels remain free.
    if polyLift && interp then
      let publicLevels := ownMVars.foldl (fun acc (m,v) =>
        if typeLevels.contains m then acc.insert m v else acc) ({} : Std.HashMap String Level)
      for (m,v) in ownMVars do
        unless typeLevels.contains m do
          let lower := minimalModelLevel genv.facts publicLevels m
          if !lower.hasMVar then
            if let .mvar id := v then assignLevelMVar id lower
    -- Native equality classes must be shared before deciding whether a cumulative
    -- transport is needed. Otherwise equal source sorts receive redundant lifts.
    if polyLift then
      for i in [:ownMVars.size] do
        for j in [:i] do
          let (a,va) := ownMVars[i]!
          let (b,vb) := ownMVars[j]!
          if genv.facts.rel a b != "none" && genv.facts.rel b a != "none" then
            unless ← isLevelDefEq va vb do
              return { base with status := "UNIVERSE_REJECTED", message := "native equal levels cannot be shared" }
    -- pre-interpreted type transport (docs/TYPE_LIFT.md, last tier): the type levels are read through
    -- their R2F reading ι *before* elaboration, so that unification cannot identify two of them (a
    -- narrowing); a cumulative use of a smaller sort then becomes an explicit `PULift` (type coercions)
    let mut preI : Array (String × Level) := #[]
    if preInterp then
      let explicitLv := globalsOf (c.body.getD (.sort .prop)) (globalsOf c.type)
      let ι := ownLevelInterp genv.facts typeLevels
        ((genv.rsOfDeps (c.typeDeps ++ c.bodyDeps)).fold (fun acc l => if explicitLv.contains l then acc else acc.insert l) {})
        genv.decoupled
      for (m, v) in ownMVars do
        if typeLevels.contains m then
          let vi ← instantiateLevelMVars v
          if let .mvar r := vi then assignLevelMVar r ι[m]!
          else unless vi.normalize == ι[m]!.normalize do
            return { base with status := "UNIVERSE_REJECTED", message := s!"pre-interpretation: native equal levels {m} read differently" }
          preI := preI.push (m, ι[m]!)
    -- coherence by unification (docs/COHERENCE_READINGS.md §6): per-occurrence shared levels
    let sharedRef? : Option (IO.Ref (Array (LMVarId × String))) ← if unify then some <$> IO.mkRef #[] else pure none
    let coerceRef? : Option (IO.Ref Nat) ← if propLift || polyLift then some <$> IO.mkRef 0 else pure none
    -- M36a
    let t36 ← IO.monoMsNow
    let env36 ← getEnv
    let use36 := !prefixOff && !polyLift && !preInterp
    let key36 := s!"{factReduce}{admit}{lower}{hypExact}{unify}{phantom}{propLift}{delta}{stmt}{wfTerm}{inheritSort}{hypsRef?.isSome}|{extraOwn}"
    let hit36 : Option PrefixState ← if !use36 then pure none else do
      prefixRef.modify (·.filter (·.c.name == c.name))
      pure ((← prefixRef.get).find? fun h => h.key == key36 && sameConstant h.c c && sameForTranslation h.genv genv0 && samePtr h.env env36)
    if let some h := hit36 then
      h.state.restore
      gl := h.gl
      ownMVars := h.ownMVars
      if let some r := hypsRef? then r.set h.hyps
      if let some r := sharedRef? then r.set h.shared
      if let some r := coerceRef? then r.set h.coerce
      if let some r := genv.premInst then r.set h.prem
      refLevelOcc.set h.occ
    let gl36 := gl
    let own36 := ownMVars
    let keep36 := fun (tyR : Except TransError Expr) (valR : Option (Except TransError Expr)) => do
      prefixMs.set ((← IO.monoMsNow) - t36, hit36.isSome)
      if use36 && hit36.isNone && samePtr (← getEnv) env36 then
        let hs36 ← match hypsRef? with | some r => r.get | none => pure #[]
        let sh36 ← match sharedRef? with | some r => r.get | none => pure #[]
        let co36 ← match coerceRef? with | some r => r.get | none => pure 0
        let pr36 ← match genv.premInst with | some r => r.get | none => pure #[]
        let oc36 ← refLevelOcc.get
        let st36 ← saveState
        let h : PrefixState := ⟨genv0, c, env36, key36, st36, gl36, own36, tyR, valR, hs36, sh36, co36, oc36, pr36⟩
        prefixRef.modify fun a => (if a.size ≥ 24 then a.extract 1 a.size else a).push h
    let tyR36 ← match hit36 with
      | some h => pure h.tyR
      | none => runTrans genv (withPath "type" (transClosed c.type)) gl polyLvls factReduce admitLv lower hypsRef? c.name hypExact sharedRef? coerceRef? phantom polyLift
    if let .error _ := tyR36 then keep36 tyR36 none
    let ty ← match tyR36 with
      | .ok e => pure e
      | .error e => return fromTransError base e
    -- (trace: the own levels' current values, when some are forced, D38)
    let ownLog := fun (w : String) => do
      unless genv.facts.forceOwn.isEmpty do
        if ← tracing then
          let mut o := s!"OWNLOG {c.name} {w}"
          for (m, v) in ownMVars do o := s!"{o} {m}={← instantiateLevelMVars v}"
          traceNow o
    ownLog "type"
    let valR36 ← match hit36.bind (·.valR) with
      | some v => pure v
      | none => runTrans genv (withPath "body" (transClosed body)) gl polyLvls factReduce admitLv lower hypsRef? c.name hypExact sharedRef? coerceRef? phantom polyLift
    keep36 tyR36 (some valR36)
    let val ← match valR36 with
      | .ok e => pure e
      | .error e =>
        if e.msg.startsWith "termination obligation required" && !wfTerm && genv.stmtMode then
          return ← processConstantCore genv results c factReduce interp admit cumul extraOwn discover lower delta stmt inferSort (wfTerm := true) (inheritSort := inheritSort) (hypExact := hypExact) (unify := unify) (propLift := propLift) (phantom := phantom)
        return fromTransError base e
    ownLog "body"
    -- D52: lift at the source (option `liftAtSource`): a named definition of a proposition is declared
    -- in `Type`, with its value wrapped in `PULift`
    let liftLv : Level := match typeLevels.back?.bind (gl[·]?) with | some v => .succ v | none => Level.one
    let (ty, val, srcLift) ← if !(genv.liftAtSource.contains c.name) || stmt then pure (ty, val, (none : Option Nat)) else do
      let r? ← forallTelescope ty fun xs cod => do
        unless (← whnf cod).isProp do return none
        let b := (mkAppN val xs).headBeta
        let v ← mkLambdaFVars xs (mkApp (mkConst ``PULift [liftLv, Level.zero]) b)
        let t ← mkForallFVars xs (mkSort liftLv)
        return some (t, v, xs.size)
      match r? with
      | some (t, v, k) => pure (t, v, some k)
      | none => pure (ty, val, none)
    -- D52c: a statement whose conclusion is a lifted definition states the proposition inside PULift
    let val ← if !stmt || genv.liftAtSource.isEmpty then pure val else
      try
        forallTelescope val fun xs b => do
          if (← isProp b) then return val
          let b' ← whnf b
          if b'.isAppOfArity ``PULift 1 then mkForallFVars xs b'.appArg! else return val
      catch _ => pure val
    -- pending validation: the hypotheses become the artifact's leading binders *before* universe
    -- solving, so that the levels of their types (references to prerequisite statements) are
    -- unified, defaulted, recorded and checked (R3) like every other level of the declaration
    let hyps ← match hypsRef? with | some ref => ref.get | none => pure #[]
    let (ty, val) ← if hyps.isEmpty then pure (ty, val) else
      pure (← abstractHyps hyps ty false, ← abstractHyps hyps val true)
    -- M35: with motive levels (`admit`), a reference to a declaration that shares such a level without reading
    -- it as a motive level is refused by `checkInstantiation` whatever the solution is: refused here, unsolved
    if !admitLv.isEmpty && !genv.facts.relax then
      for (n, _) in constOccurrences val (constOccurrences ty) do
        if let some gs := genv.constGlobals[n]? then
          let nAdmit := (genv.admitting[n]?).getD #[]
          for l in gs do
            if admitLv.contains l && !nAdmit.contains l && !genv.templateLevels.contains l then
              return { base with status := "UNIVERSE_REJECTED",
                                 message := s!"reference to {n}: coherence: source level {l} is a motive level of the referring declaration but not of the referenced one (before solving, M35)" }
    -- rule P (docs/PROP_LIFT.md, approved 2026-10-15): a definition declared at `∀ Γ, Type@{l}`
    -- whose value is a proposition (Rocq's Prop ≤ Type cumulativity) has its value lifted,
    -- `fun Γ => PULift.{u_l+1, 0} P : Type u_l`; reported as the number of non-hypothesis binders.
    -- Term level: the `PULift.up`/`down` inserted during translation (`liftCoerce`), counted.
    -- (the value against the declared type, under the value's own λs: Rocq's conversion of the body with
    -- the type, e.g. `fun b p h => o b p h` declared at `… → Rnat b (pred_N p)` with `o`'s statement the
    -- proposition; `o b p h` becomes `PULift.up (o b p h)`)
    let val ← match coerceRef? with
      | none => pure val
      | some cnt => lambdaTelescope val fun xs b => do
        let some cod ← (try some <$> instantiateForall ty xs catch _ => pure none) | return val
        -- Type-valued results receive an explicit upper-universe transport below.
        -- Trying definitional equality here can solve that upper metavariable to
        -- the payload's smaller sort before the transport has been constructed.
        if polyLift && (← whnf cod).isSort then return val
        let n0 ← cnt.get
        let b' ← liftCoerceValue b cod cnt genv.liftTargets polyLift
        if (← cnt.get) == n0 then return val
        mkLambdaFVars xs b'
    let coercions ← match coerceRef? with | some r => r.get | none => pure 0
    let (val, propLiftDepth) ← if !propLift then pure (val, none) else do
      let r? ← forallTelescope ty fun xs cod => do
        let cod ← whnf cod
        let .sort sl := cod | return none
        if sl.isZero then return none
        let b := (mkAppN val xs).headBeta
        unless (← whnf (← inferType b)).isProp do return none
        return some (← mkLambdaFVars xs (mkApp (mkConst ``PULift [sl, .zero]) b), xs.size - hyps.size)
      match r? with
      | some (v, k) => pure (v, some k)
      | none =>
        if coercions == 0 then
          return { base with status := "UNSUPPORTED_FEATURE", message := "rule P: no proposition used at a type" }
        pure (val, none)
    let propLiftDepth := if srcLift.isSome then srcLift else propLiftDepth
    -- Local cumulative result transport retains the full declared upper universe.
    -- The lower universe is inferred from the exact translated payload; Lean checks
    -- max upper lower = upper. Independent audit checks the source-derived upper.
    let (val, typeLiftDepth) ← if !polyLift || inferSort then pure (val, none) else do
      let r? ← forallTelescope ty fun xs cod => do
        let .sort upper := (← whnf cod) | return none
        if upper.isZero then return none
        let b := (mkAppN val xs).headBeta
        let .sort lower := (← whnf (← inferType b)) | return none
        let upper ← instantiateLevelMVars upper
        let lower ← instantiateLevelMVars lower
        if lower.isZero then return none
        if upper.normalize == lower.normalize then return none
        return some (← mkLambdaFVars xs (mkApp (mkConst ``PULift [upper, lower]) b), xs.size - hyps.size)
      match r? with
      | some (v, k) => pure (v, some k)
      | none => pure (val, none)
    -- an opaque-data interface `Rocq.<name>.type := ⟦T⟧` is declared at the sort Lean infers for ⟦T⟧:
    -- Rocq's native sort of T is an upper bound that cumulativity absorbs and Lean cannot; the
    -- interface is T itself, not its sort (the audit checks the type is a sort, the value is T)
    let ty ← if inferSort then instantiateMVars (← inferType val) else pure ty
    -- R2B-V: ∀ Γ, Sort s  ↦  ∀ Γ, (the sort of the value applied to Γ)
    let ty ← if !inheritSort then pure ty else
      try
        forallTelescope ty fun xs cod => do
          unless (← whnf cod).isSort do throwError "the type does not end in a sort"
          -- (checked first: argument typing unifies the levels of the value's references)
          let b := mkAppN val xs
          checkFast b
          let s ← whnf (← instantiateMVars (← inferType b))
          unless s.isSort do throwError "the value is not a type"
          -- (a lowering of a universe level only: the value must be a type, never a proposition —
          -- Rocq places a Prop-valued body in Type by Prop ≤ Type cumulativity; Prop is not a level)
          unless s.sortLevel!.isNeverZero do throwError "the value is a proposition (Prop ≤ Type cumulativity), not a type"
          mkForallFVars xs s
      catch e => return { base with status := "UNSUPPORTED_FEATURE", message := s!"R2B-V: {← e.toMessageData.toString}" }
    -- after unification: every own level still free that occurs in the (solved) type becomes a
    -- parameter — a type level, or a body level that a type level's solution now mentions
    ownLog "solve"
    let implicitRef ← IO.mkRef (#[] : Array String)
    -- R-CARRIER P2: implicit levels named per class (source level, its copies)
    let splitRef ← IO.mkRef (#[] : Array (String × Array String))
    let interpRef ← IO.mkRef (#[] : Array (String × Level))
    let cycleRef ← IO.mkRef (#[] : Array String)
    let keepParams : MetaM Unit := do
      -- R3G discovery pass: report the source levels of free metavariable classes of the *type* at
      -- references (a level below every other level of its class, not own, not template, whose
      -- every argument still contains a free metavariable); nothing is assigned
      if discover then
        -- (C: a statement row's statement is its value: implicit levels are read there)
        let tyI ← instLevelMVars (if stmt then val else ty)
        let valI ← instLevelMVars val
        let argsFor (e : Expr) : MetaM (Array (String × Level)) := do
          let mut out := #[]
          for (n, ls) in constOccurrences e do
            if let some gs := genv.constGlobals[n]? then
              let ls := ls.drop (genv.polyByTarget[n]?.getD 0)
              if gs.size == ls.length then
                for l in gs, σ in ls do out := out.push (l, ← instCollapse σ)
          return out
        let inTy ← argsFor tyI
        let all := inTy ++ (← argsFor valI)
        let mut picks : Array String := #[]
        let mut done : Std.HashSet Level := {}
        let allC := classIndex all
        let tyC := classIndex inTy
        let allL := levelIndex all
        -- (P0) a template level in the class constrains nothing: Rocq instantiates a template
        -- parameter afresh at each use (R5, as in `checkUniverseObligations`), so no fact `l ≤ l'`
        -- is required for it. Requiring one made the choice depend on unrelated loaded libraries
        -- (a global constraint some other library happened to add), i.e. on the request.
        for (_, σ) in inTy do
          unless σ.isMVar && !done.contains σ do continue
          done := done.insert σ
          let cls := ((allC.get? σ).getD #[]).toList.eraseDups
          let tyCls := (tyC.get? σ).getD #[]
          let pick := tyCls.toList.eraseDups.find? fun l =>
            !own.contains l && !picks.contains l && !genv.templateLevels.contains l &&
            cls.all (fun l' => genv.templateLevels.contains l' || entails genv.facts l l' 0) && ((allL.get? l).getD #[]).all (·.hasMVar)
          if let some l := pick then picks := picks.push l
        implicitRef.set picks
        return
      -- (P2: jointly occurring metavariables are one class — in statements, where no level may be
      -- defaulted away; a definition keeps the residual-default path, R3↓ at 0)
      -- (definitions: only on the retry tier `joint`, when the first accepted translation defaulted levels)
      if stmt || joint then
        -- (the hypothesis telescope is not scanned: its instances are the translator's choice, set to
        -- match the uses; the kernel re-checks them)
        discard <| identifyJointMVars #[maskPremises (peelBinders ty hyps.size), maskPremises (peelBinders val hyps.size)]
      -- type levels first, so that a class of levels identified by unification is represented by
      -- a type level (its source level is what R3 checks at references)
      unless interp do
        for (m, v) in ownMVars do
          if typeLevels.contains m then
            if let .mvar r ← instantiateLevelMVars v then assignLevelMVar r (.param (levelParamName m))
        -- (C: for a statement row, the levels of the statement are those of its value)
        let tyI0 ← instLevelMVars (if stmt then val else ty)
        let ((), tyMVars) := (levelMVarsOf tyI0).run #[]
        -- statement mode: the source levels of the type's reference arguments (to tell a body level
        -- shared with a referenced declaration from one unification merely identified with an argument)
        let mut tyRefArgs : Array (String × Level) := #[]
        if genv.stmtMode then
          for (n, ls) in constOccurrences tyI0 do
            if let some gs := genv.constGlobals[n]? then
              let ls := ls.drop (genv.polyByTarget[n]?.getD 0)
              if gs.size == ls.length then
                for l in gs, σ in ls do tyRefArgs := tyRefArgs.push (l, ← instCollapse σ)
        for (m, v) in ownMVars do
          if let .mvar r ← instantiateLevelMVars v then
            if tyMVars.contains r then
              if !genv.stmtMode || typeLevels.contains m then
                assignLevelMVar r (.param (levelParamName m))
              -- statement mode, a body level in the type: if it is the argument of a reference for that
              -- very level (a level shared with a referenced monomorphic declaration, e.g. `id` and `ID`),
              -- it is a type level through that reference (reported implicit; the audit checks the
              -- reference); otherwise it is left to the R3G pick below, which names the class after the
              -- referenced level, and this level is solved to it (fact-checked)
              else if tyRefArgs.any (fun (l, σ) => l == m && σ == .mvar r) then
                assignLevelMVar r (.param (levelParamName m))
                implicitRef.modify fun a => if a.contains m then a else a.push m
      -- R3G: a universe argument still free in the *type*, at a reference to a declaration whose
      -- parameter stands for source level `l`, is the source level `l` itself (Rocq references
      -- monomorphic declarations at their own levels): it becomes the parameter `u_l`, so the
      -- declaration stays as general as typing allows instead of being fixed at a default. The
      -- kernel checks the declaration for every value of it.
      -- A free metavariable may stand for several source levels (Lean's unifier identified the
      -- arguments of several references). It is taken as `u_l` for a level `l` that occurs in the
      -- *type* and lies below every other level of its class (`l ≤ l'` entailed by the native
      -- facts), so every other argument of the class satisfies R3's no-raising condition (which
      -- `checkUniverseObligations` re-checks). Own levels and template levels are never chosen.
      -- C (docs/UNIVERSE_TRANSLATION.md, R3G for statements): a statement row's type is `Prop` and its
      -- statement is its value, so the free reference levels of the statement are read in the value; a
      -- statement is never specialized by defaulting such a level to 0
      let tyI ← instLevelMVars (if stmt then val else ty)
      let valI ← instLevelMVars val
      let argsFor (e : Expr) : MetaM (Array (String × Level)) := do
        let mut out := #[]
        for (n, ls) in constOccurrences e do
          if let some gs := genv.constGlobals[n]? then
            let ls := ls.drop (genv.polyByTarget[n]?.getD 0)
            if gs.size == ls.length then
              for l in gs, σ in ls do out := out.push (l, ← instCollapse σ)
        return out
      -- D20: the unknowns of one argument `max ?a ?b` of the type are one class (instead of both 0)
      if genv.facts.relax && !stmt && !interp then
        for (l, σ) in ← argsFor tyI do
          let σ ← instCollapse σ
          if σ.isMVar || !σ.hasMVar || σ.hasParam then continue
          let ((), ms) := (levelMVarsOf (.sort σ)).run #[]
          if ← tracing then traceNow s!"MAXCLASS {c.name} {l} {σ}"
          for m in ms[1:] do
            if let .mvar r ← instantiateLevelMVars (.mvar m) then
              if r != ms[0]! then assignLevelMVar r (.mvar ms[0]!)
      let inTy ← argsFor tyI
      let all := inTy ++ (← argsFor valI)
      -- (statement mode: a class that contains an own level is represented by that own level)
      -- (R2B-V: the result-sort levels being replaced by the value's sort do not represent a class)
      -- (only own *type* levels represent a class: a proof-local level is solved, fact-checked by R2S, and
      -- never decides the class — R-CARRIER, factory_57's 551 against isSub's motive level 542)
      let ownCur ← (ownMVars.filter fun (m, _) => !resultLv.contains m && (typeLevels.contains m || stmt)).mapM fun (_, v) => instantiateLevelMVars v
      let mut done : Std.HashSet Level := {}
      let mut chosen : Array (String × Array LMVarId) := #[]
      let scan := if interp then all else inTy
      let allC := classIndex all
      let tyC := classIndex scan
      let tyArgs := levelIndex (← argsFor (maskPremises (← instLevelMVars (peelBinders (if stmt then val else ty) hyps.size))))
      -- M35: the current value of every argument, the positions of each source level, and the positions
      -- where each metavariable occurs: an assignment changes the values at these positions only
      let mut cur : Array (String × Level) := #[]
      for (l', σ') in all do cur := cur.push (l', ← instCollapse σ')
      let mut posL : Std.HashMap String (Array Nat) := {}
      let mut posM : Std.HashMap LMVarId (Array Nat) := {}
      for h : i in [0:cur.size] do
        let (l', x) := cur[i]
        posL := posL.alter l' fun o => some ((o.getD #[]).push i)
        if x.hasMVar then
          for m in ((levelMVarsOf (.sort x)).run #[]).2 do posM := posM.alter m fun o => some ((o.getD #[]).push i)
      -- (R2F-c: classes of the body are candidates too; their levels become own levels)
      for (_, σ) in scan do
        unless σ.isMVar && !done.contains σ do continue
        done := done.insert σ
        let cls := ((allC.get? σ).getD #[]).toList.eraseDups
        let tyCls := (tyC.get? σ).getD #[]
        -- every argument for `l` anywhere must still be free: they all become `u_l` (coherence)
        let curNow := cur
        let curAt (l : String) : Array Level := ((posL.get? l).getD #[]).map fun i => (curNow[i]!).2
        -- (statement mode: an argument for `l` that unification already fixed to an expression, e.g. a
        -- referenced declaration's R2F reading of its own parameter, is left as is; R3 coherence, the
        -- kernel and the audit check it like every argument)
        -- (R-CARRIER P2: an argument already named after a copy of `l` counts as free for `l`)
        let isCopyOf (l : String) (x : Level) : Bool := match x with
          | .param p => (p.toString.splitOn (toString (levelParamName l) ++ "__c")).length > 1
          | _ => false
        let pick := tyCls.toList.eraseDups.find? fun l =>
          !own.contains l && !genv.templateLevels.contains l && cls.all (fun l' => genv.templateLevels.contains l' || entails genv.facts l l' 0) &&
          (if genv.stmtMode then (curAt l).any (· == σ) && !ownCur.contains σ
           else (curAt l).all (fun x => x.isMVar || isCopyOf l x))
        -- D20: no level of the class is below the others in the source graph
        let pick := pick <|> (if genv.facts.relax && !stmt && !interp then
            tyCls.toList.eraseDups.find? fun l => !own.contains l && !genv.templateLevels.contains l &&
              (curAt l).all (fun x => x.isMVar || isCopyOf l x)
          else none)
        if pick.isNone && genv.facts.relax && (← tracing) then
          traceLine s!"FREECLASS {c.name} in type {tyCls.toList.eraseDups} all {cls} args {tyCls.toList.eraseDups.map fun l => (curAt l).toList.map toString}"
        if let some l := pick then
          let copyPrefix := toString (levelParamName l) ++ "__c"
          let isCopy (x : Level) : Bool := match x with
            | .param p => (p.toString.splitOn copyPrefix).length > 1
            | _ => false
          let mut seen : Std.HashSet Level := {}
          let mut assigned : Array LMVarId := #[]
          -- R-CARRIER P2 (docs/CARRIER_LEVELS.md): the distinct free classes of arguments for `l` in the
          -- type (operands typing does not relate) are named separately, `l__c<k>`; with one class, `u_l`
          let mut tyClasses : Array Level := #[]
          -- Count operand classes in the source interface, excluding generated prerequisite binders.
          -- Their universe instances are chosen by the translator (as for joint identification),
          -- and must not create extra independent classes beside the declaration's own operands.
          for σ' in (tyArgs.get? l).getD #[] do
            let x ← instCollapse σ'
            if seen.contains x then continue
            seen := seen.insert x
            if x.isMVar || isCopy x then tyClasses := tyClasses.push x
          let split := genv.carrierSplit && !interp && tyClasses.size ≥ 2
          let k := (tyClasses.idxOf? σ).getD 0
          let name := if split then s!"{l}__c{k}" else l
          if split then
            unless (← splitRef.get).any (·.1 == l) do
              splitRef.modify (·.push (l, (List.range tyClasses.size).toArray.map (s!"{l}__c{·}")))
          let mut ms : Array LMVarId := #[]
          for i in (posL.get? l).getD #[] do
            do
              if let .mvar r ← instCollapse (curNow[i]!).2 then
                -- (split: only this class; arguments of other type classes get their own copy, and
                -- classes of the value alone join the first copy below)
                if !split || (.mvar r) == σ then
                  if interp then ms := ms.push r else
                    assignLevelMVar r (.param (levelParamName name))
                    assigned := assigned.push r
          for r in assigned do
            for i in (posM.get? r).getD #[] do cur := cur.set! i ((cur[i]!).1, ← instCollapse (cur[i]!).2)
          if interp then chosen := chosen.push (l, ms)
          implicitRef.modify fun a => if a.contains name then a else a.push name
      -- R-CARRIER P2: free arguments for a split level outside the type's classes (the value's) take
      -- the first copy
      for (l, cs) in ← splitRef.get do
        for (l', σ') in all do
          if l' == l then
            if let .mvar r ← instCollapse σ' then assignLevelMVar r (.param (levelParamName cs[0]!))
      -- R2F-c: the explicit type levels and the chosen implicit levels are the declaration's own
      -- levels, each read as ι l = max (u_l, ι m + k) over the native facts m (+1) ≤ l among them
      -- (`ownLevelInterp`, as for inductives): every own fact holds for every parameter value,
      -- and at u := ρ (any model ρ of the facts) ι is ρ itself.
      if preInterp then interpRef.set preI
      else if interp then
        -- only type levels still free are interpreted; a level that typing already fixed is a solved
        -- level (R2S) and keeps its R2B fact check
        let mut freeT : Array String := #[]
        -- (coherence by unification: a type level that typing solved through one of its own occurrences,
        -- `?l := max (…, u_l)`, is interpreted too; its solution must be its R2F reading, checked below)
        let mut cycT : Array String := #[]
        for (m, v) in ownMVars do
          if typeLevels.contains m then
            let vi ← instantiateLevelMVars v
            if vi.isMVar then freeT := freeT.push m
            else if unify && (collectLevelParams {} (.sort vi)).params.contains (levelParamName m) then
              freeT := freeT.push m
              cycT := cycT.push m
        let ownI := (freeT ++ chosen.map (·.1)).toList.eraseDups.toArray.qsort (· < ·)
        -- (R3G-F levels are minimal only where they are implicit: not levels of this declaration's source)
        let explicitLv := globalsOf (c.body.getD (.sort .prop)) (globalsOf c.type)
        let ι := ownLevelInterp genv.facts ownI
          ((genv.rsOfDeps (c.typeDeps ++ c.bodyDeps)).fold (fun acc l => if explicitLv.contains l then acc else acc.insert l) {})
          genv.decoupled
        interpRef.set (ownI.map fun l => (l, ι[l]!))
        for (m, v) in ownMVars do
          if ownI.contains m then
            if let .mvar r ← instantiateLevelMVars v then assignLevelMVar r ι[m]!
        for (l, ms) in chosen do
          for r in ms do
            if let .mvar r' ← instantiateLevelMVars (.mvar r) then assignLevelMVar r' ι[l]!
        for (m, v) in ownMVars do
          if cycT.contains m then
            unless (← instantiateLevelMVars v).normalize == ι[m]!.normalize do
              cycleRef.modify (·.push s!"{m} solved as {← instantiateLevelMVars v}, not its R2F reading {ι[m]!}")
    -- default of a still-free proof-local level: its minimal model over the *current* values of the
    -- type levels (parameters or solutions)
    -- M42: the defaults of all levels are computed one after another with no assignment in between
    -- (`solveLevels`: `ms.mapM dflt`), so the present values of the occurrences and of the own levels are
    -- read once: occurrences by the variable they stand for, own level ↦ value (the last entry), source level
    -- ↦ its first occurrence without variables. Before, every level and every relation scanned them all.
    let tab42 ← IO.mkRef (none : Option (Std.HashMap LMVarId (Array String) × Std.HashMap String Level × Std.HashMap String Level))
    let dflt (id : LMVarId) : MetaM Level := do
      match ownMVars.find? (fun (_, v) => v == .mvar id) with
      | some (m, _) =>
        let mut cur : Std.HashMap String Level := {}
        for (t, v) in ownMVars do
          if typeLevels.contains t then cur := cur.insert t (← instantiateLevelMVars v)
        pure (minimalModelLevel genv.facts cur m)
      | none => do
        if (← IO.getEnv "ROCQ2LEAN_SHARED_DEFAULT") == some "0" then return .zero
        let (byVar, ownVal, occVal) ← match ← tab42.get with
          | some t => pure t
          | none => do
            let occs := (← match sharedRef? with | some sref => sref.get | none => pure #[]) ++ (← refLevelOcc.get).toArray.reverse
            let mut byVar : Std.HashMap LMVarId (Array String) := {}
            let mut occVal : Std.HashMap String Level := {}
            for (m, l) in occs do
              let v ← instantiateLevelMVars (.mvar m)
              if let .mvar r := v then
                let ls := byVar.getD r #[]
                unless ls.contains l do byVar := byVar.insert r (ls.push l)
              unless v.hasMVar do occVal := occVal.insertIfNew l v
            let mut ownVal : Std.HashMap String Level := {}
            for (t, v) in ownMVars do ownVal := ownVal.insert t (← instantiateLevelMVars v)
            tab42.set (some (byVar, ownVal, occVal))
            pure (byVar, ownVal, occVal)
        let ls := byVar.getD id #[]
        let mut acc : Level := .zero
        for l in ls do
          for (a, r, b) in genv.facts.touching l do
            unless b == l && a != "Set" && a != l do continue
            let k := if r == "lt" then 1 else 0
            let va := (ownVal[a]?).orElse fun _ => occVal[a]?
            if let some v := va then
              unless v.hasMVar do acc := mkLevelMax' acc (v.addOffset k)
        pure acc.normalize
    -- coherence by unification: per-occurrence shared levels left free by typing are the own variables
    -- (after the value's type is unified with the declared type, before the parameters are named)
    let rebindThenKeep : MetaM Unit := do
      if let some ref := sharedRef? then rebindShared ref gl genv.facts
      keepParams
    let solved : Except String (Expr × Expr × Array String × List Name × Expr × Expr × List Level) ←
      try pure (.ok (← solveLevels ty val dflt rebindThenKeep (solve := lower || joint)))
      catch e => pure (.error (← e.toMessageData.toString))
    let (ty, val, diags, resid, gty, gval, rdefaults) ← match solved with
      | .ok value => pure value
      | .error msg => return { base with status := "UNIVERSE_REJECTED", message := msg }
    unless (← cycleRef.get).isEmpty do
      return { base with status := "UNIVERSE_REJECTED", message := s!"coherence by unification: {← cycleRef.get}" }
    -- R-CARRIER P2 post-pass: a remaining `u_l` of a split level (e.g. own-level hypothesis types) is its
    -- first copy; copies that no longer occur in the type (a statement: its value) are merged into one that
    -- does; a level left with one copy is `u_l` again; the remaining copies are renumbered l__c0, l__c1, …
    let mut ren : Std.HashMap Name Name := {}
    let mut finalSplits : Array (String × Array String) := #[]
    let tyHere := if stmt then val else ty
    let unsplitAll : Bool ← unsplitListed c.name
    let unsplitEnv : List String := (((← IO.getEnv "ROCQ2LEAN_UNSPLIT_LEVELS").getD "").splitOn ",").filter (· != "")
    let unsplit : List String := if unsplitAll then ["*"] else unsplitEnv
    let plainData ← plainDataRef.get
    for (l, cs) in ← splitRef.get do
      let pu := levelParamName l
      let firstC := levelParamName cs[0]!
      let occ0 := (collectLevelParams {} ((tyHere.replaceLevel fun x => match x with
        | .param n => if n == pu then some (.param firstC) else none
        | _ => none))).params
      let occurring := cs.filter fun c => occ0.contains (levelParamName c)
      if occurring.size ≤ 1 || unsplit.contains "*" || unsplit.contains l || plainData.contains l then
        for c in cs do ren := ren.insert (levelParamName c) pu
      else
        let keep := occurring.mapIdx fun k _ => s!"{l}__c{k}"
        ren := ren.insert pu (levelParamName keep[0]!)
        for c in cs do
          match occurring.idxOf? c with
          | some k => ren := ren.insert (levelParamName c) (levelParamName keep[k]!)
          | none => ren := ren.insert (levelParamName c) (levelParamName keep[0]!)
        finalSplits := finalSplits.push (l, keep)
    let rn (e : Expr) : Expr := if ren.isEmpty then e else e.replaceLevel fun x => match x with
      | .param n => (ren[n]?).map (.param ·)
      | _ => none
    let (ty, val, gty, gval) := (rn ty, rn val, rn gty, rn gval)
    unless ren.isEmpty do
      -- implicit levels: every renamed copy / level replaced by its final name (source spelling)
      let finals : Array String := finalSplits.foldl (· ++ ·.2) #[]
      let split0 ← splitRef.get
      implicitRef.modify fun a =>
        let a := a.filter fun x => !split0.any (fun (l, cs) => x == l || cs.contains x)
        let collapsed := split0.filter (fun (l, _) => !finalSplits.any (·.1 == l)) |>.map (·.1)
        (a ++ finals ++ collapsed).toList.eraseDups.toArray
    let splits := finalSplits
    let genv := if splits.isEmpty then genv else
      { genv with facts := genv.facts.extend (splits.foldl (· ++ ·.2) #[]) (splits.foldl (fun acc (l, cs) =>
          acc ++ Split.copiedRelations genv.facts #[{ level := l, params := #[], names := cs }]) #[]) }
    let backCopy : String → String := fun x => ((splits.find? (·.2.contains x)).map (·.1)).getD x
    -- P3 retry tier: hypotheses of one leaf that ended at the same type are collapsed into the first
    let (ty, val, hyps) ← if !hypExact || hyps.isEmpty then pure (ty, val, hyps) else do
      unless resid.isEmpty do
        return { base with status := "UNSUPPORTED_FEATURE", message := "P3 tier: residual levels with per-instance hypotheses" }
      let (ty', val', keep) ← collapseHyps ty val (hyps.map (·.2))
      pure (ty', val', keep.map (hyps[·]!))
    if discover then
      return { base with status := "DISCOVERED", implicitLevels := (← implicitRef.get).qsort (· < ·) }
    -- C (docs/UNIVERSE_FAMILY_C.md): every level of a statement is a level of the statement; one left
    -- free after unification and R3G would be fixed by its default, specializing the statement
    -- (narrowing): refused, never defaulted
    -- (P1, ITERATION_LOG entry 7: a statement level left free is defaulted like any residual level,
    -- and the defaulted statement must then pass the binder-independence and generality checks below
    -- — it may not narrow a quantification range; the residual record is kernel-justified as usual)
    let base := { base with levelDiagnostics := diags, levelDefaults := resid.length }
    let mut sol : Std.HashMap String Level := {}
    let mut paramLevels : Array String := #[]
    let levelInterp ← interpRef.get
    -- statement mode: every own level reported as read through ι must actually be ι l (two own levels
    -- that unification identified are not both their own R2F reading: the tier is refused)
    if genv.stmtMode then
      for (m, v) in ownMVars do
        if let some (_, x) := levelInterp.find? (·.1 == m) then
          unless genv.facts.relax || (← instantiateLevelMVars v).normalize == x.normalize do
            return { base with status := "UNIVERSE_REJECTED",
                               message := s!"R2F-c: own level {m} was identified with another own level by unification; it is not its own reading" }
    for (m, v) in ownMVars do
      let s ← instantiateLevelMVars v
      -- (R2B-V: a result-sort level that no longer occurs anywhere — the result sort is the value's —
      -- has no counterpart in the target: recorded at 0, a lowering)
      let s := if resultLv.contains m && s.isMVar then .zero else s
      if levelInterp.any (·.1 == m) then continue        -- R2F-c own level: a parameter, read through ι
      if s == .param (levelParamName m) then paramLevels := paramLevels.push m
      else sol := sol.insert m s.normalize
    -- A discovery candidate can disappear when a template instance is fixed by
    -- the transported argument's type. Do not publish an unused extra parameter.
    let occurring := (collectLevelParams (collectLevelParams {} ty) val).params
    let unusedExtra := extraOwn.filter fun l =>
      !(globalsOf body (globalsOf c.type)).contains l &&
      !occurring.contains (levelParamName l) && !levelInterp.any (·.1 == l)
    let implicitLevels := (((← implicitRef.get) ++ extraOwn.filter (!explicitTy.contains ·)).filter
      (!unusedExtra.contains ·)).toList.eraseDups.toArray.qsort (· < ·)
    paramLevels := paramLevels.filter (!unusedExtra.contains ·)
    let globals := (paramLevels ++ implicitLevels ++ levelInterp.map (·.1)).toList.eraseDups.toArray.qsort (· < ·)
    if let some msg := implicitReferenceError genv implicitLevels levelInterp #[ty,val] backCopy then
      return { base with status := "UNIVERSE_REJECTED", message := msg }
    let lparams := polyNames ++ globals.toList.map levelParamName
    -- R3 coherence for R2F-c own levels: an argument for `l` must be ι l
    let solι := levelInterp.foldl (fun (m : Std.HashMap String Level) (l, x) => m.insert l x) sol
    let base := { base with bodyLevels := own.filterMap fun m => sol[m]?.map (m, ·) }
    for m in own do
      if sol.contains m then
        if resultLv.contains m then continue          -- (R2B-V: a lowering, checked below)
        if let .error msg := checkBodyLevel genv.facts globals sol m admitLv cumul then
          -- M36b: (the levels before `m` passed without `cumul`, so they pass with it)
          if !cumul && (checkBodyLevel genv.facts globals sol m admitLv true).toBool then cuSeen.set true
          return { base with status := "UNIVERSE_REJECTED", message := msg }
    -- levels for which the relaxation was actually needed (the strict check fails): proof-local ones
    -- (R2B-P, source instance checked at verify) and levels of the type's own result sort (R2B-S)
    let mut r2bp : Array (String × Level) := #[]
    let mut sortLv : Array (String × Level) := #[]
    if cumul then
      let tyGlobals := globalsOf c.type
      for m in own do
        if let some σ := sol[m]? then
          if !(checkBodyLevel genv.facts globals sol m admitLv false).toBool then
            -- a level of the type that is not only the result sort: the row is the source statement
            -- specialized at the checked instance (R2B-P with `in_type`; never on a requested root)
            if tyGlobals.contains m && onlyInResultSort c.type m then sortLv := sortLv.push (m, σ)
            else r2bp := r2bp.push (m, σ)
    -- R2B-V: each result-sort level is solved to a level its native facts place below it (a
    -- lowering, never a raising: every summand of σ is entailed ≤ the level)
    if inheritSort then
      for m in resultLv do
        if let some σ := sol[m]? then
          unless lowersTo genv.facts globals σ m do
            return { base with status := "UNIVERSE_REJECTED", message := s!"R2B-V: result-sort level {m} would be raised to {σ}" }
          unless sortLv.any (·.1 == m) do sortLv := sortLv.push (m, σ)
    let inherited := inheritSort && !sortLv.isEmpty && sortLv.all (resultLv.contains ·.1)
    -- R2B-P on a pending artifact: its source instance cannot be re-checked by Rocq (the pending
    -- artifact is the prepared declaration with hypotheses); refused, as the CLI validation requires
    let usesPrem := (c.typeDeps ++ c.bodyDeps).any fun x => match results[x]? with | some q => q.globalPrem || q.usesPrem | none => false
    if !genv.facts.relax && !r2bp.isEmpty && (!hyps.isEmpty || usesPrem) then
      return { base with status := "UNIVERSE_REJECTED",
                         message := s!"R2B-P levels {r2bp.map (·.1)} on a pending artifact: the source instance is not checkable" }
    -- P0 interface protection: a protected public declaration keeps its source statement. A
    -- statement specialization (R2B-S lowers the result sort; R2B-P fixes a level of the type) is
    -- refused for it, as root or as dependency; there is no approved representation change.
    -- statement mode: every level of a statement definition is a level of the statement (its value);
    -- no relaxation may specialize it (R2B-P / R2B-S would narrow the theorem statement)
    -- (the declared sort of an opaque-data interface type `Rocq.<name>.type` is not a statement: its
    -- result sort may follow the external definitions' R2B-S lowering, as any non-protected definition)
    if !genv.facts.relax && stmt && !(r2bp.isEmpty && (sortLv.isEmpty || c.name.endsWith ".type")) then
      return { base with status := "INTERFACE_REJECTED",
                         message := s!"statement specialization refused (R2B-P levels {r2bp.map (·.1)}, R2B-S levels {sortLv.map (·.1)})" }
    if !genv.facts.relax && genv.protectedNames.contains c.name then
      let stmt := (r2bp.map (·.1)).filter (globalsOf c.type).contains
      -- (R2B-V: a result sort taken from the value lowers no quantification range; approved
      -- representation rule, docs/UNIVERSE_FAMILY_C.md §4)
      unless (sortLv.isEmpty || inherited) && stmt.isEmpty do
        return { base with status := "INTERFACE_REJECTED",
                           message := s!"protected public declaration: statement specialization refused (R2B-S result-sort levels {sortLv.map (·.1)}, R2B-P statement levels {stmt})" }
    let nchecks ← match checkUniverseObligations genv globals ty solι admitLv cumul lower c.universes,
                         checkUniverseObligations genv globals val solι admitLv cumul lower c.universes with
      | .ok a, .ok b => pure (a + b)
      | .error msg, _ | _, .error msg =>
        unless cumul do
          -- M36b
          match checkUniverseObligations genv globals ty solι admitLv true lower c.universes,
                checkUniverseObligations genv globals val solι admitLv true lower c.universes with
          | .ok _, .ok _ => cuSeen.set true
          | .error msg', _ | _, .error msg' => if msg' != msg then cuSeen.set true
        return { base with status := "UNIVERSE_REJECTED", message := msg }
    let base := { base with universeChecks := nchecks }
    -- C: a statement (anywhere) and a protected definition (its quantification ranges) are never
    -- specialized at a level the source leaves free (refused, as R2B-P/R2B-S are: no narrowing)
    -- binder-level independence of a statement (its quantification ranges), and of a protected
    -- definition's type (no two of its binder levels identified or ordered unless the source entails it)
    if (!genv.facts.relax || genv.facts.keepRanges) && (stmt || genv.protectedNames.contains c.name) then
      let σ (b : String) : Option Level :=
        match levelInterp.find? (·.1 == b) with
        | some (_, x) => some x
        | none => if paramLevels.contains b then some (.param (levelParamName b)) else sol[b]?
      if let some m := binderIndependence genv.facts (binderLevelsIR (if stmt then body else c.type)) σ then
        return { base with status := "UNIVERSE_REJECTED",
                           message := if stmt then s!"statement specialization refused: {m}"
                                      else s!"protected public declaration: universe specialization refused (a quantification range would be narrowed): {m}" }
    let env ← getEnv
    let pinned : Option String ←
      if genv.facts.relax && !genv.facts.keepRanges then pure none else if stmt then do
        let known ← IO.mkRef {}
        match ← freeLevelPinD genv.facts lparams (peelBinders ty hyps.size) known with
        | some m => pure (some m)
        | none => freeLevelPinD genv.facts lparams (peelBinders val hyps.size) known
      else if genv.protectedNames.contains c.name then
        pure ((typeDomains (peelBinders ty hyps.size)).findSome? (freeLevelPin env genv.facts lparams))
      else pure none
    if let some m := pinned then
      return { base with status := "UNIVERSE_REJECTED",
                         message := if stmt then s!"statement specialization refused: {m}"
                                    else s!"protected public declaration: universe specialization refused (a quantification range would be narrowed): {m}" }
    unless (← whnf (← inferType ty)).isSort do
      return { base with status := "TRANSLATION_FAILED", message := "translated type is not a type" }
    -- a sealed-module implementation (e.g. HB.lock) is translated as a transparent definition: its
    -- implementation's unlock lemma is `erefl` and needs the δ-rule (the target gains a definitional
    -- unfolding that the sealed source hides; every source proof still checks)
    let kind ← if c.bodyState == "transparent" || c.bodyState == "sealed_implementation" then pure "def"
      else if ← isProp ty then pure "theorem" else pure "opaque"
    -- B (docs/TERMINATION.md): a termination obligation (a translator-generated leaf) gets its own
    -- statement `Rocq.<leaf>.statement : Prop := ∀ Γ, ∀ s, Acc R s`, kernel-checked; the artifact's
    -- hypothesis binder is typed by that statement (δ-equal), like every other leaf's
    let mut synth : Array DeclResult := #[]
    let mut ty := ty
    let mut val := val
    for j in [0:hyps.size] do
      let leaf := hyps[j]!.2
      -- (only this declaration's own obligations; a dependent's hypothesis is already typed by it)
      unless leaf.startsWith (c.name ++ "__rocq2lean_termination_") do continue
      let some p := binderTypeAt? ty j
        | return { base with status := "TRANSLATION_FAILED", message := "termination hypothesis binder not found" }
      -- B-P (docs/TERMINATION.md): a termination statement that mentions earlier hypotheses (a pending
      -- function in a recursive call's argument, `div.gcdn`'s `modn`) is a pending proof task over the
      -- prerequisites it uses (closed under their own dependencies, in telescope order):
      -- `RocqPending.<leaf>.statement : ∀ hs, Prop := fun hs => ∀ Γ, ∀ s, Acc C R s`, and the binder is it
      -- applied to those hypotheses
      let (sty, sval, deps) ← forallBoundedTelescope ty (some j) fun hs _ => do
        let p' := p.instantiateRev hs
        let mut need : Std.HashSet FVarId := {}
        let mut todo := (collectFVars {} p').fvarIds
        while !todo.isEmpty do
          let v := todo.back!
          todo := todo.pop
          if need.contains v || !hs.any (·.fvarId! == v) then continue
          need := need.insert v
          todo := todo ++ (collectFVars {} (← inferType (mkFVar v))).fvarIds
        let ds := (List.range hs.size).toArray.filter fun k => need.contains hs[k]!.fvarId!
        let dv := ds.map (hs[·]!)
        return (← mkForallFVars dv (mkSort .zero), ← mkLambdaFVars dv p', ds)
      if sty.hasLooseBVars || sval.hasLooseBVars then
        return { base with status := "UNSUPPORTED_FEATURE", message := "termination lowering: the termination statement depends on non-hypothesis binders" }
      let used := (collectLevelParams {} sval).params ++ (collectLevelParams {} sty).params
      if polyNames.any used.contains then
        return { base with status := "UNSUPPORTED_FEATURE", message := "termination lowering: termination statement of a universe-polymorphic definition" }
      let slps := lparams.filter used.contains
      let tpend := !deps.isEmpty
      let sname := if tpend then pendingTargetName (leaf ++ ".statement") else targetName (leaf ++ ".statement")
      match ← addOrReuse (genv.reuseExisting || (← getEnv).contains sname) (← mkConstDecl sname "def" slps sty sval) with
      | .rejected msg => return { base with status := "KERNEL_REJECTED", message := s!"termination statement {leaf}: {msg}" }
      | .accepted => pure ()
      -- (the binder j sees the j earlier binders as bvars j-1 … 0)
      let sc := mkAppN (mkConst sname (slps.map Level.param)) (deps.map fun k => mkBVar (j - 1 - k))
      ty := setBinderTypeAt ty j sc
      val := setBinderTypeAt val j sc
      synth := synth.push { source := leaf, kind := "constant",
                            status := if tpend then "STATEMENT_PENDING_KERNEL_CHECKED" else "STATEMENT_KERNEL_CHECKED",
                            pendingHyps := deps.map (hyps[·]!.2),
                            rule := "termination/statement", target := some sname, targetKind := "statement",
                            targetType := some sty, targetValue := some sval, levelParams := slps,
                            paramLevels := (globals.filter fun g => slps.contains (levelParamName g)).map backCopy,
                            synthesizedFrom := c.name, syntheticKind := "termination" }
    -- Dependency discovery may allocate a hypothesis collector before exact source
    -- conversion removes every use. Only hypotheses in the final telescope make
    -- this declaration pending (including resolved termination hypotheses).
    let isPending := !hyps.isEmpty
    let name := if isPending then name else targetName c.name
    let base := { base with target := some name, targetKind := kind, rule := s!"constant/{c.bodyState}" }
    if let some msg ← (if genv.facts.relax then pure none else justifyResiduals name kind lparams resid gty gval genv.reuseExisting) then
      return { base with status := "UNIVERSE_REJECTED", message := msg }
    let base := if resid.isEmpty then base
      else { base with residualParams := resid, residualDefaults := rdefaults, residualType := gty, residualValue := gval }
    let (lparams, globals, implicitLevels, levelInterp, jty, jval, jdiag) := joinParams genv.facts
      (resid.isEmpty && splits.isEmpty && synth.isEmpty && !(hyps.any fun h => h.2.startsWith (c.name ++ "__rocq2lean_termination_")))
      lparams globals implicitLevels levelInterp ty val
    ty := jty
    val := jval
    let base := { base with levelDiagnostics := base.levelDiagnostics ++ jdiag }
    match ← addOrReuse genv.reuseExisting (← mkConstDecl name kind lparams ty val) with
    | .accepted =>
      -- B: the unfolding equation of a termination-lowered fixpoint at the top of the body, stated
      -- from the source body (a proof task; with the artifact's hypotheses when pending)
      let ownTerm := c.name ++ "__rocq2lean_termination_"
      let usedWf := hyps.any (·.2.startsWith ownTerm) ||
        (val.find? fun e => match e with | .const n _ => (n.toString.splitOn ownTerm).length == 2 | _ => false).isSome
      if usedWf then
        let leafU := c.name ++ "__rocq2lean_unfold_1"
        let uref ← IO.mkRef (#[] : Array (MVarId × String))
        let selfX : TransM Expr := do
          let e := mkConst name (lparams.map Level.param)
          if hyps.isEmpty then pure e else applyHyps uref e (hyps.map (·.2))
        match ← runTrans genv (withPath "unfolding equation" (do transUnfoldEq body (← selfX))) gl polyLvls factReduce admitLv lower (some uref) c.name with
        | .ok (some eq0) =>
          let uh ← uref.get
          let eqV ← instantiateMVars (← abstractHyps uh eq0 true)
          let uty ← instantiateMVars (← abstractHyps uh (mkSort .zero) false)
          let upend := !uh.isEmpty
          let un := if upend then pendingTargetName (leafU ++ ".statement") else targetName (leafU ++ ".statement")
          if eqV.hasExprMVar || eqV.hasLevelMVar then
            synth := synth.push { source := leafU, kind := "constant", status := "TRANSLATION_FAILED", message := "unfolding equation with unresolved metavariables",
                                  synthesizedFrom := c.name, syntheticKind := "unfolding_equation" }
          else
          match ← addOrReuse (genv.reuseExisting || (← getEnv).contains un) (← mkConstDecl un "def" lparams uty eqV) with
          | .accepted =>
            synth := synth.push { source := leafU, kind := "constant",
                                  status := if upend then "STATEMENT_PENDING_KERNEL_CHECKED" else "STATEMENT_KERNEL_CHECKED",
                                  rule := "termination/unfolding_equation", target := some un, targetKind := "statement",
                                  targetType := some uty, targetValue := some eqV, levelParams := lparams, paramLevels := globals.map backCopy,
                                  pendingHyps := uh.map (·.2), synthesizedFrom := c.name, syntheticKind := "unfolding_equation",
                                  }
          | .rejected msg =>
            synth := synth.push { source := leafU, kind := "constant", status := "KERNEL_REJECTED", message := msg,
                                  synthesizedFrom := c.name, syntheticKind := "unfolding_equation" }
        | .ok none => pure ()
        | .error e =>
          synth := synth.push { source := leafU, kind := "constant", status := e.status, message := s!"unfolding equation: {e.msg}",
                                synthesizedFrom := c.name, syntheticKind := "unfolding_equation" }
      return { base with status := if isPending then "PENDING_KERNEL_CHECKED" else "TRANSLATED_AND_CHECKED",
                                      synthetic := synth,
                                      pendingHyps := hyps.map (·.2), targetType := ty, targetValue := val,
                                      levelParams := lparams, paramLevels := globals.map backCopy, levelCopies := splits, polyParams := polyNames.length,
                                      factReduced := factReduce, implicitLevels, levelInterp, polyLevelInterp := polyImage, typeLift := typeLiftDepth, propLift := propLiftDepth, propLiftCoercions := if polyLift then 0 else coercions, typeLiftCoercions := if polyLift then coercions else 0,
                                      admittingLevels := admitLv, cumulativity := cumul, r2bpLevels := r2bp, sortLevels := sortLv, resultSortInherited := inherited,
                                      r2bpInType := (r2bp.map (·.1)).filter (globalsOf c.type).contains,
                                      universeLowered := lower, deltaInlined := inlinedA,
                                      levelDiagnostics := if srcLift.isSome then base.levelDiagnostics.push "LIFT_AT_SOURCE: Rocq Prop, declared Type with value PULift (equivalent)" else base.levelDiagnostics }
    | .rejected msg => return { base with status := "KERNEL_REJECTED", message := msg }
  | st, _ =>
    return { base with status := "EXPORT_VALIDATION_FAILED", message := s!"body state '{st}' inconsistent with body" }

/-- Template binding of a template inductive (R5), from the Rocq kernel's own record
(`native.template_info`, round-trip checked): each template level is bound by exactly one
parameter whose sort is exactly `Type@{l}`, every global level of the declaration is a template
level, and the quoted parameter types agree. Returns `(level, parameter position)` pairs. -/
def templateBinding (i : IR.InductiveDecl) (globals : Array String) :
    Except (String × String) (Array (String × Nat)) := do
  let ti := i.native.getObjValD "template_info"
  let some defaults := (ti.getObjValAs? (Array String) "defaults").toOption | throw ("EXPORT_VALIDATION_FAILED", "template inductive without template_info")
  let some pargs := (ti.getObjValAs? (Array Json) "param_arguments").toOption | throw ("EXPORT_VALIDATION_FAILED", "template_info without param_arguments")
  -- other (non-template) global levels are allowed: they are solved by unification (R5S)
  let _ := globals
  if i.params.any (·.body.isSome) then throw ("UNSUPPORTED_FEATURE", "template inductive with let-bound parameters")
  unless pargs.size == i.params.size do throw ("EXPORT_VALIDATION_FAILED", "template_info parameter count differs from the quoted parameters")
  let mut out : Array (String × Nat) := #[]
  for pa in pargs, k in [0:pargs.size] do
    if pa.isNull then continue
    let us := (pa.getObjValAs? (Array Json) "u").toOption.getD #[]
    -- `quality_sort`: the parameter also binds a sort quality (Rocq: "can be instantiated to
    -- Prop"); the kernel's template defaults fix the quality to Type, which is the instance
    -- translated here. References instantiating it at Prop are rejected explicitly (R5).
    let kind := (pa.getObjValAs? String "k").toOption
    let ok := (kind == some "type" || kind == some "quality_sort") && us.size == 1 &&
      (us[0]!.getObjValAs? Nat "n").toOption == some 0 && !(us[0]!.getObjValD "bound").isNull
    unless ok do throw ("UNSUPPORTED_FEATURE", s!"template parameter {k} binds a level with an offset or an algebraic universe")
    let l := (us[0]!.getObjValAs? String "l").toOption.getD ""
    -- the quoted parameter (MetaRocq, innermost-first) must be an arity ending in exactly that
    -- sort: `Type@{l}` or `∀ zs, Type@{l}` (e.g. sigT's `P : A → Type@{l}`)
    let rec codomain : IR.Term → IR.Term
      | .prod _ _ b => codomain b
      | t => t
    match codomain i.params[i.params.size - 1 - k]!.type with
    | .sort (.type #[{ level := .global l', offset := 0 }]) =>
      unless l' == l do throw ("EXPORT_VALIDATION_FAILED", s!"template parameter {k}: quoted sort level {l'} differs from the kernel's {l}")
    | _ => throw ("UNSUPPORTED_FEATURE", s!"template parameter {k}: its type is not an arity ending in Type@\{{l}}")
    out := out.push (l, k)
  for d in defaults do
    unless (out.filter (·.1 == d)).size == 1 do throw ("UNSUPPORTED_FEATURE", s!"template level {d} is not bound by exactly one parameter")
  return out

/-- R3G-F: the levels read minimally in a block's R2F interpretation — its own R3G-F levels and those in
its dependency closure, where they are implicit (not levels of this block's source). -/
def rsMinimalFor (genv : GEnv) (i : IR.InductiveDecl) (rsOwn : Array String) (extraOwn : Array String := #[]) : Std.HashSet String :=
  let expl := globalsOfInd i
  let base := (rsOwn.foldl (·.insert ·) (genv.rsOfDeps i.typeDeps)).fold (fun acc l => if expl.contains l then acc else acc.insert l) {}
  if !genv.topMinimal then base else
    -- M32: the implicit levels below no other level of the block
    let own := (expl.toList ++ extraOwn.toList).eraseDups
    let below (a b : String) : Bool := genv.facts.rel a b == "le" || genv.facts.rel a b == "lt"
    extraOwn.foldl (fun acc l => if expl.contains l || own.any (fun m => m != l && below l m) then acc else acc.insert l) base

/-- The block without the levels that occur only in its result sort (marked `least_sort`: the sort is solved). -/
def leastSortView (i : IR.InductiveDecl) : Option (IR.InductiveDecl × Array String) := do
  guard (i.bodies.size == 1)
  let b := i.bodies[0]!
  let .type u := b.sort | none
  let ro := (globalsOfInd i).filter fun l =>
    onlyInResultSort b.type l && b.ctors.all fun c => !(globalsOf c.type).contains l
  guard (!ro.isEmpty)
  let keep := u.filter fun e => match e.level with | .global l => !ro.contains l | _ => true
  let s : IR.SortIR := .type (if keep.isEmpty then #[{ level := .set, offset := 0 }] else keep)
  let rec setSort : IR.Term → IR.Term
    | .prod n a t => .prod n a (setSort t)
    | .sort _ => .sort s
    | t => t
  return ({ i with bodies := #[{ b with sort := s, type := setSort b.type }],
                   native := i.native.setObjVal! "least_sort" (Json.bool true) }, ro)

/-- B10: the fields of a conjunction. -/
partial def conjuncts (t : IR.Term) : Array IR.Term :=
  match t with
  | .app (.ind c _) args =>
    if c.mind == "Corelib.Init.Logic.and" && args.size == 2 then conjuncts args[0]! ++ conjuncts args[1]! else #[t]
  | _ => #[t]

/-- B10: one `ex` of a constructor field at depth `ctx.size` (`ctx` outermost first) as auxiliary type number `k` of a block
of `nb` types; the replacement of the field and the new type. -/
def exAux (nb k : Nat) (base : String) (ctx : Array IR.Term) (n : IR.AName) (dom body : IR.Term) : Option (IR.Term × IR.OneInd) := do
  let d := ctx.size
  let mut need : Array Bool := (List.replicate d false).toArray
  for p in [0:d] do
    if dom.mentionsRels (d - 1 - p) 1 || body.mentionsRels (d - p) 1 then need := need.set! p true
  for r in [0:d] do
    let p := d - 1 - r
    if need[p]! then
      if ctx[p]!.mentionsRels p nb then none
      for q in [0:p] do
        if ctx[p]!.mentionsRels (p - 1 - q) 1 then need := need.set! q true
  let ps := (List.range d).toArray.filter (need[·]!)
  let m := ps.size
  let pos (p : Nat) : Nat := (ps.findIdx? (· == p)).getD 0
  -- a term at depth `e` over the first `e` positions, moved over the first `e'` kept ones
  let move (e e' : Nat) (t : IR.Term) : IR.Term := t.mapRels fun i b =>
    let j := i - b
    if j < e then .rel (b + (e' - 1 - pos (e - 1 - j))) else .rel (b + (j - e + e'))
  let anon : IR.AName := { name := none, rel := .relevant }
  let tel : Array (IR.AName × IR.Term) := ps.mapIdx fun q p => ({ name := some s!"x{q}", rel := .relevant }, move p q ctx[p]!)
  let dom' := move d m dom
  let body' := body.mapRels fun i b =>
    let j := i - b
    if j == 0 then .rel b
    else if j - 1 < d then .rel (b + 1 + (m - 1 - pos (d - 1 - (j - 1)))) else .rel (b + 1 + (j - 1 - d + m))
  let fields := (conjuncts body').mapIdx fun r f => (anon, f.liftRels r)
  let all := tel ++ #[(n, dom')] ++ fields
  let D := all.size
  let concl : Array IR.Term := (List.range m).toArray.map fun q => .rel (D - 1 - q)
  let self (e : Nat) : IR.Term := .rel (e + nb - 1 - k)
  let close (xs : Array (IR.AName × IR.Term)) (t : IR.Term) : IR.Term := xs.foldr (fun (a, ty) r => .prod a ty r) t
  let decls (xs : Array (IR.AName × IR.Term)) : Array IR.CtxDecl := xs.reverse.map fun (a, ty) => { name := a, body := none, type := ty }
  let app (f : IR.Term) (xs : Array IR.Term) : IR.Term := if xs.isEmpty then f else .app f xs
  let name := s!"{base}__ex{k}"
  return (app (self d) (ps.map fun p => .rel (d - 1 - p)),
    { name, indices := decls tel, sort := .prop, type := close tel (.sort .prop), kelim := "IntoPropSProp",
      ctors := #[{ name := s!"{name}_intro", args := decls all, indices := concl, type := close all (app (self D) concl), arity := D }],
      projs := #[], rel := .relevant })

/-- B10: the block with every blocked `ex` of a constructor field as an auxiliary type; `none` when there is none. -/
def exView (i : IR.InductiveDecl) : Option (IR.InductiveDecl × Nat) := do
  guard (i.bodies.size == 1 && i.npars == 0 && i.params.isEmpty && i.finite == "Finite")
  guard (i.universes matches .monomorphic)
  let b := i.bodies[0]!
  guard (b.sort == .prop && b.projs.isEmpty)
  let build (nb : Nat) : Array IR.OneInd × Array IR.CtorBody := Id.run do
    let rec field (aux : Array IR.OneInd) (ctx : Array IR.Term) (t : IR.Term) : IR.Term × Array IR.OneInd :=
      match t with
      | .prod n a r => let (r', aux) := field aux (ctx.push a) r; (.prod n a r', aux)
      | .app (.ind e _) args =>
        if e.mind == "Corelib.Init.Logic.ex" && args.size == 2 then
          match args[1]! with
          | .lam n _ body =>
            if body.mentionsRels (ctx.size + 1) nb then
              match exAux nb (aux.size + 1) b.name ctx n args[0]! body with
              | some (u, o) => (u, aux.push o)
              | none => (t, aux)
            else (t, aux)
          | _ => (t, aux)
        else (t, aux)
      | _ => (t, aux)
    let rec ctor (aux : Array IR.OneInd) (ctx : Array IR.Term) (t : IR.Term) : IR.Term × Array IR.OneInd :=
      match t with
      | .prod n a r =>
        let (a', aux) := field aux ctx a
        let (r', aux) := ctor aux (ctx.push a) r
        (.prod n a' r', aux)
      | _ => (t, aux)
    let rec peel (xs : Array IR.CtxDecl) (t : IR.Term) : Array IR.CtxDecl × IR.Term :=
      match t with
      | .prod n a r => peel (xs.push { name := n, body := none, type := a }) r
      | _ => (xs, t)
    let mut aux : Array IR.OneInd := #[]
    let mut cs : Array IR.CtorBody := #[]
    for c in b.ctors do
      let (ty, aux') := ctor aux #[] (c.type.liftRels (nb - 1))
      aux := aux'
      let (xs, concl) := peel #[] ty
      cs := cs.push { c with type := ty, args := xs.reverse, indices := match concl with | .app _ as => as | _ => #[] }
    return (aux, cs)
  let n := (build 2).1.size
  guard (n > 0)
  let (aux, cs) := build (n + 1)
  return ({ i with bodies := #[{ b with ctors := cs }] ++ aux }, n)

/-- Universe variables of a term's sorts and universe instances. -/
partial def univVarsOf (t : IR.Term) (acc : Std.HashSet Nat := {}) : Std.HashSet Nat :=
  let lv (acc : Std.HashSet Nat) (l : IR.Level) := match l with | .var i => acc.insert i | _ => acc
  match t with
  | .sort (.type u) => u.foldl (fun a e => lv a e.level) acc
  | .const _ u | .ind _ u | .construct _ _ u => u.foldl lv acc
  | .prod _ a b | .lam _ a b => univVarsOf b (univVarsOf a acc)
  | .letIn _ v t b => univVarsOf b (univVarsOf t (univVarsOf v acc))
  | .app f as => as.foldl (fun a x => univVarsOf x a) (univVarsOf f acc)
  | .evar _ as => as.foldl (fun a x => univVarsOf x a) acc
  | .cast a _ b => univVarsOf b (univVarsOf a acc)
  | .case _ _ _ pu ps _ r c brs =>
    brs.foldl (fun a x => univVarsOf x.2 a) (univVarsOf c (univVarsOf r (ps.foldl (fun a x => univVarsOf x a) (pu.foldl lv acc))))
  | .proj _ _ _ t => univVarsOf t acc
  | .fix ds _ | .cofix ds _ => ds.foldl (fun a (_, t, b, _) => univVarsOf b (univVarsOf t a)) acc
  | _ => acc

/-- The block with its result sort to be solved: the universe variables that occur in the arity only in the
result sort are unknowns (`poly_least`), wherever the constructors mention them. -/
def polyLeastView (i : IR.InductiveDecl) : Option (IR.InductiveDecl × Array Nat) := do
  guard (i.bodies.size ≥ 1)
  let b := i.bodies[0]!
  guard (i.bodies.all (·.sort == b.sort))
  let .type u := b.sort | none
  let rec doms : IR.Term → Std.HashSet Nat → Std.HashSet Nat
    | .prod _ a t, acc => doms t (univVarsOf a acc)
    | _, acc => acc
  let inDoms := i.bodies.foldl (fun a (b : IR.OneInd) => doms b.type a) {}
  let ro := (u.filterMap fun e => match e.level with | .var k => if inDoms.contains k then none else some k | _ => none).toList.eraseDups.toArray
  -- (a result variable that the parameters mention too keeps its place: the sort is then the maximum of the
  -- source sort and the fields' sorts, equal to the source sort at every instance the source constraints allow)
  guard (u.any fun e => e.level matches .var _)
  let keep := u.filter fun e => match e.level with | .var k => !ro.contains k | _ => true
  let s : IR.SortIR := .type (if keep.isEmpty then #[{ level := .set, offset := 0 }] else keep)
  let rec setSort : IR.Term → IR.Term
    | .prod n a t => .prod n a (setSort t)
    | .sort _ => .sort s
    | t => t
  return ({ i with bodies := i.bodies.map fun (b : IR.OneInd) => { b with sort := s, type := setSort b.type },
                   native := (i.native.setObjVal! "least_sort" (Json.bool true)).setObjVal! "poly_least" (toJson ro) }, ro)

/-- Replace the result sort of an arity. -/
def setResultSort (l : Level) : Expr → Expr
  | .forallE n d b bi => .forallE n d (setResultSort l b) bi
  | .sort _ => .sort l
  | e => e
def resultSortOf : Expr → Level
  | .forallE _ _ b _ => resultSortOf b
  | .sort l => l
  | _ => .zero

/-- Level parameters among `cand` that occur in the result sort of `ty` and nowhere else (`self`'s own arguments aside). -/
def deadSortLevels (self : Name) (ty : Expr) (ctors : Array Constructor) (cand : List Name) : List Name := Id.run do
  let rec strip (e : Expr) : Expr := e.replace fun
    | .const n _ => if n == self then some (.const n []) else none
    | _ => none
  let mut used : CollectLevelParams.State := {}
  let mut t := ty
  repeat
    match t with
    | .forallE _ d b _ => used := collectLevelParams used d; t := b
    | _ => break
  for c in ctors do used := collectLevelParams used (strip c.type)
  let inSort := (collectLevelParams {} t).params
  return cand.filter fun q => inSort.contains q && !used.params.contains q

/-- Remove the level parameters `dead` (read as 0) from a term and from the arguments of `self`. -/
def dropLevels (self : Name) (lps dead : List Name) (e : Expr) : Expr :=
  let e := e.instantiateLevelParams dead (dead.map fun _ => Level.zero)
  e.replace fun
    | .const n ls => if n == self && ls.length == lps.length then
        some (.const n ((lps.zip ls).filterMap fun (q, l) => if dead.contains q then none else some l)) else none
    | _ => none

def processInductiveCore (genv : GEnv) (results : Std.HashMap String DeclResult) (i : IR.InductiveDecl)
    (raw : Json) (extraOwn : Array String := #[]) (discover : Bool := false) (lower : Bool := false)
    (plain : Bool := false) (rsOwn : Array String := #[]) (unify : Bool := false)
    (allowTemplateSort : Bool := true) (tieEqual : Bool := false) (tieBelow : Bool := false) :
    MetaM (DeclResult × Option IndTarget) := do
  let genv ← if genv.globalPrem then pure { genv with premInst := some (← IO.mkRef #[]) } else pure genv
  let base : DeclResult := { source := i.name, kind := "inductive", status := "" }
  let (missing, failed, pending) := blockedDeps results (i.typeDeps.filter (· != i.name))
  unless missing.isEmpty && failed.isEmpty do
    return ({ base with status := if missing.isEmpty then "BLOCKED_DEPENDENCY" else "EXPORT_VALIDATION_FAILED",
                        message := s!"dependencies missing {missing} / failed {failed}",
                        blockedBy := missing ++ failed }, none)
  -- statement mode, pending validation (as for constants): the block is translated with its unproved
  -- prerequisites as leading hypothesis parameters, as `RocqPending.<name>`
  let unavailable := pending.filter fun d => !(genv.leafStmt.contains d || genv.pendingDefs.contains d || genv.inds.contains d)
  unless unavailable.isEmpty do
    return ({ base with status := "OBLIGATIONS_PENDING",
                        message := s!"needs pending declarations not validated: {unavailable}", blockedBy := pending }, none)
  let hypsRef? : Option (IO.Ref (Array (MVarId × String))) ← if pending.isEmpty then pure none else some <$> IO.mkRef #[]
  let bad := relaxedFlags i.native
  unless bad.isEmpty do
    return ({ base with status := "AUDIT_REJECTED", message := s!"source declared with relaxed checking: {bad}" }, none)
  match findBootstrap? i.name with
  | some rule =>
    match ← verifyBootstrap rule i raw with
    | .ok () =>
      return ({ base with status := "BOOTSTRAP_RESOLVED", rule := rule.id, target := rule.target.types[0]?,
                          targetKind := "inductive (bootstrap)" }, some rule.target)
    | .error msg => return ({ base with status := "AUDIT_REJECTED", rule := rule.id, message := msg }, none)
  | none => do
    let (r, t) ← generateInductive base i hypsRef?
    pure ({ r with coinductiveAsInductive := i.finite == "CoFinite" }, t)

where
  /-- M3a: emit a fresh Lean inductive for a single-body, monomorphic, non-coinductive block. -/
  generateInductive (base : DeclResult) (i : IR.InductiveDecl) (hypsRef? : Option (IO.Ref (Array (MVarId × String)))) :
      MetaM (DeclResult × Option IndTarget) := do
    let unsupported (msg : String) := ({ base with status := "UNSUPPORTED_FEATURE", message := msg }, none)
    -- R6-I: use the same explicit universe-variable mapping as constants. The
    -- kernel checks the generated inductive for every target universe instance.
    let polyNames : List Name := match i.universes with
      | .polymorphic names _ => (List.range names.size).map polyParamName
      | _ => []
    let polyUnknown := (i.native.getObjValAs? (Array Nat) "poly_least").toOption.getD #[]
    let mut polyLvls : Array Level := (polyNames.map Level.param).toArray
    for k in polyUnknown do polyLvls := polyLvls.set! k (← mkFreshLevelMVar)
    -- rule T (docs/COINDUCTIVE.md, approved 2026-10-15): a non-recursive coinductive block (one body, no
    -- constructor argument or index mentions it) is its least fixed point too; translated as the inductive
    -- (a `cofix` stays refused by the term translation)
    if i.finite == "CoFinite" && !nonRecursiveBlock i then return unsupported "recursive coinductive type"
    let nb := i.bodies.size
    if nb != 1 && ((i.native.getObjValAs? Bool "template").toOption == some true || i.bodies.any fun (b : IR.OneInd) => !b.projs.isEmpty) then
      return unsupported s!"mutual block of {i.bodies.size} inductives"
    let body := { i.bodies[0]! with ctors := i.bodies.foldl (fun (a : Array _) (b : IR.OneInd) => a ++ b.ctors) #[] }
    -- Primitive records (M5): structure-like (one constructor, no indices, non-recursive), so Lean's
    -- kernel projections and structure eta apply; projections are translated to `Expr.proj`.
    let isRecord := !body.projs.isEmpty
    if isRecord then
      unless body.ctors.size == 1 && body.indices.isEmpty && body.projs.size == body.ctors[0]!.args.size do
        return unsupported "primitive record that is not structure-like (one constructor, no indices, one projection per field)"
    if (← getEnv).contains (inductiveNames i.name body.name #[]).1 && !genv.reuseExisting then
      return ({ base with status := "TRANSLATION_FAILED", message := "target name already in use" }, none)
    let nms := i.bodies.map fun b => inductiveNames i.name b.name (b.ctors.map (·.name))
    let (tname, cnames) := (nms[0]!.1, nms.foldl (fun (a : Array Name) n => a ++ n.2) #[])
    let pend (n : Name) : Name := if hypsRef?.isSome then n.replacePrefix `Rocq `RocqPending else n
    let (tname, cnames) := (pend tname, cnames.map pend)
    let tnames := nms.map (pend ·.1)
    let ctorSizes := i.bodies.map (·.ctors.size)
    -- Source global levels of the declaration become universe parameters (R2T); for a template
    -- inductive they must be exactly its template levels, each bound by one parameter sort (R5).
    let isTemplate := (i.native.getObjValAs? Bool "template").toOption == some true
    -- R3G for blocks: implicit levels (discovered in a first pass) are own levels of the block from
    -- the start, interpreted by R2F together with the explicit ones
    -- (R3G for template blocks, entry 14: their implicit levels are ordinary, non-template parameters,
    -- left free by the constructors like the other non-template levels of the block)
    let allGlobals := (globalsOfInd i ++ extraOwn).toList.eraseDups.toArray.qsort (· < ·)
    let templateParams ← if isTemplate then
        match templateBinding i allGlobals with
        | .ok b => pure b
        | .error (st, msg) => return ({ base with status := st, message := msg }, none)
      else pure #[]
    -- Template inductives: the template levels are the parameters (R5); any other global level of
    -- the block (e.g. Corelib mem_pred's conclusion Type@{max(Set, pred.u0)}, where pred is used on
    -- the parameter by cumulativity) is solved by unifying the constructor types (R5S).
    -- Non-template inductives: every global level is a parameter, read through its fact-respecting
    -- interpretation (R2F).
    -- Fixed Prop and fixed Type conclusions admit Sort parameters. For Type,
    -- retain its non-Prop floor even if every template parameter is a proposition.
    -- Quality-polymorphic conclusions still require a separate representation.
    let nativeConclusion := i.native.getObjValD "template_info" |>.getObjValD "concl"
    let nativeConcl := (nativeConclusion.getObjValAs? String "k").toOption
    let fixedType := nativeConcl == some "type" && (match body.sort with | .type _ => true | _ => false)
    let templateSort := allowTemplateSort && isTemplate &&
      ((body.sort == .prop && nativeConcl == some "prop") || fixedType)
    let rec typeFloor : IR.Term → IR.Term
      | .prod n a b => .prod n a (typeFloor b)
      | .sort (.type u) => .sort (.type (u.push { level := .set, offset := 0 }))
      | t => t
    let arity := if templateSort && fixedType then typeFloor body.type else body.type
    let sortParams := if templateSort then templateParams.map (·.1) else #[]
    let globals := if isTemplate then (templateParams.map (·.1)).qsort (· < ·) else allGlobals
    let extra := allGlobals.filter (!globals.contains ·)
    let lparams := polyNames ++ globals.toList.map levelParamName
    let plain := plain && !isTemplate
    let mut gl : Std.HashMap String Level :=
      if isTemplate || plain then globals.foldl (fun m n => m.insert n (.param (levelParamName n))) {}
      else ownLevelInterp genv.facts globals (rsMinimalFor genv i rsOwn extraOwn) genv.decoupled
    let mut extraMVars : Array (String × Level) := #[]
    for m in extra do
      -- (`tieEqual`: the native facts give `m ≤ t` and `t ≤ m` for a template level `t`: one level)
      let tied := if tieEqual && isTemplate then
          globals.find? fun t => genv.facts.rel m t == "le" && genv.facts.rel t m == "le"
        else none
      -- (`tieBelow`: the template levels `t ≤ m`; `m` at its least value, their maximum — its native facts are
      -- checked for the solution as for one found by unification)
      let below := if tieBelow && isTemplate then globals.filter fun t => genv.facts.rel t m == "le" else #[]
      let v ← match tied, below.toList with
        | some t, _ => pure (Level.param (levelParamName t))
        | none, t :: ts => pure (ts.foldl (fun a t => mkLevelMax' a (.param (levelParamName t))) (Level.param (levelParamName t)))
        | none, [] => mkFreshLevelMVar
      gl := gl.insert m v
      extraMVars := extraMVars.push (m, v)
    -- coherence by unification (docs/COHERENCE_READINGS.md §6): per-occurrence shared levels
    let sharedRef? : Option (IO.Ref (Array (LMVarId × String))) ← if unify then some <$> IO.mkRef #[] else pure none
    let ty ← match ← runTrans genv (withPath "arity" (transClosed arity)) gl (polyLevels := polyLvls) (admitLevels := sortParams) (lowerShared := lower) (hyps := hypsRef?) (sharedFresh := sharedRef?) with
      | .ok e => pure e
      | .error e => return (fromTransError base e, none)
    -- (plain parameters per occurrence: the block's own sort is its R2F reading, which equals the source
    -- sort at every model of the facts and bounds the fields' readings, e.g. `Finite.type`'s at 110)
    let sortInterp := plain && unify
    let ty ← if !sortInterp then pure ty else
      match ← runTrans genv (withPath "sort" (transSort body.sort)) (ownLevelInterp genv.facts globals (rsMinimalFor genv i rsOwn extraOwn) genv.decoupled) (polyLevels := polyLvls) with
      | .ok s =>
        let rec repl : Expr → Expr
          | .forallE n d b bi => .forallE n d (repl b) bi
          | .sort _ => s
          | e => e
        pure (repl ty)
      | .error e => return (fromTransError base e, none)
    -- constructor types are translated and type-checked against a local `self` of the arity type
    -- (the block is not declared yet), which is then replaced by the constant at the parameters
    let mut tys2 : Array Expr := #[]
    for b in i.bodies.extract 1 nb do
      match ← runTrans genv (withPath "arity" (transClosed b.type)) gl (polyLevels := polyLvls) (admitLevels := sortParams) (lowerShared := lower) (hyps := hypsRef?) (sharedFresh := sharedRef?) with
      | .ok e => tys2 := tys2.push e
      | .error e => return (fromTransError base e, none)
    let least := (i.native.getObjValAs? Bool "least_sort").toOption == some true
    let kept := resultSortOf ty
    let sortVar ← mkFreshLevelMVar
    let ty := if least then setResultSort sortVar ty else ty
    if least then tys2 := tys2.map (setResultSort sortVar)
    let rec literalSort : Expr → Bool
      | .forallE _ _ b _ => literalSort b
      | .mdata _ b => literalSort b
      | .sort _ => true
      | _ => false
    let aliased := !literalSort ty
    let r : Except TransError (Array Constructor × Array Expr) ← withLocalDeclsD ((#[ty] ++ tys2).map fun t => (`self, fun _ => pure t)) fun svs => do
      let mut out : Array Constructor := #[]
      let mut need : Level := if aliased then .zero else kept
      for c in body.ctors, cn in cnames do
        let selfSrc : Array (Option IR.CtxDecl) := i.bodies.map fun b => some { name := { name := some "self", rel := .relevant }, type := b.type, body := none }
        let r ← (withReader (fun ctx => { ctx with locals := svs, sourceScope := svs, sourceContext := selfSrc })
                   (withPath s!"ctor {c.name}" (do return eraseBinderScopes (← instLevelMVars (← trans c.type))))).run { genv, globalLevels := gl, polyLevels := polyLvls, admitLevels := sortParams, lowerShared := lower, hyps := hypsRef?, sharedFresh := sharedRef? } |>.run
        match r with
        | .ok cty =>
          -- R3″/R5S: unify level metavariables of the block by type-checking the constructor type
          try checkFast cty catch _ => pure ()
          if least || aliased then
            need ← try
                forallTelescope cty fun xs _ => do
                  let mut m := need
                  for x in xs.extract i.npars xs.size do
                    let l := (← instantiateLevelMVars (← getLevel (← inferType x))).normalize
                    for a in levelSummands l do unless a == sortVar || a == .zero do m := mkLevelMax' m a
                  pure m
              catch _ => pure need
          out := out.push { name := cn, type := cty }
        | .error e => return .error e
      if aliased then
        -- the alias unfolds to `Sort ?x` or `Sort (?x + 1)`
        let concl ← try forallTelescope ty fun _ c => do
            match ← whnfD c with
            | .sort l => return (← instantiateLevelMVars l).normalize
            | _ => return .zero
          catch _ => pure .zero
        let (x, k) := (concl.getLevelOffset, concl.getOffset)
        if let .mvar xid := x then
          let mut v : Level := .zero
          let mut ok := true
          for a in levelSummands (← instantiateLevelMVars need).normalize do
            if a == concl || a == .zero then continue
            if a.getOffset < k then
              ok := false
            else v := mkLevelMax' v (a.getLevelOffset.addOffset (a.getOffset - k))
          if ok && !x.occurs v then assignLevelMVar xid v.normalize
      if least then
        if let .mvar sid ← instantiateLevelMVars sortVar then
          let least ← instantiateLevelMVars need
          if sortVar.occurs least then
            return .error { status := "UNIVERSE_REJECTED", msg := "the result sort has no least value", path := [] }
          assignLevelMVar sid least.normalize
      return .ok (out, svs)
    let (rawCtors, selfVars) ← match r with
      | .ok cs => pure cs
      | .error e => return (fromTransError base e, none)
    try checkFast ty catch _ => pure ()
    if let some ref := sharedRef? then rebindShared ref gl genv.facts
    -- a non-template level that unification leaves free is a genuine independent level of the
    -- block: it becomes a (non-template) universe parameter, R3 applies at references (R2T)
    for k in polyUnknown do
      if let .mvar r ← instantiateLevelMVars polyLvls[k]! then assignLevelMVar r (.param (polyParamName k))
    let mut sol : Std.HashMap String Level := {}
    let mut freeExtra : Array String := #[]
    for (m, v) in extraMVars do
      if let .mvar r ← instantiateLevelMVars v then
        assignLevelMVar r (.param (levelParamName m))
        freeExtra := freeExtra.push m
    for (m, v) in extraMVars do
      let s ← instantiateLevelMVars v
      if s.hasMVar then
        return ({ base with status := "UNSUPPORTED_FEATURE",
                            message := s!"level {m} of the template inductive is only partly determined by its constructors" }, none)
      unless freeExtra.contains m do sol := sol.insert m s.normalize
    -- (an implicit level of a template block is a parameter or nothing: one the constructors solve is
    -- refused, and the block is translated without it)
    if let some m := extraOwn.find? (fun m => !(globalsOfInd i).contains m && sol.contains m) then
      return ({ base with status := "UNIVERSE_REJECTED", message := s!"implicit level {m} of the template block is solved by its constructors" }, none)
    let globals := (globals ++ freeExtra).qsort (· < ·)
    let lparams := polyNames ++ globals.toList.map levelParamName
    -- pending validation: the hypotheses created so far are the block's leading parameters; the
    -- block refers to itself applied to them
    let hyps ← match hypsRef? with | some ref => ref.get | none => pure #[]
    let selves := tnames.map fun t => mkAppN (mkConst t (lparams.map Level.param)) (hyps.map fun (m, _) => mkMVar m)
    let mut ctors : Array Constructor := #[]
    for c in rawCtors do
      let cty ← instLevelMVars (c.type.replaceFVars selfVars selves)
      let onlyHyps ← if hyps.isEmpty then pure false else
        pure ((← getMVars cty).all fun m => hyps.any (·.1 == m))
      if cty.hasFVar || (cty.hasExprMVar && !onlyHyps) then
        return ({ base with status := "TRANSLATION_FAILED", message := s!"constructor {c.name} has escaping free or meta variables" }, none)
      ctors := ctors.push { c with type := cty }
    let ty ← instLevelMVars ty
    tys2 ← tys2.mapM fun t => instLevelMVars t
    for m in extra.filter (!freeExtra.contains ·) do
      if let .error msg := checkBodyLevel genv.facts globals sol m then
        return ({ base with status := "UNIVERSE_REJECTED", message := msg }, none)
    let base := { base with bodyLevels := extra.filterMap fun m => sol[m]?.map (m, ·) }
    -- R3G (inductives), discovery pass: a level metavariable left free at a reference to a
    -- declaration whose parameter stands for source level `l` is `l` itself. The pass reports the
    -- levels so found (same choice and coherence conditions as for constants); the block is then
    -- translated again with them as own levels (`extraOwn`).
    if discover then
      let mut occ : Array (String × Level) := #[]
      for e in #[ty] ++ tys2 ++ ctors.map (·.type) do
        for (n, ls) in constOccurrences (← instLevelMVars e) do
          -- (rule H: a prerequisite hypothesis's statement is instantiated where it is used — the
          -- translator's choice, as in R-CARRIER refinement 1 — so its arguments decide no class)
          if genv.leafStmtTargets.contains n && !(n.getRoot == `RocqPremise && n matches .str _ "type") then continue
          if let some gs := genv.constGlobals[n]? then
            let ls := ls.drop (genv.polyByTarget[n]?.getD 0)
            if gs.size == ls.length then
              for l in gs, σ in ls do occ := occ.push (l, ← instantiateLevelMVars σ)
      -- candidates: classes occurring in the arity (parameter and index types), where a level can
      -- never make a constructor field too big for the block's sort
      let mut inArity : Array Level := #[]
      for (n, ls) in constOccurrences (← instLevelMVars ty) do
        if let some gs := genv.constGlobals[n]? then
          let ls' := ls.drop (genv.polyByTarget[n]?.getD 0)
          for σ in ls do inArity := inArity.push (← instantiateLevelMVars σ)
          -- (rule R: an arity argument `max (?x, …)` that unification built from a referenced declaration's
          -- R2F reading; its metavariable `?x`, an argument for the same source level elsewhere, is the class)
          if gs.size == ls'.length then
            for l in gs, σ in ls' do
              let σ ← instantiateLevelMVars σ
              unless σ.isMVar do
                for m in (σ.collectMVars {}).toArray do
                  if occ.any (fun (l', x) => l' == l && x == .mvar m) then inArity := inArity.push (.mvar m)
      let mut picks : Array String := #[]
      let mut done : Array Level := #[]
      for (_, σ) in occ.filter (fun (_, σ) => inArity.contains σ) do
        unless σ.isMVar && !done.contains σ do continue
        done := done.push σ
        let cls := (occ.filter (·.2 == σ)).map (·.1)
        let pick := cls.toList.eraseDups.find? fun l =>
          !globals.contains l && !picks.contains l && !genv.templateLevels.contains l &&
          cls.all (fun l' => genv.templateLevels.contains l' || entails genv.facts l l' 0) && (occ.filter (·.1 == l)).all (·.2.hasMVar)
        -- D26: no level of the class is below the others in the source graph
        -- (or the level is also used elsewhere in the block with a known value, e.g. 247 for R and for V: per occurrence)
        let pick := pick <|> (if genv.facts.relax then
            cls.toList.eraseDups.find? fun l => !globals.contains l && !picks.contains l && !genv.templateLevels.contains l
          else none)
        if let some l := pick then picks := picks.push l
      -- R3G-F (docs/RESULT_SORT_LEVELS.md): a class occurring only in constructor fields, at references
      -- for a level that is result-sort-only in the referenced declaration and that the native facts
      -- bound by a level of this block's result sort (so in Rocq the field fits the block's sort): that
      -- level, rather than R3″'s 0
      let resLv : Array String := if i.bodies.size == 1 then
          match i.bodies[0]!.sort with
          | .type u => u.filterMap fun e => match e.level with | .global n => some n | _ => none
          | _ => #[]
        else #[]
      let mut occF : Array (Name × String × Level) := #[]
      for c in ctors do
        for (n, ls) in constOccurrences (← instLevelMVars c.type) do
          if let some gs := genv.constGlobals[n]? then
            let ls := ls.drop (genv.polyByTarget[n]?.getD 0)
            if gs.size == ls.length then
              for l in gs, σ in ls do occF := occF.push (n, l, ← instantiateLevelMVars σ)
      let mut rsPicks : Array String := #[]
      let doneArity := done
      if !isTemplate && !resLv.isEmpty then
        for (_, _, σ) in occF do
          unless σ.isMVar && !done.contains σ && !inArity.contains σ do continue
          done := done.push σ
          let occσ := occF.filter (·.2.2 == σ)
          let cls := occσ.map (·.2.1)
          let pick := cls.toList.eraseDups.find? fun l =>
            !globals.contains l && !picks.contains l && !rsPicks.contains l && !genv.templateLevels.contains l &&
            occσ.all (fun (n, l', _) => l' == l && ((genv.resultOnly[n]?).getD #[]).contains l) &&
            resLv.any (fun s => entails genv.facts l s 0)
          if let some l := pick then rsPicks := rsPicks.push l
      -- R3G for fields (entry 13): a class occurring only in constructor fields that R3G-F does not take is
      -- the source level of its references too, under the same conditions as an arity class; the block
      -- is tried with it first, and without it (R3″'s 0) when the kernel finds a field too big
      let mut fieldPicks : Array String := #[]
      let mut doneF := doneArity
      if !isTemplate then
        for (_, _, σ) in occF do
          unless σ.isMVar && !doneF.contains σ && !inArity.contains σ do continue
          doneF := doneF.push σ
          let cls := (occ.filter (·.2 == σ)).map (·.1)
          let pick := cls.toList.eraseDups.find? fun l =>
            !globals.contains l && !picks.contains l && !rsPicks.contains l && !fieldPicks.contains l &&
            !genv.templateLevels.contains l &&
            cls.all (fun l' => genv.templateLevels.contains l' || entails genv.facts l l' 0) && (occ.filter (·.1 == l)).all (·.2.hasMVar)
          if let some l := pick then fieldPicks := fieldPicks.push l
      if genv.facts.relax && (← tracing) then
        traceLine s!"INDDISC {i.name} picks {picks} rs {rsPicks} field {fieldPicks} arity {inArity.map toString} occ {occ.map fun (l, x) => (l, toString x)}"
      return ({ base with status := "DISCOVERED", implicitLevels := (picks ++ rsPicks ++ fieldPicks).qsort (· < ·),
                          resultSortImplicit := rsPicks.qsort (· < ·), fieldImplicit := fieldPicks.qsort (· < ·) }, none)
    -- R3″: references inside the block (to generalized constants / level-parameter inductives) carry
    -- level metavariables; those not fixed by type-checking (nor taken by R3G) take their least
    -- R3-admissible value 0, and R3 is checked on every universe argument of the block.
    let mut ms : Array LMVarId := #[]
    for e in #[ty] ++ tys2 ++ ctors.map (·.type) do
      let e ← instLevelMVars e
      let ((), m) := (levelMVarsOf e).run ms
      ms := m
    for m in ms do assignLevelMVar m .zero
    let ty ← instLevelMVars ty
    tys2 ← tys2.mapM fun t => instLevelMVars t
    ctors ← ctors.mapM fun c => do return { c with type := ← instLevelMVars c.type }
    let mut nchecks := 0
    -- R3 coherence: an argument for an own level of a non-template block must be the level standing
    -- for it, its R2F interpretation ι l (u_l itself when no fact constrains l)
    let interpMap : Std.HashMap String Level :=
      if isTemplate || plain then {} else (ownLevelInterp genv.facts globals (rsMinimalFor genv i rsOwn extraOwn) genv.decoupled)
    -- R3G (as the audit requires, independently): an implicit level is the argument — its parameter, or its
    -- R2F image — of some reference for that level in the block (else it stands for nothing, and an
    -- occurrence lowered below it would be a specialization; entry 14)
    unless discover || genv.facts.relax do
      for l in extraOwn.filter (!(globalsOfInd i).contains ·) do
        let want := ((interpMap[l]?).getD (.param (levelParamName l))).normalize
        let mut found := false
        for e in #[ty] ++ tys2 ++ ctors.map (·.type) do
          for (n, ls) in constOccurrences e do
            if let some gs := genv.constGlobals[n]? then
              let ls := ls.drop (genv.polyByTarget[n]?.getD 0)
              if gs.size == ls.length then
                for g in gs, σ in ls do
                  if g == l && σ.normalize == want then found := true
        unless found do
          return ({ base with status := "UNIVERSE_REJECTED", message := s!"implicit level {l} is not the argument of a reference for that level" }, none)
    for e in #[ty] ++ tys2 ++ ctors.map (·.type) do
      match checkUniverseObligations genv globals e interpMap (allowLower := lower) (polyContext := i.universes) with
      | .ok n => nchecks := nchecks + n
      | .error msg => return ({ base with status := "UNIVERSE_REJECTED", message := msg }, none)
    let base := { base with minimalLevels := ms.size, universeChecks := nchecks }
    -- C: a protected inductive's quantification ranges (arity and constructor binder domains) are
    -- never specialized at a level the source leaves free (its own self-references are not yet in
    -- the environment and are skipped)
    if !genv.facts.relax && genv.protectedNames.contains base.source then
      let env ← getEnv
      if let some m := (#[ty] ++ tys2 ++ ctors.map (·.type)).findSome? fun e => (typeDomains e).findSome? (freeLevelPin env genv.facts lparams) then
        return ({ base with status := "UNIVERSE_REJECTED",
                            message := s!"protected public declaration: universe specialization refused (a quantification range would be narrowed): {m}" }, none)
      -- binder-level independence of the arity and the constructor types (parameters, indices, fields)
      let σ (b : String) : Option Level :=
        match base.bodyLevels.find? (·.1 == b), interpMap[b]? with
        | some (_, x), _ => some x
        | none, some x => some x
        | none, none => if globals.contains b then some (.param (levelParamName b)) else none
      for t in (i.bodies.map fun (b : IR.OneInd) => b.type) ++ body.ctors.map (·.type) do
        if let some m := binderIndependence genv.facts (binderLevelsIR t) σ then
          return ({ base with status := "UNIVERSE_REJECTED",
                              message := s!"protected public declaration: universe specialization refused (a quantification range would be narrowed): {m}" }, none)
    -- M6: non-uniform parameters (the native `nparams_rec`, round-trip checked) become the first
    -- indices of the Lean inductive; the arity and constructor types are unchanged
    let nparamsRec := (i.native.getObjValAs? Nat "nparams_rec").toOption.getD i.npars
    unless nparamsRec ≤ i.npars do
      return ({ base with status := "EXPORT_VALIDATION_FAILED", message := s!"nparams_rec {nparamsRec} exceeds npars {i.npars}" }, none)
    if nparamsRec < i.npars && (isRecord || (isTemplate && templateParams.any (·.2 ≥ nparamsRec))) then
      return ({ base with status := "UNSUPPORTED_FEATURE",
                          message := "non-uniform parameters of a primitive record or template inductive" }, none)
    -- pending validation: the hypotheses become the first parameters (the leaves used after the arity
    -- and constructors were translated must all be among them)
    let hyps ← match hypsRef? with | some ref => ref.get | none => pure #[]
    let ty ← if hyps.isEmpty then pure ty else instLevelMVars (← abstractHyps hyps ty false)
    unless hyps.isEmpty do
      tys2 ← tys2.mapM fun t => do instLevelMVars (← abstractHyps hyps t false)
      ctors ← ctors.mapM fun c => do return { c with type := ← instLevelMVars (← abstractHyps hyps c.type false) }
      let mut openLv : Array LMVarId := #[]
      for e in #[ty] ++ tys2 ++ ctors.map (·.type) do
        let ((), m) := (levelMVarsOf (← instLevelMVars e)).run openLv
        openLv := m
      for m in openLv do assignLevelMVar m .zero
      tys2 ← tys2.mapM fun t => instLevelMVars t
      ctors ← ctors.mapM fun c => do return { c with type := ← instLevelMVars c.type }
    let ty ← instLevelMVars ty
    unless hyps.isEmpty do
      if ty.hasLevelMVar || ctors.any (·.type.hasLevelMVar) then
        return ({ base with status := "UNSUPPORTED_FEATURE",
                            message := "pending inductive: universe levels of its hypothesis parameters left unsolved" }, none)
    let nparamsRec := nparamsRec + hyps.size
    let dead := if nb != 1 then [] else deadSortLevels tname ty ctors ((globals.toList.filter fun g => !templateParams.any (·.1 == g)).map levelParamName)
    let dead := if nb != 1 || !genv.facts.zeroAll then dead else
      let cand := (globals.toList.filter fun g => !templateParams.any (·.1 == g)).map levelParamName
      let strip (e : Expr) : Expr := e.replace fun | .const n _ => if n == tname then some (.const n []) else none | _ => none
      let used := (#[ty] ++ ctors.map (·.type)).foldl (fun acc e => acc ++ (collectLevelParams {} (strip e)).params) #[]
      cand.filter (!used.contains ·)
    let fits ← if dead.isEmpty then pure false else do
      let saved ← getEnv
      let r ← addOrReuse genv.reuseExisting (Declaration.inductDecl (lparams.filter (!dead.contains ·)) nparamsRec
        [{ name := tname, type := dropLevels tname lparams dead ty,
           ctors := (ctors.map fun c => { c with type := dropLevels tname lparams dead c.type }).toList }] false)
      setEnv saved
      pure (r matches .accepted)
    let dead := if fits then dead else []
    let ty := if fits then dropLevels tname lparams dead ty else ty
    if fits then ctors := ctors.map fun c => { c with type := dropLevels tname lparams dead c.type }
    let globals := globals.filter fun g => !dead.contains (levelParamName g)
    let lparams := lparams.filter (!dead.contains ·)
    let base := { base with levelDiagnostics := base.levelDiagnostics ++ (dead.map fun q => s!"LEAST_RESULT_SORT {q}").toArray }
    -- D22: parameters that always occur together
    let own (e : Expr) : Expr := e.replace fun | .const n _ => if n == tname then some (.const n []) else none | _ => none
    let joined := if nb != 1 then #[] else
      jointParams genv.facts (#[own ty] ++ ctors.map (own ·.type)) (globals.filter fun g => !templateParams.any (·.1 == g))
    let goneN := (joined.map fun q => levelParamName q.1).toList
    let to (l : Name) : Option Level := (joined.find? fun (q, _) => levelParamName q == l).map fun (_, k) => .param (levelParamName k)
    let ty := if joined.isEmpty then ty else mergeParams to (dropLevels tname lparams goneN ty)
    unless joined.isEmpty do ctors := ctors.map fun c => { c with type := mergeParams to (dropLevels tname lparams goneN c.type) }
    let globals := globals.filter fun g => !joined.any (·.1 == g)
    let lparams := lparams.filter (!goneN.contains ·)
    let base := if joined.isEmpty then base else { base with levelDiagnostics := base.levelDiagnostics.push s!"JOINT_PARAMS: {joined} joined with a parameter they always occur with" }
    let split {α} (xs : Array α) : Array (Array α) := Id.run do
      let mut out := #[]
      let mut k := 0
      for n in ctorSizes do
        out := out.push (xs.extract k (k + n))
        k := k + n
      return out
    let types : List InductiveType := ((tnames.zip (#[ty] ++ tys2)).zip (split ctors)).toList.map fun ((n, t), cs) =>
      { name := n, type := t, ctors := cs.toList }
    let decl := Declaration.inductDecl lparams nparamsRec types false
    let base := { base with target := some tname, targetKind := "inductive",
                            rule := if isTemplate then "inductive/generated-template"
                                    else if lparams.isEmpty then "inductive/generated" else "inductive/generated-levels" }
    match ← addOrReuse genv.reuseExisting decl with
    | .accepted =>
      let univ := if globals.isEmpty then UnivRule.mono else .params globals.size isTemplate
      let tgt : IndTarget := { types := tnames, ctors := split cnames, univ, rule := "generated",
                               templateParamPos := templateParams.map (·.2), templateSort, isStructure := isRecord,
                               polyParams := polyNames.length,
                               templateLevelIdx := (List.range globals.size).toArray.filter
                                 (fun k => templateParams.any (·.1 == globals[k]!)),
                               nonUniform := i.npars - (nparamsRec - hyps.size), pendingHyps := hyps.map (·.2) }
      return ({ base with status := if hyps.isEmpty then "TRANSLATED_AND_CHECKED" else "PENDING_KERNEL_CHECKED",
                          pendingHyps := hyps.map (·.2), targetType := ty, numParams := nparamsRec, primitiveRecord := isRecord,
                          universeLowered := lower, plainLevels := plain, sortInterp := plain && unify,
                          levelParams := lparams, paramLevels := globals, polyParams := polyNames.length, isTemplate, templateParams, templateSort,
                          implicitLevels := extraOwn.filter (!(globalsOfInd i).contains ·),
                          resultSortImplicit := rsOwn,
                          targetCtors := ctors.map fun c => (c.name, c.type) }, some tgt)
    | .rejected msg =>
      if genv.facts.relax && (← tracing) then traceLine s!"INDREJ {i.name} {extraOwn} {msg.take 900}"
      return ({ base with status := "KERNEL_REJECTED", message := msg }, none)

/-! ## Report -/

/-- Speed (entry 14): the source levels of the generalized declarations a declaration depends on
(accepted, pending, statements, blocks), as their parameters stand for them. -/
def depGlobalLevels (genv : GEnv) (deps : Array String) : Std.HashSet String := Id.run do
  let mut out : Std.HashSet String := {}
  for d in deps do
    let mut ts : Array Name := #[]
    if let some t := genv.consts[d]? then ts := ts.push t
    if let some (t, _) := genv.pendingDefs[d]? then ts := ts.push t
    if let some (t, _) := genv.leafStmt[d]? then ts := ts.push t
    if let some it := genv.inds[d]? then ts := ts ++ it.types ++ it.ctors.foldl (· ++ ·) #[]
    for t in ts do
      if let some gs := genv.constGlobals[t]? then
        for g in gs do out := out.insert g
  return out

/-- Speed (entry 14): whether R2⁺ can change any sort of a source term (`factReduceUniverse` drops a
summand somewhere). If not, a fact-reduced tier translates exactly as its plain counterpart. -/
partial def termFactReducible (f : IR.UniverseFacts) : IR.Term → Bool
  | .sort (.type u) => (factReduceUniverse f u).size != u.size
  | .cast t _ ty => termFactReducible f t || termFactReducible f ty
  | .prod _ a b | .lam _ a b => termFactReducible f a || termFactReducible f b
  | .letIn _ v t b => termFactReducible f v || termFactReducible f t || termFactReducible f b
  | .app g as => termFactReducible f g || as.any (termFactReducible f)
  | .evar _ as => as.any (termFactReducible f)
  | .case _ _ _ _ ps _ r c brs => ps.any (termFactReducible f) || termFactReducible f r ||
      termFactReducible f c || brs.any (termFactReducible f ·.2)
  | .proj _ _ _ t => termFactReducible f t
  | .fix defs _ | .cofix defs _ => defs.any fun (_, t, b, _) => termFactReducible f t || termFactReducible f b
  | _ => false

partial def termHasFix : IR.Term → Bool
  | .fix .. | .cofix .. => true
  | .cast t _ ty => termHasFix t || termHasFix ty
  | .prod _ a b | .lam _ a b => termHasFix a || termHasFix b
  | .letIn _ v t b => termHasFix v || termHasFix t || termHasFix b
  | .app g as => termHasFix g || as.any termHasFix
  | .case _ _ _ _ ps _ r c brs => ps.any termHasFix || termHasFix r || termHasFix c || brs.any (termHasFix ·.2)
  | .proj _ _ _ t => termHasFix t
  | _ => false

/-- Speed (entry 14): a late, last-resort tier with its own, smaller heartbeat budget (a fifth of the
declaration's) under a fresh counter; an attempt exhausting it is a failed attempt (`RESOURCE_LIMIT`,
state restored), not the end of the declaration's other tiers. -/
def budgeted (src kind : String) (x : MetaM DeclResult) : MetaM DeclResult := do
  let saved ← saveState
  tryCatchRuntimeEx
    (withTheReader Core.Context (fun c => { c with maxHeartbeats := c.maxHeartbeats / 5 }) (withCurrHeartbeats x))
    fun e => do
      saved.restore
      pure { source := src, kind, status := if e.isRuntime then "RESOURCE_LIMIT" else "TRANSLATION_FAILED",
             message := s!"late tier: {(← e.toMessageData.toString).take 300}" }

/-- Timing (entry 14): every translation attempt of a declaration is logged with its tier's flags, its
time and its status, and the log is reported per row (`tier_times`). -/
def tierLabel (kind : String) (flags : List (String × Bool)) (eo : Nat) : String :=
  let fs := flags.filterMap fun (n, b) => if b then some n else none
  s!"{kind}[{",".intercalate fs}]{if eo == 0 then "" else s!" eo{eo}"}"

/-- Rule P, statements (docs/PROP_LIFT.md §3.3): the head-δ chain `[c₁, …, cₙ]` of a term (under its
products) that reaches a definition translated with a lifted value: each `cᵢ` a transparent monomorphic
constant whose body, β-applied to the arguments, has head `cᵢ₊₁`; `cₙ` is a `prop_lift` row. -/
partial def liftChain (bodies : Std.HashMap String IR.Term) (results : Std.HashMap String DeclResult)
    (t : IR.Term) (fuel : Nat := 8) : Option (Array String) :=
  match t with
  | .prod _ _ b => liftChain bodies results b fuel
  | t => go t fuel
where
  go (t : IR.Term) (fuel : Nat) : Option (Array String) :=
    let (c, args) := match t with
      | .app (.const c _) args => (some c, args)
      | .const c _ => (some c, #[])
      | _ => (none, #[])
    match c, fuel with
    | none, _ | _, 0 => none
    | some c, fuel + 1 =>
      if ((results[c]?).bind (·.propLift)).isSome then some #[c] else
      match bodies[c]? with
      | some b => (go (IR.betaApp b args).flattenApps fuel).map (#[c] ++ ·)
      | none => none

/-! ## Record and replay of failed attempts (D53)

A run with `ROCQ2LEAN_RECORD=<file>` appends one JSON line per failed attempt on a constant (failures at
a time limit excepted: they depend on the machine's load): the declaration, the attempt's number for that
declaration, its key (`attemptKey`), status, message and milliseconds. A later run on the same input with
`ROCQ2LEAN_REPLAY=<file>` returns these results without running the attempts, while the n-th attempt on
each declaration has the recorded key; from the first difference on, that declaration runs normally. A
replayed attempt's recorded time counts against the declaration's time budget, as it did. -/

/-- The number of the next attempt on each declaration. -/
initialize attemptCount : IO.Ref (Std.HashMap String Nat) ← IO.mkRef {}
/-- The recorded attempts, (declaration, number) ↦ (key, status, message, ms); read once. -/
initialize replayTable : IO.Ref (Option (Std.HashMap (String × Nat) (String × String × String × Nat))) ← IO.mkRef none
/-- The declarations whose attempts no longer follow the record. -/
initialize replayOff : IO.Ref (Std.HashSet String) ← IO.mkRef {}

def loadReplay : IO (Std.HashMap (String × Nat) (String × String × String × Nat)) := do
  if let some t ← replayTable.get then return t
  let mut t : Std.HashMap (String × Nat) (String × String × String × Nat) := {}
  if let some f ← IO.getEnv "ROCQ2LEAN_REPLAY" then
    if ← System.FilePath.pathExists f then
      for l in (← IO.FS.lines f) do
        if let .ok j := Json.parse l then
          let g := fun (k : String) => (j.getObjValAs? String k).toOption.getD ""
          let i := (j.getObjValAs? Nat "i").toOption.getD 0
          let ms := (j.getObjValAs? Nat "t").toOption.getD 0
          t := t.insert (g "d", i) (g "k", g "s", g "m", ms)
  replayTable.set (some t)
  return t

/-- The key of an attempt: its kind and every setting that can change its result. -/
def attemptKey (genv : GEnv) (label : String) (extraOwn : Array String) (stmt : Bool) : String :=
  let f := genv.facts
  s!"{label}|{f.relax}{f.keepRanges}{f.argInst}{f.zeroAll}{f.minAll}|{f.zeroSet}|{f.forceOwn}|{extraOwn}|{genv.declSeconds}|{stmt}"

/-- The recorded (status, message, ms) of attempt `idx` on `name`, if the record has it with key `key`. -/
def replayed (name : String) (idx : Nat) (key : String) : IO (Option (String × String × Nat)) := do
  unless (← IO.getEnv "ROCQ2LEAN_REPLAY").isSome do return none
  if (← replayOff.get).contains name then return none
  if let some (k, st, msg, ms) := (← loadReplay)[(name, idx)]? then
    if k == key then return some (st, msg, ms)
  replayOff.modify (·.insert name)
  return none

/-- Record a failed attempt (not one stopped by a time limit). -/
def recordAttempt (name : String) (idx : Nat) (key : String) (r : DeclResult) (t0 : Nat) : IO Unit := do
  let some f ← IO.getEnv "ROCQ2LEAN_RECORD" | return
  if r.good || r.status == "RESOURCE_LIMIT" then return
  let h ← IO.FS.Handle.mk f .append
  h.putStrLn (Json.mkObj [("d", name), ("i", idx), ("k", key), ("s", r.status), ("m", r.message), ("t", (← IO.monoMsNow) - t0)]).compress

/-- (option `ROCQ2LEAN_PHASES`: one line per attempt with the time of its translation part) -/
def phaseLine (name lbl : String) (t0 : Nat) (status how : String) : IO Unit := do
  let some f ← IO.getEnv "ROCQ2LEAN_PHASES" | return
  let h ← IO.FS.Handle.mk f .append
  h.putStrLn s!"{name}\t{lbl}\t{status}\t{how}\t{(← prefixMs.get).1}\t{(← IO.monoMsNow) - t0}"

/-- M38: did an attempt of the current declaration stop for lack of time? -/
initialize timeHit : IO.Ref Bool ← IO.mkRef false

/-- M67: the time (ms) spent on refused attempts with `p3` (one hypothesis for each instance), for each declaration over
all rounds. The time limit of a declaration counts one round only; every round of the level checks began these attempts
again: mathcomp.field.galois.gal_matrix, seven to nine of them of 100 to 330 s in its repeat, all refused. After
`refusedP3Limit` ms no further one is started; the other attempts, a few seconds each, go on in every round. -/
initialize refusedP3 : IO.Ref (Std.HashMap String Nat) ← IO.mkRef {}
def refusedP3Limit : Nat := 160000   -- (p3limit.py, on the records of both field runs: no accepted attempt is lost, 1,812 and 2,903 s saved)

/-- Has the declaration used up its time budget (`declSeconds`, over all its attempts so far)? -/
def outOfTime (genv : GEnv) : IO Bool := do
  let some ref := genv.tierLog | return false
  let limit := genv.declSeconds
  return (← ref.get).foldl (fun a (_, t, _) => a + t) 0 > limit * 1000

def processConstant (genv : GEnv) (results : Std.HashMap String DeclResult) (c : IR.ConstantDecl)
    (factReduce : Bool := false) (interp : Bool := false) (admit : Bool := false) (cumul : Bool := false)
    (extraOwn : Array String := #[]) (discover : Bool := false) (lower : Bool := false) (delta : Bool := false)
    (stmt : Bool := false) (inferSort : Bool := false) (wfTerm : Bool := false) (inheritSort : Bool := false)
    (hypExact : Bool := false) (joint : Bool := false) (unify : Bool := false) (propLift : Bool := false)
    (phantom : Bool := false) (polyLift : Bool := false) (preInterp : Bool := false) :
    MetaM DeclResult := do
  if ← outOfTime genv then
    timeHit.set true
    return { source := c.name, kind := "constant", status := "RESOURCE_LIMIT", message := "time budget of the declaration used up" }
  if hypExact && (← refusedP3.get).getD c.name 0 > refusedP3Limit then
    return { source := c.name, kind := "constant", status := "UNSUPPORTED_FEATURE", message := "M67: refused for long in this way already" }
  let t0 ← IO.monoMsNow
  let lbl := tierLabel "c" [("fr", factReduce), ("it", interp), ("ad", admit), ("cu", cumul), ("di", discover), ("lo", lower),
      ("de", delta), ("wf", wfTerm), ("rv", inheritSort), ("p3", hypExact), ("jo", joint), ("un", unify), ("pl", propLift), ("ph", phantom), ("ul", polyLift), ("pi", preInterp)] extraOwn.size
  let traceAttempt ← tracing
  let idx ← attemptCount.modifyGet fun m => (m.getD c.name 0, m.insert c.name (m.getD c.name 0 + 1))
  let key := attemptKey genv lbl extraOwn stmt
  if let some (st, msg, ms) ← replayed c.name idx key then
    if let some ref := genv.tierLog then ref.modify (·.push (lbl, ms, if st == "UNSUPPORTED_FEATURE" then st else s!"{st} | {msg.take 600}"))
    if traceAttempt then traceNow s!"REPLAY {c.name} {lbl} {st}"
    return { source := c.name, kind := "constant", status := st, message := msg }
  if traceAttempt then traceNow s!"START {c.name} {lbl}"
  -- M36b
  let env36 ← getEnv
  let key36 := s!"{factReduce}{interp}{admit}{discover}{lower}{delta}{stmt}{inferSort}{wfTerm}{inheritSort}{hypExact}{joint}{unify}{propLift}{phantom}{polyLift}{preInterp}|{extraOwn}"
  if cumul && !prefixOff then
    if let some h := (← cuRef.get).find? fun h => h.key == key36 && samePtr h.c c && samePtr h.genv genv && samePtr h.env env36 then
      if let some ref := genv.tierLog then ref.modify (·.push (lbl, (← IO.monoMsNow) - t0, s!"{h.r.status} | (M36b) {h.r.message.take 600}"))
      phaseLine c.name lbl t0 h.r.status "skipped"
      recordAttempt c.name idx key h.r t0
      return h.r
  cuSeen.set false
  prefixMs.set (0, false)
  kernelStage.set (if genv.facts.zeroAll || genv.facts.minAll then 2 else if genv.facts.relax then 1 else 0)
  -- Candidate typing failures reject this attempt, not the whole declaration.
  -- Restore partial metavariable/environment changes before trying another rule.
  -- Runtime/resource exceptions retain the outer declaration budget behavior.
  let attemptState ← saveState
  -- (an attempt with lifted branches has a quarter of the heartbeats)
  let ulDefault := (Core.getMaxHeartbeats (← getOptions)) / 4
  let ulLimit := match (← IO.getEnv "ROCQ2LEAN_UL_HB").bind String.toNat? with
    | some n => n * 1000
    | none => ulDefault
  let inBudget (x : MetaM DeclResult) : MetaM DeclResult :=
    if polyLift then withTheReader Core.Context (fun c => { c with maxHeartbeats := min c.maxHeartbeats ulLimit }) (withCurrHeartbeats x) else x
  let r ← tryCatchRuntimeEx (inBudget <| processConstantCore genv results c factReduce interp admit cumul extraOwn discover lower delta stmt inferSort
      wfTerm inheritSort hypExact joint unify propLift phantom polyLift preInterp) fun e => do
    if e.isRuntime && polyLift then
      attemptState.restore
      return { source := c.name, kind := "constant", status := "RESOURCE_LIMIT", message := "time budget of the attempt with lifted branches used up" }
    if e.isRuntime then
      if let some ref := genv.tierLog then ref.modify (·.push (lbl, (← IO.monoMsNow) - t0, "RESOURCE_LIMIT | aborted"))
      throw e
    let message ← e.toMessageData.toString
    attemptState.restore
    pure { source := c.name, kind := "constant", status := "TRANSLATION_FAILED", message }
  if hypExact && !r.good then
    let dt := (← IO.monoMsNow) - t0
    refusedP3.modify fun m => m.insert c.name (m.getD c.name 0 + dt)
  if traceAttempt then traceLine s!"END {c.name} {lbl} {r.status} {match r.message.splitOn "argument has type" with | a :: b :: _ => (a.take 400).toString ++ " ... " ++ (a.takeEnd 500).toString ++ " ARGTYPE " ++ (b.take 9000).toString | _ => (r.message.take 1500).toString}"
  if let some ref := genv.tierLog then
    -- (a refused attempt's reason, abbreviated: diagnostics only, the timing file is not the report)
    let st := if r.accepted || r.status == "UNSUPPORTED_FEATURE" then r.status else s!"{r.status} | {r.message.take 600}"
    ref.modify (·.push (lbl, (← IO.monoMsNow) - t0, st))
  recordAttempt c.name idx key r t0
  phaseLine c.name lbl t0 r.status (if (← prefixMs.get).2 then "reused" else "full")
  if !cumul && !prefixOff then
    cuRef.modify (·.filter (samePtr ·.c c))
    if !r.accepted && r.status != "RESOURCE_LIMIT" && r.status != "DISCOVERED" && !(← cuSeen.get) && samePtr (← getEnv) env36 then
      cuRef.modify fun a => (if a.size ≥ 8 then a.extract 1 a.size else a).push { genv, c, env := env36, key := key36, r }
  return r

def processInductive (genv : GEnv) (results : Std.HashMap String DeclResult) (i : IR.InductiveDecl)
    (raw : Json) (extraOwn : Array String := #[]) (discover : Bool := false) (lower : Bool := false)
    (plain : Bool := false) (rsOwn : Array String := #[]) (unify : Bool := false) :
    MetaM (DeclResult × Option IndTarget) := do
  if ← outOfTime genv then
    timeHit.set true
    return ({ source := i.name, kind := "inductive", status := "RESOURCE_LIMIT", message := "time budget of the declaration used up" }, none)
  let t0 ← IO.monoMsNow
  let initial ← saveState
  let first ← processInductiveCore genv results i raw extraOwn discover lower plain rsOwn unify
  -- A general Sort interface can expose a dependency that still needs Type.
  -- Retry the original interpretation with identical source/target checks.
  let r ← if first.1.accepted || first.1.status == "DISCOVERED" ||
      !(i.native.getObjValAs? Bool "template").toOption.getD false then pure first else do
    initial.restore
    let original ← processInductiveCore genv results i raw extraOwn discover lower plain rsOwn unify
      (allowTemplateSort := false)
    if ← tracing then
      traceNow s!"IND {i.name} di={discover} lo={lower} pl={plain} un={unify} eo={extraOwn}\n  SORT {first.1.status} {first.1.message}\n  TYPE {original.1.status} {original.1.message}"
    if original.1.accepted then pure original else do
      -- (after a level refusal: the extra levels that the native facts tie to template levels are fixed by
      -- them, as one of them (`tieEqual`) or, if still refused, as their maximum (`tieBelow`))
      if original.1.status == "KERNEL_REJECTED" || original.1.status == "UNIVERSE_REJECTED" then
        for (below, tag) in [(false, "TIED"), (true, "BELOW")] do
          initial.restore
          let tied ← processInductiveCore genv results i raw extraOwn discover lower plain rsOwn unify
            (allowTemplateSort := false) (tieEqual := true) (tieBelow := below)
          if ← tracing then traceNow s!"IND {i.name} {tag} {tied.1.status} {tied.1.message}"
          if tied.1.accepted then return tied
      initial.restore
      pure ({ first.1 with message := first.1.message ++ s!" [Type-parameter attempt: {original.1.status}: {original.1.message.take 900}]" }, first.2)
  if let some ref := genv.tierLog then
    let lbl := tierLabel "i" [("di", discover), ("lo", lower), ("pl", plain), ("un", unify)] extraOwn.size
    ref.modify (·.push (lbl, (← IO.monoMsNow) - t0, r.1.status))
  if ← tracing then traceNow s!"INDTRY {i.name} pl={plain} un={unify} lo={lower} top={genv.topMinimal} eo={extraOwn} {r.1.status} {r.1.message.take 1500}"
  return r

partial def levelJson : Level → Json
  | .zero => Json.mkObj [("k", "zero")]
  | .succ l => Json.mkObj [("k", "succ"), ("l", levelJson l)]
  | .max a b => Json.mkObj [("k", "max"), ("a", levelJson a), ("b", levelJson b)]
  | .imax a b => Json.mkObj [("k", "imax"), ("a", levelJson a), ("b", levelJson b)]
  | .param n => Json.mkObj [("k", "param"), ("n", n.toString)]
  | .mvar _ => Json.mkObj [("k", "mvar")]

/-- Lean `Expr` as JSON, for the independent audit. Binder names are kept but are not compared. -/
partial def exprJson : Expr → Json
  | .bvar i => Json.mkObj [("k", "bvar"), ("i", i)]
  | .fvar _ => Json.mkObj [("k", "fvar")]
  | .mvar _ => Json.mkObj [("k", "mvar")]
  | .sort l => Json.mkObj [("k", "sort"), ("l", levelJson l)]
  | .const n ls => Json.mkObj [("k", "const"), ("n", n.toString), ("u", Json.arr (ls.map levelJson).toArray)]
  | .app f a => Json.mkObj [("k", "app"), ("f", exprJson f), ("a", exprJson a)]
  | .lam n t b _ => Json.mkObj [("k", "lam"), ("n", n.toString), ("t", exprJson t), ("b", exprJson b)]
  | .forallE n t b _ => Json.mkObj [("k", "forall"), ("n", n.toString), ("t", exprJson t), ("b", exprJson b)]
  | .letE n t v b _ =>
    Json.mkObj [("k", "let"), ("n", n.toString), ("t", exprJson t), ("v", exprJson v), ("b", exprJson b)]
  | .lit (.natVal n) => Json.mkObj [("k", "natlit"), ("v", n)]
  | .lit (.strVal s) => Json.mkObj [("k", "strlit"), ("v", s)]
  | .mdata _ e => Json.mkObj [("k", "mdata"), ("e", exprJson e)]
  | .proj s i e => Json.mkObj [("k", "proj"), ("s", s.toString), ("i", i), ("e", exprJson e)]

def DeclResult.toJson (r : DeclResult) : Json :=
  -- (two typed halves: one long list literal is beyond the elaborator's coercion heuristics)
  let universes : List (String × Json) := [
    ("universe_cumulativity", Json.bool r.cumulativity),
    ("universe_lowered", Json.bool r.universeLowered),
    ("plain_levels", Json.bool r.plainLevels),
    ("sort_interp", Json.bool r.sortInterp),
    ("poly_level_interp", Json.arr (r.polyLevelInterp.map levelJson)),
    ("type_lift", match r.typeLift with | some k => Json.num k | none => Json.null),
    ("type_lift_coercions", Json.num r.typeLiftCoercions),
    ("source_computed", Json.arr (r.sourceComputed.map Json.str)),
    ("prop_lift", match r.propLift with | some k => Json.num k | none => Json.null),
    ("prop_lift_coercions", Json.num r.propLiftCoercions),
    ("prop_lift_unfold", Json.arr (r.propLiftUnfold.map Json.str)),
    ("phantom_lowered", Json.arr (r.phantomLowered.map Json.str)),
    ("coinductive_as_inductive", Json.bool r.coinductiveAsInductive),

    ("delta_inlined", Json.arr (r.deltaInlined.map Json.str)),
    ("r2bp_levels", Json.arr (r.r2bpLevels.map fun (m, l) =>
      Json.mkObj [("level", m), ("sigma", levelJson l), ("in_type", Json.bool (r.r2bpInType.contains m))])),
    ("sort_lowered_levels", Json.arr (r.sortLevels.map fun (m, l) => Json.mkObj [("level", m), ("sigma", levelJson l)])),
    ("result_sort_inherited", Json.bool r.resultSortInherited),
    ("result_sort_implicit_levels", Json.arr (r.resultSortImplicit.map Json.str)),
    ("level_copies", Json.arr (r.levelCopies.map fun (l, cs) => Json.mkObj [("level", Json.str l), ("copies", Json.arr (cs.map Json.str))])),
    ("level_split", Json.arr (r.levelSplit.map fun (l, ps, cs) =>
      Json.mkObj [("level", Json.str l), ("params", Json.arr (ps.map fun (k : Nat) => Json.num k)), ("copies", Json.arr (cs.map Json.str))])),
    ("protected", Json.bool r.protectedIface),
    ("pending_hypotheses", Json.arr (r.pendingHyps.map Json.str))]
  let rest : List (String × Json) := [
    ("source", r.source), ("kind", r.kind), ("status", r.status), ("rule", r.rule),
    ("target", match r.target with | some n => Json.str n.toString | none => .null),
    ("target_kind", r.targetKind), ("message", r.message),
    ("path", Json.arr (r.path.map Json.str).toArray),
    ("blocked_by", Json.arr (r.blockedBy.map Json.str)),
    ("target_type", match r.targetType with | some e => exprJson e | none => .null),
    ("target_value", match r.targetValue with | some e => exprJson e | none => .null),
    ("level_params", Json.arr (r.levelParams.map (Json.str ·.toString)).toArray),
    ("num_params", r.numParams),
    ("template", r.isTemplate),
    ("primitive_record", r.primitiveRecord),
    ("universe_minimal_levels", r.minimalLevels),
    ("solved_levels", Json.arr (r.bodyLevels.map fun (m, l) => Json.mkObj [("level", m), ("sigma", levelJson l)])),
    ("template_params", Json.arr (r.templateParams.map fun (l, k) => Json.mkObj [("level", l), ("param", k)])),
    ("template_sort", Json.bool r.templateSort),
    ("quality_prop", r.qualityProp.getD Json.null),
    ("universe_level_defaults", r.levelDefaults),
    ("universe_poly_params", r.polyParams),
    ("sort_fact_reduced", r.factReduced),
    ("implicit_levels", Json.arr (r.implicitLevels.map Json.str)),
    ("admitting_levels", Json.arr (r.admittingLevels.map Json.str)),
    ("level_interp", Json.arr (r.levelInterp.map fun (l, x) => Json.mkObj [("level", l), ("sigma", levelJson x)])),
    ("universe_checks", r.universeChecks),
    ("universe_diagnostics", Json.arr (r.levelDiagnostics.map Json.str)),
    ("universe_residuals", if r.residualParams.isEmpty then .null else Json.mkObj [
      ("params", Json.arr (r.residualParams.map (Json.str ·.toString)).toArray),
      ("defaults", Json.arr (r.residualDefaults.map levelJson).toArray),
      ("justification", "kernel accepted the declaration with these levels as fresh universe parameters"),
      ("generic_type", match r.residualType with | some e => exprJson e | none => .null),
      ("generic_value", match r.residualValue with | some e => exprJson e | none => .null)]),
    ("target_ctors", Json.arr (r.targetCtors.map fun (n, e) =>
      Json.mkObj [("name", n.toString), ("type", exprJson e)]))]
  -- assembly (docs/ASSEMBLY.md): the row's assembly state; a carried-over row is its validated JSON
  let asm : List (String × Json) := if r.assembly.isEmpty then [] else [
    ("assembly", r.assembly), ("assembly_note", r.assemblyNote), ("proof_state", r.proofState),
    ("assembled_from", match r.assembledFrom with | some n => Json.str n.toString | none => .null),
    ("proof_target", match r.proofTarget with | some n => Json.str n.toString | none => .null),
    ("proof_template", match r.proofTemplate with | some n => Json.str n.toString | none => .null),
    ("proof_type", match r.proofType with | some e => exprJson e | none => .null),
    ("proof_value", match r.proofValue with | some e => exprJson e | none => .null)]
  -- B: a translator-generated row names its source declaration and kind
  let syn : List (String × Json) := if r.synthesizedFrom.isEmpty then [] else
    [("synthesized_from", r.synthesizedFrom), ("synthetic_kind", r.syntheticKind)]
  match r.verbatim with
  | some v@(.obj _) => asm.foldl (fun j (k, x) => j.setObjVal! k x) v
  | _ => Json.mkObj (rest ++ universes ++ syn ++ asm)

/-! ## Assembly (docs/ASSEMBLY.md)

The validated statement library (`Rocq2LeanOut`) and the verified proof templates
(`RocqProofTemplates.T<task_id>.proof`, each proving its task statement, generalized over the task's
prerequisites) are imported. The export is translated again, in order:

* a row the validated library accepted is translated again and must be *identical* to the imported
  declaration (`addOrReuse`); it is not added a second time;
* a proof task whose statement is accepted and whose template was supplied gets its final theorem
  `Rocq.<leaf> : Rocq.<leaf>.statement := T Rocq.<p₁> … Rocq.<pₖ>` (its prerequisites' final
  theorems), *if the kernel accepts that instantiation at the final statement*. A template about a
  pending artifact does not prove a statement about a re-emitted inductive (a new type): the kernel
  refuses, and the row records `ASSEMBLY_TRANSPORT_REQUIRED` — nothing is cast or identified;
* a pending row whose prerequisite leaves all have final theorems, and whose dependencies are all
  available, is translated again without hypotheses, as `Rocq.<name>` (`ASSEMBLED`);
* every other row is carried over unchanged from the validated report (its pending artifact stays in
  `Rocq2LeanOut`; `PENDING`, `OPAQUE_BINDING_PENDING`, `ASSEMBLY_BLOCKED`, `NOT_TRANSLATED`).

Opaque data is never assembled here: no submitted value may stand for a source body (A′). -/

/-- Assembly input: the validated report's rows by source, and the verified proof templates by proof
task (leaf key ↦ template constant). -/
structure AsmInput where
  validated : Std.HashMap String Json
  templates : Std.HashMap String Name
  deriving Inhabited

private def jStr (j : Json) (k : String) : String := (j.getObjValAs? String k).toOption.getD ""

def asmAcceptedSt : List String := ["TRANSLATED_AND_CHECKED", "STATEMENT_KERNEL_CHECKED", "BOOTSTRAP_RESOLVED"]
def asmPendingSt : List String := ["PENDING_KERNEL_CHECKED", "STATEMENT_PENDING_KERNEL_CHECKED"]

/-- A row carried over from the validated report. -/
def asmCopy (d : IR.Decl) (v : Json) (state note : String) : DeclResult :=
  { source := d.name, kind := match d with | .constant _ => "constant" | _ => "inductive",
    status := jStr v "status", message := jStr v "message",
    target := if (jStr v "target").isEmpty then none else some (jStr v "target").toName,
    pendingHyps := (v.getObjValAs? (Array String) "pending_hypotheses").toOption.getD #[],
    blockedBy := (v.getObjValAs? (Array String) "blocked_by").toOption.getD #[],
    assembly := state, assemblyNote := note, verbatim := some v }

/-- The dependencies of a declaration (its statement's, for a proof task). -/
def declDeps (d : IR.Decl) : Array String := match d with
  | .constant c => c.typeDeps ++ c.bodyDeps
  | .inductive i => i.typeDeps.filter (· != i.name)

/-- Before translating `d` in assembly: `some row` when the validated row is carried over unchanged. -/
def asmBefore (a : AsmInput) (opaqueData : Std.HashSet String) (results : Std.HashMap String DeclResult)
    (d : IR.Decl) : DeclResult ⊕ Unit :=
  match a.validated[d.name]? with
  | none => .inl { source := d.name, kind := "", status := "ASSEMBLY_REJECTED", assembly := "ASSEMBLY_REJECTED",
                   assemblyNote := "no row in the validated report" }
  | some v =>
    let st := jStr v "status"
    if asmAcceptedSt.contains st then .inr ()
    else if !asmPendingSt.contains st then .inl (asmCopy d v "NOT_TRANSLATED" s!"validated status {st}")
    else
      let hs := (v.getObjValAs? (Array String) "pending_hypotheses").toOption.getD #[]
      let waiting := hs.filter fun h => !((results[h]?.map (·.proofTarget.isSome)).getD false)
      if !waiting.isEmpty then
        let opq := waiting.filter opaqueData.contains
        if opq.isEmpty then .inl (asmCopy d v "PENDING" s!"waiting for proofs of {waiting}")
        else
          let rest := waiting.filter (!opq.contains ·)
          let more := if rest.isEmpty then "" else s!" and proofs of {rest}"
          .inl (asmCopy d v "OPAQUE_BINDING_PENDING"
            s!"waiting for opaque data values {opq} (not assembled: no submitted value stands for a source body; A′){more}")
      else
        let blocked := (declDeps d).filter fun x => match results[x]? with
          | some r => !r.available
          | none => false
        if blocked.isEmpty then .inr ()
        else .inl (asmCopy d v "ASSEMBLY_BLOCKED" s!"dependencies not assembled: {blocked}")

/-- The final theorem of a proof task: its verified template instantiated at its prerequisites' final
theorems, at the final (accepted, audited) statement. Refused — `ASSEMBLY_TRANSPORT_REQUIRED` — unless
the kernel accepts exactly that; the submitted proof is never rewritten or cast. -/
def assembleProof (results : Std.HashMap String DeclResult) (r : DeclResult) (leaf : String) (tmpl : Name)
    (hyps : Array String) : MetaM DeclResult := do
  let transport (msg : String) : DeclResult :=
    { r with proofState := "ASSEMBLY_TRANSPORT_REQUIRED", proofTemplate := some tmpl,
             assemblyNote := s!"verified template {tmpl} not reusable at the final statement: {msg}" }
  let some stmt := r.target | return transport "no statement target"
  let thm := targetName leaf
  if (← getEnv).contains thm then return transport s!"{thm} already declared"
  let some tci := (← getEnv).find? tmpl | return transport "template not imported"
  let mut val := mkConst tmpl (← tci.levelParams.mapM fun _ => mkFreshLevelMVar)
  for h in hyps do
    let some pt := (results[h]?).bind (·.proofTarget) | return transport s!"prerequisite {h} has no final theorem"
    let hci ← getConstInfo pt
    val := mkApp val (mkConst pt (← hci.levelParams.mapM fun _ => mkFreshLevelMVar))
  let want := mkConst stmt (r.levelParams.map Level.param)
  let ok ← try isDefEq (← inferType val) want catch _ => pure false
  unless ok do return transport "the instantiated template's type is not convertible to the final statement"
  val ← instantiateMVars val
  if val.hasLevelMVar || val.hasExprMVar then return transport "universe levels of the instantiation left unresolved"
  match ← addChecked (.thmDecl { name := thm, levelParams := r.levelParams, type := want, value := val, all := [thm] }) with
  | .accepted =>
    return { r with proofState := "PROOF_ASSEMBLED", proofTarget := some thm, proofTemplate := some tmpl,
                    proofType := some want, proofValue := some val }
  | .rejected msg => return transport s!"kernel: {msg.take 600}"

/-- After translating `d` in assembly: classify the row against its validated row, and assemble the
final theorem of a proof task. Returns the row and whether the translation result (and its `GEnv`
update) is kept. -/
def asmAfter (a : AsmInput) (opaqueData : Std.HashSet String) (results : Std.HashMap String DeclResult)
    (d : IR.Decl) (r : DeclResult) : MetaM (DeclResult × Bool) := do
  let some v := a.validated[d.name]? | return (r, false)
  let vst := jStr v "status"
  let mut r := r
  if asmAcceptedSt.contains vst then
    -- the validated row, reproduced exactly (determinism of the translation, identity with the import)
    let rj := r.toJson
    let keys := ["status", "target", "target_kind", "target_type", "target_value", "target_ctors", "level_params",
                 "pending_hypotheses", "quality_prop"]
    let diff := keys.filter fun k => rj.getObjValD k != v.getObjValD k
    if diff.isEmpty then r := { r with assembly := "VALIDATED" }
    else return ({ r with assembly := "REUSE_MISMATCH", assemblyNote := s!"differs from the validated row in {diff}" }, true)
  else
    if !asmAcceptedSt.contains r.status then
      return (asmCopy d v "ASSEMBLY_REJECTED" s!"translation without hypotheses gave {r.status}: {r.message.take 600}", false)
    r := { r with assembly := "ASSEMBLED", assembledFrom := (if (jStr v "target").isEmpty then none else some (jStr v "target").toName) }
  -- proof tasks: the final theorem
  if r.status == "STATEMENT_KERNEL_CHECKED" then
    if opaqueData.contains d.name then
      r := { r with proofState := "OPAQUE_BINDING_PENDING",
                    assemblyNote := "opaque data: a value is not accepted from a submission (A′ translates the source body)" }
    else match a.templates[d.name]? with
      | none => r := { r with proofState := "PROOF_NOT_SUPPLIED" }
      | some tmpl =>
        let hs := (v.getObjValAs? (Array String) "pending_hypotheses").toOption.getD #[]
        r ← assembleProof results r d.name tmpl hs
  return (r, true)

/-- Auxiliary representation records do not enlarge the source coverage set.
This checks their envelope; the source-derived signatures are independently audited. -/
def qualityAuxRows (r : Json) : Except String (Array Json) := do
  let q := r.getObjValD "quality_prop"
  if q.isNull then return #[]
  let src ← r.getObjValAs? String "source"
  unless (← r.getObjValAs? String "kind") == "inductive" &&
      (← r.getObjValAs? String "status") == "TRANSLATED_AND_CHECKED" &&
      (← r.getObjValAs? String "target_kind") == "inductive" do
    throw "quality representation attached to a non-accepted inductive"
  unless (← q.getObjValAs? String "source") == src ++ ".qualityProp" &&
      (← q.getObjValAs? String "target") == (targetName (src ++ ".qualityProp")).toString &&
      (← q.getObjValAs? String "kind") == "inductive" &&
      (← q.getObjValAs? String "status") == "TRANSLATED_AND_CHECKED" &&
      (← q.getObjValAs? String "target_kind") == "inductive" &&
      (← q.getObjValAs? (Array Json) "pending_hypotheses").isEmpty &&
      (q.getObjValD "quality_prop").isNull do
    throw "invalid or nested auxiliary quality representation"
  return #[q]

/-- A quality family is registered only when both representations passed. -/
def processQualityFamily (src : IR.Source) (genv : GEnv) (results : Std.HashMap String DeclResult)
    (i : IR.InductiveDecl) (plan : QualityFamilyPlan) : MetaM (DeclResult × Option IndTarget × GEnv) := do
  let saved ← saveState
  let typeView := { plan.typeBranch with name := i.name, bodies := #[{ plan.typeBranch.bodies[0]! with name := i.bodies[0]!.name }] }
  let familyEnv := {genv with protectedNames := genv.protectedNames.insert i.name |>.insert plan.propBranch.name}
  let (rp,tp) ← processInductiveCore familyEnv results plan.propBranch Json.null
  let (rt,tt) ← if rp.ok then processInductiveCore familyEnv results typeView src.rawDecls[i.name]!
    else pure (rp,none)
  match tp,tt with
  | some tp,some tt =>
    if rp.ok && rt.ok && rp.pendingHyps.isEmpty && rt.pendingHyps.isEmpty then
      let pairs := genv.qualityTargets.insert i.name (tp,tt)
      let source := sourceQualityEnv src.decls
      let mut next := { genv with qualityTargets := pairs, qualitySelect := some (qualityDispatch source pairs), sourceCaseScopes := some (sourceCaseContexts source) }
      for n in rp.target.toArray ++ rp.targetCtors.map (·.1) do
        next := {next with constGlobals := next.constGlobals.insert n rp.paramLevels}
      return ({rt with qualityProp := some rp.toJson},some tt,next)
  | _,_ => pure ()
  saved.restore
  return ({source := i.name,kind := "inductive",status := "UNSUPPORTED_FEATURE", message := s!"complete quality family refused: Prop {rp.status}: {rp.message}; Type {rt.status}: {rt.message}"},none,genv)

/-! ## Helpers of the fallback stages of `translateSource` -/

/-- The outcome of one attempt on a declaration: its row and the environment it leaves, or an exception
(a resource limit?, the message). -/
abbrev AttemptResult := Sum (DeclResult × GEnv) (Bool × String)

/-- Options of a run, from the environment (default in brackets). -/
structure SourceOptions where
  /-- ROCQ2LEAN_DECL_SECONDS [90]: time budget of a root (all its attempts in one stage). -/
  rootSecs : Nat
  /-- ROCQ2LEAN_DEP_SECONDS [3]: time budget of a constant that is a dependency, strict level checks. -/
  depSecs : Nat
  /-- ROCQ2LEAN_DEP_RELAX_SECONDS [12]: the same with relaxed level checks. -/
  depRelaxSecs : Nat
  /-- ROCQ2LEAN_DEP_IND_SECONDS [150]: time budget of an inductive dependency. -/
  depIndSecs : Nat
  /-- ROCQ2LEAN_ROOT_STEPS [20]: heartbeats of a root, as a multiple of a dependency's. -/
  rootSteps : Nat
  /-- ROCQ2LEAN_CARRY_FAILS [4]: carry attempts (D38) that may fail on one level of a dependency. -/
  carryFails : Nat
  /-- ROCQ2LEAN_CARRY_SECONDS [20]: time for the carry stage (D38) of one declaration. -/
  carrySecs : Nat
  /-- ROCQ2LEAN_PROGRESS: file that gets a line at the start of each declaration. -/
  progress : Option String
  /-- ROCQ2LEAN_TIERFILE: file that gets the attempts of each declaration that took at least 4 s. -/
  tierFile : Option String

def SourceOptions.read : IO SourceOptions := do
  let num (v : String) (dflt : Nat) : IO Nat := do return ((← IO.getEnv v).bind (·.toNat?)).getD dflt
  return { rootSecs := (← num "ROCQ2LEAN_DECL_SECONDS" 90), depSecs := (← num "ROCQ2LEAN_DEP_SECONDS" 3),
           depRelaxSecs := (← num "ROCQ2LEAN_DEP_RELAX_SECONDS" 12), depIndSecs := (← num "ROCQ2LEAN_DEP_IND_SECONDS" 150),
           rootSteps := (← num "ROCQ2LEAN_ROOT_STEPS" 20), carryFails := (← num "ROCQ2LEAN_CARRY_FAILS" 4),
           carrySecs := (← num "ROCQ2LEAN_CARRY_SECONDS" 20),
           progress := (← IO.getEnv "ROCQ2LEAN_PROGRESS"), tierFile := (← IO.getEnv "ROCQ2LEAN_TIERFILE") }

/-- A constant read through its type only, as an opaque interface. -/
def asInterface (c : IR.ConstantDecl) : IR.ConstantDecl := { c with bodyState := "opaque_interface", body := none, bodyDeps := #[] }

/-- C1: the relaxed attempts, in order: (keep the quantification ranges, note on the row, instances from
the arguments `argInst`, fixed levels `zeroAll`, smallest values `minAll`). A root keeps its ranges first;
without them its statement may be narrowed, and the row says so. -/
def relaxModes (isRoot : Bool) : List (Bool × String × Bool × Bool × Bool) :=
  if isRoot then
    [(true, "RELAXED_LEVEL", false, false, false), (true, "RELAXED_LEVEL", true, false, false),
     (false, "NARROWED_STATEMENT", false, false, false), (false, "NARROWED_STATEMENT", true, false, false),
     (false, "NARROWED_STATEMENT (lowest levels)", false, true, true),
     -- M44: as for a dependency (below): with the smallest values two levels that must agree in Lean can get
     -- different numbers (ring_quotient isUnitRingQuotient.axioms_: `T` at 0, `ssrbool.rel` at 1); last of all
     (false, "NARROWED_STATEMENT (all levels 0)", false, true, false)]
  else
    [(false, "RELAXED_LEVEL", false, false, false), (false, "RELAXED_LEVEL", true, false, false),
     (false, "LEVEL_ZERO_DEPENDENCY RELAXED_LEVEL (lowest levels)", false, true, true),
     (false, "LEVEL_ZERO_DEPENDENCY RELAXED_LEVEL", false, true, false)]

/-- D31c: `xs` with the lifted constants they depend on, up to four steps down. -/
def liftedBelow (liftedSrc : Std.HashMap String IR.ConstantDecl) (xs : Array String) : Array String := Id.run do
  let mut below := xs
  for _ in [0:4] do
    for x in below do
      if let some cx := liftedSrc[x]? then
        for y in cx.typeDeps ++ cx.bodyDeps do
          if liftedSrc.contains y && !below.contains y then below := below.push y
  return below

/-- D31: the sets of source levels to fix at 0 in a low copy of a constant with levels `levels`, in order.
With `z0` (the levels inside its lift): each of them alone, all of them, all of them with each level below
them, all of them with all those; without: every set of at most three levels (at most 7 levels). -/
def lowCopySets (facts : IR.UniverseFacts) (z0 levels : Array String) : Array (Array String) :=
  let tl := levels.qsort (· < ·)
  let less := tl.filter fun l => !z0.contains l && z0.any fun z => let r := facts.rel l z; r == "le" || r == "eq"
  let small : Array (Array String) := if tl.size > 7 then #[] else
    let one := tl.map fun l => #[l]
    let two := one.flatMap fun a => (tl.filter (a.back! < ·)).map (a.push ·)
    let three := two.flatMap fun a => (tl.filter (a.back! < ·)).map (a.push ·)
    one ++ two ++ three
  if z0.isEmpty then small
  else (if z0.size > 1 then z0.map (#[·]) else #[]) ++ #[z0] ++ (less.map fun l => z0.push l) ++ (if less.size > 1 then #[z0 ++ less] else #[])

/-- D38: the source levels that the accepted row `r` fixes and that are not its parameters, and (D40b) its
parameters that stand for such a level under another name. A level counts when it is hidden in an
argument type (D40: a level of a referenced type or definition that its own arguments do not show), or
when it is a level of a type without an unfoldable body (`carried`) anywhere in the type or value. -/
def hiddenLevels (env : Environment) (genv : GEnv) (carried : Std.HashSet String) (r : DeclResult) : Array String × Array String := Id.run do
  let mut out : Array String := #[]
  let mut ren : Array String := #[]
  for dom in (r.targetType.map typeDomains).getD #[] do
    for (n, ls) in constOccurrences dom do
      let ci? := match env.find? n with
        | some (.inductInfo iv) => some (iv.type, true)
        | some (.defnInfo dv) => some (dv.type, false)
        | _ => none
      if let some (cty, isI) := ci? then
        let doms := typeDomains cty
        if let some gs := genv.constGlobals[n]? then
          let ls := ls.drop (genv.polyByTarget[n]?.getD 0)
          if gs.size == ls.length && (if doms.isEmpty then isI && dom.getAppFn.isConstOf n else true) then
            let shown := paramsIn doms
            for l in gs, σ in ls do
              if !shown.contains (levelParamName l) && !σ.hasParam && !σ.hasMVar && !out.contains l && !r.paramLevels.contains l && !entails genv.facts l "Set" 0 then out := out.push l
              -- D40b: the hidden level carries the name of another level
              if let .param u := σ then
                if !shown.contains (levelParamName l) && !out.contains l && !r.paramLevels.contains l then
                  for l' in r.paramLevels do
                    if levelParamName l' == u then
                      out := out.push l
                      ren := ren.push l'
  for e in #[r.targetType, r.targetValue] do
    if let some e := e then
      for (n, ls) in constOccurrences e do
        if let some gs := genv.constGlobals[n]? then
          let ls := ls.drop (genv.polyByTarget[n]?.getD 0)
          if gs.size == ls.length then
            for l in gs, σ in ls do
              if carried.contains l && !σ.hasParam && !σ.hasMVar && !out.contains l && !r.paramLevels.contains l && !entails genv.facts l "Set" 0 then out := out.push l
  return (out, ren)

/-- M24 (layered library): what a translated layer leaves for the layers that import it. -/
structure LayerData where
  seq : Nat := 0
  results : Array DeclResult := #[]
  genv : GEnv := {}
  carried : Array String := #[]
  carryFail : Array (String × Int) := #[]
  lifted : Array String := #[]
  deriving Inhabited

initialize layerExt : SimplePersistentEnvExtension LayerData (Array LayerData) ←
  registerSimplePersistentEnvExtension {
    addEntryFn := fun s e => s.push e
    addImportedFn := fun as => as.foldl (· ++ ·) #[] }

/-- Translate all declarations of an export, in order (`asm?`: assembly, see above). -/
def translateSource (src : IR.Source) (protectedNames : Std.HashSet String := {}) (asm? : Option AsmInput := none)
    (interfaceFallback : Bool := false) :
    MetaM (Array DeclResult) := do
  let fallback := interfaceFallback
  let irBodies := src.decls.foldl (init := ({} : Std.HashMap String IR.Term)) fun m d => match d with
    | .constant c => match c.body, c.universes with
      | some b, .monomorphic => if c.bodyState == "transparent" then m.insert c.name b else m
      | _, _ => m
    | _ => m
  -- C9: the inductive types that live above a shared level, and the constants with a binder `… → such a type`
  let bigInd := src.decls.foldl (init := ({} : Std.HashSet String)) fun m d => match d with
    | .inductive i => if i.bodies.any (fun b => !(globalsOf (.sort b.sort)).isEmpty) then m.insert i.name else m
    | _ => m
  let famInst := src.decls.foldl (init := ({} : Std.HashSet String)) fun m d => match d with
    | .constant c => if irBodies.contains c.name && famBinder bigInd c.type then m.insert c.name else m
    | _ => m
  let setMotive := src.decls.foldl (init := ({} : Std.HashSet String)) fun m d => match d with
    | .constant c => if irBodies.contains c.name && c.type.hasSetMotive then m.insert c.name else m
    | _ => m
  let mut erasingPoly := src.decls.foldl (init := ({} : Std.HashMap String IR.Term)) fun m d => match d with
    | .constant c => match erasingPolyBody? c with | some b => m.insert c.name b | none => m
    | _ => m
  let deferred (c : IR.ConstantDecl) :=
    ((src.rawDecls[c.name]?).map (fun j => (j.getObjValD "termination").getObjValD "state") == some (Json.str "deferred"))
  let mut computingTypes := src.decls.foldl (init := ({} : Std.HashMap String IR.Term)) fun m d => match d with
    | .constant c => if deferred c then m else
        match computingTypeBody? c with | some b => m.insert c.name b | none => m
    | _ => m
  -- Type aliases and constructor-driven type computations can reveal each
  -- other's result sort. Derive the least eligibility closure using only the
  -- previous round's established source conversions; retain original bodies.
  for _ in [:2 * src.decls.size] do
    let known := erasingPoly
    let computed := computingTypes
    let names : Std.HashSet String := known.fold (fun acc k _ => acc.insert k) {}
    for d in src.decls do
      let .constant c := d | continue
      if c.bodyState != "transparent" || (known.contains c.name && computed.contains c.name) then continue
      let (ty, _) := inlineConsts known names c.type
      let (ty, _) := computeSourceTypes computed ty
      let viewed := { c with type := ty }
      unless known.contains c.name do
        if let some b := erasingPolyBody? viewed then erasingPoly := erasingPoly.insert c.name b
      unless computed.contains c.name || deferred c do
        if let some b := computingTypeBody? viewed then computingTypes := computingTypes.insert c.name b
    if erasingPoly.size == known.size && computingTypes.size == computed.size then break
  let phantomDefs := src.decls.foldl (init := ({} : Std.HashMap String (Array (Nat × Nat)))) fun m d => match d with
    | .constant c => match phantomDefPairs? c with | some ps => m.insert c.name ps | none => m
    | _ => m
  let phantomProofs := src.decls.foldl (init := ({} : Std.HashSet String)) fun m d => match d with
    | .constant c => if phantomDefs.contains c.name && !(c.bodyState == "transparent" && c.body.isSome) then m.insert c.name else m
    | _ => m
  let stmtMode := ((src.header.getObjVal? "mode").toOption.bind (fun m => (m.getObjValAs? String "name").toOption)) == some "statement"
  -- R-CARRIER P1: parameter carrier levels of every exported block, once, from the source
  let carrierSet : Std.HashSet String := src.decls.foldl (fun acc d => match d with
    | .inductive i => if (i.native.getObjValAs? Bool "template").toOption == some true then acc
                      else (Split.carrierLevels i).foldl (·.insert ·) acc
    | _ => acc) {}
  let decoupled : Std.HashSet (String × String) := src.decls.foldl (fun acc d => match d with
    | .inductive i => if (i.native.getObjValAs? Bool "template").toOption == some true then acc
                      else (Split.decoupledPairs i).foldl (·.insert ·) acc
    | _ => acc) {}
  plainDataRef.set (plainDataLevels src.decls)
  let tierLog ← IO.mkRef (#[] : Array (String × Nat × String))
  let globalPrem := (← IO.getEnv "ROCQ2LEAN_GLOBAL_PREMISES") == some "1"
  let valueSort := (← IO.getEnv "ROCQ2LEAN_VALUE_SORT") == some "1"
  let liftAtSource := (((← IO.getEnv "ROCQ2LEAN_LIFT_AT_SOURCE").getD "").splitOn ",").toArray.filter (· != "")
  let mut genv : GEnv := { globalPrem, valueSort, liftAtSource, facts := src.facts, irBodies, setMotive, famInst, erasingPoly, computingTypes, phantomDefs, phantomProofs, protectedNames, stmtMode, reuseExisting := asm?.isSome, carrierSet, decoupled, tierLog := some tierLog, interfaceFallback := fallback && asm?.isNone }
  let mut results : Std.HashMap String DeclResult := {}
  let mut out := #[]
  -- D31: accepted constants whose type has the wrapper
  let mut liftedSrc : Std.HashMap String IR.ConstantDecl := {}
  let mut liftedOrd : Std.HashMap String Nat := {}
  -- D38: levels of constants that cannot be unfolded
  let mut carried : Std.HashSet String := {}
  let mut carryFail : Std.HashMap String Int := {}
  let opaqueData : Std.HashSet String := src.decls.foldl (init := {}) fun m d => match d with
    | .constant c => if c.bodyState == "opaque_interface" then m.insert c.name else m
    | _ => m
  -- B (docs/TERMINATION.md): the validated rows generated for each declaration, in report order
  let generatedOf : Std.HashMap String (Array (String × Json)) := match asm? with
    | none => {}
    | some a => a.validated.fold (init := {}) fun m k v =>
      let p := jStr v "synthesized_from"
      if p.isEmpty then m else m.insert p ((m.getD p #[]).push (k, v))
  -- M24: results and translation state of the imported layers (the last layer's state includes the earlier ones')
  let layers := layerExt.getState (← getEnv)
  let layerReuse := (← IO.getEnv "ROCQ2LEAN_LAYER_REUSE") == some "1"
  let mut imported : Std.HashMap String DeclResult := {}
  IO.eprintln s!"M24: imported layers {layers.size}, rows {layers.foldl (fun a l => a + l.results.size) 0}, reuse {layerReuse}"
  if layerReuse && !layers.isEmpty then
    let last := layers.foldl (fun a b => if b.seq > a.seq then b else a) layers[0]!
    let g := last.genv
    genv := { genv with
      qualityTargets := g.qualityTargets, consts := g.consts, constLevels := g.constLevels,
      constGlobals := g.constGlobals, resultOnly := g.resultOnly, rsClosure := g.rsClosure,
      copyPositions := g.copyPositions, templateLevels := g.templateLevels, inds := g.inds,
      sortOverride := g.sortOverride, constPoly := g.constPoly, polyByTarget := g.polyByTarget,
      admitting := g.admitting, liftReach := g.liftReach, liftTargets := g.liftTargets, leafStmt := g.leafStmt,
      leafStmtTargets := g.leafStmtTargets, pendingDefs := g.pendingDefs,
      carrierSet := g.carrierSet.fold (·.insert ·) genv.carrierSet,
      decoupled := g.decoupled.fold (·.insert ·) genv.decoupled }
    unless genv.qualityTargets.isEmpty do
      let qsource := sourceQualityEnv src.decls
      genv := { genv with qualitySelect := some (qualityDispatch qsource genv.qualityTargets),
                          sourceCaseScopes := some (sourceCaseContexts qsource) }
    for l in layers do
      for r in l.results do
        imported := imported.insert r.source r
        results := results.insert r.source r
    for x in last.carried do carried := carried.insert x
    for (k, v) in last.carryFail do carryFail := carryFail.insert k v
    let byName := src.decls.foldl (init := ({} : Std.HashMap String IR.ConstantDecl)) fun m d => match d with
      | .constant c => m.insert c.name c
      | _ => m
    for n in last.lifted do
      if let some c := byName[n]? then
        liftedSrc := liftedSrc.insert n c
        liftedOrd := liftedOrd.insert n liftedOrd.size
  let opts ← SourceOptions.read
  let rootNames : Std.HashSet String := src.roots.foldl (fun m x => m.insert x.name) {}
  -- M38 (ROCQ2LEAN_LONG_SECONDS): the budgets of the run are short; a declaration they do not suffice for
  -- (refused or weaker, and an attempt stopped for lack of time) is translated again with the long
  -- one: at once if another declaration uses it, else after all the others
  let longSecs := ((← IO.getEnv "ROCQ2LEAN_LONG_SECONDS").bind (·.toNat?)).getD 0
  let usedByOthers : Std.HashSet String := if longSecs == 0 then {} else src.decls.foldl (init := {}) fun m d =>
    match d with
    | .constant c => (c.typeDeps ++ c.bodyDeps).foldl (fun m x => if x == c.name then m else m.insert x) m
    | .inductive i => i.typeDeps.foldl (fun m x => if x == i.name then m else m.insert x) m
  let mut again : Std.HashSet String := {}
  let mut late : Std.HashSet String := {}
  let passes : Array (IR.Decl × Nat) := if longSecs == 0 && kernelFirst == 0 then src.decls.map (·, 0) else
    src.decls.foldl (fun a d => (a.push (d, 0)).push (d, 1)) #[] ++ src.decls.map (·, 2)
  for (d, pass) in passes do
    -- M46 (set for the skipped passes too: the limit ends with the last declaration)
    capHit.set 9
    kernelCap.set (if pass == 0 then kernelFirst else 0)
    if pass == 1 && !again.contains d.name then continue
    if pass == 2 && !late.contains d.name then continue
    timeHit.set false
    castStop.set false
    castLimited.set (!m54Off && (longSecs > 0 || kernelFirst > 0))
    castRepeat.set (pass != 0)
    modifyThe Meta.State fun s => { s with cache := {}, mctx := {}, postponed := {} }
    modifyThe Core.State fun s => { s with cache := {} }
    if let some f := opts.progress then
      let h ← IO.FS.Handle.mk f .append
      h.putStrLn s!"DECL {← IO.monoMsNow} {d.name}"
    -- M24: translated by an imported layer (its constants are in the environment)
    if let some r := imported[d.name]? then
      if r.good then
        out := out.push r
        continue
    -- A sort-quality family is accepted only after every non-default branch.
    -- Export order puts the canonical all-Type case last; no branch is skipped.
    let raw := src.rawDecls.getD d.name .null
    let family := (raw.getObjValD "native").getObjValD "quality_family"
    unless family.isNull do
      let members := (family.getObjValAs? (Array Json) "members").toOption.getD #[]
      let failed := members.filterMap fun m =>
        let n := jStr m "name"
        if n == d.name then none else
        if (results[n]?).map (·.status) == some "TRANSLATED_AND_CHECKED" then none else some n
      unless failed.isEmpty do
        let r : DeclResult := {
          source := d.name
          kind := "constant"
          status := "BLOCKED_QUALITY_FAMILY"
          blockedBy := failed
          protectedIface := protectedNames.contains d.name
          message := s!"incomplete source sort-quality family: {failed}" }
        results := results.insert d.name r
        out := out.push r
        continue
    -- assembly, B: a termination obligation of `d` (its statement is in the validated library) gets its
    -- final theorem before `d` is translated again, so that the lowering can use it
    if let some a := asm? then
      for (k, v) in (generatedOf.getD d.name #[]).qsort (·.1 < ·.1) do
        unless jStr v "synthetic_kind" == "termination" do continue
        let lps := ((v.getObjValAs? (Array String) "level_params").toOption.getD #[]).toList.map String.toName
        let c0 := asmCopy d v "VALIDATED" ""
        let mut tr : DeclResult := { c0 with source := k, levelParams := lps }
        if jStr v "status" != "STATEMENT_KERNEL_CHECKED" then
          tr := { tr with assembly := "NOT_TRANSLATED", assemblyNote := s!"validated status {jStr v "status"}" }
        else match a.templates[k]? with
          | none => tr := { tr with proofState := "PROOF_NOT_SUPPLIED" }
          | some tmpl => tr ← assembleProof results tr k tmpl #[]
        if let some thm := tr.proofTarget then
          genv := { genv with consts := genv.consts.insert k thm, constLevels := genv.constLevels.insert k tr.levelParams.length }
        if let some n := tr.target then
          genv := { genv with leafStmt := genv.leafStmt.insert k (n, #[]), leafStmtTargets := genv.leafStmtTargets.insert n }
        results := results.insert k tr
        out := out.push tr
    -- assembly: a row that stays as validated is carried over without translation
    if let some a := asm? then
      if let .inl r := asmBefore a opaqueData results d then
        let r := { r with protectedIface := protectedNames.contains r.source }
        results := results.insert r.source r
        out := out.push r
        -- (B: its other generated rows are carried over with it)
        for (k, v) in (generatedOf.getD d.name #[]).qsort (·.1 < ·.1) do
          unless jStr v "synthetic_kind" == "termination" do
            let x0 := asmCopy d v r.assembly r.assemblyNote
            let x := { x0 with source := k }
            results := results.insert k x
            out := out.push x
        continue
    -- the heartbeat budget is per declaration; a declaration exceeding it is a RESOURCE_LIMIT row
    let saved ← saveState
    if let some ref := genv.tierLog then ref.set #[]
    let tDecl ← IO.monoMsNow
    -- (an internal error of one declaration is its TRANSLATION_FAILED row, not the end of the run)
    -- resource limits per declaration (docs/TRUST.md): reflection proofs (ring/lia certificates)
    -- evaluate the translated normalizers on concrete data during the checks
    let limits := fun (c : Core.Context) => { c with maxRecDepth := 8192, maxHeartbeats := c.maxHeartbeats * 5 }
    let genvD := genv
    let resultsD := results
    /- One attempt on `d` (or a variant of it) with the settings `g`, from the state left by the earlier
    attempt; an exception restores the state before all attempts. A root (or `big`) has `rootSteps` times
    the heartbeats. -/
    let attemptWith := fun (big : Bool) (g : GEnv) (d : IR.Decl) => tryCatchRuntimeEx (Sum.inl <$> withTheReader Core.Context
        (fun c => let c := limits c; if big || rootNames.contains d.name then { c with maxHeartbeats := c.maxHeartbeats * opts.rootSteps } else c)
        (withCurrHeartbeats (translateSplit g resultsD d))) fun e => do
      saved.restore
      pure (Sum.inr (e.isRuntime, ← e.toMessageData.toString))
    let attemptIn := attemptWith false
    let isRoot := rootNames.contains d.name
    let isInd := d matches .inductive _
    let long := fun (n : Nat) => if pass == 0 then n else max n longSecs
    let strictSecs := long <| if isRoot then opts.rootSecs else if isInd then opts.depIndSecs else opts.depSecs
    let relaxSecs := long <| if isRoot then opts.rootSecs else if isInd then opts.depIndSecs else opts.depRelaxSecs
    let attempt := attemptIn { genvD with declSeconds := strictSecs }
    -- (the relaxed settings `facts` for one attempt; the settings of the run are given back afterwards, `back`)
    let relaxed (g : GEnv) (facts : IR.UniverseFacts) : GEnv := { g with facts := facts, declSeconds := relaxSecs }
    let back (g : GEnv) : GEnv := { g with facts := genvD.facts, declSeconds := genvD.declSeconds }
    let noted (q : DeclResult) (note : String) : DeclResult := { q with levelDiagnostics := q.levelDiagnostics.push note }
    /- The stages, in order. Each later stage starts from the state before the first attempt (`saved`),
    and only when the row so far is not good enough; a stage's result replaces the row only if accepted.
    [1] D16  inductive: a Prop-valued field at `Set+1` read at `Set` (first)
    [2] D26  accepted inductive with parameters at constant levels: relaxed, if more general
    [3]      (opt-in) opaque data not translated: through its type only
    [4] D36  refused at its levels: without the `t :: Type@{u}` annotations
    [5] C1   refused at its levels: relaxed level checks (`relaxModes`)
    [6] D21  obligation not translated: its type as an opaque interface
    [7] D31  refused next to lifted dependencies: those copied at level 0
    [8] D38  accepted, but fixing hidden levels: those levels as its own parameters -/
    -- [1] D16: an inductive with a Prop-valued field at `Set+1` is tried first with that field at `Set`
    let low? : Option IR.Decl := match d with
      | .inductive i =>
        let bs := i.bodies.map fun b => { b with sort := lowerPropSort b.sort, type := lowerPropConcl b.type }
        if (i.bodies.zip bs).any fun (b, b') => sortSize b.sort != sortSize b'.sort then some (.inductive { i with bodies := bs }) else none
      | _ => none
    let mut r? ← attempt (low?.getD d)
    if low?.isSome then
      let fine := match r? with
        | .inl (r, _) => r.accepted
        | .inr _ => false
      if ← tracing then
        traceNow s!"PROPFIELD {d.name} {match r? with | .inl (r, _) => r.status ++ " " ++ r.message | .inr (_, m) => m}"
      if fine then
        r? := match r? with
          | .inl (r, g) => .inl (noted r "PROP_FIELD_SORT: Set+1 of a Prop-valued field read as Set", g)
          | x => x
      else
        saved.restore
        r? ← attempt d
    -- [2] D26: an accepted inductive with a parameter at a constant level: tried again with relaxed level
    -- checks (the quantification ranges kept), kept if fewer parameters are at a constant level
    if isInd then
      if let .inl (r, _) := r? then
        if r.accepted then
          let n0 := fixedBinders (← getEnv) (r.targetType.getD (.sort .zero))
          if n0 > 0 then
            let sAcc ← saveState
            let r1 := r?
            saved.restore
            let d1 := if r.levelDiagnostics.any (·.startsWith "PROP_FIELD_SORT") then low?.getD d else d
            let mut better := false
            match ← attemptIn (relaxed genvD { genvD.facts with relax := true, keepRanges := true }) d1 with
            | .inl (q, g) =>
              if q.accepted then
                let n1 := fixedBinders (← getEnv) (q.targetType.getD (.sort .zero))
                if ← tracing then traceNow s!"INDFIXED {d.name} {q.status} {n0} -> {n1}"
                if n1 < n0 then
                  r? := .inl (noted q s!"RELAXED_LEVEL: {n0 - n1} parameter(s) at a constant level kept general", back g)
                  better := true
              else if ← tracing then traceLine s!"INDFIXED {d.name} {q.status} {q.message.take 700}"
            | .inr _ => pure ()
            unless better do
              sAcc.restore
              r? := r1
    -- [3] (opt-in) an opaque data constant (`Qed`, type not a proposition) whose body is not accepted: Rocq
    -- never unfolds it, so its dependents need its type only. It is treated like an opaque interface
    -- (`Rocq.<name>.type`, an explicit hypothesis of every dependent), and the row says so.
    if genv.interfaceFallback then
      if let .constant c := d then
        if c.bodyState == "opaque_data" then
          let (bad, why) := match r? with
            | .inl (r, _) => (!r.accepted, s!"{r.status}: {r.message.take 300}")
            | .inr (_, m) => (true, s!"{m.take 300}")
          if bad then
            let r1 := r?
            saved.restore
            match ← attempt (.constant (asInterface c)) with
            | .inl (r, g) =>
              if r.status == "STATEMENT_KERNEL_CHECKED" || r.status == "STATEMENT_PENDING_KERNEL_CHECKED" then
                r? := .inl (noted r s!"INTERFACE_FALLBACK: {why}", g)
              else
                saved.restore
                r? := r1
            | .inr _ => r? := r1
    -- (timing file, option `tierFile`: the attempts of a declaration that took at least 4 s)
    let dump (mode : String) : IO Unit := do
      let some f := opts.tierFile | return
      let some ref := genv.tierLog | return
      let ts ← ref.get
      if ts.foldl (fun a (_, t, _) => a + t) 0 < 4000 then return
      let h ← IO.FS.Handle.mk f .append
      for (l, t, o) in ts do h.putStrLn s!"{d.name}\t{mode}\t{l}\t{t}\t{o.take 160}"
    dump "strict"
    -- [4] D36: a constant refused at its levels, once more without the annotations `t :: Type@{u}`
    if let .constant c := d then
      if let .inl (r, _) := r? then
        if !r.good && (r.status == "UNIVERSE_REJECTED" || r.status == "KERNEL_REJECTED" || r.status == "INTERFACE_REJECTED") &&
            (Split.sortCasts c.type + (c.body.map Split.sortCasts).getD 0) > 0 then
          let r1 := r?
          saved.restore
          match ← attempt (.constant { c with type := Split.dropSortCasts c.type, body := c.body.map Split.dropSortCasts }) with
          | .inl (q, g) =>
            if q.good then
              r? := .inl (noted q "SORT_CAST: annotations with a bare Type left out", g)
            else
              if ← tracing then traceLine s!"SORTCAST {d.name} {q.status} {q.message.take 600}"
              saved.restore
              r? := r1
          | .inr _ =>
            saved.restore
            r? := r1
    -- [5] C1 (last tier): level refusals off, the kernel still decides (`relaxModes`, in order)
    if let .inl (r, _) := r? then
      if !r.good && (r.status == "UNIVERSE_REJECTED" || r.status == "INTERFACE_REJECTED" || r.status == "KERNEL_REJECTED" ||
          (r.status == "RESOURCE_LIMIT" && r.message.startsWith "time budget")) then
        let r1 := r?
        let mut why := ""
        for (keep, note, inst, zero, low) in relaxModes isRoot do
          saved.restore
          if let some ref := genv.tierLog then ref.set #[]
          match ← attemptIn (relaxed genvD { genvD.facts with relax := true, keepRanges := keep, argInst := inst, zeroAll := zero, minAll := low }) d with
          | .inl (q, g) =>
            dump "relaxed"
            if q.good then
              r? := .inl (noted q s!"{note}: {r.status}: {r.message.take 300}{why}", back g)
              break
            else
              why := s!"{why} [relaxed: {q.status}: {q.message.take 900}]"
              saved.restore
              r? := .inl ({ r with message := s!"{r.message}{why}" }, genvD)
          | .inr _ =>
            dump "relaxed"
            saved.restore
            r? := r1
    -- [6] D21: an obligation (or, opt-in, opaque data) not translated: its type as an opaque interface,
    -- strict, then relaxed; at least 120 s and the heartbeats of a root
    if let .constant c := d then
      if let .inl (r, _) := r? then
        if !r.good && (c.bodyState == "obligation" || (c.bodyState == "opaque_data" && genv.interfaceFallback)) && (r.status == "RESOURCE_LIMIT" || r.status == "TRANSLATION_FAILED" || r.status == "KERNEL_REJECTED" || r.status == "UNIVERSE_REJECTED") then
          let r1 := r?
          let d' := IR.Decl.constant (asInterface c)
          for (rl, keep, low) in [(false, false, false), (true, true, false), (true, false, false), (true, false, true)] do
            saved.restore
            let g0 := if rl then relaxed genvD { genvD.facts with relax := true, keepRanges := keep, zeroAll := low, minAll := low } else { genvD with declSeconds := strictSecs }
            match ← attemptWith true { g0 with declSeconds := max g0.declSeconds 120 } d' with
            | .inl (q, g) =>
              if q.status == "STATEMENT_KERNEL_CHECKED" || q.status == "STATEMENT_PENDING_KERNEL_CHECKED" then
                let notes := #[s!"{if c.bodyState == "obligation" then "DATA_OBLIGATION" else "INTERFACE_FALLBACK"}: {r.status}: {r.message.take 200}"] ++ (if rl then #[if isRoot && !keep then "NARROWED_STATEMENT (data obligation)" else "RELAXED_LEVEL"] else #[]) ++ (if low then #["LEVEL_ZERO_DEPENDENCY"] else #[])
                r? := .inl ({ q with levelDiagnostics := q.levelDiagnostics ++ notes }, back g)
                break
              saved.restore
              r? := .inl ({ r with message := s!"{r.message} [data: {q.status}: {q.message.take 500}]" }, genvD)
            | .inr _ =>
              saved.restore
              r? := r1
    -- [7] D31: a constant refused next to dependencies with a lifted (`PULift`) type: those dependencies are
    -- copied at level 0 without the lift (`<x>__low0`, kept as extra rows), and the constant tried with them
    let mut lowRows : Array DeclResult := #[]
    if let .constant c := d then
      if let .inl (r, _) := r? then
        let xs := (c.typeDeps ++ c.bodyDeps).toList.eraseDups.toArray.filter liftedSrc.contains
        if !r.good && (r.status == "KERNEL_REJECTED" || r.status == "UNIVERSE_REJECTED" ||
            (r.status == "TRANSLATION_FAILED" && r.message.startsWith "default cast annotation is not convertible")) && !xs.isEmpty then
          let r1 := r?
          -- D31c: with the lifted constants below them too (in declaration order), when there are few
          let below := liftedBelow liftedSrc xs
          let deepList := (below.qsort fun a b => liftedOrd.getD a 0 < liftedOrd.getD b 0)
          let hasLift := fun (t : Expr) => (t.find? fun e => e.isConstOf ``PULift).isSome
          let lowOk := fun (q : DeclResult) => q.good && !((q.targetType.map hasLift).getD true)
          let mut lowDone := false
          for xs2 in (if below.size > xs.size && below.size ≤ 12 then [xs, deepList] else [xs]) do
            if lowDone then break
            lowRows := #[]
            saved.restore
            let mut gR := genvD
            let mut used : Array String := #[]
            for x in xs2 do
              let some cx := liftedSrc[x]? | continue
              -- M34: a copy made by an earlier declaration is reused
              if let some t := genvD.consts[x ++ "__low0"]? then
                if let some rq := results[x ++ "__low0"]? then
                  if lowOk rq then
                    gR := { gR with consts := gR.consts.insert x t, constLevels := gR.constLevels.insert x rq.levelParams.length }
                    used := used.push x
                    continue
              -- (the levels inside the lift of its translation, from its row)
              let z0 : Array String := match results[x]? with
                | some rx => ((rx.targetType.map fun t => collectPULiftParams t).getD #[]).filterMap genvD.facts.ofParam
                | none => #[]
              let sx ← saveState
              let mut found? : Option AttemptResult := none
              for (zs, al) in ((lowCopySets genvD.facts z0 (globalsOf cx.type).toArray).map fun z => (z, false)).push (#[], true) do
                sx.restore
                let a ← attemptIn (relaxed gR { genvD.facts with relax := true, keepRanges := false, zeroAll := al, zeroSet := zs }) (.constant { cx with name := x ++ "__low0" })
                found? := some a
                if let .inl (q, _) := a then
                  if ← tracing then traceLine s!"LOWTRY {x} {zs} {q.status} {q.levelParams} {(q.targetType.map hasLift)} {q.message.take 300}"
                  if lowOk q then break
              let some a := found? | continue
              match a with
              | .inl (q, g) =>
                if let some t := (if lowOk q then g.consts[x ++ "__low0"]? else none) then
                  gR := { back g with consts := g.consts.insert x t, constLevels := g.constLevels.insert x q.levelParams.length }
                  used := used.push x
                  lowRows := lowRows.push q
                else
                  if ← tracing then traceLine s!"LOWCOPY {x} {q.status} {q.message.take 600}"
                  sx.restore
              | .inr _ =>
                used := #[]
                break
            let mut done := false
            unless used.isEmpty do
              let sLow ← saveState
              for (rl, keep) in [(false, false), (true, true), (true, false)] do
                sLow.restore
                let g0 := if rl then relaxed gR { genvD.facts with relax := true, keepRanges := keep } else { gR with declSeconds := strictSecs }
                match ← attemptIn g0 d with
                | .inl (q, g) =>
                  if q.good then
                    -- (the run's own references to the copied constants are given back)
                    let backC := fun (m : Std.HashMap String Name) => used.foldl (fun m x => match genvD.consts[x]? with | some t => m.insert x t | none => m) m
                    let backL := fun (m : Std.HashMap String Nat) => used.foldl (fun m x => match genvD.constLevels[x]? with | some t => m.insert x t | none => m.erase x) m
                    r? := .inl ({ q with levelDiagnostics := (q.levelDiagnostics.push s!"LOW_COPY: {used} used at level 0") ++ (if rl && isRoot && !keep then #["NARROWED_STATEMENT (low copy)"] else #[]) },
                                { back g with consts := backC g.consts, constLevels := backL g.constLevels })
                    done := true
                    break
                  else if ← tracing then traceLine s!"LOWUSE {d.name} {q.status} {q.message.take 900}"
                | .inr _ => break
            lowDone := done
            unless done do
              saved.restore
              lowRows := #[]
              r? := r1
    -- M46: a check was stopped by the first budget, and the result is refused or of a weaker stage
    if pass == 0 && (← capHit.get) < 9 then
      let stage := match r? with
        | .inl (r, _) => if !r.good then 9 else if r.levelDiagnostics.any fun q =>
            q.startsWith "NARROWED" || q.startsWith "LEVEL_ZERO" || q.startsWith "INTERFACE_FALLBACK" || q.startsWith "DATA_OBLIGATION" || q.startsWith "LOW_COPY" then 2
          else if r.levelDiagnostics.any (·.startsWith "RELAXED") then 1 else 0
        | .inr _ => 9
      if stage > (← capHit.get) && (m53Off || stage > 1) then
        saved.restore
        IO.eprintln s!"M46 FULL {d.name} {(← IO.monoMsNow) - tDecl} ms {match r? with | .inl (r, _) => r.status | .inr _ => "EXCEPTION"} stage {stage} stopped at {← capHit.get}"
        again := again.insert d.name
        continue
      else IO.eprintln s!"M46 KEPT {d.name} {(← IO.monoMsNow) - tDecl} ms stage {stage} stopped at {← capHit.get}"
    -- M54: refused or narrowed, and a comparison at a cast was stopped by its budget
    if pass == 0 && (← castStop.get) then
      let bad := match r? with
        | .inl (r, _) => !r.good || r.levelDiagnostics.any fun q =>
            q.startsWith "NARROWED" || q.startsWith "LEVEL_ZERO" || q.startsWith "INTERFACE_FALLBACK" || q.startsWith "DATA_OBLIGATION" || q.startsWith "LOW_COPY"
        | .inr _ => true
      IO.eprintln s!"M54 {if bad then "AGAIN" else "KEPT"} {d.name} {(← IO.monoMsNow) - tDecl} ms"
      if bad then
        saved.restore
        if longSecs > 0 && !usedByOthers.contains d.name then late := late.insert d.name else again := again.insert d.name
        continue
    -- M38: not good enough for lack of time: nothing of this pass is kept
    if longSecs > 0 && pass == 0 && (← timeHit.get) then
      let weak := match r? with
        | .inl (r, _) => !r.good || r.levelDiagnostics.any fun q =>
            q.startsWith "NARROWED" || q.startsWith "LEVEL_ZERO" || q.startsWith "INTERFACE_FALLBACK" || q.startsWith "DATA_OBLIGATION"
        | .inr _ => true
      if weak then
        saved.restore
        let now := usedByOthers.contains d.name
        IO.eprintln s!"M38 {if now then "AGAIN" else "LATE"} {d.name} {(← IO.monoMsNow) - tDecl} ms {match r? with | .inl (r, _) => r.status | .inr _ => "EXCEPTION"}"
        if now then again := again.insert d.name else late := late.insert d.name
        continue
    for q in lowRows do
      results := results.insert q.source q
      out := out.push q
    -- [8] D38: an accepted constant (not a root's statement) that fixes a hidden level (`hiddenLevels`): tried
    -- again with those levels as its own parameters, kept if it has them; a level that fails `carryFails`
    -- times is no longer tried (roots excepted), and the stage stops after `carrySecs`
    if let .constant c := d then
      if let .inl (r, _) := r? then
        if r.good then
          if (!isRoot || !r.status.startsWith "STATEMENT") then
            let (picks, renamed) := hiddenLevels (← getEnv) genvD carried r
            let picks := picks.filter fun l => (isRoot || carryFail.getD l 0 < opts.carryFails)
            -- (M65: not when one attempt before took longer than all the time of this stage: the same term is translated
            -- once more here, and the stage stops after the first attempt. analysis cantor.HB_unnamed_mixin_74: 159 s, and
            -- 211 s here for a refusal. field galois.gal_morphism, for which M60 is, has attempts of at most 3 s)
            let longest ← do if let some ref := genv.tierLog then pure ((← ref.get).foldl (fun m x => max m x.2.1) 0) else pure 0
            unless picks.isEmpty || longest > 1000 * opts.carrySecs do
              let r1 := r?
              let sOld ← saveState
              saved.restore
              let mut done := false
              -- (all of them together, then the first four one by one)
              let owns := if picks.size > 1 then #[picks] ++ (picks.extract 0 4).map (#[·]) else #[picks]
              let inArgs := paramsIn ((r.targetType.map typeDomains).getD #[])
              let wasRelaxed := r.levelDiagnostics.any (·.startsWith "RELAXED_LEVEL")
              let runs := if wasRelaxed then owns.map fun o => (o, true, d) else owns.map (fun o => (o, false, d)) ++ owns.map (fun o => (o, true, d))
              let di := IR.Decl.constant (asInterface c)
              let runs := if c.bodyState == "opaque_data" && genv.interfaceFallback then runs ++ owns.map (fun o => (o, false, di)) ++ owns.map (fun o => (o, true, di)) else runs
              let t0 ← IO.monoMsNow
              for (own, rlx, dTry) in runs do
                if (← IO.monoMsNow) - t0 > 1000 * opts.carrySecs then break
                -- (M60: this stage has a time budget of its own, `carrySecs`: what the attempts before it took does not
                -- count. field galois.gal_morphism, accepted after 19.6 of its 20 s, lost its hidden level here, two
                -- parameters of galoisG were joined, and normalField_isom was refused)
                if let some ref := genv.tierLog then ref.set #[]
                let iface := match dTry with | .constant ct => ct.bodyState == "opaque_interface" && c.bodyState != "opaque_interface" | _ => false
                saved.restore
                let notes := r.levelDiagnostics.filter fun m => m.startsWith "RELAXED_LEVEL" || m.startsWith "LEVEL_ZERO" || m.startsWith "SORT_CAST"
                let notes := if iface then #["INTERFACE_FALLBACK: the body is accepted only with a hidden level at 0"] else notes
                let notes := if rlx && (iface || !wasRelaxed) then notes.push "RELAXED_LEVEL: a carried level kept general" else notes
                let g0 := { genvD with declSeconds := if rlx then relaxSecs else strictSecs, facts := { genvD.facts with forceOwn := own, relax := genvD.facts.relax || rlx } }
                match ← attemptIn g0 dTry with
                | .inl (q, g) =>
                  if q.good && own.any q.paramLevels.contains && r.paramLevels.all (fun l => renamed.contains l || q.paramLevels.contains l || !inArgs.contains (levelParamName l)) then
                    done := true
                    r? := .inl ({ q with levelDiagnostics := (q.levelDiagnostics ++ notes).push s!"CARRIED_LEVEL: {own.filter q.paramLevels.contains}" }, back g)
                    break
                  else if ← tracing then traceLine s!"CARRIED {d.name} {own} {rlx} {q.status} {q.paramLevels} {q.message.take 500}"
                | .inr _ => pure ()
              for l in picks do carryFail := carryFail.insert l (carryFail.getD l 0 + (if done then -1 else 1))
              unless done do
                sOld.restore
                r? := r1
    -- (what later declarations need from this one: the levels of a type without unfoldable body, D38;
    -- the constants with a lifted type, D31)
    if let .constant c := d then
      if let .inl (r, _) := r? then
        if r.good && (c.bodyState == "opaque_data" || c.bodyState == "opaque_interface" || c.body.isNone) &&
            (c.type matches .sort (.type _) | .ind _ _) then
          if (← tracing) && !r.paramLevels.isEmpty then traceNow s!"CARRIER {d.name} {r.paramLevels}"
          for l in r.paramLevels do carried := carried.insert l
        if r.good && !r.levelParams.isEmpty && (r.targetType.map fun t => (t.find? fun e => e.isConstOf ``PULift).isSome).getD false then
          liftedSrc := liftedSrc.insert d.name c
          liftedOrd := liftedOrd.insert d.name liftedOrd.size
    let (r, genv?) := match r? with
      | .inl (r, genv') => (r, some genv')
      | .inr (rt, msg) =>
        ({ source := d.name, kind := match d with | .constant _ => "constant" | _ => "inductive",
           status := if rt then "RESOURCE_LIMIT" else "TRANSLATION_FAILED",
           message := if rt then s!"resource limit per declaration: {msg.take 300}" else s!"internal error: {msg.take 600}" }, none)
    let mut r := r
    r := { r with timeMs := (← IO.monoMsNow) - tDecl, tierTimes := ← match genv.tierLog with | some ref => ref.get | none => pure #[] }
    match asm? with
    | none => if let some g := genv? then genv := g
    | some a =>
      let (r', keep) ← asmAfter a opaqueData results d r
      r := r'
      if keep then if let some g := genv? then genv := g
      -- a proof task's final theorem is referenced like an accepted constant by its dependents
      if let some thm := r.proofTarget then
        genv := { genv with consts := genv.consts.insert d.name thm,
                            constLevels := genv.constLevels.insert d.name r.levelParams.length,
                            constGlobals := if r.levelParams.isEmpty then genv.constGlobals
                              else genv.constGlobals.insert thm r.paramLevels }
        if r.polyParams > 0 then
          genv := { genv with constPoly := genv.constPoly.insert d.name r.polyParams,
                              polyByTarget := genv.polyByTarget.insert thm r.polyParams }
    r := { r with protectedIface := protectedNames.contains r.source }
    -- (B: termination statements are reported before their declaration, unfolding equations after
    -- it: each row only references rows reported earlier)
    let gen := r.synthetic
    r := { r with synthetic := #[] }
    let mut after : Array DeclResult := #[]
    for x0 in gen do
      let mut x := x0
      -- assembly, B: a generated row is classified against its validated row like any row (a termination
      -- obligation was handled above: only one with hypotheses could be generated again here)
      if let some a := asm? then
        match a.validated[x.source]? with
        | none => x := { x with assembly := "ASSEMBLY_REJECTED", assemblyNote := "no row in the validated report" }
        | some v =>
          if asmAcceptedSt.contains (jStr v "status") then
            let xj := x.toJson
            let diff := ["status", "target", "target_kind", "target_type", "target_value", "level_params", "pending_hypotheses"].filter
              fun k => xj.getObjValD k != v.getObjValD k
            x := if diff.isEmpty then { x with assembly := "VALIDATED" }
              else { x with assembly := "REUSE_MISMATCH", assemblyNote := s!"differs from the validated row in {diff}" }
          else if asmAcceptedSt.contains x.status then
            x := { x with assembly := "ASSEMBLED", assembledFrom := (if (jStr v "target").isEmpty then none else some (jStr v "target").toName) }
          else
            x := { x with assembly := "ASSEMBLY_REJECTED", assemblyNote := s!"generated again as {x.status}" }
          if x.status == "STATEMENT_KERNEL_CHECKED" && x.proofTarget.isNone && !x.assembly.startsWith "ASSEMBLY_REJ" then
            match a.templates[x.source]? with
            | none => x := { x with proofState := "PROOF_NOT_SUPPLIED" }
            | some tmpl =>
              x ← assembleProof results x x.source tmpl ((v.getObjValAs? (Array String) "pending_hypotheses").toOption.getD #[])
      if x.syntheticKind == "termination" then
        results := results.insert x.source x
        out := out.push x
      else after := after.push x
    results := results.insert r.source r
    out := out.push r
    for x in after do
      results := results.insert x.source x
      out := out.push x
  -- M24: this layer's results and state, saved in its module for the layers that import it
  if (← IO.getEnv "ROCQ2LEAN_LAYER_SAVE") == some "1" then
    let seq := layers.foldl (fun a l => max a (l.seq + 1)) 0
    let rows := results.fold (init := #[]) fun acc k r =>
      if (imported[k]?.map (·.good)).getD false then acc else acc.push { r with tierTimes := #[], verbatim := none }
    let g := { genv with
      sourceCaseScopes := none, qualitySelect := none, tierLog := none, premInst := none,
      irBodies := {}, erasingPoly := {}, computingTypes := {}, phantomDefs := {}, phantomProofs := {}, setMotive := {},
      famInst := {}, facts := { levels := #[], relations := #[] }, protectedNames := {} }
    let lifted := (liftedOrd.toArray.qsort (fun a b => a.2 < b.2)).map (·.1)
    let data : LayerData := {
      seq, results := rows, genv := g, carried := carried.toArray,
      carryFail := carryFail.toArray, lifted }
    modifyEnv fun env => layerExt.addEntry env data
    IO.eprintln s!"M24: layer {seq} saved, {rows.size} rows; layers in the environment {(layerExt.getState (← getEnv)).size}"
  return out
where
  /-- R-SPLIT (docs/LEVEL_SPLIT.md, experimental): a declaration with an eligible level is first
  translated through its split view (each copy a universe parameter; the copies inherit the level's
  upper bounds); if that view is not accepted, the declaration is translated as before. References
  read every copy as the source level itself (R3 at references: an argument `a ≤ l`). -/
  translateSplit (genv0 : GEnv) (results : Std.HashMap String DeclResult) (d : IR.Decl) : MetaM (DeclResult × GEnv) := do
    let some (d', infos) := Split.view d | translateDecl genv0 results d
    let copies := infos.foldl (fun a inf => a ++ inf.names) #[]
    let back : String → String := fun x => (infos.find? (·.names.contains x)).map (·.level) |>.getD x
    let facts' := genv0.facts.extend copies (Split.copiedRelations genv0.facts infos)
    let saved ← saveState
    let (r, genv) ← translateDecl { genv0 with facts := facts' } results d'
    -- (every copy must stay a universe parameter: a copy solved or defaulted would not be the split view)
    let generic := copies.all fun c => r.levelParams.contains (levelParamName c)
    if generic && r.good then
      -- references: each copy stands for the source level
      let mut cg := genv.constGlobals
      for n in (r.target.toList ++ (r.targetCtors.map (·.1)).toList) do
        if let some gs := cg[n]? then cg := cg.insert n (gs.map back)
      let note := s!"R-SPLIT: {infos.map fun i => (i.level, i.params)}"
      return ({ r with levelSplit := infos.map fun i => (i.level, i.params, i.names),
                       levelDiagnostics := r.levelDiagnostics.push note },
              { genv with constGlobals := cg })
    saved.restore
    let (r0, g0) ← translateDecl genv0 results d
    let why := if generic then s!"{r.status}: {r.message.take 300}" else "a copy was not kept as a universe parameter"
    return ({ r0 with levelDiagnostics := r0.levelDiagnostics.push s!"R-SPLIT view not accepted ({why}); unsplit translation" }, g0)

  /-- One declaration (the attempts and retry tiers), with the environment it extends. -/
  translateDecl (genv0 : GEnv) (results : Std.HashMap String DeclResult) (d : IR.Decl) : MetaM (DeclResult × GEnv) := do
    let mut genv := genv0
    let r ← match d with
      | .constant c0 =>
        -- Native primitive types are kernel-registered types, not arbitrary source axioms.
        -- The source roundtrip independently rechecks the registration. Its full declared
        -- type is preserved and kernel-checked against the finite representation.
        let c0 := if (c0.native.getObjValAs? String "primitive_type").toOption == some "int63"
            && c0.bodyState == "assumption" && c0.body.isNone then
          { c0 with bodyState := "transparent", body := some (.prim "int63_type" Json.null) }
          else c0
        let c0 := if (c0.native.getObjValAs? String "primitive_type").toOption == some "array"
            && c0.bodyState == "assumption" && c0.body.isNone then
          { c0 with bodyState := "transparent", body := some (.prim "array_type" c0.native) }
          else c0
        let c0 := if (c0.native.getObjValAs? String "primitive_type").toOption == some "string"
            && c0.bodyState == "assumption" && c0.body.isNone then
          { c0 with bodyState := "transparent", body := some (.prim "string_type" c0.native) }
          else c0
        let c0 := if (c0.native.getObjValAs? String "primitive_type").toOption == some "float64"
            && c0.bodyState == "assumption" && c0.body.isNone then
          { c0 with bodyState := "transparent", body := some (.prim "float64_type" Json.null) }
          else c0
        let signature := (c0.native.getObjVal? "primitive_signature").toOption.getD Json.null
        let op := (signature.getObjValAs? String "operator").toOption.getD ""
        let c0 := if c0.bodyState == "unsupported_primitive" && c0.body.isNone
            && (c0.native.getObjValAs? String "body_kind").toOption == some "primitive"
            && ((int63OpTarget? op).isSome || (int63BoolOpTarget? op).isSome || (arrayOpTarget? op).isSome || (stringOpTarget? op).isSome || (comparisonOpTarget? op).isSome || (structuredIntOpTarget? op).isSome || (floatOpTarget? op).isSome || (floatBoolOpTarget? op).isSome || (floatCtorOpTarget? op).isSome) then
          { c0 with bodyState := "transparent",
                    body := some (.prim (if (floatOpTarget? op).isSome then "float64_op" else if (floatBoolOpTarget? op).isSome then "float64_bool_op" else if (floatCtorOpTarget? op).isSome then "float64_ctor_op" else if (structuredIntOpTarget? op).isSome then "int63_structured_op" else if (stringOpTarget? op).isSome then "string_op" else if (comparisonOpTarget? op).isSome then "comparison_op" else if (arrayOpTarget? op).isSome then "array_op" else if (int63BoolOpTarget? op).isSome then "int63_bool_op" else "int63_op") signature) }
          else c0
        -- Statement mode (docs/STATEMENT_ONLY_DESIGN.md): a proof-valued constant or an extracted
        -- obligation is translated as its statement, `def Rocq.<name>.statement : Prop := ⟦T⟧`, by the
        -- same path as any definition, with every universe level of the statement an own type level
        -- (a parameter: a statement is never specialized by defaulting a level). The constant itself
        -- gets no Lean term: what needs it is pending (its proof is a task for the proving agent).
        -- A source guard deferred by proof extraction is not itself a target
        -- termination argument. Let the existing checked recursor / accessibility
        -- lowering attempt the body; it must construct a kernel-accepted term,
        -- or explicitly bind the existing well-foundedness obligations, or reject.
        if c0.bodyState == "obligation_extraction_failed" then
          return ({ source := c0.name, kind := "constant", status := "OBLIGATION_EXTRACTION_REFUSED",
                    message := "Rocq's kernel did not accept the definition with its proof subterms extracted (e.g. computation that eliminates a proof); exported without body" }, genv)
        let isStmt := c0.bodyState == "statement_only" || c0.bodyState == "obligation" || c0.bodyState == "opaque_interface"
        -- opaque data (Qed, type not a proposition): Rocq never unfolds it; its type is kernel-checked as
        -- `def Rocq.<name>.type : Sort u := ⟦T⟧` (the exporter's native sort of `T`) and providing a value
        -- is the task
        let sortT? : Option IR.Term := if c0.bodyState == "opaque_interface" then
            match (src.rawDecls[c0.name]?).bind (fun j => (j.getObjVal? "type_sort").toOption) with
            | some j => (IR.parseTerm j).toOption
            | none => if genv.interfaceFallback || (c0.native.getObjVal? "obligation").toOption.isSome then some (.sort (.type #[{ level := .set, offset := 0 }])) else none
          else none
        if c0.bodyState == "opaque_interface" && sortT?.isNone then
          return ({ source := c0.name, kind := "constant", status := "EXPORT_VALIDATION_FAILED",
                    message := "opaque data without its native sort" }, genv)
        -- (an opaque interface's declared sort is inferred from its translated type, `inferSort`; the
        -- native sort only certifies that the export carries one and contributes no levels: `Set`)
        let c : IR.ConstantDecl := if isStmt then
            { c0 with name := c0.name ++ (if c0.bodyState == "opaque_interface" then ".type" else ".statement"),
                      type := if sortT?.isSome then .sort (.type #[{ level := .set, offset := 0 }]) else .sort .prop,
                      body := some c0.type,
                      bodyState := "transparent", typeDeps := #[], bodyDeps := c0.typeDeps }
          else c0
        -- R8 first when the type has motive levels: the sort-level form is strictly more general
        -- (u := v+1 gives the R2 form), so it is kept whenever the kernel accepts it
        -- R3G discovery pass (adds nothing): implicit levels of the type, then every attempt below with
        -- them as own levels; if all fail, the same attempts without them (the earlier behaviour)
        -- (The discovery pass for constants, `discover := true`, is not used yet: implicit levels
        -- relate to other references only through `max` arguments that Lean's level unifier cannot
        -- invert, which made more general constants break their own dependants. In-place R3G below.)
        -- (an opaque interface's levels include those of its native sort, which can name a level that
        -- its type only reaches through a referenced constant)
        let exts : List (Array String) := [if isStmt then (globalsOf c0.type).toArray.qsort (· < ·) else #[]]
        let mut r : DeclResult := default
        let mut first : Option DeclResult := none
        let mut lastTier : Option DeclResult := none
        -- P0: a tier that would only succeed by specializing a protected statement
        let mut iface : Option DeclResult := none
        -- rule Q-a (docs/PHANTOM_SORT.md): the declaration with its phantom checks' sort arguments marked, and
        -- the levels occurring only there
        let (cQ, gone) : IR.ConstantDecl × Array String := Id.run do
          if genv.phantomDefs.isEmpty then return (c, #[])
          let (tyQ, ch1) := erasePhantomSorts genv.phantomDefs c.type
          let (bdQ, ch2) := match c.body with
            | some b => let (b', ch) := erasePhantomSorts genv.phantomDefs b; (some b', ch)
            | none => (none, false)
          if !(ch1 || ch2) then return (c, #[])
          let before := match c.body with | some b => globalsOf b (globalsOf c.type) | none => globalsOf c.type
          let after := match bdQ with | some b => globalsOf b (globalsOf tyQ) | none => globalsOf tyQ
          return ({ c with type := tyQ, body := bdQ }, (before.toArray.filter (!after.contains ·)).qsort (· < ·))
        for eo in exts do
          let sBefore ← saveState
          -- (an accepted row is tried once more for more generality: in statement mode, own levels solved in
          -- its type, one hypothesis per use instead; C9, a structure instance on a family unfolded, fewer
          -- variables at a constant level. Used after the first attempts and after the retry ladder.)
          let improve (r : DeclResult) : MetaM DeclResult := do
            let mut r := r
            if r.accepted && genv.stmtMode && !r.pendingHyps.isEmpty then
              let tyLv := globalsOf (if isStmt then c.body.getD c.type else c.type)
              let solvedTy (x : DeclResult) := (x.bodyLevels.filter fun (m, _) => tyLv.contains m).size
              if solvedTy r > 0 then
                let sAcc ← saveState
                let mut better := false
                for (ad, it, un) in [(true, false, false), (false, false, false), (false, true, false), (false, false, true)] do
                  if ad && (motiveLevels (if isStmt then c.body.getD c.type else c.type)).isEmpty then continue
                  sBefore.restore
                  let r' ← budgeted c.name "constant" <| processConstant genv results c (stmt := isStmt)
                    (inferSort := c0.bodyState == "opaque_interface") (admit := ad) (interp := it) (extraOwn := eo) (unify := un) (hypExact := true)
                  if ← tracing then
                    traceNow s!"GENERAL {c.name} ad={ad} it={it} un={un} {r'.status} {r'.message.take 300} solved {solvedTy r} -> {solvedTy r'} hyps {r.pendingHyps.size} -> {r'.pendingHyps.size}"
                  if r'.accepted && solvedTy r' < solvedTy r && r'.levelDefaults ≤ r.levelDefaults then
                    r := { r' with levelDiagnostics := r'.levelDiagnostics.push s!"GENERALITY: {solvedTy r} narrowed own level(s) reduced to {solvedTy r'} (one hypothesis per use)" }
                    better := true
                    break
                unless better do sAcc.restore
            if r.accepted && !genv.famInst.isEmpty then
              let stmtOf (x : DeclResult) : Expr := ((if isStmt then x.targetValue else x.targetType).orElse fun _ => x.targetType).getD (.sort .zero)
              let env0 ← getEnv
              let n0 := fixedBinders env0 (stmtOf r)
              if n0 > 0 then
                let (tyE, u1) := inlineConsts genv.irBodies genv.famInst c.type
                let (bdE, u2) := match c.body with
                  | some b => let (b', u) := inlineConsts genv.irBodies genv.famInst b; (some b', u)
                  | none => (none, {})
                let used := (u1.insertMany u2).toArray.qsort (· < ·)
                do
                  let sAcc ← saveState
                  let mut better := false
                  for (it, un, rl) in (if used.isEmpty then [(false, true, false), (false, false, true), (false, true, true)] else [(false, false, false), (false, true, false), (false, false, true), (false, true, true)]) do
                    sBefore.restore
                    let r' ← budgeted c.name "constant" <| processConstant (if rl then { genv with facts := { genv.facts with relax := true, keepRanges := true } } else genv) results { c with type := tyE, body := bdE } (stmt := isStmt)
                      (inferSort := c0.bodyState == "opaque_interface") (extraOwn := eo) (interp := it) (unify := un)
                    let env1 ← getEnv
                    let n1 := if r'.accepted then fixedBinders env1 (stmtOf r') else n0
                    if ← tracing then
                      traceNow s!"FAMILY {c.name} un={un} relaxed={rl} {r'.status} {r'.message.take 600} fixed {n0} -> {n1}"
                    if n1 < n0 then
                      r := { r' with deltaInlined := used, levelDiagnostics := (if rl then r'.levelDiagnostics.push "RELAXED_LEVEL: structure instance on a family unfolded, parts at different levels" else r'.levelDiagnostics).push s!"FAMILY_UNFOLDED: {n0} variable(s) at a constant level reduced to {n1}" }
                      better := true
                      break
                  unless better do sAcc.restore
            return r
          -- (rule Q-a first, when it applies: strictly more general, as it leaves the phantom-only levels out
          -- and every other level as before; otherwise a plain attempt may identify the carriers of a phantom
          -- check, a narrowing)
          -- (a declaration using a proof of a phantom check, HB's `id_phant` — a prerequisite then used at a
          -- different lowered sort at each occurrence — starts with per-instance hypotheses, P3: 587/608 on the
          -- GEL frontier; the plain attempt follows if it fails, so only the order differs)
          let rQ ← if gone.isEmpty then pure none else do
            let p3First := (c0.typeDeps ++ c0.bodyDeps).any genv.phantomProofs.contains
            let mut res : Option DeclResult := none
            for p3 in (if p3First then [true, false] else [false]) do
              let q ← processConstant genv results cQ (stmt := isStmt) (inferSort := c0.bodyState == "opaque_interface")
                (extraOwn := eo.filter (!gone.contains ·)) (hypExact := p3) (phantom := true)
              if q.accepted then
                res := some { q with phantomLowered := gone }
                break
              sBefore.restore
            pure res
          let r0 ← if let some q := rQ then pure q else
            if (motiveLevels (if isStmt then c.body.getD c.type else c.type)).isEmpty then processConstant genv results c (stmt := isStmt) (inferSort := c0.bodyState == "opaque_interface") (extraOwn := eo) else do
              let a ← processConstant genv results c (stmt := isStmt) (inferSort := c0.bodyState == "opaque_interface") (admit := true) (extraOwn := eo)
              if a.accepted then pure a else processConstant genv results c (stmt := isStmt) (inferSort := c0.bodyState == "opaque_interface") (extraOwn := eo)
          first := some r0          -- the diagnosis kept is that of the last (earlier-behaviour) attempt
          r := r0
          -- P2 for definitions (ITERATION_LOG entry 10): a definition accepted only with defaulted levels is
          -- retried with jointly occurring level metavariables identified (as for statements) and the M6
          -- bounded solver on postponed `max` constraints (`max(?a, X) = max(?b, X)` ↦ `?a := ?b`: the
          -- two references at one instance, as in the source); the retry is kept only when it is accepted
          -- with fewer defaulted levels
          if r.accepted && !isStmt && genv.stmtMode && r.levelDefaults > 0 then
            let sAcc ← saveState
            let mut better := false
            for it in [false, true] do
              sBefore.restore
              let r' ← processConstant genv results c (stmt := isStmt) (inferSort := c0.bodyState == "opaque_interface")
                (interp := it) (extraOwn := eo) (joint := true)
              -- (only parameters of the type: a level of the value alone generalizes nothing a use can see,
              -- and its argument at uses is then undetermined — e.g. ssrnat.leq inside fintype.ordinal)
              let tyPs := match r'.targetType with
                | some t => (collectLevelParams {} t).params
                | none => #[]
              -- (M63: not when more than half of the parameters are lost: the joined ones are missing in every dependent, whose own
              -- attempts are then refused. field fieldext.trivial_fieldOver: 306 s, 7 parameters, NARROWED; without
              -- the joining 16 s, 20 parameters. boot eqtype isSub.phant_axioms, 2 to 3, and a loss of one or two, interval.HB_unnamed_mixin_71, 4 to 3, are still taken)
              if r'.accepted && r'.levelDefaults < r.levelDefaults && 2 * r'.levelParams.length ≥ r.levelParams.length && r'.levelParams.all tyPs.contains then
                r := { r' with levelDiagnostics := r'.levelDiagnostics.push s!"P2-def: {r.levelDefaults} defaulted level(s) reduced to {r'.levelDefaults} (joint identification, bounded solver)" }
                better := true
                break
            unless better do sAcc.restore
          if !r.accepted && !isStmt && genv.computingTypes.contains c0.name && irEndsInSort c.type then
            -- Keep independent carrier/result universes by representing cumulative
            -- type-valued recursive branches before attempting level identification.
            let extra := ((depGlobalLevels genv (c.typeDeps ++ c.bodyDeps)).insertMany eo).toArray.qsort (· < ·)
            for it in [false, true] do
              let candidate ← processConstant genv results c (extraOwn := extra) (polyLift := true) (interp := it)
              lastTier := some candidate
              if candidate.accepted then
                r := candidate
                break
          r ← improve r
          if r.accepted then break
          -- Universe retry ladder (docs/UNIVERSE_TRANSLATION.md): a kernel or universe rejection under
          -- R2 is retried with fact-reduced universes (R2⁺), then with the fact interpretation of the
          -- own levels (R2F-c), then both; the first accepted translation is kept.
          let retry (st : String) := st == "KERNEL_REJECTED" || st == "UNIVERSE_REJECTED"
          if retry r.status then
            -- strict tiers first; the cumulativity tier (R3↑, R2B-P) only when they all fail
            -- R3↓ last (cumulativity tier, reported): references instantiated below shared levels
            -- coherence by unification (§6 of docs/COHERENCE_READINGS.md) after the strict tiers: the same
            -- checks, with shared levels instantiated per occurrence and rebound where typing leaves them free
            -- (speed, entry 14: per-occurrence tiers only for a constant sharing a level with a reference)
            let cDep := depGlobalLevels genv (c.typeDeps ++ c.bodyDeps)
            let cShared := (globalsOf (c.body.getD (.sort .prop)) (globalsOf c.type)).toList.any cDep.contains || !eo.isEmpty
            let cReducible := termFactReducible genv.facts c.type || (c.body.map (termFactReducible genv.facts)).getD false
            for (fr, it, cu, lo, un) in [(true, false, false, false, false), (false, true, false, false, false), (true, true, false, false, false),
                                     (false, false, false, false, true), (false, true, false, false, true), (true, true, false, false, true),
                                     (false, false, true, false, false), (true, false, true, false, false), (false, true, true, false, false),
                                     (true, true, true, false, false), (false, false, true, true, false), (true, false, true, true, false),
                                     (false, true, true, true, false), (true, true, true, true, false)] do
              if un && !cShared then continue
              -- (an R2⁺ tier with nothing to reduce is its plain counterpart, which already failed)
              if fr && !cReducible then continue
              let late := cu || lo || un
              let att := processConstant genv results c (stmt := isStmt) (inferSort := c0.bodyState == "opaque_interface") (factReduce := fr) (interp := it) (cumul := cu) (extraOwn := eo) (lower := lo) (unify := un)
              let r' ← if late then budgeted c.name "constant" att else att
              lastTier := some r'
              if r'.status == "INTERFACE_REJECTED" then iface := some r'
              if r'.accepted then
                r := r'
                break
            -- M6 last: δ-inline Set-motive constants (Prop ≤ Set at a family argument), then retry
            if !r.accepted then
              for (fr, it, cu, lo) in [(false, false, false, false), (true, true, true, true)] do
                let r' ← processConstant genv results c (stmt := isStmt) (inferSort := c0.bodyState == "opaque_interface") (factReduce := fr) (interp := it) (cumul := cu) (extraOwn := eo)
                  (lower := lo) (delta := true)
                if r'.status != "UNSUPPORTED_FEATURE" then lastTier := some r'
                if r'.status == "INTERFACE_REJECTED" then iface := some r'
                if r'.accepted then
                  r := r'
                  break
          let castFail := r.status == "TRANSLATION_FAILED" && (r.message.startsWith "default cast annotation is not convertible" ||
            r.message.startsWith "scrutinee type is not an application of")
          let castFail := castFail || (r.status == "UNSUPPORTED_FEATURE" && r.message.startsWith "template inductive" &&
            (r.message.splitOn "instantiated at quality Prop").length > 1)
          -- δβ-inlining of erasing polymorphic definitions for constants (entry 15, last tier): the constant's
          -- type and value with those applications δβ-reduced (definitional; the audit re-derives the names
          -- and audits the row against the inlined source), when the attempts above failed
          if !r.accepted && (retry r.status || castFail) && !genv.erasingPoly.isEmpty then
            let names : Std.HashSet String := genv.erasingPoly.fold (fun acc k _ => acc.insert k) {}
            let (tyE, u1) := inlineConsts genv.erasingPoly names c.type
            let (bdE, u2) := match c.body with
              | some b => let (b', u) := inlineConsts genv.erasingPoly names b; (some b', u)
              | none => (none, {})
            let used := (u1.insertMany u2).toArray.qsort (· < ·)
            unless used.isEmpty do
              let cE := { c with type := tyE, body := bdE }
              -- (a statement's own levels are those of the inlined statement: a level that occurred only in
              -- an inlined reference's instance, e.g. `reverse_coercion@{eqtype.58}`, is no longer one; S9 audit)
              let eoE := match bdE with
                | some b => eo.filter (fun g => !(globalsOf' c).contains g || (globalsOf b (globalsOf tyE)).contains g)
                | none => eo.filter (fun g => !(globalsOf' c).contains g || (globalsOf tyE).contains g)
              for (it, cu, lo, un, pl) in [(false, false, false, false, false), (true, false, false, false, false),
                    (false, false, false, true, false), (true, false, false, true, false),
                    (false, true, true, false, false), (false, true, true, true, false),
                    (false, false, false, false, true), (true, false, false, false, true),
                    (false, true, true, false, true)] do
                let r' ← budgeted c.name "constant" <| processConstant genv results cE (stmt := isStmt)
                  (inferSort := c0.bodyState == "opaque_interface") (interp := it) (cumul := cu) (extraOwn := eoE) (lower := lo) (unify := un) (propLift := pl)
                if r'.status != "UNSUPPORTED_FEATURE" then lastTier := some r'
                if r'.accepted then
                  r := { r' with deltaInlined := used }
                  iface := none
                  break
          -- D49: unused lets removed (zeta, definitional), when a cast annotation is not convertible
          if !r.accepted && castFail then
            let (tyD, n1) := dropDeadLets c.type
            let (bdD, n2) := match c.body with
              | some b => let (b', n) := dropDeadLets b; (some b', n)
              | none => (none, 0)
            if n1 + n2 > 0 then
              let cD := { c with type := tyD, body := bdD }
              let eoD := match bdD with
                | some b => eo.filter (fun g => !(globalsOf' c).contains g || (globalsOf b (globalsOf tyD)).contains g)
                | none => eo.filter (fun g => !(globalsOf' c).contains g || (globalsOf tyD).contains g)
              for (it, cu, lo, un, pl) in [(false, false, false, false, false), (true, false, false, false, false),
                    (false, false, false, true, false), (true, false, false, true, false),
                    (false, true, true, false, false), (false, true, true, true, false),
                    (false, false, false, false, true), (true, false, false, false, true),
                    (false, true, true, false, true)] do
                let r' ← budgeted c.name "constant" <| processConstant genv results cD (stmt := isStmt)
                  (inferSort := c0.bodyState == "opaque_interface") (interp := it) (cumul := cu) (extraOwn := eoD) (lower := lo) (unify := un) (propLift := pl)
                if r'.status != "UNSUPPORTED_FEATURE" then lastTier := some r'
                if r'.accepted then
                  r := { r' with levelDiagnostics := r'.levelDiagnostics.push s!"DEAD_LET: {n1 + n2} unused let(s) removed (zeta, definitional)" }
                  iface := none
                  break
          -- (option ROCQ2LEAN_VALUE_SORT: a definition of a type declared at a larger sort is declared at its
          -- value's own sort, R2B-V, before its value is wrapped in a lift)
          if !r.accepted && !isStmt && (retry r.status) && c.body.isSome && irEndsInSort c.type && c0.bodyState != "opaque_interface" then
            if (← IO.getEnv "ROCQ2LEAN_VALUE_SORT") == some "1" then
              for it in [false, true] do
                let r' ← budgeted c.name "constant" <| processConstant genv results c (extraOwn := eo) (interp := it) (inheritSort := true)
                if r'.status != "UNSUPPORTED_FEATURE" then lastTier := some r'
                if r'.accepted then
                  r := r'
                  iface := none
                  break
          -- Last-tier local constrained universes and Type-to-Type result transport.
          -- Expand only the same independently audited transparent aliases.
          if !r.accepted && (retry r.status || castFail || r.status == "TRANSLATION_FAILED") && c0.bodyState != "opaque_interface" then
            let names : Std.HashSet String := genv.erasingPoly.fold (fun acc k _ => acc.insert k) {}
            let (tyE, u1) := inlineConsts genv.erasingPoly names c.type
            let (bdE, u2) := match c.body with
              | some b => let (b', u) := inlineConsts genv.erasingPoly names b; (some b', u)
              | none => (none, {})
            let used := (u1.insertMany u2).toArray.qsort (· < ·)
            let cE := { c with type := tyE, body := bdE }
            let eoE := match bdE with
              | some b => eo.filter (fun g => !(globalsOf' c).contains g || (globalsOf b (globalsOf tyE)).contains g)
              | none => eo.filter (fun g => !(globalsOf' c).contains g || (globalsOf tyE).contains g)
            for it in [false, true] do
              let r' ← budgeted c.name "constant" <| processConstant genv results cE
                (stmt := isStmt) (extraOwn := eoE) (polyLift := true) (interp := it)
              if r'.status != "UNSUPPORTED_FEATURE" then lastTier := some r'
              if r'.accepted then
                r := { r' with deltaInlined := used }
                iface := none
                break
          -- Computational type aliases on known constructors: source conversion
          -- precedes target universe solving, preserving the public interface.
          if genv.stmtMode && !r.accepted && !genv.computingTypes.isEmpty && (retry r.status || castFail ||
              r.status == "INTERFACE_REJECTED" || r.status == "TRANSLATION_FAILED") then
            let names : Std.HashSet String := genv.erasingPoly.fold (fun acc k _ => acc.insert k) {}
            let (tyE,u1) := inlineConsts genv.erasingPoly names c.type
            let (bdE,u2) := match c.body with
              | some b => let (b,u) := inlineConsts genv.erasingPoly names b; (some b,u)
              | none => (none,{})
            -- M50: without such a constant in the declaration nothing can be computed, `computed` is empty
            let t50 ← IO.monoMsNow
            let any50 := mentionsConst genv.computingTypes.contains tyE || (bdE.map (mentionsConst genv.computingTypes.contains)).getD false
            let (tyC,v1) := if any50 then computeSourceTypes genv.computingTypes tyE else (tyE, {})
            let (bdC,v2) := if !any50 then (bdE, {}) else match bdE with
              | some b => let (b,u) := computeSourceTypes genv.computingTypes b; (some b,u)
              | none => (none,{})
            let computed := (v1.insertMany v2).toArray.qsort (· < ·)
            if (← IO.monoMsNow) - t50 > 300 then
              let ns := genv.computingTypes.fold (fun (a : Array String) k _ => if mentionsConst (· == k) tyE || (bdE.map (mentionsConst (· == k))).getD false then a.push k else a) #[]
              IO.eprintln s!"M50 {c.name} {(← IO.monoMsNow) - t50} ms computed {computed} mentions {ns}"
            unless computed.isEmpty do
              let cC := { c with type := tyC, body := bdC }
              let eoC := match bdC with
                | some b => eo.filter (fun g => !(globalsOf' c).contains g || (globalsOf b (globalsOf tyC)).contains g)
                | none => eo.filter (fun g => !(globalsOf' c).contains g || (globalsOf tyC).contains g)
              for (it,pl,tl) in [(false,false,false),(true,false,false),(false,false,true),
                    (true,false,true),(false,true,false),(true,true,false)] do
                let r' ← budgeted c.name "constant" <| processConstant genv results cC
                  (stmt := isStmt) (extraOwn := eoC) (interp := it) (propLift := pl) (polyLift := tl)
                if r'.status != "UNSUPPORTED_FEATURE" then lastTier := some r'
                if r'.accepted then
                  r := { r' with deltaInlined := (u1.insertMany u2).toArray.qsort (· < ·), sourceComputed := computed }
                  iface := none
                  break
          -- rule P (approved): a proposition used at a type, lifted by `PULift` (last tier; only a declaration
          -- whose value is a proposition at a declared `Type`, refused otherwise at once)
          -- (speed, exact gate: coercions need a dependency reaching a lifted definition; a value lift needs a
          -- definition declared at a `Type`)
          let liftPossible := (c0.typeDeps ++ c0.bodyDeps).any genv.liftReach.contains || (!isStmt && irEndsInSort c0.type)
          if !r.accepted && c0.bodyState != "opaque_interface" && (retry r.status || castFail) && liftPossible then
            -- (with the ladder's variants: R2F-c, cumulativity, R3↓, per-occurrence coherence)
            let plain7 := [(false, false, false, false), (true, false, false, false), (false, true, false, false),
                                     (false, false, true, false), (false, false, false, true), (true, false, false, true), (false, true, true, false)]
            let withSort := !genv.facts.forceOwn.isEmpty && !isStmt && c0.bodyState != "opaque_interface" && irEndsInSort c0.type
            for ((it, cu, lo, un), rv) in (if withSort then (plain7.take 5).map (·, true) else []) ++ plain7.map (·, false) do
              let r' ← budgeted c.name "constant" <| processConstant genv results c (stmt := isStmt) (inferSort := c0.bodyState == "opaque_interface")
                (interp := it) (cumul := cu) (extraOwn := eo) (lower := lo) (unify := un) (propLift := true) (inheritSort := rv)
              if rv && r'.status == "UNSUPPORTED_FEATURE" then continue
              -- (no lift to insert, or a translation failure or exhausted budget the universe variants cannot change)
              if r'.status == "UNSUPPORTED_FEATURE" || r'.status == "TRANSLATION_FAILED" || r'.status == "RESOURCE_LIMIT" then
                if r'.status != "UNSUPPORTED_FEATURE" then lastTier := some r'
                break
              lastTier := some r'
              if r'.accepted then
                r := r'
                iface := none
                break
          -- rule P, statements (docs/PROP_LIFT.md §3.3): an unprotected statement whose codomain is a lifted type
          -- (an obligation of a proof used at `Rnat …`, `Rnat := fun_hrel …`) is stated as the proposition: the
          -- head-δ chain to the lifted definition δβ-inlined (Rocq conversion); its uses get `PULift.up`
          if !r.accepted && isStmt && c0.bodyState != "opaque_interface" && !genv.protectedNames.contains c0.name && (retry r.status) then
            if let some chain := (c.body.bind (liftChain genv.irBodies results ·)) then
              let names : Std.HashSet String := chain.foldl (·.insert ·) {}
              let (bU, _) := inlineConsts genv.irBodies names c.body.get!
              let cU := { c with body := some bU }
              for (it, cu, pl) in [(false, false, false), (true, false, false), (false, true, false), (false, false, true)] do
                let r' ← budgeted c.name "constant" <| processConstant genv results cU (stmt := true)
                  (interp := it) (cumul := cu) (extraOwn := eo) (propLift := pl)
                if r'.status != "UNSUPPORTED_FEATURE" then lastTier := some r'
                if r'.accepted then
                  r := { r' with propLiftUnfold := chain }
                  iface := none
                  break
          -- rule Q-a (docs/PHANTOM_SORT.md, approved 2026-10-15): the sort arguments of phantom checks
          -- (HB's `unify T1 T2 t1 t2 s := phantom T1 t1 → phantom T2 t2`) at the types of their values, per
          -- occurrence; levels occurring only there are no longer the declaration's (no parameter, no fact)
          if !r.accepted && (retry r.status || r.status == "INTERFACE_REJECTED") && !gone.isEmpty then
                let eoQ := eo.filter (!gone.contains ·)
                -- (with per-instance prerequisite hypotheses, P3: a proof of a phantom check, HB's `id_phant`,
                -- is a prerequisite used at a different lowered sort at each occurrence)
                -- (order from the timing data, GEL frontier: P3 587/608 successes, cu+lo 38, cu 1, it+P3 2; it, un
                -- and it+un 0/647 each — tried last, not pruned: no claim depends on the order)
                for (it, cu, lo, un, p3) in [(false, false, false, false, true), (false, true, true, false, false),
                                             (false, true, false, false, false), (true, false, false, false, true),
                                             (true, false, false, false, false), (false, false, false, true, false),
                                             (true, false, false, true, false), (false, false, true, false, true),
                                             (false, false, false, true, true)] do
                  let r' ← budgeted c.name "constant" <| processConstant genv results cQ (stmt := isStmt)
                    (inferSort := c0.bodyState == "opaque_interface") (interp := it) (cumul := cu) (extraOwn := eoQ)
                    (lower := lo) (unify := un) (hypExact := p3) (phantom := true)
                  if r'.status != "UNSUPPORTED_FEATURE" then lastTier := some r'
                  -- (speed: an exhausted budget is not changed by the next variant)
                  if r'.status == "RESOURCE_LIMIT" then break
                  if r'.accepted then
                    r := { r' with phantomLowered := gone }
                    iface := none
                    break
          -- R3G for definitions, last resort (entry 15): a failing definition is retried with the implicit levels
          -- of its references (discovery pass) as its own levels, instead of leaving those references' levels
          -- to their defaults (`refines`' relation level forced to 0 below `Set < l`; Classic `job_eqdef`'s
          -- carrier pinned to 0). Only declarations that fail without it: no accepted row, hence no dependant,
          -- changes (the reason the pass is not used in place)
          -- (not for a declaration with phantom checks: Q-a lowers those, and the constant discovery pass recursed
          -- without bound on HB's `BaseAddMagma_isAddMagma.phant_Build`, aborting a whole run — S15)
          -- (speed, entry 16: only when a failure shows the symptom it addresses, a level defaulted to 0 — no claim
          -- that existed before the tier depends on it)
          let msgs := r.message ++ ((lastTier.map (·.message)).getD "")
          let zeroDefault := (msgs.splitOn "(some 0)").length > 1 || (msgs.splitOn "argument is 0").length > 1
          if !r.accepted && !isStmt && genv.stmtMode && gone.isEmpty && zeroDefault &&
              (retry r.status || r.status == "INTERFACE_REJECTED" || r.status == "TRANSLATION_FAILED") then
            let sD ← saveState
            let dsc ← budgeted c.name "constant" <| processConstant genv results c (inferSort := c0.bodyState == "opaque_interface")
              (discover := true)
            sD.restore
            if dsc.status == "DISCOVERED" && !dsc.implicitLevels.isEmpty then
              let eoD := (eo ++ dsc.implicitLevels).toList.eraseDups.toArray
              for (it, cu, lo, p3) in [(false, false, false, false), (true, false, false, false), (false, true, true, false),
                                       (false, false, false, true)] do
                let r' ← budgeted c.name "constant" <| processConstant genv results c (inferSort := c0.bodyState == "opaque_interface")
                  (interp := it) (cumul := cu) (lower := lo) (hypExact := p3) (extraOwn := eoD)
                if r'.status != "UNSUPPORTED_FEATURE" then lastTier := some r'
                if r'.status == "RESOURCE_LIMIT" then break
                if r'.accepted then
                  r := r'
                  iface := none
                  break
          -- P3 (ITERATION_LOG entry 8): per-instance prerequisite hypotheses (no level unified across uses;
          -- duplicates collapsed after solving), when the attempts above failed
          if !r.accepted && genv.stmtMode && (retry r.status || r.status == "TRANSLATION_FAILED") then
            -- (speed, entry 14: without pending prerequisites or a fixpoint no hypothesis exists, and the first two
            -- variants are exactly earlier tiers)
            let (_, _, cPend) := blockedDeps results (c.typeDeps ++ c.bodyDeps)
            let noHyps := cPend.isEmpty && !((c.body.map termHasFix).getD false)
            for (fr, it, cu, lo) in [(false, false, false, false), (false, true, false, false), (false, false, false, true)] do
              if noHyps && !lo then continue
              let r' ← budgeted c.name "constant" <| processConstant genv results c (stmt := isStmt) (inferSort := c0.bodyState == "opaque_interface")
                (factReduce := fr) (interp := it) (cumul := cu) (extraOwn := eo) (lower := lo) (hypExact := true)
              if r'.status != "UNSUPPORTED_FEATURE" then lastTier := some r'
              if r'.accepted then
                r := r'
                iface := none
                break
          -- R2B-V last (docs/UNIVERSE_FAMILY_C.md §4): a type-valued definition declared at the sort
          -- of its value (only when every other tier failed: no accepted translation changes)
          if !r.accepted && !isStmt && genv.stmtMode && (retry r.status || r.status == "INTERFACE_REJECTED") then
            for (fr, it, cu, lo) in [(false, false, false, false), (false, true, false, false), (false, false, false, true),
                                     (false, true, false, true), (true, true, true, true)] do
              let r' ← processConstant genv results c (stmt := isStmt) (factReduce := fr) (interp := it) (cumul := cu)
                (extraOwn := eo) (lower := lo) (inheritSort := true)
              if r'.status != "UNSUPPORTED_FEATURE" then lastTier := some r'
              if r'.accepted then
                r := r'
                iface := none
                break
          -- pre-interpreted type transport last (docs/TYPE_LIFT.md): the type levels fixed at their R2F
          -- readings before elaboration, cumulative uses explicit (only when every other tier failed)
          if !r.accepted && genv.stmtMode && retry r.status then
            let r' ← budgeted c.name "constant" <| processConstant genv results c (stmt := isStmt)
              (inferSort := c0.bodyState == "opaque_interface") (interp := true) (polyLift := true) (extraOwn := eo)
              (preInterp := true)
            if r'.status != "UNSUPPORTED_FEATURE" then lastTier := some r'
            if r'.accepted then
              r := r'
              iface := none
          -- generality first (docs/COHERENCE_READINGS.md §6): a definition accepted with an own *type*
          -- level solved by typing (R2S) under coherence by construction is retried with shared levels
          -- instantiated per occurrence; the retry is kept only when it is accepted with fewer solved type
          -- levels (the same checks: it is at least as general)
          if r.accepted && !isStmt && genv.stmtMode then
            let tyLv := globalsOf c.type
            let solvedTy (x : DeclResult) := (x.bodyLevels.filter fun (m, _) => tyLv.contains m).size
            let gDep := depGlobalLevels genv (c.typeDeps ++ c.bodyDeps)
            if solvedTy r > 0 && (r.bodyLevels.any fun (m, _) => gDep.contains m) then
              let sAcc ← saveState
              let mut better := false
              for it in [false, true] do
                sBefore.restore
                let r' ← processConstant genv results c (stmt := isStmt) (inferSort := c0.bodyState == "opaque_interface")
                  (interp := it) (extraOwn := eo) (unify := true)
                if r'.accepted && solvedTy r' < solvedTy r && r'.levelDefaults ≤ r.levelDefaults then
                  r := { r' with levelDiagnostics := r'.levelDiagnostics.push s!"generality: {solvedTy r} solved type level(s) reduced to {solvedTy r'} (shared levels per occurrence)" }
                  better := true
                  break
              unless better do sAcc.restore
          r ← improve r
          if r.accepted then break
        -- a declaration that no attempt accepts keeps the diagnosis of the plain attempt without
        -- implicit levels (the earlier behaviour)
        if !r.accepted then
          r := first.getD r
          -- the last tier's diagnosis (R2⁺ + R2F-c + cumulativity + R3↓ with the bounded solver) is
          -- appended, with its solver log
          if let some lt := lastTier then
            let slog := lt.levelDiagnostics.filter (·.startsWith "solver:")
            r := { r with message := s!"{r.message} [last tier: {lt.status}: {lt.message.take 600}{if slog.isEmpty then "" else s!" {slog}"}]" }
          -- the refusal is the reason when a tier was refused only for interface protection
          if let some i := iface then
            r := { i with message := s!"{i.message} [plain attempt: {r.status}: {r.message.take 400}]" }
        if isStmt then
          let st := if r.status == "TRANSLATED_AND_CHECKED" then "STATEMENT_KERNEL_CHECKED"
            else if r.status == "PENDING_KERNEL_CHECKED" then "STATEMENT_PENDING_KERNEL_CHECKED" else r.status
          r := { r with source := c0.name, status := st,
                        targetKind := if st != r.status then "statement" else r.targetKind }
        -- B: generated statements (termination obligations, unfolding equations) are proof tasks
        for x in r.synthetic do
          if let some n := x.target then
            if x.status == "STATEMENT_KERNEL_CHECKED" || x.status == "STATEMENT_PENDING_KERNEL_CHECKED" then
              genv := { genv with leafStmt := genv.leafStmt.insert x.source (n, x.pendingHyps),
                                  leafStmtTargets := genv.leafStmtTargets.insert n }
              unless x.levelParams.isEmpty do
                genv := { genv with constGlobals := genv.constGlobals.insert n x.paramLevels }
        -- statement mode: register proof tasks (statements) and pending artifacts for later references
        if r.status == "STATEMENT_KERNEL_CHECKED" || r.status == "STATEMENT_PENDING_KERNEL_CHECKED" || r.status == "PENDING_KERNEL_CHECKED" then
          if let some n := r.target then
            if r.status == "PENDING_KERNEL_CHECKED" then
              genv := { genv with pendingDefs := genv.pendingDefs.insert c0.name (n, r.pendingHyps) }
            else
              genv := { genv with leafStmt := genv.leafStmt.insert c0.name (n, r.pendingHyps),
                                  leafStmtTargets := genv.leafStmtTargets.insert n }
            unless r.levelParams.isEmpty do
              genv := { genv with constGlobals := genv.constGlobals.insert n r.paramLevels }
            if r.polyParams > 0 then
              genv := { genv with constPoly := genv.constPoly.insert c0.name r.polyParams,
                                  polyByTarget := genv.polyByTarget.insert n r.polyParams }
        if r.ok then if let some n := r.target then
          genv := { genv with consts := genv.consts.insert c.name n,
                              constLevels := genv.constLevels.insert c.name r.levelParams.length,
                              constGlobals := if r.levelParams.isEmpty then genv.constGlobals
                                else genv.constGlobals.insert n r.paramLevels }
          if r.polyParams > 0 then
            genv := { genv with constPoly := genv.constPoly.insert c.name r.polyParams,
                                polyByTarget := genv.polyByTarget.insert n r.polyParams }
        -- R8 applies equally to checked statements and conditional definitions.
        -- Their reference universe parameters must retain the sort-level reading.
        if r.accepted || r.status == "STATEMENT_KERNEL_CHECKED" || r.status == "STATEMENT_PENDING_KERNEL_CHECKED" then
          if let some n := r.target then
            unless r.admittingLevels.isEmpty do
              genv := { genv with admitting := genv.admitting.insert n r.admittingLevels }
        pure r
      | .inductive i =>
        -- R3G for blocks: first with free reference levels as implicit parameters (more general); if
        -- the kernel rejects that (an implicit level in a field may exceed the block's sort), the
        -- R3″ translation (free reference levels at 0) as before
        -- M6: each attempt first with plain universe parameters (more general: the R2F interpretation
        -- also bakes in facts that only uses elsewhere impose, e.g. Ring_theory.ring_morph's
        -- C ≥ R from IDmorph), then with the R2F interpretation
        let ladder (i : IR.InductiveDecl) : MetaM (DeclResult × Option IndTarget) := do
          let run1 (eo : Array String) (lower : Bool) (rs : Array String := #[]) : MetaM (DeclResult × Option IndTarget) := do
            -- (per-occurrence attempts only when some level of the block is a referenced declaration's: its own
            -- levels against the dependencies' generalized levels, or implicit levels, which are such by definition)
            let depLv := depGlobalLevels genv i.typeDeps
            let shared := !eo.isEmpty || (globalsOfInd i).any depLv.contains
            -- (R3↓ tier: shared levels per occurrence first — lowered where typing lowers them, otherwise the
            -- own level — then fresh and defaulted, as before)
            if lower && shared then
              for pl in [true, false] do
                let (u, tu) ← processInductive genv results i src.rawDecls[i.name]! (extraOwn := eo) (lower := true) (plain := pl) (rsOwn := rs) (unify := true)
                if u.accepted then return (u, tu)
            let (a, ta) ← processInductive genv results i src.rawDecls[i.name]! (extraOwn := eo) (lower := lower) (plain := true) (rsOwn := rs)
            if a.accepted then return (a, ta)
            -- coherence by unification (docs/COHERENCE_READINGS.md §6) before the R2F interpretation, as plain
            -- parameters are (M6): the plain attempt with shared levels instantiated per occurrence
            if !lower && shared && (a.status == "KERNEL_REJECTED" || a.status == "UNIVERSE_REJECTED") then
              let (u, tu) ← processInductive genv results i src.rawDecls[i.name]! (extraOwn := eo) (plain := true) (rsOwn := rs) (unify := true)
              if u.accepted then return (u, tu)
            -- M32: before the full interpretation, the implicit top levels stay free
            if !lower && !eo.isEmpty then
              let (m, tm) ← processInductive { genv with topMinimal := true } results i src.rawDecls[i.name]! (extraOwn := eo) (rsOwn := rs)
              if m.accepted then return (m, tm)
            let (b, tb) ← processInductive genv results i src.rawDecls[i.name]! (extraOwn := eo) (lower := lower) (rsOwn := rs)
            if b.accepted || lower || !shared || !(b.status == "KERNEL_REJECTED" || b.status == "UNIVERSE_REJECTED") then return (b, tb)
            let (u, tu) ← processInductive genv results i src.rawDecls[i.name]! (extraOwn := eo) (rsOwn := rs) (unify := true)
            if u.accepted then return (u, tu)
            return (b, tb)
          -- (speed, entry 14: discovery only when a dependency has generalized levels — otherwise no reference
          -- level can be free; per-occurrence attempts only when the block shares a level with a reference)
          let depLv := depGlobalLevels genv i.typeDeps
          let shared := (globalsOfInd i).any depLv.contains
          let noDisc : DeclResult := { source := i.name, kind := "inductive", status := "DISCOVERED" }
          let (d0, _) ← if depLv.isEmpty then pure (noDisc, none) else processInductive genv results i src.rawDecls[i.name]! (discover := true)
          let attempt (d : DeclResult) : MetaM (DeclResult × Option IndTarget) := do
            let (r, t?) ← do
              if d.status == "DISCOVERED" && !d.implicitLevels.isEmpty then
                let (r1, t1) ← run1 d.implicitLevels false d.resultSortImplicit
                if r1.accepted then pure (r1, t1) else
                -- (R3G for fields refused by the kernel: the levels found in the arity and by R3G-F, as before)
                let (r1, t1) ← if d.fieldImplicit.isEmpty then pure (r1, t1) else
                  let ex := d.implicitLevels.filter (!d.fieldImplicit.contains ·)
                  if ex.isEmpty then run1 #[] false else run1 ex false d.resultSortImplicit
                if r1.accepted then pure (r1, t1) else
                -- (R3G-F levels refused by the kernel: the arity's implicit levels alone, as before)
                let old := d.implicitLevels.filter (!d.resultSortImplicit.contains ·)
                if !d.resultSortImplicit.isEmpty && !old.isEmpty then
                  let (r2, t2) ← run1 old false
                  if r2.accepted then pure (r2, t2) else run1 #[] false
                else run1 #[] false
              else run1 #[] false
            -- R3↓ last (reported): references in the block instantiated below its shared levels
            if r.accepted || !(r.status == "KERNEL_REJECTED" || r.status == "UNIVERSE_REJECTED") then return (r, t?)
            -- (with the discovered implicit levels first: per occurrence, a lowered field keeps them; entry 13)
            let (r2, t2) ← if d.status == "DISCOVERED" && !d.implicitLevels.isEmpty then do
                let (a, ta) ← run1 d.implicitLevels true d.resultSortImplicit
                if a.accepted then pure (a, ta) else run1 #[] true
              else run1 #[] true
            if r2.accepted then pure (r2, t2) else pure ({ r with message := s!"{r.message} [R3↓ attempt: {r2.status}: {r2.message}]" }, t?)
          let (r, t?) ← attempt d0
          -- per-occurrence discovery (entry 14), only when the plain attempts failed on a block that shares a
          -- level with a reference: classes that coherence by construction identifies with an own level (a
          -- lower carrier under `Equality.sort`) can then be named
          if r.accepted || !shared || d0.status != "DISCOVERED" ||
              !(r.status == "KERNEL_REJECTED" || r.status == "UNIVERSE_REJECTED") then return (r, t?)
          let (du, _) ← processInductive genv results i src.rawDecls[i.name]! (discover := true) (unify := true)
          let extra := du.implicitLevels.filter (!d0.implicitLevels.contains ·)
          if du.status != "DISCOVERED" || extra.isEmpty then return (r, t?)
          let d := { d0 with implicitLevels := (d0.implicitLevels ++ extra).qsort (· < ·),
                             fieldImplicit := (d0.fieldImplicit ++ extra.filter du.fieldImplicit.contains).qsort (· < ·) }
          let (r2, t2) ← attempt d
          if r2.accepted then return (r2, t2)
          return (r, t?)
        let (r,t?,familyEnv) ← match qualityFamilyPlan i with
          | .error _ => do
            let premLevels := i.typeDeps.foldl (init := (#[] : Array String)) fun acc x =>
              match genv.consts[x]? with
              | some t => if t.getRoot == `RocqPremise then acc ++ (genv.constGlobals.getD t #[]) else acc
              | none => acc
            let (r,t?) ← match (leastSortView i).filter (fun (_, ro) => !ro.any premLevels.contains) with
              | none => ladder i
              | some (j, ro) => do
                let (a, ta) ← ladder j
                if a.accepted then
                  pure ({ a with levelDiagnostics := a.levelDiagnostics ++ ro.map fun l => s!"LEAST_RESULT_SORT {levelParamName l}" }, ta)
                else ladder i
            let (r,t?) ← if r.accepted || !(r.status == "KERNEL_REJECTED" || r.status == "UNIVERSE_REJECTED") then pure (r,t?) else
              match polyLeastView i with
              | none => pure (r,t?)
              | some (j, ro) => do
                let (a, ta) ← ladder j
                if a.accepted then
                  pure ({ a with levelDiagnostics := a.levelDiagnostics ++ (if ro.isEmpty then #["LEAST_RESULT_SORT max with the fields"] else ro.map fun l => s!"LEAST_RESULT_SORT v_{l}") }, ta)
                else pure ({ r with message := s!"{r.message} [least polymorphic sort: {a.status}: {a.message.take 500}]" }, t?)
            let (r,t?) ← if r.accepted || (r.message.splitOn "nested inductive datatypes parameters cannot contain local variables").length < 2 then pure (r,t?) else
              match exView i with
              | none => pure (r,t?)
              | some (j, n) => do
                let (a, ta) ← ladder j
                if a.accepted then pure ({ a with levelDiagnostics := a.levelDiagnostics.push s!"NESTED_EXISTS_AUX {n}" }, ta)
                else pure ({ r with message := s!"{r.message} [exists as own type: {a.status}: {a.message.take 900}]" }, t?)
            pure (r,t?,genv)
          | .ok plan => processQualityFamily src genv results i plan
        genv := familyEnv
        -- δ-inlining of erasing polymorphic definitions (entry 14, last tier): the whole ladder on the
        -- block with those applications δβ-reduced (definitional; the audit re-derives both the names
        -- and the inlined source), when every attempt on the source block failed
        let (r, t?) ← if r.accepted || genv.erasingPoly.isEmpty ||
            !(r.status == "KERNEL_REJECTED" || r.status == "UNIVERSE_REJECTED") then pure (r, t?) else do
          let names : Std.HashSet String := genv.erasingPoly.fold (fun acc k _ => acc.insert k) {}
          let bodies := genv.erasingPoly
          let inl (t : IR.Term) (used : Std.HashSet String) : IR.Term × Std.HashSet String :=
            let (t', u) := inlineConsts bodies names t
            (t', used.insertMany u)
          let mut used : Std.HashSet String := {}
          let mut params := #[]
          for p in i.params do
            let (t, u) := inl p.type used
            used := u
            params := params.push { p with type := t }
          let mut bodies' := #[]
          for b in i.bodies do
            let (ty, u) := inl b.type used
            used := u
            let mut ctors := #[]
            for c in b.ctors do
              let (cty, u) := inl c.type used
              used := u
              let mut args := #[]
              for a in c.args do
                let (at', u) := inl a.type used
                used := u
                args := args.push { a with type := at' }
              ctors := ctors.push { c with type := cty, args }
            -- (primitive records: the projections' types, as the audit inlines them)
            let mut projs := #[]
            for (pn, pr, pt) in b.projs do
              let (pt', u) := inl pt used
              used := u
              projs := projs.push (pn, pr, pt')
            bodies' := bodies'.push { b with type := ty, ctors, projs }
          if used.isEmpty then pure (r, t?) else
          let (r2, t2) ← ladder { i with params, bodies := bodies' }
          let usedA := used.toArray.qsort (· < ·)
          if r2.accepted then pure ({ r2 with deltaInlined := usedA }, t2)
          else pure ({ r with message := s!"{r.message} [δ-inlined {usedA}: {r2.status}: {r2.message.take 400}]" }, t?)
        if let some t := t? then genv := { genv with inds := genv.inds.insert i.name t }
        -- Non-template inductives with generalized global levels: references obey R3 like
        -- generalized constants (the type and its constructors carry the same parameters).
        if (r.ok || r.status == "PENDING_KERNEL_CHECKED") && !r.levelParams.isEmpty then
          if let some tn := r.target then
            for n in ((genv.inds[i.name]?).map (·.types)).getD #[tn] ++ r.targetCtors.map (·.1) do
              genv := { genv with constGlobals := genv.constGlobals.insert n r.paramLevels }
              if r.polyParams > 0 then
                genv := { genv with polyByTarget := genv.polyByTarget.insert n r.polyParams }
            -- R3G-F: the type's result-sort-only levels (source) and its own R3G-F levels
            if !r.isTemplate then
              let ro := Split.resultOnlyLevels i ++ r.resultSortImplicit
              unless ro.isEmpty do genv := { genv with resultOnly := genv.resultOnly.insert tn ro }

            for (l, _) in r.templateParams do
              genv := { genv with templateLevels := genv.templateLevels.insert l }
        pure r
    -- R-CARRIER P2: the copy positions of the declaration's universe parameters, for references to it
    unless r.levelCopies.isEmpty do
      let copies := r.levelCopies.foldl (· ++ ·.2) #[]
      let mask := (r.levelParams.drop r.polyParams).toArray.map fun p => copies.any (levelParamName · == p)
      for n in (r.target.toList ++ (r.targetCtors.map (·.1)).toList) do
        genv := { genv with copyPositions := genv.copyPositions.insert n mask }
    -- R3G-F: the declaration's closure of result-sort implicit levels (its dependencies' and its own)
    let deps := match d with
      | .constant c => c.typeDeps ++ c.bodyDeps
      | .inductive i => i.typeDeps
    -- rule P gate: the declaration reaches a lifted definition
    if r.propLift.isSome || r.typeLift.isSome || r.typeLiftCoercions > 0 || deps.any genv.liftReach.contains then
      genv := { genv with liftReach := genv.liftReach.insert d.name,
                          liftTargets := (r.target.toList ++ (r.targetCtors.map (·.1)).toList).foldl (fun s n => s.insert n)
                            (genv.liftTargets.insert ``PULift) }
    let cl := r.resultSortImplicit.foldl (·.insert ·) (genv.rsOfDeps deps)
    unless cl.isEmpty do genv := { genv with rsClosure := genv.rsClosure.insert d.name cl }
    -- R3G-F applicability at references to this declaration (docs/RESULT_SORT_LEVELS.md §2): besides an
    -- inductive's source result-sort-only levels (registered above), the R3G-F levels of its dependency
    -- closure that are not levels of its own source (they reach it only through such blocks)
    if r.accepted || r.status == "STATEMENT_KERNEL_CHECKED" || r.status == "STATEMENT_PENDING_KERNEL_CHECKED" then
      let expl : Std.HashSet String := match d with
        | .constant c => globalsOf (c.body.getD (.sort .prop)) (globalsOf c.type)
        | .inductive i => (globalsOfInd i).foldl (·.insert ·) {}
      let inh := (genv.rsOfDeps deps).fold (fun acc l => if expl.contains l then acc else acc.push l) #[]
      unless inh.isEmpty do
        for n in (r.target.toList ++ (r.targetCtors.map (·.1)).toList) do
          let old := (genv.resultOnly[n]?).getD #[]
          genv := { genv with resultOnly := genv.resultOnly.insert n (old ++ inh.filter (!old.contains ·)) }
    -- D9: the statement as a global premise; references to the leaf are ordinary references to it
    let mut r := r
    if genv.globalPrem then
      let reaches := deps.any fun x => match results[x]? with | some q => q.globalPrem || q.usesPrem | none => false
      r := { r with usesPrem := reaches }
      if r.status == "STATEMENT_KERNEL_CHECKED" && r.pendingHyps.isEmpty then
        if let some (n, _) := genv.leafStmt[d.name]? then
          let ci ← getConstInfo n
          let ax := n.replacePrefix `Rocq `RocqPremise
          unless ax == n || (← getEnv).contains ax do
            let decl : Declaration := .axiomDecl { name := ax, levelParams := ci.levelParams, type := mkConst n (ci.levelParams.map Level.param), isUnsafe := false }
            match ← addChecked decl with
            | .accepted =>
              r := { r with globalPrem := true }
              genv := { genv with consts := genv.consts.insert d.name ax, constLevels := genv.constLevels.insert d.name ci.levelParams.length,
                                  leafStmtTargets := genv.leafStmtTargets.insert ax }
              if let some v := genv.constGlobals[n]? then genv := { genv with constGlobals := genv.constGlobals.insert ax v }
              if let some v := genv.polyByTarget[n]? then genv := { genv with polyByTarget := genv.polyByTarget.insert ax v }
              if let some v := genv.copyPositions[n]? then genv := { genv with copyPositions := genv.copyPositions.insert ax v }
              if let some v := genv.resultOnly[n]? then genv := { genv with resultOnly := genv.resultOnly.insert ax v }
              if let some v := genv.admitting[n]? then genv := { genv with admitting := genv.admitting.insert ax v }
            | _ => pure ()
    return (r, genv)

end Rocq2Lean
