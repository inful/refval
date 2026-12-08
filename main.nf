// The standalone pre-flight entry point.
//
//   nextflow run github.com/inful/refval --refs refs.tsv --outdir results/
//
// Validates the references listed in refs.tsv and writes the report under
// --outdir. The exit code says whether the run may continue: 0 if every
// reference passed, 1 otherwise.
//
// This is the way to gate a pipeline: run this first, and only start the
// pipeline if it exits 0. Nothing else is running, so the gate is
// complete - inside a pipeline a gate only blocks the work that consumes
// its output.
//
// The references file is a TSV of id<TAB>path. The md5sum.txt beside each
// reference is found automatically: the expectation travels with the
// reference, so there is no separate manifest to keep in sync.

include { VALIDATE_REFERENCES } from './subworkflows/nf-core/validate_references/main.nf'

// A yes/no parameter. Nextflow 26 turns --abort_on_warn false into the
// String "false", which is TRUE in Groovy, so the value is compared as a
// string rather than used as a truth value.
def isTrue(Object value, String name) {
    def v = value?.toString()?.trim()?.toLowerCase()
    if (v in ['true', 'yes', '1']) return true
    if (v in ['false', 'no', '0', '']) return false
    error "${name} must be true or false, got '${value}'"
}

workflow {

    def refsFile = file(params.refs ?: 'refs.tsv')
    if (!refsFile.exists()) {
        error "References file not found: ${refsFile}\n" +
              "  It is a TSV of id<TAB>path, one reference per line:\n" +
              "    b37_fasta\t/refs/Reference_b37/human_g1k_v37.fasta"
    }

    // id<TAB>path, one per line. Blank lines and # comments are skipped.
    def rows = []
    refsFile.readLines().each { line ->
        def t = line.trim()
        if (!t || t.startsWith('#')) return
        def parts = t.split('\t', 2)
        if (parts.length != 2 || !parts[0].trim() || !parts[1].trim()) {
            error "Malformed line in ${refsFile}: '${line}'\n" +
                  "  Each line is id<TAB>path"
        }
        rows << [parts[0].trim(), parts[1].trim()]
    }

    // An empty list would validate nothing and exit 0 - a silent pass.
    if (!rows) {
        error "No references listed in ${refsFile}: there is nothing to validate"
    }

    // Each reference, and the md5sum.txt beside it. A reference whose
    // directory has no md5sum.txt gets an empty list, so the row says
    // WARN - the reference has no recorded expectation.
    def ch_references = Channel.fromList(rows.collect { id, path ->
        def ref = file(path, checkIfExists: false)
        // Path has no parentFile; the parent is the path minus its last
        // element.
        def parent = ref.parent
        def sumsPath = parent ? "${parent}/md5sum.txt" : 'md5sum.txt'
        def sums = file(sumsPath, checkIfExists: false)
        tuple(id, ref, sums.exists() ? sums : [])
    })

    VALIDATE_REFERENCES(ch_references, isTrue(params.abort_on_warn, 'abort_on_warn'))
}
