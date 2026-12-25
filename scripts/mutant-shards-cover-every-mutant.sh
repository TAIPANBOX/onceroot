#!/bin/sh
# CI runs the mutants in parts, side by side. This reads the split, without
# running a mutant, and refuses one that could lose one:
#
#   1. the parts the matrix in ci.yml lists select, together, every mutant of
#      scripts/mutate.py exactly once, and none of them is empty;
#   2. the matrix job hands each part to mutate.py;
#   3. the verdict job keeps the name the single job had, waits for the gates and
#      every part, always runs, and accepts success from each and nothing else.
set -u
cd "$(dirname "$0")/.."

python3 -I - <<'PY'
import os, re, subprocess, sys

problems = []

def listing(shard):
    env = dict(os.environ, MUTATE_LIST="1", MUTATE_SHARD=shard)
    r = subprocess.run([sys.executable, "-I", "scripts/mutate.py"], env=env, capture_output=True, text=True)
    if r.returncode != 0:
        problems.append("mutate.py cannot list part %r: %s" % (shard, r.stderr.strip()))
        return []
    return r.stdout.splitlines()

try:
    ci = open(".github/workflows/ci.yml").read()
except OSError:
    sys.exit("ci.yml is not there, so nothing was measured")
ci = "\n".join(l for l in ci.splitlines() if not l.lstrip().startswith("#"))
ci = ci.split("\njobs:\n", 1)[-1]
heads = list(re.finditer(r"(?m)^  ([A-Za-z0-9_-]+):$", ci))
jobs = {h.group(1): ci[h.end(): heads[i + 1].start() if i + 1 < len(heads) else len(ci)] for i, h in enumerate(heads)}

whole = listing("")
if not whole:
    problems.append("mutate.py lists no mutant, so nothing was measured")
if len(set(whole)) != len(whole):
    problems.append("two mutants share a name, so a part cannot be told by its names")

split = jobs.get("mutants", "")
m = re.search(r"(?m)^        shard: \[([^\]]*)\]$", split)
shards = [x.strip().strip('"') for x in m.group(1).split(",") if x.strip()] if m else []
if not shards:
    problems.append("the matrix lists no part, so CI would run no mutant")
if re.search(r"(?m)^        (include|exclude):", split):
    problems.append("the matrix adds or removes entries with include or exclude")
if ("MUTATE_SHARD: ${{ matrix.shard }}" not in split
        or not re.search(r"(?m)^        run: python3 -I scripts/mutate\.py$", split)):
    problems.append("the matrix job does not run mutate.py with its own part")

taken = []
for s in shards:
    part = listing(s)
    if not part:
        problems.append("part %s selects no mutant" % s)
    taken += part
lost = [n for n in whole if n not in taken]
twice = sorted({n for n in taken if taken.count(n) > 1})
if lost:
    problems.append("%d mutant(s) are in no part, first: %s" % (len(lost), lost[0]))
if twice:
    problems.append("%d mutant(s) are in two parts, first: %s" % (len(twice), twice[0]))

verdict = jobs.get("verdict", "")
if not re.search(r"(?m)^    name: format, vet, test as user and root, gates, mutants and vulnerabilities$", verdict):
    problems.append("the verdict job does not keep the name of the single job")
if not re.search(r"(?m)^    if: always\(\)$", verdict):
    problems.append("the verdict job does not always run, and a skipped check reads as passed")
needs = re.search(r"(?m)^    needs: \[([^\]]*)\]$", verdict)
needed = [x.strip() for x in needs.group(1).split(",")] if needs else []
line = re.search(r"(?m)^          (\[ .* \])$", verdict)
terms = line.group(1).split(" && ") if line else []
for j in [j for j in jobs if j not in ("verdict", "package")]:
    if j not in needed:
        problems.append("the verdict does not wait for %s" % j)
    var = re.search(r"(?m)^          ([A-Z_]+): \$\{\{ needs\.%s\.result \}\}$" % re.escape(j), verdict)
    if not var or '[ "$%s" = "success" ]' % var.group(1) not in terms:
        problems.append("the verdict does not require success from %s" % j)

if problems:
    print("\n".join(problems))
    sys.exit(1)
print("%d mutants, %d parts, each mutant in one" % (len(whole), len(shards)))
PY
