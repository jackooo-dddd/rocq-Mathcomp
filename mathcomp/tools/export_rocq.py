"""Export MathComp from its compiled Rocq files (instead of using the export that comes with this repository).
usage: export_rocq.py [-j N] [package ...]     (without packages: all twelve)

Needs the opam switch `rocq930-mc` (translator/scripts/setup-switch-mc). The declarations of one Rocq file are exported
together, N files at a time (default 4). Finished files are not exported again. The result is
work/export/<name>.ndjson; <name> is `mathcomp`, or the packages joined with `-`."""
import argparse, concurrent.futures, hashlib, json, pathlib, re, resource, signal, subprocess, sys
from common import DEPS, KEY, PACKAGES, STATE, TRANSLATOR, WORK, log, os, targets

SWITCH = "rocq930-mc"
EXPORTER = TRANSLATOR / "rocq/exporter"
SIZE = 1000                         # at most this many declarations in one export


def opam_env():
    base = dict(os.environ, PATH=f"{pathlib.Path.home()}/.local/bin:" + os.environ.get("PATH", ""))
    p = subprocess.run(["opam", "exec", f"--switch={SWITCH}", "--", "env", "-0"], capture_output=True, env=base)
    if p.returncode:
        sys.exit(f"opam switch {SWITCH} not found; see translator/scripts/setup-switch-mc\n{p.stderr.decode()[-500:]}")
    env = dict(x.split("=", 1) for x in p.stdout.decode().split("\0") if "=" in x)
    env.update(OCAMLRUNPARAM="o=40",                              # less memory
               ROCQ2LEAN_OPAQUE_DATA_MAX_NODES="200000",          # content closed with Qed: at most this size,
               ROCQ2LEAN_OPAQUE_DATA_SECONDS="60",                # and this time to prepare it; otherwise its statement
               ROCQ2LEAN_OPAQUE_DATA_INTERFACE_NAMES="mathcomp.field.fieldext.irredp_FAdjoin")   # needs over 16 GB
    return env


def file_of(name):
    return name.split("/")[0] if "/" in name else name.rsplit(".", 1)[0]


def big_stack():
    resource.setrlimit(resource.RLIMIT_STACK, (resource.RLIM_INFINITY, resource.RLIM_INFINITY))


def export(env, module, names, d):
    """One export; names that Rocq cannot refer to are left out and reported. A failing group is halved."""
    done = d / "names.json"
    if done.exists() and json.loads(done.read_text())["asked"] == names:
        return [d], json.loads(done.read_text())["missing"]
    d.mkdir(parents=True, exist_ok=True)
    out, blockers, missing, left = d / "source.ndjson", d / "source.ndjson.blockers.json", {}, list(names)
    while left:
        blockers.unlink(missing_ok=True)
        (d / "Export.v").write_text("From Rocq2LeanExport Require Import Loader.\n" + f"Require {module}.\n"
                                    + f'Rocq2Lean ExportStatements "{out}" {" ".join(x.replace("/", ".") for x in left)}.\n')
        p = subprocess.run(["rocq", "compile", "-I", str(EXPORTER / "src"), "-Q", str(EXPORTER / "theories"), "Rocq2LeanExport",
                            "Export.v"], cwd=d, env=env, capture_output=True, text=True, preexec_fn=big_stack)
        text = p.stdout + p.stderr
        (d / "export.log").write_text(text)
        if p.returncode == 0:
            break
        dotted = {x.replace("/", "."): x for x in left}
        if blockers.exists():
            b = json.loads(blockers.read_text())
            gone = {dotted[r["requested"]]: b["reason"] for r in b["roots"] if r["requested"] in dotted}
        else:
            m = re.search(r"The reference (\S+?)\.?\s+was\s+not\s+found", text)
            gone = {dotted[m[1]]: "not found"} if m and m[1] in dotted else {}
        if not gone:
            if p.returncode < 0:
                sys.exit(f"{module}: the export was stopped by signal {-p.returncode} (not enough memory?); start it again with a smaller -j")
            if len(left) == 1:
                gone = {left[0]: text[-300:]}
            else:
                h = len(left) // 2
                a, b = export(env, module, left[:h], d / "a"), export(env, module, left[h:], d / "b")
                return a[0] + b[0], {**missing, **a[1], **b[1]}
        missing.update(gone)
        left = [x for x in left if x not in gone]
    done.write_text(json.dumps({"asked": names, "missing": missing}))
    return ([d] if left else []), missing


