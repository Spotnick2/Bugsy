#!/usr/bin/env bash
# The release job's "Create the GitHub Release" step (#48), run against a fake `gh` that
# keeps one release's state in a folder: a fresh release, a retry after a run that failed
# once the zip was up, a repeat once both assets exist, and the mismatches that must stop
# a run. The script is read from the workflow itself, so the test runs the step CI runs:
# .github/workflows/package-check.yml, or the file given (CI passes the workflow commit's,
# Codex on #76). Needs bash 4, jq, node and python3 (or python).
# `test_release_job.sh --deps` only checks those, exit 0 or 1: run.ps1 skips the fixture on 1.
set -u
# The first of python3 and python that runs Python 3. A name can resolve and still not run:
# Windows' Store alias answers `command -v python3` with no Python installed (Codex on #76).
find_python() {
    local c
    for c in python3 python; do
        command -v "$c" > /dev/null 2>&1 || continue
        "$c" -c 'import sys; sys.exit(sys.version_info[0] != 3)' > /dev/null 2>&1 && { command -v "$c"; return 0; }
    done
    return 1
}
if [ "${1:-}" = --deps ]; then
    command -v jq > /dev/null 2>&1 && command -v node > /dev/null 2>&1 && find_python > /dev/null
    exit
fi
here=$(cd "$(dirname "$0")/.." && pwd)
workflow=${1:-$here/.github/workflows/package-check.yml}
test -f "$workflow" || { echo "no workflow at $workflow"; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "  FAIL: $1"; }
check() { if eval "$1"; then ok; else bad "$2"; fi; }

py=$(find_python) || { echo "no Python 3 that runs (python3 or python)"; exit 1; }
mkdir -p "$work/bin"
printf '#!/usr/bin/env bash\nexec "%s" "$@"\n' "$py" > "$work/bin/python3"

# The step's script: the `run: |` block under "- name: Create the GitHub Release".
"$py" - "$workflow" "$work/step.sh" <<'PY'
import sys
lines = open(sys.argv[1], encoding="utf-8").read().replace("\r\n", "\n").split("\n")
i = next(k for k, l in enumerate(lines) if l.strip() == "- name: Create the GitHub Release")
i = next(k for k in range(i, len(lines)) if lines[k].strip() == "run: |")
body, ind = [], None
for l in lines[i + 1:]:
    if l.strip() == "":
        body.append(""); continue
    n = len(l) - len(l.lstrip(" "))
    if ind is None: ind = n
    if n < ind: break
    body.append(l[ind:])
open(sys.argv[2], "w", encoding="utf-8", newline="\n").write("\n".join(body).rstrip("\n") + "\n")
PY
grep -q 'gh release' "$work/step.sh" || { echo "the step's script wasn't found"; exit 1; }

# The fake gh: one release, its assets in $GHSTATE/assets, their states in
# $GHSTATE/states, every upload logged. Like GitHub, it stores "!Bugsy-...zip" as
# "Bugsy-...zip" (#38), refuses to upload over an existing name without --clobber, and
# can fail one upload (FAIL_UPLOAD=<name>) leaving an empty "starter" asset.
cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
set -e
S=$GHSTATE
die() { echo "gh: $*" >&2; exit 1; }
view_json() {
    local json; json=$(jq -n --argjson d "$(cat "$S/draft")" '{isDraft: $d, assets: []}')
    for f in "$S"/states/*; do
        [ -e "$f" ] || continue
        json=$(jq --arg n "$(basename "$f")" --arg s "$(cat "$f")" \
            '.assets += [{name: $n, state: $s, apiUrl: ("https://api.github.com/repos/o/r/releases/assets/" + $n)}]' <<< "$json")
    done
    printf '%s' "$json"
}
if [ "$1" = api ]; then cmd=api; shift; else cmd="$1 ${2:-}"; shift 2 || shift $#; fi
args=() json= q= clobber= draft= title= out= pat= undraft= method=GET
while [ $# -gt 0 ]; do
    case "$1" in
        --repo|--notes-file) shift ;;
        --json) json=$2; shift ;;
        --jq) q=$2; shift ;;
        --title) title=$2; shift ;;
        -p) pat=$2; shift ;;
        -O) out=$2; shift ;;
        --clobber) clobber=1 ;;
        --draft) draft=1 ;;
        --draft=false) undraft=1 ;;
        --verify-tag|--yes|--prerelease=*) ;;
        -X) method=$2; shift ;;
        *) args+=("$1") ;;
    esac
    shift
done
case "$cmd" in
    "release view")
        [ -f "$S/exists" ] || die "release not found"
        if [ -n "$json" ]; then jq -r "$q" <<< "$(view_json)"; fi
        ;;
    "release create")
        [ -f "$S/exists" ] && die "a release with the same tag name already exists"
        touch "$S/exists"; mkdir -p "$S/assets" "$S/states"
        if [ -n "$draft" ]; then echo true > "$S/draft"; else echo false > "$S/draft"; fi
        echo "$title" > "$S/title"; echo "create" >> "$S/log"
        if [ ${#args[@]} -gt 1 ]; then         # create TAG FILE: the asset with it
            name=$(basename "${args[1]}"); name=${name#!}
            cp "${args[1]}" "$S/assets/$name"; echo uploaded > "$S/states/$name"; echo "upload $name" >> "$S/log"
        fi
        ;;
    "release edit")
        [ -f "$S/exists" ] || die "release not found"
        [ -n "$title" ] && echo "$title" > "$S/title"
        [ -n "$undraft" ] && echo false > "$S/draft" && echo "publish" >> "$S/log"
        :
        ;;
    "release upload")
        file=${args[1]}; name=$(basename "$file"); name=${name#!}
        if [ -e "$S/states/$name" ]; then
            [ -n "$clobber" ] || die "asset under the same name already exists: $name"
            rm -f "$S/assets/$name" "$S/states/$name"
        fi
        if [ "${FAIL_UPLOAD:-}" = "$name" ] && [ ! -e "$S/failed-$name" ]; then
            touch "$S/failed-$name" "$S/assets/$name"; echo starter > "$S/states/$name"
            die "upload of $name failed"
        fi
        cp "$file" "$S/assets/$name"; echo uploaded > "$S/states/$name"
        echo "upload $name" >> "$S/log"
        ;;
    "release download")
        cp "$S/assets/$pat" "$out"
        ;;
    "release delete-asset")
        rm -f "$S/assets/${args[1]}" "$S/states/${args[1]}"; echo "delete ${args[1]}" >> "$S/log"
        ;;
    api)
        path=${args[-1]}
        if [ "$method" = DELETE ]; then
            name=${path##*/}
            rm -f "$S/assets/$name" "$S/states/$name"; echo "delete $name" >> "$S/log"
        else                                    # GET repos/o/r/releases/tags/TAG
            [ -f "$S/exists" ] || die "Not Found"
            jq -r "$q" <<< "$(view_json)"
        fi
        ;;
    *) die "unknown command: $cmd ${args[*]}" ;;
