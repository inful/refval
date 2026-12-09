// The REPORT module: collect the per-reference rows into one report.
//
// The rows are sorted, because the report's purpose is to be diffed
// between runs: without the sort the row order is whatever order the
// parallel REFVAL tasks happened to finish in, and three runs of the same
// input gave three different orders.
//
// The sort happens here, after the collection, so it does not depend on
// task scheduling.

process REPORT {
    // The report is published under the output directory, so a run's
    // output is all in one place. The component takes no output-directory
    // input: publishDir goes to the including pipeline's params.outdir,
    // which for the standalone entry point is the directory the user
    // asked for, and for a consuming pipeline is the consumer's own
    // results directory - which is what a consumer wants.
    //
    // A consuming pipeline may not define params.outdir at all, and then
    // the report is not published - it is still emitted on the channel.
    //
    // The path is NEVER null. Nextflow 22.10 resolves a null publishDir
    // path before it looks at the enabled flag, and fails the task with
    // "Cannot invoke method toAbsolutePath() on null object" - so a null
    // path is an error even when publishing is disabled. The fallback
    // below is never written to, because enabled is false whenever it is
    // in play; it only has to be a path that resolves.
    //
    // params.outdir is read through params.containsKey(): on Nextflow
    // 22.10 a missing parameter is a null that cannot be coerced, and
    // the warning it logs on every task is noise.
    publishDir { params.containsKey('outdir') && params.outdir ? "${params.outdir}/pipeline_info" : "${launchDir}/.refval-unpublished" },
        mode: 'copy',
        enabled: params.containsKey('outdir') && params.outdir as boolean

    input:
    path rows

    output:
    path "reference_report.tsv", emit: report

    script:
    """
    {
      printf 'reference\\tfile\\tstatus\\texpected_md5\\tactual_md5\\tdetail\\n'
      cat ${rows} | LC_ALL=C sort
    } > reference_report.tsv
    """
}
