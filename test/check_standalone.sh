#!/usr/bin/env bash
# Checks the standalone pre-flight entry point: the references file is read,
# the report is published to --outdir, and the exit code says whether the
# run may continue.
#
# Usage: test/check_standalone.sh
#
# Needs nextflow and groovy on PATH (mise reads mise.toml for both).

set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$HERE/.."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/standalone.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
fail=0
ok()  { printf "  [ OK ] %s\n" "$1"; }
bad() { printf "  [FAIL] %s\n" "$1"; fail=1; }

cd "$ROOT"

. "$HERE/lib.sh"

if ! command -v nextflow >/dev/null 2>&1; then
    echo "nextflow not found in PATH" >&2; exit 127
fi

require_md5_tool || exit 127

# --- fixtures: three reference directories, each with its md5sum.txt ------
# mk_ref writes the file and its md5sum.txt, recording the hash of the
# content as written.
mk_ref() {
    local dir="$WORK/$1" name="$2" content="$3"
    mkdir -p "$dir"
    printf '%s' "$content" > "$dir/$name"
    write_sums "$dir" "$name" || { echo "could not write the md5sum.txt fixture" >&2; exit 1; }
}

# mk_bad_ref writes a file and an md5sum.txt that records the hash of
# DIFFERENT content, so the reference really does not match. The hash is
# computed from the file and then rewritten with the right name - piping
# into md5sum would record it as '-', which is not the filename the
# lookup uses.
mk_bad_ref() {
    local dir="$WORK/$1" name="$2" hash
    mkdir -p "$dir"
    printf 'chr1\t100\t200\nCHANGED\n' > "$dir/$name"
    hash=$(md5_of <(printf 'chr1\t100\t200\n')) || { echo "could not compute the fixture hash" >&2; exit 1; }
    printf '%s *./%s\n' "$hash" "$name" > "$dir/md5sum.txt"
}

mk_ref good    bedfile.bed  $'chr1\t100\t200\n'
mk_bad_ref bad bedfile.bed
mk_ref noentry onlyfile.bed $'chr1\t100\t200\n'

# A references file: id<TAB>path
# A references file with every reference good
{
    printf 'good\t%s/good/bedfile.bed\n' "$WORK"
    printf 'noentry\t%s/noentry/onlyfile.bed\n' "$WORK"
} > "$WORK/refs.tsv"

# A references file with one reference whose md5 does not match
{
    printf 'good\t%s/good/bedfile.bed\n' "$WORK"
    printf 'bad\t%s/bad/bedfile.bed\n' "$WORK"
} > "$WORK/refs_bad.tsv"

# A references file with one reference that has no md5sum.txt at all
mkdir -p "$WORK/nosums"
printf 'chr1\t100\t200\n' > "$WORK/nosums/bedfile.bed"
printf 'nosums\t%s/nosums/bedfile.bed\n' "$WORK" > "$WORK/refs_nosums.tsv"

# An empty references file
: > "$WORK/refs_empty.tsv"

report_of() {
    cat "$1/pipeline_info/reference_report.tsv" 2>/dev/null
}

# --- every reference good: exit 0, the report is published --------------
echo "A references file where every reference passes"
out=$(nextflow run main.nf --refs "$WORK/refs.tsv" --outdir "$WORK/out_ok" 2>&1)
rc=$?
[ $rc -eq 0 ] && ok "the run exits 0" || { bad "the run exited $rc"; echo "$out" | tail -20; }
[ -s "$WORK/out_ok/pipeline_info/reference_report.tsv" ] && ok "the report is published" \
    || bad "the report is not published"

rep=$(report_of "$WORK/out_ok")
echo "$rep" | head -1 | grep -q '^reference	file	status	expected_md5	actual_md5	detail$' \
    && ok "the report has the expected header" || bad "unexpected report header: $(echo "$rep" | head -1)"
echo "$rep" | grep -q '^good	' && ok "the report lists the good reference" \
    || bad "the report does not list the good reference"
echo "$rep" | grep -q 'PASS' && ok "the good reference is PASS" || bad "the good reference is not PASS"

# --- one reference wrong: exit 1, but the report is still published ------
echo "A references file where one reference is wrong"
out=$(nextflow run main.nf --refs "$WORK/refs_bad.tsv" --outdir "$WORK/out_bad" 2>&1)
rc=$?
[ $rc -ne 0 ] && ok "the run exits non-zero" || bad "the run exited 0 although a reference is wrong"
[ -s "$WORK/out_bad/pipeline_info/reference_report.tsv" ] \
    && ok "the report is published even though the run failed" \
    || bad "the report was lost when the run failed"
rep=$(report_of "$WORK/out_bad")
echo "$rep" | grep -q 'FAIL' && ok "the report names the failing reference" \
    || bad "the report does not show a FAIL"

# --- a reference with no md5sum.txt: WARN, and the run still exits 0 -----
echo "A reference with no md5sum.txt"
out=$(nextflow run main.nf --refs "$WORK/refs_nosums.tsv" --outdir "$WORK/out_warn" 2>&1)
rc=$?
[ $rc -eq 0 ] && ok "the run exits 0 - a WARN does not abort by default" \
    || { bad "the run exited $rc although the only reference is a WARN"; echo "$out" | tail -20; }
rep=$(report_of "$WORK/out_warn")
echo "$rep" | grep -q 'WARN' && ok "the report shows the WARN" || bad "the report does not show a WARN"

# --- the same, with --abort_on_warn: the run exits 1 --------------------
echo "A reference with no md5sum.txt, with --abort_on_warn"
out=$(nextflow run main.nf --refs "$WORK/refs_nosums.tsv" --outdir "$WORK/out_warn_abort" --abort_on_warn true 2>&1)
rc=$?
[ $rc -ne 0 ] && ok "the run exits non-zero with --abort_on_warn" \
    || { bad "the run exited 0 although --abort_on_warn was set"; echo "$out" | tail -20; }

# --- an empty references file: the run must not pass silently ------------
echo "An empty references file"
out=$(nextflow run main.nf --refs "$WORK/refs_empty.tsv" --outdir "$WORK/out_empty" 2>&1)
rc=$?
[ $rc -ne 0 ] && ok "the run exits non-zero" \
    || { bad "the run exited 0 although no reference was checked"; echo "$out" | tail -20; }
echo "$out" | grep -qi 'no reference' && ok "the run says there is no reference" \
    || bad "the run does not say that no reference was given"

echo
if [ $fail -eq 0 ]; then echo "TEST PASSED"; else echo "TEST FAILED"; exit 1; fi
