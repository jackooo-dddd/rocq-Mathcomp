"""Shared by the scripts of this directory: paths, the list of packages, reading an export."""
import json, os, pathlib, re, subprocess, sys, time

REPO = pathlib.Path(__file__).resolve().parents[2]
TRANSLATOR = REPO / "translator"
DATA = REPO / "mathcomp" / "data"
WORK = pathlib.Path(os.environ.get("MATHCOMP_WORK", REPO / "work")).resolve()
LEAN_DIR = WORK / "lean"          # all translated modules
EXPORT = WORK / "mathcomp-export.ndjson"

# Order of translation. `imports`: the packages whose translated modules are imported.
# `rows`: a package with more new declarations than this is translated in several parts.
FIRST = ["boot", "order", "finite_group", "algebra"]
MIDDLE = ["bigenough", "finmap", "zify", "classical", "reals"]
PACKAGES = {
    "boot": ([], None), "order": (FIRST[:1], None), "finite_group": (FIRST[:2], None), "algebra": (FIRST[:3], 4000),
    "bigenough": (FIRST, None), "finmap": (FIRST + MIDDLE[:1], None), "zify": (FIRST + MIDDLE[:2], None),
    "classical": (FIRST + MIDDLE[:3], None), "reals": (FIRST + MIDDLE[:4], None), "analysis": (FIRST + MIDDLE, 2500),
    "solvable": (FIRST, None), "field": (FIRST + ["solvable"], 2500),
}
PASSED = {"BOOTSTRAP_RESOLVED", "TRANSLATED_AND_CHECKED", "STATEMENT_KERNEL_CHECKED",
          "PENDING_KERNEL_CHECKED", "STATEMENT_PENDING_KERNEL_CHECKED"}


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


def targets(pkg):
    return [x for x in (DATA / "targets" / f"{pkg}.txt").read_text(encoding="utf-8").split("\n") if x]


def owner(name):
    """The source declaration that `name` was generated from (itself, if it is one)."""
    return name.split("__rocq2lean_")[0]


KEY = re.compile(rb'^\{"kind":"(constant|inductive)","name":"((?:[^"\\]|\\.)*)"')
STATE = re.compile(rb'"body_state":"([a-z_]*)"')
DEPS = re.compile(rb'"deps":(\{(?:[^{}]|\{[^{}]*\})*\})')
LEVEL = re.compile(rb'\{"k":"global","n":"([^"]+)"\}')


