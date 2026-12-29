import Lake
open Lake DSL

package rocq2lean_pilot where
  moreLeanArgs := #["-j", "4"]
  leanOptions := #[⟨`autoImplicit, false⟩]

/-- Translator library: IR reader, translation, kernel insertion, audits. -/
@[default_target]
lean_lib Rocq2Lean where
  -- speed: the translator runs as native code (`--load-dynlib`), not in the IR interpreter;
  -- the same program, still checked by the kernel and the independent audit
  precompileModules := true