esac
GH
chmod +x "$work/bin/gh" "$work/bin/python3"

# The inputs `check` hands the job: the zip, notes.md and release.json (the packager's
# schema, filename as the packager names it).
TAG=v9.9.9
mkdir -p "$work/run/dist" "$work/run/out"
mkzip() {   # mkzip <path> <toc text>
    "$py" - "$1" "$2" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("!Bugsy/!Bugsy.toc", sys.argv[2])
    z.writestr("!Bugsy/Bugsy.lua", "-- code\n")
PY
}
ZIP="dist/!Bugsy-$TAG-forever.zip"
mkzip "$work/run/$ZIP" "## Title: Bugsy
## Version: $TAG
"
mkzip "$work/other.zip" "## Title: Bugsy
## Version: v0.0.1
"
echo "## $TAG" > "$work/run/out/notes.md"
printf '{"releases":[{"name":"Bugsy","version":"%s","filename":"!Bugsy-%s-forever.zip","nolib":false,"metadata":[{"flavor":"mainline","interface":16001}]}]}\n' \
    "$TAG" "$TAG" > "$work/run/out/release.json"

reset() { rm -rf "$work/state"; mkdir -p "$work/state"; echo false > "$work/state/draft"; }
step() {   # step [FAIL_UPLOAD]: runs the step as CI does (bash -e), its output in $work/out.txt
    (cd "$work/run" && rm -rf gh && env TAG="$TAG" ZIP="$ZIP" GITHUB_REPOSITORY=o/r GHSTATE="$work/state" \
        FAIL_UPLOAD="${1:-}" PATH="$work/bin:$PATH" bash -e "$work/step.sh") > "$work/out.txt" 2>&1
}
S="$work/state"
stored="Bugsy-$TAG-forever.zip"
uploads() { grep -c "^upload $1\$" "$S/log" 2> /dev/null || true; }
published() { [ "$(cat "$S/draft")" = false ]; }
manifest_ok() {
    jq -e --arg f "$stored" '.releases[0].filename == $f and .releases[0].version == "v9.9.9"' \
        "$S/assets/release.json" > /dev/null 2>&1 && [ "$(cat "$S/states/release.json")" = uploaded ]
}

echo "-- a fresh release"
reset
step; rc=$?
check '[ $rc = 0 ]' "fresh: the step succeeds ($(tail -3 "$work/out.txt"))"
check 'published' "fresh: published"
check '[ "$(cat "$S/states/$stored")" = uploaded ]' "fresh: the zip, stored under GitHub's name"
check 'cmp -s "$S/assets/$stored" "$work/run/$ZIP"' "fresh: the zip check built"
check 'manifest_ok' "fresh: release.json names the stored zip (#38)"
check '[ "$(cat "$S/title")" = "Bugsy 9.9.9" ]' "fresh: the title"

