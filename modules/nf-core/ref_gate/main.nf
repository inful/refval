// The GATE module: decide whether the run may continue.
//
// This is the only process that fails. It is separate from the report
// writer on purpose: a failed process publishes nothing, so one process
// that wrote the report and then failed would lose the report exactly
// when it is needed. Here the report is always written, and the gate is
// what aborts.
//
// A FAIL always aborts. A WARN - a reference with no entry in its
// md5sum.txt - aborts only when abort_on_warn is set: a directory may
// legitimately hold files nobody recorded, and the run should not stop
// for that.
//
// The verdict in the row is the same either way; only the gate's decision
// to abort changes.

process GATE {
    input:
    path report
    val abort_on_warn

    output:
    path "gate.ok", emit: ok

    script:
    // awk, not grep -v: the ANSI-C quoting grep needs ($'...') is not
    // valid inside a Nextflow script block.
    // abort_on_warn arrives as the string "true" or "false" - Nextflow 26
    // turns --abort_on_warn true into the String "true", which is TRUE in
    // Groovy, so the comparison is against the string.
    """
    if awk -F'\\t' -v abort_on_warn="${abort_on_warn}" \\
        'NR>1 && (\$3=="FAIL" || (abort_on_warn=="true" && \$3=="WARN")) {bad=1} END{exit bad?0:1}' \\
        ${report}; then
        echo "Reference validation failed - see ${report}" >&2
        awk -F'\\t' 'NR==1 || \$3=="FAIL" || \$3=="WARN"' ${report} >&2
        exit 1
    fi
    echo ok > gate.ok
    """
}
