"""Result of the translation, package by package, and the comparison with the reference in mathcomp/data/reference.
usage: compare.py [package ...]       (without arguments: every package translated so far)
Writes work/results.tsv: package, Rocq name, Lean name, status, marks."""
import collections, json, lzma, sys
from common import DATA, PACKAGES, PASSED, WORK, targets


def result(pkg):
    plan = WORK / "results" / f"{pkg}.parts"
    out = {}
    for i in range(1, int(plan.read_text()) + 1 if plan.exists() else 1):
        f = WORK / "results" / f"MC_{pkg}_{i}.json"
        if not f.exists():
            return None
        out.update(json.loads(f.read_text())["declarations"])
    return out or None


def reference(pkg):
    f = DATA / "reference" / f"{pkg}.tsv.xz"
    if not f.exists():
        return {}
    rows = (l.rstrip("\n").split("\t") for l in lzma.open(f, "rt", encoding="utf-8"))
    return {r[0]: (r[1], r[2]) for r in rows}


ok, table, bad = True, [], []
print(f"{'package':14}{'targets':>9}{'passed':>9}{'narrowed':>10}{'relaxed':>9}   reference")
total = collections.Counter()
for pkg in sys.argv[1:] or PACKAGES:
    got = result(pkg)
    if got is None:
        if len(sys.argv) > 1:
            print(f"{pkg:14}not translated yet")
            ok = False
        continue
    T, ref = targets(pkg), reference(pkg)
    n = collections.Counter(targets=len(T))
    for x in T:
        r = got.get(x) or {"status": "MISSING", "marks": [], "lean": ""}
        n["passed"] += r["status"] in PASSED
        n["narrowed"] += any(m.startswith("NARROWED") for m in r["marks"])
        n["relaxed"] += any(m.startswith("RELAXED") for m in r["marks"])
        if r["status"] not in PASSED:
            bad.append((x, r["status"], r.get("message", "")))
        if ref and (r["status"], ",".join(r["marks"])) != ref.get(x):
            n["different"] += 1
        table.append((pkg, x, r["lean"] or "", r["status"], ",".join(r["marks"])))
    total += n
    note = "no reference" if not ref else "same" if not n["different"] else f"{n['different']} with another status or mark"
    print(f"{pkg:14}{n['targets']:>9}{n['passed']:>9}{n['narrowed']:>10}{n['relaxed']:>9}   {note}")
print(f"{'total':14}{total['targets']:>9}{total['passed']:>9}{total['narrowed']:>10}{total['relaxed']:>9}")
(WORK / "results.tsv").write_text("".join("\t".join(r) + "\n" for r in table), encoding="utf-8")
for x, s, m in bad[:20]:
    print("not passed:", x, s, m[:200])
print("list of all targets:", WORK / "results.tsv")
sys.exit(0 if ok and not bad else 1)