class Export:
    """An export file: five header lines, one line for each declaration (after everything it uses), a footer.
    Only the positions and the dependencies are kept in memory."""

    def __init__(self, path):
        self.path = pathlib.Path(path)
        self.head, self.names, self.kinds, self.states, self.deps, self.type_deps = [], [], [], [], [], []
        self.pos, self.size = [], []
        at = 0
        with open(self.path, "rb") as f:
            for i, line in enumerate(f):
                if i < 5:
                    self.head.append(line)
                elif m := KEY.match(line):
                    s = STATE.search(line)
                    d = DEPS.search(line)
                    d = json.loads(d[1]) if d else {}
                    every = [x for v in d.values() if isinstance(v, list) for x in v if isinstance(x, str)]
                    self.names.append(json.loads(b'"' + m[2] + b'"'))
                    self.kinds.append(m[1].decode())
                    self.states.append(s[1].decode() if s else "")
                    self.deps.append(every)
                    self.type_deps.append([x for x in d.get("type", []) if isinstance(x, str)])
                    self.pos.append(at)
                    self.size.append(len(line))
                at += len(line)
        if len(self.head) < 5 or not line.startswith(b'{"kind":"footer"') and b'"kind": "footer"' not in line[:40]:
            sys.exit(f"{self.path}: incomplete export")
        self.index = {n: i for i, n in enumerate(self.names)}
        self.children = {}
        for i, n in enumerate(self.names):
            if owner(n) != n:
                self.children.setdefault(owner(n), []).append(i)
        self.roots = json.loads(self.head[1])["roots"]

    def closure(self, wanted, statement_only):
        """The rows needed for `wanted`: everything they use, and the obligations generated for them. A declaration in
        `statement_only` is translated through its statement: what only its content uses is left out."""
        named = {x for n in statement_only if n in self.index for x in self.type_deps[self.index[n]]}
        gone = {i for n in statement_only for i in self.children.get(n, []) if self.names[i] not in named}
        keep, stack = set(), [self.index[n] for n in wanted if n in self.index]
        while stack:
            i = stack.pop()
            if i in keep or i in gone:
                continue
            keep.add(i)
            n = self.names[i]
            uses = self.type_deps[i] if n in statement_only else self.deps[i]
            stack += [self.index[d] for d in uses if d in self.index]
            stack += self.children.get(n, [])
        return sorted(keep)

    def write(self, out, rows, statement_only):
        """Write the rows `rows` as an export of their own."""
        kept = {self.names[i] for i in rows}
        used = {b"Set"}
        body = pathlib.Path(str(out) + ".rows")
        with open(self.path, "rb") as f, open(body, "wb") as o:
            for i in rows:
                f.seek(self.pos[i])
                line = f.read(self.size[i])
                if self.names[i] in statement_only:
                    d = json.loads(line)
                    if isinstance(d.get("deps"), dict):
                        d["deps"] = {k: (v if k == "type" else []) for k, v in d["deps"].items()}
                    line = (json.dumps(d, ensure_ascii=False, separators=(",", ":")) + "\n").encode()
                used.update(LEVEL.findall(line))
                o.write(line)
        used = {x.decode() for x in used}
        dump = lambda x: json.dumps(x, ensure_ascii=False, separators=(",", ":")) + "\n"
        roots = json.loads(self.head[1])
        roots["roots"] = [r for r in roots["roots"] if r.get("name") in kept]
        universes = json.loads(self.head[3])
        universes["levels"], universes["constraints"] = [], []
        facts = json.loads(self.head[4])
        facts["levels"] = [x for x in facts["levels"] if x in used]
        facts["relations"] = [r for r in facts["relations"] if r["l"] in used and r["r"] in used]
        with open(out, "wb") as o:
            o.write(self.head[0])
            o.write(dump(roots).encode())
            o.write(self.head[2])
            o.write(json.dumps(universes, separators=(",", ":")).encode() + b"\n")
            o.write(json.dumps(facts, separators=(",", ":")).encode() + b"\n")
            with open(body, "rb") as f:
                while block := f.read(1 << 24):
                    o.write(block)
            o.write((json.dumps({"kind": "footer", "declarations": len(rows)}) + "\n").encode())
        body.unlink()


def statement_only(export, limit=20_000_000):
    """The declarations translated through their statement only, found from the export alone.

    Rule: a constant that gives data and is closed with `Qed`, and that no ordinary definition uses directly.
    Rocq itself never looks into such a constant. If a definition uses it, its content is translated too,
    unless the proof obligations generated for that content are together larger than `limit` bytes."""
    ordinary = {"transparent", "sealed_implementation", "opaque_present", "opaque_interface"}
    sealed, used = set(), set()
    for i, n in enumerate(export.names):
        constant, first = export.kinds[i] == "constant", owner(n) == n
        if constant and first and export.states[i] == "opaque_data":
            sealed.add(n)
        elif not constant or first and export.states[i] in ordinary:
            used.update(owner(d) for d in export.deps[i])
    size = lambda n: sum(export.size[i] for i in export.children.get(n, []))
    return {n for n in sealed if n not in used or size(n) > limit}, sealed


def lean_env():
    env = dict(os.environ)
    for k in list(env):
        if k.startswith("ROCQ2LEAN_"):
            del env[k]
    env["PATH"] = f"{pathlib.Path.home()}/.elan/bin:" + env.get("PATH", "")
    return env


def plugin():
    so = TRANSLATOR / ".lake/build/lib/librocq2lean__pilot_Rocq2Lean.so"
    if not so.exists():
        sys.exit("the translator is not built: cd translator && lake build Rocq2Lean Rocq2Lean:shared")
    return so
