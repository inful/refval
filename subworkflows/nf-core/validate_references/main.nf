// The VALIDATE_REFERENCES sub-workflow: validate references, report on
// them, and gate the run.
//
// The caller supplies the references AND their sibling md5sum.txt, so the
// module does no path arithmetic and the caller decides how references are
// discovered.
//
// The three stages are separate processes on purpose. The report is
// written whether or not the validation passed, because a failed process
// publishes nothing: one process that wrote the report and then failed
// would lose the report exactly when it is needed. The gate is the only
// process that fails.
//
// The gate's output is emitted so that downstream work CAN be gated by
// taking it as an input. A gate only blocks what depends on it - work
// that does not consume the gate's output runs regardless.

include { REFVAL } from '../../../modules/nf-core/ref_validate/main.nf'
include { REPORT } from '../../../modules/nf-core/ref_report/main.nf'
include { GATE }   from '../../../modules/nf-core/ref_gate/main.nf'

workflow VALIDATE_REFERENCES {
    take:
    ch_references   // channel of tuple(val(id), path(reference), path(md5sum.txt))
    abort_on_warn   // boolean: when true a WARN row fails the gate too

    main:
    // The library is staged as a path input rather than copied from
    // moduleDir inside the process: moduleDir is a host path that is not
    // mounted inside a container, so copying from it fails there. Here
    // moduleDir is the sub-workflow's own directory, so the path resolves
    // to the library next to the module it belongs to.
    REFVAL(ch_references, file("${moduleDir}/../../../modules/nf-core/ref_validate/RefValidator.groovy"))
    REFVAL.out.rows.map { it[1] }.collect() | REPORT
    GATE(REPORT.out.report, abort_on_warn)
    emit:
    report   = REPORT.out.report
    gate     = GATE.out.ok
    versions = REFVAL.out.versions
}
