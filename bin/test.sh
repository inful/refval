#!/usr/bin/env bash
# Runs the refval tests.
#
# Three modes:
#   1. unit    — the Groovy unit tests of the validation library. Fast:
#                 finishes in seconds. Needs `groovy` on PATH.
#   2. nf-test — the nf-test suites: the three modules and the
#                 sub-workflow. Needs `nf-test` and `nextflow`.
#   3. smoke   — the standalone entry point, end to end. Needs `nextflow`.
#   4. consumer — the component used from a consuming pipeline, vendored
#                 the way `nf-core subworkflows install` does it. Needs
#                 `nextflow`.
#   auto      — runs every mode whose tools are available. The default.
#
#   bin/test.sh              # auto
#   bin/test.sh --unit       # just the library tests
#   bin/test.sh --nf-test    # just the nf-test suites
#   bin/test.sh --smoke      # just the standalone check
#   bin/test.sh --consumer   # just the consuming-pipeline check
#
# Why both unit AND nf-test?
#   unit    = fast, in-process — every parser and validation edge case.
#              Does not exercise the Nextflow wire.
#   nf-test = slow, full integration — module wrapping, the Groovy
#              subprocess, path staging and the emit channels. Does not
#              check every semantic case.
# Both are needed; together they cover the semantics and the wire.

set -uo pipefail
cd "$(dirname "$0")/.."

mode="auto"
for arg in "$@"; do
    case "$arg" in
        --unit)    mode="unit"    ;;
        --nf-test) mode="nf-test" ;;
        --smoke)   mode="smoke"   ;;
        --consumer) mode="consumer" ;;
        -h|--help)
            sed -n '2,25p' "$0"
            exit 0
            ;;
        *)
            echo "error: unknown argument: $arg" >&2; exit 2
            ;;
    esac
done

# The library lives next to the module it belongs to, so that it travels
# with the module into a consuming pipeline.
LIB=modules/nf-core/ref_validate

run_unit() {
    if ! command -v groovy >/dev/null 2>&1; then
        cat >&2 <<EOF
error: 'groovy' not found on PATH.

The unit tests need a standalone Groovy (separate from the Groovy inside
Nextflow's fat JAR). Install it with one of:
  - mise:    mise use --yes groovy@latest
  - SDKMAN:  sdk install groovy
  - Homebrew: brew install groovy
EOF
        return 127
    fi
    local out
    out=$(groovy -cp "$LIB" tests/test_ref_validator.groovy 2>&1)
    local rc=$?
    echo "$out"
    return $rc
}

run_nf_test() {
    if ! command -v nf-test >/dev/null 2>&1; then
        echo "error: 'nf-test' not found on PATH." >&2
        echo "  Install it with: curl -fsSL https://get.nf-test.com | bash" >&2
        return 127
    fi
    if ! command -v nextflow >/dev/null 2>&1; then
        echo "error: 'nextflow' not found on PATH." >&2
        return 127
    fi
    local rc=0
    # nf-test 0.9.x runs one suite per file, so each has its own command.
    for suite in subworkflows/nf-core/validate_references/tests/*.nf.test; do
        echo "==> $suite"
        nf-test test "$suite" || rc=1
    done
    return $rc
}

run_smoke() {
    if ! command -v nextflow >/dev/null 2>&1; then
        echo "error: 'nextflow' not found on PATH." >&2
        return 127
    fi
    bash test/check_standalone.sh
}

run_consumer() {
    if ! command -v nextflow >/dev/null 2>&1; then
        echo "error: 'nextflow' not found in PATH." >&2
        return 127
    fi
    bash test/check_consumer.sh
}

total=0
case "$mode" in
    unit)     run_unit;     total=$? ;;
    nf-test)  run_nf_test;  total=$? ;;
    smoke)    run_smoke;    total=$? ;;
    consumer) run_consumer; total=$? ;;
    auto)
        # Every mode whose tools are present. A missing tool is a skip,
        # not a failure; a failing test is a failure.
        for m in unit nf-test smoke consumer; do
            echo "==> $m"
            case "$m" in
                unit)     run_unit     ;;
                nf-test)  run_nf_test  ;;
                smoke)    run_smoke    ;;
                consumer) run_consumer ;;
            esac
            rc=$?
            [ $rc -eq 127 ] && continue
            [ $rc -ne 0 ] && total=1
        done
        ;;
esac

echo
if [ $total -eq 0 ]; then echo "TESTS PASSED"; else echo "TESTS FAILED"; fi
exit $total
