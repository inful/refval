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
