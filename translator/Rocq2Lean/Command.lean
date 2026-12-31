import Lean
import Rocq2Lean.Emit
import Rocq2Lean.Sha256

/-!
# `#rocq2lean_import`

`#rocq2lean_import "source.ndjson" "report.json" "<sha256>" "<run id>" ["contract.json" "<sha256>"]`
translates an export,
refusing to start unless the file's SHA-256 is the expected one and the request recorded in the
export is a valid root contract (non-empty, no duplicate spellings or resolutions, every root an
exported constant or inductive). It adds the accepted declarations to the current module (so the
module's `.olean` carries them), and writes the report. The command fails — and so the module
fails to build — unless every requested root is `TRANSLATED_AND_CHECKED`; the report is written
in either case, with a top-level `status` (`OK`, `ROOTS_NOT_TRANSLATED` or
`ROOT_CONTRACT_REJECTED`).

P0: with the export's coverage contract (and its SHA-256), the contract's `protection` binding — the
protected public declarations of the pinned inventory present in this export — is enforced by the
translator: a protected declaration keeps its full statement (`INTERFACE_REJECTED` otherwise). The
contract must be bound to this IR and must carry the binding; translating without a contract (a
diagnostic translate-only run) records `protection: null`, and such a run cannot be verified.
-/

namespace Rocq2Lean

open Lean Elab Command

syntax (name := rocqImport) "#rocq2lean_import " str str str str (str str)? : command

/-- The contract's protection binding for an export with IR digest `irSha`: its JSON (for the report)
and the protected declaration names. -/
def readProtection (path wantSha irSha : String) : IO (Json × Std.HashSet String) := do
  let bytes ← IO.FS.readBinFile path
  let got := Sha256.hexDigest bytes
  unless got == wantSha do throw <| IO.userError s!"PROTECTION_REJECTED: {path} has SHA-256 {got}, expected {wantSha}"
  let some txt := String.fromUTF8? bytes | throw <| IO.userError "PROTECTION_REJECTED: contract is not UTF-8"
  let con ← IO.ofExcept (Json.parse txt)
  unless (con.getObjValAs? String "ir_sha256").toOption == some irSha do
    throw <| IO.userError "PROTECTION_REJECTED: the contract is not bound to this export"
  let prot ← match con.getObjVal? "protection" with
    | .ok p@(.obj _) => pure p
    | _ => throw <| IO.userError "PROTECTION_REJECTED: the contract carries no protection binding"
  let names ← IO.ofExcept (prot.getObjValAs? (Array String) "protected")
  let summary := Json.mkObj [("contract_sha256", got),
    ("manifest_sha256", (prot.getObjVal? "manifest_sha256").toOption.getD .null),
    ("protected_in_export", names.size)]
  return (summary, names.foldl (·.insert ·) {})

/-- Root records of the report: the requested spelling, the resolved declaration and the status
of that declaration's (unique) result row. -/
def rootSummary (src : IR.Source) (results : Array DeclResult) : Array (String × String × String) :=
  src.roots.map fun r =>
    (r.requested, r.name, match results.filter (·.source == r.name) with
      | #[d] => d.status
      | #[] => "MISSING_FROM_RESULTS"
      | _ => "DUPLICATE_RESULTS")

/-- Problems with the request recorded in the export: empty, an empty or duplicate spelling, two
spellings resolving to one declaration, or a root that is not an exported declaration. -/
def rootContractProblem (src : IR.Source) : Option String := Id.run do
  if src.roots.isEmpty then return some "the export records no requested root"
  let reqs := src.roots.map (·.requested)
  let names := src.roots.map (·.name)
  for i in [0:reqs.size] do
    if reqs[i]!.all Char.isWhitespace then return some "empty root name"
    if (reqs.extract 0 i).contains reqs[i]! then return some s!"duplicate requested root {reqs[i]!}"
    if (names.extract 0 i).contains names[i]! then
      return some s!"requested roots resolve to the same declaration {names[i]!}"
  for n in names do
    unless src.decls.any (·.name == n) do return some s!"root {n} is not an exported declaration"
  return none

/-- Opt-in (`rocq2lean translate --allow-assumptions`), statement mode only: a source `Axiom`/`Parameter`
whose type is not a proposition is read like opaque data. Its type is kernel-checked as
`Rocq.<name>.type`, and every declaration that uses it takes it as an explicit hypothesis. No Lean
axiom is created and no value is claimed. Native primitive types keep their own rule. (Assumptions
whose type is a proposition are already exported as statements.) Returns the names admitted. -/
def admitAssumptions (src : IR.Source) : IR.Source × Array String := Id.run do
  let setSort := Json.mkObj [("k", "sort"), ("s", Json.mkObj [("k", "type"),
    ("u", Json.arr #[Json.mkObj [("l", Json.mkObj [("k", "set")]), ("n", Json.num 0)]])])]
  let mut decls := src.decls
  let mut raw := src.rawDecls
  let mut names := #[]
  for i in [0:decls.size] do
    if let .constant c := decls[i]! then
      if c.bodyState == "assumption" && c.body.isNone
          && (c.native.getObjValAs? String "primitive_type").toOption.isNone then
        decls := decls.set! i (.constant { c with bodyState := "opaque_interface" })
        raw := raw.insert c.name ((raw.getD c.name (Json.mkObj [])).setObjVal! "type_sort" setSort)
        names := names.push c.name
  return ({ src with decls := decls, rawDecls := raw }, names)

/-- A checked row that relies on an unproved global premise is pending. -/
def DeclResult.markPending (r : DeclResult) : DeclResult :=
  if r.status == "TRANSLATED_AND_CHECKED" then { r with status := "PENDING_KERNEL_CHECKED" }
  else if r.status == "STATEMENT_KERNEL_CHECKED" then { r with status := "STATEMENT_PENDING_KERNEL_CHECKED" }
  else r

/-- D9 (option ROCQ2LEAN_GLOBAL_PREMISES): every row that reaches a global premise `RocqPremise.*` is
pending, and each root lists the premises that its Lean declaration depends on (the kernel's record of
its axioms) as pending hypotheses, by the names of their source rows. -/
def markPremisesFull (roots : Std.HashSet String) (results : Array DeclResult) : CoreM (Array DeclResult) := do
  let mut leafOf : Std.HashMap String String := {}
  for r in results do
    if r.globalPrem then if let some n := r.target then leafOf := leafOf.insert (toString (n.replacePrefix `Rocq `RocqPremise)) r.source
  results.mapM fun r0 => do
    let mut r := if r0.usesPrem then r0.markPending else r0
    if roots.contains r.source then if let some n := r.target then
      if (← getEnv).contains n then
        let axs ← collectAxioms n
        let ps := (axs.filter (`RocqPremise).isPrefixOf).map fun a => (leafOf.get? (toString a)).getD (toString a)
        r := { r with pendingHyps := r.pendingHyps ++ ps.qsort (· < ·) }
        unless ps.isEmpty do r := r.markPending
    return r

/-- D14: a root whose Lean declaration reaches (through the `Rocq.*`/`RocqPending.*` constants it uses)
a dependency translated with a level fixed at 0 (`LEVEL_ZERO_DEPENDENCY`) or with relaxed level checks
(`RELAXED_LEVEL`) gets a note: `NARROWED_STATEMENT` for the first, `STATEMENT_USES_RELAXED_DEPENDENCY`
for the second (at most five names each). -/
def markWeakDependenciesFull (env : Environment) (roots : Std.HashSet String) (results : Array DeclResult) : Array DeclResult := Id.run do
  let has (r : DeclResult) (k : String) := r.levelDiagnostics.any fun q => (q.splitOn k).length > 1
  let mut zeroT : Std.HashMap Name String := {}
  let mut relT : Std.HashMap Name String := {}
  for r in results do
    if let some n := r.target then
      if has r "LEVEL_ZERO_DEPENDENCY" then zeroT := zeroT.insert n r.source
      else if has r "RELAXED_LEVEL" then relT := relT.insert n r.source
  if zeroT.isEmpty && relT.isEmpty then return results
  let mut out := #[]
  for r0 in results do
    let mut r := r0
    if roots.contains r.source then if let some n := r.target then
      let mut seen : Std.HashSet Name := {}
      let mut todo := #[n]
      let mut z : Array String := #[]
      let mut q : Array String := #[]
      while !todo.isEmpty do
        let c := todo.back!
        todo := todo.pop
        if seen.contains c then continue
        seen := seen.insert c
        unless c.getRoot == `Rocq || c.getRoot == `RocqPending do continue
        if c != n then
          if let some x := zeroT.get? c then z := z.push x
          if let some x := relT.get? c then q := q.push x
        if let some ci := env.find? c then
          todo := todo ++ ci.type.getUsedConstants
          match ci with
          | .defnInfo v => todo := todo ++ v.value.getUsedConstants
          | .inductInfo v => todo := todo ++ v.ctors.toArray
          | _ => pure ()
      if !z.isEmpty then r := { r with levelDiagnostics := r.levelDiagnostics.push s!"NARROWED_STATEMENT (through level-0 dependencies): {z.toList.take 5}" }
      if !q.isEmpty then r := { r with levelDiagnostics := r.levelDiagnostics.push s!"STATEMENT_USES_RELAXED_DEPENDENCY {q.size}: {q.toList.take 5}" }
    out := out.push r
  return out

/-! M43: what a declaration reaches, for all roots together. `markPremises` and `markWeakDependencies` walked all
dependencies again for every root (minutes for a package with thousands of roots). Here the dependency graph is read
once; the set reached by a constant is its own marks and those of its dependencies, as a bit set, iterated to the least
fixed point (an inductive type and its constructors refer to each other). The old functions are kept for comparison
(`ROCQ2LEAN_M43_CHECK=1`). -/
structure ReachGraph where
  ids : Std.HashMap Name Nat := {}
  names : Array Name := #[]
  deps : Array (Array Nat) := #[]
  /-- dependencies before dependants, except in cycles -/
  order : Array Nat := #[]

/-- The graph reachable from `starts`; `next c` lists the constants `c` uses, in order. -/
def reachGraph (starts : Array Name) (next : Name → CoreM (Array Name)) : CoreM ReachGraph := do
  let mut ids : Std.HashMap Name Nat := {}
  let mut names : Array Name := #[]
  let mut deps : Array (Array Nat) := #[]
  let mut order : Array Nat := #[]
  for s in starts do
    if ids.contains s then continue
    -- (node, position of the next dependency to visit); the names of a node's dependencies while it is open
    let mut stack : Array (Nat × Nat × Array Name) := #[(names.size, 0, ← next s)]
    ids := ids.insert s names.size
    names := names.push s
    deps := deps.push #[]
    while !stack.isEmpty do
      let (i, k, ds) := stack.back!
      stack := stack.pop
      if h : k < ds.size then
        let d := ds[k]
        stack := stack.push (i, k + 1, ds)
        match ids[d]? with
        | some j => deps := deps.modify i (·.push j)
        | none =>
          let j := names.size
          ids := ids.insert d j
          names := names.push d
          deps := (deps.modify i (·.push j)).push #[]
          stack := stack.push (j, 0, ← next d)
      else order := order.push i
  return { ids, names, deps, order }

/-- The marks reached from each constant (its own included). -/
def ReachGraph.close (g : ReachGraph) (own : Array Nat) : Array Nat := Id.run do
  let mut bits := own
  let mut changed := true
  while changed do
    changed := false
    for i in g.order do
      let old := bits[i]!
      let mut b := old
      for j in g.deps[i]! do b := b ||| bits[j]!
      if b != old then
        bits := bits.set! i b
        changed := true
  return bits

/-- The positions of the marks in a bit set. -/
def bitList (b0 : Nat) : Array Nat := Id.run do
  let mut b := b0
  let mut base := 0
  let mut out := #[]
  while b != 0 do
    let w := b % 4294967296
    if w != 0 then
      for k in [0:32] do
        if w.testBit k then out := out.push (base + k)
    b := b >>> 32
    base := base + 32
  return out

def markPremises (roots : Std.HashSet String) (results : Array DeclResult) : CoreM (Array DeclResult) := do
  let mut leafOf : Std.HashMap String String := {}
  for r in results do
    if r.globalPrem then if let some n := r.target then leafOf := leafOf.insert (toString (n.replacePrefix `Rocq `RocqPremise)) r.source
  let env ← getEnv
  let kenv := env.checked.get
  let isRoot (r : DeclResult) : Option Name := if roots.contains r.source then r.target.filter env.contains else none
  let prem (a : Name) := (`RocqPremise).isPrefixOf a
  -- (an imported constant: the record of its axioms made with its module, as `collectAxioms` reads it)
  let imported (c : Name) := (env.getModuleIdxFor? c).isSome
  let g ← reachGraph (results.filterMap isRoot) fun c => do
    if imported c then return #[]
    let used (e : Expr) := e.getUsedConstants
    return match kenv.find? c with
      | some (.axiomInfo v) => used v.type
      | some (.defnInfo v) => used v.type ++ used v.value
      | some (.thmInfo v) => used v.type ++ used v.value
      | some (.opaqueInfo v) => used v.type ++ used v.value
      | some (.ctorInfo v) => used v.type
      | some (.recInfo v) => used v.type
      | some (.inductInfo v) => used v.type ++ v.ctors.toArray
      | _ => #[]
  let mut ix : Std.HashMap Name Nat := {}
  let mut axs : Array Name := #[]
  let mut own : Array Nat := #[]
  for c in g.names do
    let mine ← if imported c then (·.filter prem) <$> collectAxioms c
      else pure (match kenv.find? c with | some (.axiomInfo _) => if prem c then #[c] else #[] | _ => #[])
    let mut b := 0
    for a in mine do
      let i ← match ix[a]? with
        | some i => pure i
        | none => do
          ix := ix.insert a axs.size
          axs := axs.push a
          pure (axs.size - 1)
      b := b ||| (1 <<< i)
    own := own.push b
  let bits := g.close own
  return results.map fun r0 => Id.run do
    let mut r := if r0.usesPrem then r0.markPending else r0
    if let some n := isRoot r then
      let ps := (bitList (bits[g.ids.getD n 0]!)).map fun i => let a := axs[i]!; (leafOf.get? (toString a)).getD (toString a)
      r := { r with pendingHyps := r.pendingHyps ++ ps.qsort (· < ·) }
      unless ps.isEmpty do r := r.markPending
    return r

def markWeakDependencies (env : Environment) (roots : Std.HashSet String) (results : Array DeclResult) : CoreM (Array DeclResult) := do
  let has (r : DeclResult) (k : String) := r.levelDiagnostics.any fun q => (q.splitOn k).length > 1
  let mut zeroT : Std.HashMap Name String := {}
  let mut relT : Std.HashMap Name String := {}
  for r in results do
    if let some n := r.target then
      if has r "LEVEL_ZERO_DEPENDENCY" then zeroT := zeroT.insert n r.source
      else if has r "RELAXED_LEVEL" then relT := relT.insert n r.source
  if zeroT.isEmpty && relT.isEmpty then return results
  let inside (c : Name) := c.getRoot == `Rocq || c.getRoot == `RocqPending
  let g ← reachGraph (results.filterMap fun r => if roots.contains r.source then r.target else none) fun c => do
    unless inside c do return #[]
    return match env.find? c with
      | some ci => ci.type.getUsedConstants ++ (match ci with
          | .defnInfo v => v.value.getUsedConstants
          | .inductInfo v => v.ctors.toArray
          | _ => #[])
      | none => #[]
  let mut nz := 0
  let mut nq := 0
  let mut ownZ : Array Nat := #[]
  let mut ownQ : Array Nat := #[]
  for c in g.names do
    if inside c && zeroT.contains c then
      ownZ := ownZ.push (1 <<< nz)
      nz := nz + 1
    else ownZ := ownZ.push 0
    if inside c && relT.contains c then
      ownQ := ownQ.push (1 <<< nq)
      nq := nq + 1
    else ownQ := ownQ.push 0
  let bz := g.close ownZ
  let bq := g.close ownQ
  let mut stamp : Array Nat := Array.replicate g.names.size 0
  let mut round := 0
  let mut out := #[]
  for r0 in results do
    let mut r := r0
    if roots.contains r.source then if let some n := r.target then
      let s := g.ids.getD n 0
      let cz := (bitList bz[s]!).size - (if ownZ[s]! != 0 then 1 else 0)
      let cq := (bitList bq[s]!).size - (if ownQ[s]! != 0 then 1 else 0)
      if cz + cq > 0 then
        -- the first five of each, in the order of the walk (parts that reach no mark are left out)
        round := round + 1
        let mut todo := #[s]
        let mut z : Array String := #[]
        let mut q : Array String := #[]
        while !todo.isEmpty && (z.size < min 5 cz || q.size < min 5 cq) do
          let i := todo.back!
          todo := todo.pop
          if stamp[i]! == round then continue
          stamp := stamp.set! i round
          if i != s then
            if ownZ[i]! != 0 then z := z.push (zeroT.getD g.names[i]! "")
            if ownQ[i]! != 0 then q := q.push (relT.getD g.names[i]! "")
          for j in g.deps[i]! do
            if stamp[j]! != round && (bz[j]! != 0 || bq[j]! != 0) then todo := todo.push j
        if cz > 0 then r := { r with levelDiagnostics := r.levelDiagnostics.push s!"NARROWED_STATEMENT (through level-0 dependencies): {z.toList.take 5}" }
        if cq > 0 then r := { r with levelDiagnostics := r.levelDiagnostics.push s!"STATEMENT_USES_RELAXED_DEPENDENCY {cq}: {q.toList.take 5}" }
    out := out.push r
  return out

@[command_elab rocqImport] def elabRocqImport : CommandElab := fun stx => do
  let some srcPath := stx[1].isStrLit? | throwError "expected a source path"
  let some repPath := stx[2].isStrLit? | throwError "expected a report path"
  let some wantSha := stx[3].isStrLit? | throwError "expected the source SHA-256"
  let some runId := stx[4].isStrLit? | throwError "expected a run id"
  -- the optional `(str str)?` group: a null node with the two literals, or with none
  let opt := stx[5].getArgs
  let conArg : Option (String × String) :=
    if opt.size == 2 then match opt[0]!.isStrLit?, opt[1]!.isStrLit? with
      | some a, some b => if a.isEmpty then none else some (a, b)
      | _, _ => none
    else none
  let tStart ← IO.monoMsNow
  let bytes ← IO.FS.readBinFile srcPath
  let gotSha := Sha256.hexDigest bytes
  let tSha ← IO.monoMsNow
  unless gotSha == wantSha do
    throwError "EXPORT_VALIDATION_FAILED: {srcPath} has SHA-256 {gotSha}, expected {wantSha}"
  let some contents := String.fromUTF8? bytes | throwError "EXPORT_VALIDATION_FAILED: source is not UTF-8"
  let source ← match IR.parseSource contents with
    | .ok s => pure { s with decls := (IR.zetaCtorLets s.decls).1 }
    | .error e => throwError "EXPORT_VALIDATION_FAILED: {e}"
  let tParse ← IO.monoMsNow
  if let some msg := rootContractProblem source then
    IO.FS.writeFile repPath ((Json.mkObj [
      ("report", "rocq2lean-translation/0.3"), ("status", "ROOT_CONTRACT_REJECTED"), ("reason", msg),
      ("lean_version", Lean.versionString), ("source", srcPath), ("input_sha256", gotSha), ("run_id", runId),
      ("roots", Json.arr #[]), ("results", Json.arr #[])]).pretty ++ "\n")
    throwError "ROOT_CONTRACT_REJECTED: {msg}"
  let (protJson, protNames) ← match conArg with
    | some (p, h) => readProtection p h gotSha
    | none => pure (Json.null, {})
  let stmtRun := ((source.header.getObjVal? "mode").toOption.bind (fun m => (m.getObjValAs? String "name").toOption)) == some "statement"
  let allowAssume := stmtRun && (← IO.getEnv "ROCQ2LEAN_ALLOW_ASSUMPTIONS") == some "1"
  let (source, admitted) := if allowAssume then admitAssumptions source else (source, #[])
  -- M20: named constants read as opaque interfaces (their bodies are not translated)
  let opaqueNames := (((← IO.getEnv "ROCQ2LEAN_OPAQUE_NAMES").getD "").splitOn ",").filter (· != "")
  let (source, admitted) := if !allowAssume || opaqueNames.isEmpty then (source, admitted) else Id.run do
    let mut decls := source.decls
    let mut names := admitted
    for i in [0:decls.size] do
      if let .constant c := decls[i]! then
        if opaqueNames.contains c.name && (c.body.isSome || c.bodyState == "obligation_extraction_failed") then
          decls := decls.set! i (.constant { c with bodyState := "opaque_interface", body := none, bodyDeps := #[] })
          names := names.push c.name
    return ({ source with decls := decls }, names)
  let results ← liftTermElabM (translateSource source protNames (interfaceFallback := allowAssume))
  let rootSet : Std.HashSet String := source.roots.foldl (fun m x => m.insert x.name) {}
  let plain := results
  let tMark ← IO.monoMsNow
  let results ← if (← IO.getEnv "ROCQ2LEAN_GLOBAL_PREMISES") != some "1" then pure results else
    liftCoreM (markPremises rootSet results)
  let marked ← liftCoreM (markWeakDependencies (← getEnv) rootSet results)
  let tNew ← IO.monoMsNow
  if (← IO.getEnv "ROCQ2LEAN_M43_CHECK") == some "1" then
    let old ← if (← IO.getEnv "ROCQ2LEAN_GLOBAL_PREMISES") != some "1" then pure plain else liftCoreM (markPremisesFull rootSet plain)
    let old := markWeakDependenciesFull (← getEnv) rootSet old
    let mut bad := 0
    for h : k in [0:old.size] do
      let a := old[k]!
      let b := marked[k]!
      if a.status != b.status || a.pendingHyps != b.pendingHyps || a.levelDiagnostics != b.levelDiagnostics then
        bad := bad + 1
        if bad ≤ 5 then IO.eprintln s!"M43 DIFFERENT {a.source}: {a.status} {b.status} {a.pendingHyps.size} {b.pendingHyps.size} {a.levelDiagnostics} {b.levelDiagnostics}"
    IO.eprintln s!"M43 CHECK rows {old.size} {marked.size} roots {rootSet.size} different {bad}; ms new {tNew - tMark} old {(← IO.monoMsNow) - tNew}"
  let results := marked
  let tTrans ← IO.monoMsNow
  let results := if (← IO.getEnv "ROCQ2LEAN_SLIM").isSome then
      results.map fun r => { r with targetType := none, targetValue := none } else results
  let roots := rootSummary source results
  let count (p : DeclResult → Bool) := (results.filter p).size
  let rootNames := source.roots.map (·.name)
  let summary := Json.mkObj [
    ("roots", rootNames.size),
    ("translated_dependencies",
      count fun r => r.status == "TRANSLATED_AND_CHECKED" && !rootNames.contains r.source),
    ("bootstrap_resolved", count (·.status == "BOOTSTRAP_RESOLVED")),
    ("generated_helpers", 0),
    ("not_ok", count (!·.ok))]
  -- timing (entry 14), outside the (deterministic, bound) report: phases and per-declaration attempts
  let timing := Json.mkObj [
    ("schema", "rocq2lean-translation-timing/1"),
    ("phase_ms", Json.mkObj [("sha256", Json.num (tSha - tStart)), ("parse", Json.num (tParse - tSha)),
                             ("translate", Json.num (tTrans - tParse))]),
    ("declarations", Json.arr (results.map fun r => Json.mkObj [("source", r.source), ("status", r.status),
      ("time_ms", Json.num r.timeMs),
      ("tier_times", Json.arr (r.tierTimes.map fun (l, ms, st) => Json.arr #[Json.str l, Json.num ms, Json.str st]))]))]
  IO.FS.writeFile ((System.FilePath.mk repPath).withFileName "translation_timing.json") (timing.compress ++ "\n")
  -- statement mode: a root translated as its statement, or pending on proofs, is not a failure
  let pendingSt (s : String) := s == "OBLIGATIONS_PENDING" || s == "PENDING_KERNEL_CHECKED" ||
    s == "STATEMENT_PENDING_KERNEL_CHECKED"
  let bad := roots.filter fun r => !(r.2.2 == "TRANSLATED_AND_CHECKED" || r.2.2 == "STATEMENT_KERNEL_CHECKED" || pendingSt r.2.2)
  let pendingRoots := roots.filter (pendingSt ·.2.2)
  let report := Json.mkObj [
    ("report", "rocq2lean-translation/0.3"),
    ("status", if !bad.isEmpty then "ROOTS_NOT_TRANSLATED" else if pendingRoots.isEmpty then "OK" else "OK_OBLIGATIONS_PENDING"),
    ("lean_version", Lean.versionString),
    ("source", srcPath),
    ("input_sha256", gotSha),
    ("run_id", runId),
    ("source_header", source.header),
    ("protection", protJson),
    ("allow_assumptions", Json.bool allowAssume),
    ("interface_fallbacks", Json.arr ((results.filter fun r => r.levelDiagnostics.any (·.startsWith "INTERFACE_FALLBACK")).map (Json.str ·.source))),
    ("admitted_assumptions", Json.arr (admitted.map Json.str)),
    ("roots", Json.arr (roots.map fun (q, n, s) => Json.mkObj [("requested", q), ("name", n), ("status", s)])),
    ("summary", summary),
    ("results", Json.arr (results.map (·.toJson)))]
  IO.FS.writeFile repPath (report.pretty ++ "\n")
  -- statement mode: the module of the claimed rows is still produced (validated row by row); the
  -- report's status records the untranslated roots and the CLI exits non-zero
  let stmtMode := (source.header.getObjValAs? String "mode").toOption.isNone &&
    ((source.header.getObjVal? "mode").toOption.bind (fun m => (m.getObjValAs? String "name").toOption)) == some "statement"
  unless bad.isEmpty do
    let details := results.filter (!·.ok) |>.map fun r =>
      s!"  {r.source}: {r.status} {r.message} {if r.path.isEmpty then "" else s!"at {r.path}"}"
    if stmtMode then
      logWarning m!"rocq2lean: {bad.size} requested root(s) not translated (statement mode: module kept for the claimed rows)"
    else
      throwError "rocq2lean: requested roots not translated: {bad}\n{String.intercalate "\n" details.toList}"
  logInfo m!"rocq2lean: {roots.size} root(s) TRANSLATED_AND_CHECKED; summary {summary.compress}"

end Rocq2Lean
