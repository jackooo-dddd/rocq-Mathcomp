"""Translate MathComp packages to Lean.
usage: translate.py [package ...]      (without arguments: all twelve)

Every package becomes one or several Lean modules `MC_<package>_<part>` in work/lean. A module imports the modules before
it, so each declaration is translated once. A finished module is never translated again: after an interruption the same
command goes on with the next one."""
import hashlib, json, os, subprocess, sys, time
from common import *

SETTINGS = {
    "ROCQ2LEAN_ALLOW_ASSUMPTIONS": "1",      # axioms and parameters of the source become explicit assumptions
    "ROCQ2LEAN_GLOBAL_PREMISES": "1",        # an unproved statement is declared once (RocqPremise.*)
    "ROCQ2LEAN_VALUE_SORT": "1",             # a type abbreviation is declared at the level of its value
    "ROCQ2LEAN_SLIM": "1",                   # short reports
    "ROCQ2LEAN_LAYER_SAVE": "1", "ROCQ2LEAN_LAYER_REUSE": "1",      # modules build on each other
    "ROCQ2LEAN_UNSPLIT_LEVELS": "none",      # no level is named by hand
    # time for one declaration in seconds: first pass; second pass for those the first did not suffice for
    "ROCQ2LEAN_DECL_SECONDS": "20", "ROCQ2LEAN_DEP_SECONDS": "20", "ROCQ2LEAN_DEP_RELAX_SECONDS": "20",
    "ROCQ2LEAN_LONG_SECONDS": "400",
    # work limits of single steps (thousands of Lean heartbeats; KERNEL_FIRST: thousands of kernel steps)
    "ROCQ2LEAN_ROOT_STEPS": "1", "ROCQ2LEAN_KERNEL_FIRST": "2000", "ROCQ2LEAN_UL_HB": "60000",
    "ROCQ2LEAN_SOLVE_HB": "50000", "ROCQ2LEAN_COERCEALL_HB": "10000", "ROCQ2LEAN_COERCE_HB": "5000",
    "ROCQ2LEAN_LEVELCHECK_HB": "5000", "ROCQ2LEAN_HYPEQ_HB": "1000",
}


def summary_file(module):
    return WORK / "results" / f"{module}.json"


def finished(module):
    return summary_file(module).exists() and (LEAN_DIR / f"{module}.olean").exists()


def modules_of(pkg):
    plan = WORK / "results" / f"{pkg}.parts"
    n = int(plan.read_text()) if plan.exists() else 0
    return [f"MC_{pkg}_{i}" for i in range(1, n + 1)]


def split(e, pkg, imports, only, rows):
    """The parts of a package: its goals in the order of the export, a new part after `rows` new declarations."""
    part = e.closure(targets(pkg), only)
    here = {e.names[i] for i in part}
    goals = {r["name"] for r in e.roots if r["name"] in here}
    known = set()
    if rows:
        for m in imports:
            known |= {k for k, v in json.loads(summary_file(m).read_text())["declarations"].items() if v["status"] in PASSED}
    out, cur, n = [], [], 0
    for i in part:
        x = e.names[i]
        n += x not in known
        if x in goals:
            cur.append(x)
        if rows and n >= rows and cur:
            out.append(cur)
            cur, n = [], 0
    if cur:
        out.append(cur)
    return out


