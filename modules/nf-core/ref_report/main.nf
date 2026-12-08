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
    // A consuming pipeline may not define params.outdir at all, and a
    // publishDir of null is an error ("Target path for directive
    // publishDir cannot be null"), so it is only set when there is one.
    //
    // params.outdir is read through params.containsKey(): on Nextflow
    // 22.10 a missing parameter is a null that cannot be coerced, and
    // the warning it logs on every task is noise. The report is still
    // emitted on the channel either way - it is only published when
    // there is a directory to publish it to.
    publishDir { params.containsKey('outdir') && params.outdir ? "${params.outdir}/pipeline_info" : null },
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
