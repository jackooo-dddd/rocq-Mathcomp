"""Unpack the export of MathComp and list the declarations translated through their statement only.
usage: prepare.py [export.ndjson]     (without an argument: the export that comes with this repository)"""
import hashlib, lzma, os, pathlib, sys
from common import DATA, EXPORT, WORK, Export, log, statement_only

WORK.mkdir(parents=True, exist_ok=True)
if len(sys.argv) > 1:
    src = pathlib.Path(sys.argv[1]).resolve()
    if src != EXPORT:
        EXPORT.unlink(missing_ok=True)
        EXPORT.symlink_to(src)
elif not EXPORT.exists():
    log("unpacking the export (3.6 GB)")
    want = (DATA / "mathcomp-export.sha256").read_text().split()[0]
    h, tmp = hashlib.sha256(), EXPORT.with_suffix(".tmp")
    unpack = lzma.LZMADecompressor()
    with open(tmp, "wb") as o:
        for part in sorted((DATA / "export").glob("mathcomp-export.ndjson.xz.*")):
            block = unpack.decompress(part.read_bytes())
            h.update(block)
            o.write(block)
    if h.hexdigest() != want:
        sys.exit("the unpacked export is damaged (sha256 differs)")
    os.replace(tmp, EXPORT)
log("reading the export")
e = Export(EXPORT)
only, sealed = statement_only(e)
(WORK / "statement-only.txt").write_text("".join(x + "\n" for x in sorted(only)), encoding="utf-8")
log(f"declarations {len(e.names)}; closed with Qed and giving data {len(sealed)}: statement only {len(only)}, with content {len(sealed) - len(only)}")