def translate(e, only, module, goals, imports):
    run = WORK / "runs" / module
    run.mkdir(parents=True, exist_ok=True)
    src, report, progress = run / "source.ndjson", run / "translation_report.json", run / "progress.log"
    for f in (report, progress, LEAN_DIR / f"{module}.olean"):
        f.unlink(missing_ok=True)
    e.write(src, e.closure(goals, only), only)
    h = hashlib.sha256()
    with open(src, "rb") as f:
        while block := f.read(1 << 24):
            h.update(block)
    (LEAN_DIR / f"{module}.lean").write_text(
        "import Rocq2Lean\n" + "".join(f"import {m}\n" for m in imports) + "set_option maxHeartbeats 4000000\n"
        + f'#rocq2lean_import "{src}" "{report}" "{h.hexdigest()}" "big8"\n')
    env = lean_env()
    env.update(SETTINGS, ROCQ2LEAN_PROGRESS=str(progress), ROCQ2LEAN_OPAQUE_NAMES=",".join(sorted(only)))
    tmp = LEAN_DIR / f"{module}.olean.tmp"
    cmd = (f'LEAN_PATH="$LEAN_PATH:{LEAN_DIR}" exec lean --root="{LEAN_DIR}" -o "{tmp}" --plugin="{plugin()}" '
           f'"{LEAN_DIR / module}.lean"')
    t, seen, peak = time.time(), 0, 0
    with open(run / "output.log", "w") as o:
        p = subprocess.Popen(["lake", "-d", str(TRANSLATOR), "env", "bash", "-c", cmd], env=env, stdout=o,
                             stderr=subprocess.STDOUT, start_new_session=True)
        while p.poll() is None:
            try:
                time.sleep(1)
            except KeyboardInterrupt:
                os.killpg(p.pid, 15)
                sys.exit("interrupted")
            rss = subprocess.run(["ps", "-o", "rss=", "--sid", str(p.pid)], capture_output=True, text=True).stdout
            peak = max(peak, sum(map(int, rss.split())))
            if time.time() - seen > 60 and progress.exists():
                seen = time.time()
                lines = progress.read_text().splitlines()
                if lines:
                    log(f"  {module}: {len(lines)} declarations, now {lines[-1].split(' ', 2)[-1]}")
    if not report.exists() or not tmp.exists():
        sys.exit(f"{module}: the translation stopped (exit status {p.returncode}); see {run / 'output.log'}\n"
                 "If the memory was not enough, free some and start the same command again.")
    rep = json.loads(report.read_text())
    decls = {r["source"]: {
        "lean": r.get("target"), "status": r["status"], "levels": len(r.get("level_params") or []),
        "marks": sorted({q.split(":")[0].split(" ")[0] for q in r.get("universe_diagnostics") or [] if q.startswith(("NARROWED", "RELAXED"))}),
        **({} if r["status"] in PASSED else {"message": (r.get("message") or "")[:700]})} for r in rep["results"]}
    failed = [r["name"] for r in rep["roots"] if r["status"] not in PASSED]
    if os.environ.get("KEEP_REPORTS") != "1":
        report.unlink()
    src.unlink()
    os.replace(tmp, LEAN_DIR / f"{module}.olean")
    s = summary_file(module)
    s.with_suffix(".tmp").write_text(json.dumps({"seconds": round(time.time() - t), "memory_gb": round(peak / 2**20, 1),
                                                 "goals": len(rep["roots"]), "failed": failed, "declarations": decls}))
    os.replace(s.with_suffix(".tmp"), s)
    log(f"{module} done: {round(time.time() - t)} s, memory {peak / 2**20:.1f} GB, goals {len(rep['roots'])}, not passed {len(failed)}")


def main():
    asked = sys.argv[1:] or list(PACKAGES)
    if bad := [p for p in asked if p not in PACKAGES]:
        sys.exit(f"unknown package {bad[0]}; the packages are: {' '.join(PACKAGES)}")
    todo = [p for p in PACKAGES if p in asked or any(p in PACKAGES[q][0] for q in asked)]
    plugin()
    LEAN_DIR.mkdir(parents=True, exist_ok=True)
    (WORK / "results").mkdir(exist_ok=True)
    e = None
    for pkg in todo:
        mods = modules_of(pkg)
        if mods and all(map(finished, mods)):
            log(pkg, "already translated")
            continue
        if e is None:
            log("reading the export")
            e = Export(EXPORT)
            only = set((WORK / "statement-only.txt").read_text(encoding="utf-8").split("\n")) - {""}
        before, rows = PACKAGES[pkg]
        imports = [m for q in before for m in modules_of(q)]
        parts = split(e, pkg, imports, only, rows)
        (WORK / "results" / f"{pkg}.parts").write_text(str(len(parts)))
        log(f"{pkg}: {len(targets(pkg))} targets, {len(parts)} part(s)")
        for i, goals in enumerate(parts, 1):
            m = f"MC_{pkg}_{i}"
            if not finished(m):
                translate(e, only, m, goals, imports)
            imports.append(m)


main()
