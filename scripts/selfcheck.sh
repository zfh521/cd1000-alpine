#!/usr/bin/env bash
# Cheap CI preflight — no network, no toolchain, no containers.
#
# 1) bash -n on every script, and require the executable bit (build.sh invokes
#    each step directly; a 100644 script fails with exit code 126 in CI);
# 2) reject `local` statements that reference a variable declared in the SAME
#    statement. Under `set -u` all expansions happen before any assignment,
#    so `local name="$1" dest="$X/$name"` aborts with "name: unbound variable".
#    This is exactly what broke the first --ci run.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

rc=0
for f in "$ROOT"/scripts/*.sh "$ROOT"/sources/*.sh; do
    if [ ! -x "$f" ]; then
        printf 'not executable: %s (chmod +x before committing)\n' "$f" >&2
        rc=1
    fi
    if ! bash -n "$f"; then
        printf 'syntax error: %s\n' "$f" >&2
        rc=1
    fi
done

if ! python3 - "$ROOT" <<'PY'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
name_re = re.compile(r"(?:^|\s)([A-Za-z_][A-Za-z0-9_]*)(?==|\s|$)")
ref_re = re.compile(r"\$([A-Za-z_][A-Za-z0-9_]*)|\$\{([A-Za-z_][A-Za-z0-9_]*)")
bad = []

for p in sorted(list((root / "scripts").glob("*.sh")) +
                list((root / "sources").glob("*.sh"))):
    for lineno, line in enumerate(p.read_text().splitlines(), 1):
        m = re.match(r"\s*local\s+(.+)$", line)
        if not m:
            continue
        declared = set(name_re.findall(m.group(1)))
        referenced = {a or b for a, b in ref_re.findall(line)}
        hit = sorted(declared & referenced)
        if hit:
            bad.append("%s:%d: %s  ->  %s" %
                       (p.relative_to(root), lineno, line.strip(), ", ".join(hit)))

if bad:
    print("nounset-unsafe `local` (split into separate lines):", file=sys.stderr)
    for b in bad:
        print("  " + b, file=sys.stderr)
    sys.exit(1)
print("nounset/syntax preflight OK")
PY
then
    rc=1
fi

exit "$rc"