def merge(dirs, out):
    """One export from many. A declaration found in several with different content keeps the one with the most content;
    a relation between two levels is kept if it holds in every export that has both."""
    rank = {b"statement_only": 1, b"opaque_present": 2, b"transparent": 3}
    row, order, head, roots, libraries, has, relations = {}, [], None, {}, {}, {}, {}
    for n, d in enumerate(dirs):
        with open(d / "source.ndjson", "rb") as f:
            h, r, l, u, facts = (json.loads(next(f)) for _ in range(5))
            head = head or h
            roots.update((x["name"], x) for x in r["roots"])
            libraries.update((x["dirpath"], x) for x in l["libraries"])
            for x in facts["levels"]:
                has.setdefault(x, set()).add(n)
            for x in facts["relations"]:
                relations.setdefault((x["l"], x["r"]), {})[n] = x["rel"]
            source, at = facts["source"], f.tell()
            f.seek(at)
            while line := f.readline():
                if m := KEY.match(line):
                    s = STATE.search(line)
                    k = rank.get(s[1], 0) if s else 0
                    if m[2] not in row:
                        order.append(m[2])
                    if m[2] not in row or k > row[m[2]][0]:
                        q = DEPS.search(line)
                        uses = [x for v in json.loads(q[1]).values() if isinstance(v, list) for x in v if isinstance(x, str)] if q else []
                        row[m[2]] = (k, d, at, len(line), uses)
                at = f.tell()
    has["Set"] = set(range(len(dirs)))
    empty = set()
    facts = [{"l": a, "rel": "lt" if all(x == "lt" for x in v.values()) else "le", "r": b} for (a, b), v in relations.items()
             if len(v) >= len(has.get(a, empty) & has.get(b, empty))]
    key = {json.loads(b'"' + k + b'"'): k for k in row}
    done, sorted_rows = set(), []
    for k in order:                                    # every declaration after what it uses
        stack = [(k, False)]
        while stack:
            x, ready = stack.pop()
            if x in done:
                continue
            if ready:
                done.add(x)
                sorted_rows.append(x)
                continue
            stack.append((x, True))
            stack += [(key[y], False) for y in row[x][4] if y in key and key[y] not in done and key[y] != x]
    dump = lambda x: (json.dumps(x, ensure_ascii=False, separators=(",", ":")) + "\n").encode()
    files = {d: open(d / "source.ndjson", "rb") for d in dirs}
    tmp = out.with_suffix(".tmp")
    with open(tmp, "wb") as o:
        for x in (head, {"kind": "roots", "roots": list(roots.values())}, {"kind": "libraries", "libraries": list(libraries.values())},
                  {"kind": "universes", "levels": [], "constraints": []},
                  {"kind": "universe_facts", "levels": [x for x in has if x != "Set"], "relations": facts, "source": source}):
            o.write(dump(x))
        for x in sorted_rows:
            _, d, at, size, _ = row[x]
            files[d].seek(at)
            o.write(files[d].read(size))
        o.write(dump({"kind": "footer", "declarations": len(sorted_rows)}))
    os.replace(tmp, out)
    log(f"{out}: {len(sorted_rows)} declarations")


def main():
    a = argparse.ArgumentParser()
    a.add_argument("-j", type=int, default=4)
    a.add_argument("packages", nargs="*")
    a = a.parse_args()
    if bad := [p for p in a.packages if p not in PACKAGES]:
        sys.exit(f"unknown package {bad[0]}; the packages are: {' '.join(PACKAGES)}")
    pkgs = [p for p in PACKAGES if p in a.packages] or list(PACKAGES)
    env = opam_env()
    if subprocess.run(["make", "-C", str(EXPORTER)], env=env, stdout=subprocess.DEVNULL).returncode:
        sys.exit("the exporter plugin does not compile")
    jobs = []
    for pkg in pkgs:
        by_file = {}
        for x in targets(pkg):
            by_file.setdefault(file_of(x), []).append(x)
        for f, names in by_file.items():
            for i in range(0, len(names), SIZE):
                jobs.append((f, names[i:i + SIZE], WORK / "export" / pkg / f"{f.removeprefix('mathcomp.')}_{i // SIZE}"))
    log(f"{len(jobs)} exports, {a.j} at a time")
    dirs, missing = [], {}
    with concurrent.futures.ThreadPoolExecutor(a.j) as ex:
        for i, (d, m) in enumerate(ex.map(lambda j: export(env, *j), jobs), 1):
            dirs += d
            missing.update(m)
            log(f"{i} of {len(jobs)}: {jobs[i - 1][0]}")
    for x, why in missing.items():
        log("not exported:", x, why)
    merge(dirs, WORK / "export" / (("mathcomp" if len(pkgs) == len(PACKAGES) else "-".join(pkgs)) + ".ndjson"))


main()