echo "-- a run that fails once the zip is up, then a retry"
reset
step release.json; rc=$?
check '[ $rc != 0 ]' "failed run: the step fails"
check '[ "$(cat "$S/draft")" = true ]' "failed run: the release stays a draft"
check '[ "$(cat "$S/states/$stored")" = uploaded ]' "failed run: the zip is up"
check '[ "$(cat "$S/states/release.json")" = starter ]' "failed run: an unfinished release.json is left"
step; rc=$?
check '[ $rc = 0 ]' "retry: the step succeeds ($(tail -3 "$work/out.txt"))"
check 'published' "retry: published"
check '[ "$(uploads "$stored")" = 1 ]' "retry: the zip kept, not uploaded again"
check 'grep -q "keeping $stored" "$work/out.txt"' "retry: it says it kept the zip"
check 'manifest_ok' "retry: release.json uploaded, naming the stored zip"
check '[ "$(grep -c ^create "$S/log")" = 1 ]' "retry: the release reused, not created again"

echo "-- a repeat once both assets exist"
before=$(wc -l < "$S/log")
step; rc=$?
check '[ $rc = 0 ]' "repeat: the step succeeds ($(tail -3 "$work/out.txt"))"
check '[ "$(grep -c ^upload "$S/log")" = 2 ]' "repeat: nothing uploaded again"
check 'grep -q "keeping the release.json" "$work/out.txt"' "repeat: release.json kept"
check 'published && manifest_ok' "repeat: still published, release.json unchanged"

echo "-- a published release with another zip: stopped, untouched"
cp "$work/other.zip" "$S/assets/$stored"
step; rc=$?
check '[ $rc != 0 ]' "published, another zip: the run stops"
check 'grep -q "which is not the package check built" "$work/out.txt"' "published, another zip: it says why"
check 'cmp -s "$S/assets/$stored" "$work/other.zip"' "published, another zip: not replaced"

echo "-- a published release with another release.json: stopped, untouched"
reset
step
echo '{"releases":[]}' > "$S/assets/release.json"
step; rc=$?
check '[ $rc != 0 ]' "published, another release.json: the run stops"
check 'grep -q "is published with another release.json" "$work/out.txt"' "published, another release.json: it says why"
check '[ "$(cat "$S/assets/release.json")" = "{\"releases\":[]}" ]' "published, another release.json: not replaced"

echo "-- a draft with another zip: replaced"
reset
step release.json
cp "$work/other.zip" "$S/assets/$stored"
step; rc=$?
check '[ $rc = 0 ]' "draft, another zip: the step succeeds ($(tail -3 "$work/out.txt"))"
check 'cmp -s "$S/assets/$stored" "$work/run/$ZIP"' "draft, another zip: replaced by the package check built"
check 'published && manifest_ok' "draft, another zip: published with release.json"

# #83: the same entries, but bytes after the end record's comment. Python reads such a zip;
# yauzl (WowUp) takes the last end record and rejects it unless its comment ends the file.
cp "$work/run/$ZIP" "$work/trailing.zip"
printf 'trailing bytes' >> "$work/trailing.zip"
"$py" - "$work/run/$ZIP" "$work/commented.zip" <<'PY'
import shutil, sys, zipfile
shutil.copy(sys.argv[1], sys.argv[2])
with zipfile.ZipFile(sys.argv[2], "a") as z:
    z.comment = b"a valid comment"
PY

echo "-- a published release whose zip has bytes after its end record: stopped, untouched"
reset
step
cp "$work/trailing.zip" "$S/assets/$stored"
step; rc=$?
check '[ $rc != 0 ]' "published, trailing bytes: the run stops"
check 'grep -q "which is not the package check built" "$work/out.txt"' "published, trailing bytes: it says why"
check 'cmp -s "$S/assets/$stored" "$work/trailing.zip"' "published, trailing bytes: not replaced"

echo "-- a draft whose zip has bytes after its end record: replaced"
reset
step release.json
cp "$work/trailing.zip" "$S/assets/$stored"
step; rc=$?
check '[ $rc = 0 ]' "draft, trailing bytes: the step succeeds ($(tail -3 "$work/out.txt"))"
check 'cmp -s "$S/assets/$stored" "$work/run/$ZIP"' "draft, trailing bytes: replaced by the package check built"
check 'published && manifest_ok' "draft, trailing bytes: published with release.json"

echo "-- a draft whose zip has a valid comment: kept"
reset
step release.json
cp "$work/commented.zip" "$S/assets/$stored"
step; rc=$?
check '[ $rc = 0 ]' "draft, valid comment: the step succeeds ($(tail -3 "$work/out.txt"))"
check 'cmp -s "$S/assets/$stored" "$work/commented.zip"' "draft, valid comment: the same zip, kept"
check 'grep -q "keeping $stored" "$work/out.txt"' "draft, valid comment: it says it kept the zip"

echo "test_release_job: $pass passed, $fail failed"
[ "$fail" = 0 ]
