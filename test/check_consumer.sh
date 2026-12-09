#!/usr/bin/env bash
# Checks that the component works from a CONSUMING pipeline: the
# sub-workflow and the modules are vendored the way
# `nf-core subworkflows install` does - subworkflows/ and modules/ only,
# with no lib/ to copy - and the validation runs.
#
# Usage: test/check_consumer.sh
#
# This is the check that matters for the "usable standalone AND includable"
# goal. A consumer that has to copy a library by hand is a consumer that
# forgets to.

set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$HERE/.."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/consumer.XXXXXX")"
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

# --- the consumer's repository --------------------------------------------
mkdir -p "$WORK/refs" "$WORK/subworkflows" "$WORK/modules"
cp -r subworkflows/nf-core "$WORK/subworkflows/"
cp -r modules/nf-core "$WORK/modules/"

# The consumer needs groovy on PATH for the validation task, the same as
# any other pipeline that uses this component. mise reads this file by
# walking up from the working directory, so the task's work dir (which is
# under this one) finds it too.
cat > "$WORK/mise.toml" <<'EOF'
[tools]
java   = "21"
groovy = "4.0.33"
EOF

echo "The consumer's repository"
[ -f "$WORK/modules/nf-core/ref_validate/RefValidator.groovy" ] \
    && ok "the library travelled with the modules" \
    || bad "the library did not travel with the modules"
[ -d "$WORK/lib" ] && bad "the consumer has a lib/ to copy" \
    || ok "there is no lib/ for the consumer to copy"

# A reference and its md5sum.txt.
printf 'chr1\t100\t200\n' > "$WORK/refs/bedfile.bed"
write_sums "$WORK/refs" bedfile.bed || { echo "could not write the md5sum.txt fixture" >&2; exit 1; }

cat > "$WORK/main.nf" <<'EOF'
// A consuming pipeline that includes the refval sub-workflow.
include { VALIDATE_REFERENCES } from './subworkflows/nf-core/validate_references/main.nf'

workflow {
    def ref = file("${projectDir}/refs/bedfile.bed")
    def sums = file("${projectDir}/refs/md5sum.txt")
    VALIDATE_REFERENCES(Channel.of(tuple('myref', ref, sums)), false)
    VALIDATE_REFERENCES.out.report.view { r ->
        new File(r.toString()).text.eachLine { println "ROW ${it}" }
    }
}
EOF

# --- the run ---------------------------------------------------------------
echo "A consuming pipeline that validates a reference"
out=$( cd "$WORK" && nextflow run main.nf 2>&1 )
rc=$?
[ $rc -eq 0 ] && ok "the consumer's run succeeds" \
    || { bad "the consumer's run exited $rc"; echo "$out" | tail -20; }
echo "$out" | grep -q "ROW myref" && ok "the consumer gets the report" \
    || bad "the consumer did not get the report"
echo "$out" | grep -q "PASS" && ok "the reference passes" \
    || bad "the reference did not pass"

# --- a consumer with no params.outdir --------------------------------------
# The report must still be emitted on the channel: a publishDir of null is
# an error that fails the run.
echo "A consumer that defines no params.outdir"
cat > "$WORK/main.nf" <<'EOF'
include { VALIDATE_REFERENCES } from './subworkflows/nf-core/validate_references/main.nf'

workflow {
    def ref = file("${projectDir}/refs/bedfile.bed")
    def sums = file("${projectDir}/refs/md5sum.txt")
    VALIDATE_REFERENCES(Channel.of(tuple('myref', ref, sums)), false)
    VALIDATE_REFERENCES.out.report.view { r ->
        new File(r.toString()).text.eachLine { println "ROW ${it}" }
    }
}
EOF
out=$( cd "$WORK" && nextflow run main.nf 2>&1 )
rc=$?
[ $rc -eq 0 ] && ok "the run succeeds without a params.outdir" \
    || { bad "the run exited $rc without a params.outdir"; echo "$out" | tail -20; }
echo "$out" | grep -q "ROW myref" && ok "the report is still emitted" \
    || bad "the report was not emitted"

echo
if [ $fail -eq 0 ]; then echo "TEST PASSED"; else echo "TEST FAILED"; exit 1; fi
