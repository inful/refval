// The reference validation logic.
//
// Pure Groovy: no dependencies beyond what Nextflow already ships.
//
// The library lives NEXT TO main.nf in the module's directory, not in a
// repo-root lib/: projectDir is the *including* pipeline's root, so a
// repo-root lib/ does not travel to a consumer that installs this module.
// moduleDir does resolve to the module's own directory.
//
// The md5sum.txt convention: one file per reference directory, listing
// every file in it, in GNU's format - 32 hex characters, whitespace, an
// optional '*' (the binary marker), then the filename. The lookup key is
// the BASENAME: a reference is validated by finding its own entry in its
// sibling md5sum.txt, whether that file lists one entry or twenty.

class RefValidator {

    /**
     * Parse one md5sum.txt line: "<32 hex> *./name" or "<32 hex>  name".
     * Returns null for a blank line, a comment, or a line that is not a
     * checksum entry.
     */
    static Map parseSumsLine(String line) {
        def t = line?.trim()
        if (!t || t.startsWith('#')) return null
        def m = (t =~ /^([0-9a-fA-F]{32})\s+[*]?(.+)$/)
        if (!m.matches()) return null
        [hash: m.group(1).toLowerCase(), name: m.group(2).trim()]
    }

    /**
     * Read an md5sum.txt into its entries, keyed by basename.
     *
     * Returns [entries: {basename -> hash}, malformed: List<String>].
     *
     * The malformed list matters: a line that cannot be parsed must not be
     * dropped, because a dropped line becomes "no entry" for that file,
     * which is a WARN - a reference nobody checked, passing quietly. A
     * malformed line is reported so the caller can fail that reference.
     */
    static Map parseSumsFile(File sums) {
        def entries = [:]
        def malformed = []
        if (sums == null || !sums.exists()) return [entries: entries, malformed: malformed]
        sums.readLines().each { line ->
            if (!line?.trim() || line.trim().startsWith('#')) return
            def e = parseSumsLine(line)
            if (e) {
                entries[new File(e.name).name] = e.hash
            } else {
                malformed << line.trim()
            }
        }
        [entries: entries, malformed: malformed]
    }

    /** The MD5 of a file, streamed. */
    static String md5(File f) {
        def md = java.security.MessageDigest.getInstance('MD5')
        f.withInputStream { ins ->
            byte[] buf = new byte[1 << 16]
            int n
            while ((n = ins.read(buf)) > 0) md.update(buf, 0, n)
        }
        md.digest().encodeHex().toString()
    }

    /** The first n bytes of a file, as a byte array. */
    private static byte[] head(File f, int n) {
        def bytes = new byte[(int) Math.min(n, f.length())]
        f.withInputStream { ins -> ins.read(bytes, 0, bytes.length) }
        bytes
    }

    /** The first n bytes of a file, as text. */
    private static String headText(File f, int n = 65536) {
        new String(head(f, n), 'ISO-8859-1')
    }

    /**
     * A cheap structural check of a reference file.
     *
     * Returns null when the file is fine, or when its format is not this
     * module's business - an unknown extension is not checked. Otherwise a
     * human-readable problem.
     *
     * The checks are deliberately structural, not deep: gzip magic bytes, a
     * FASTA that starts with '>', a VCF with its v4 header, a BED row with
     * at least three columns. Deeper validation (FASTA linting, index
     * coherence, contig naming) belongs to other tools.
     */
    static String formatProblem(File f) {
        if (!f.exists()) return 'file does not exist'
        if (f.isDirectory()) return 'is a directory, not a file'
        if (f.length() == 0) return 'file is empty'

        def name = f.name.toLowerCase()

        if (name.endsWith('.gz') || name.endsWith('.bgz')) {
            def b = head(f, 18)
            if (b.length < 2 || (b[0] & 0xff) != 0x1f || (b[1] & 0xff) != 0x8b) {
                return 'not gzip (bad magic bytes)'
            }
            return null
        }
        if (name.endsWith('.fasta') || name.endsWith('.fa') || name.endsWith('.fna')) {
            def first = headText(f).readLines().find { it.trim() }
            if (!first) return 'file is empty'
            if (!first.startsWith('>')) return 'FASTA does not start with ">"'
            return null
        }
        if (name.endsWith('.vcf')) {
            if (!headText(f).contains('##fileformat=VCFv4')) {
                return 'VCF has no ##fileformat=VCFv4 header'
            }
            return null
        }
        if (name.endsWith('.bed')) {
            def first = headText(f).readLines().find { it.trim() && !it.startsWith('#') }
            if (!first) return 'BED is empty'
            if (first.split('\t').length < 3) return 'BED row has fewer than 3 columns'
            return null
        }
        null   // unknown extension: not checked
    }

    /**
     * The malformed md5sum.txt line that names this reference, or null.
     *
     * A line that cannot be parsed may still name the file it was meant
     * for - "GARBAGE *./bedfile.bed" is a broken entry for bedfile.bed. The
     * blast radius is narrow on purpose: only the reference it names fails,
     * not every reference sharing the md5sum.txt.
     */
    private static String malformedFor(File ref, List malformed) {
        def base = ref.name
        malformed.find { line ->
            def t = line.trim()
            // The name is whatever follows the hash-ish prefix: take the
            // last whitespace-separated token and strip the '*' marker.
            def token = t.split(/\s+/).last()?.replaceFirst(/^\*/, '')
            token == base || token == "./${base}"
        }
    }

    /**
     * Validate one reference.
     *
     * The md5sum.txt is the reference's sibling - the expectation travels
     * with the reference, so there is no separate manifest to drift.
     *
     * Returns [id, file, status, expected, actual, detail], where status is
     * PASS, WARN (no expectation recorded) or FAIL.
     */
    static Map validate(String id, String refPath) {
        def ref = new File(refPath)
        // A staged path inside a task's work directory has no parent
        // directory, so the sibling md5sum.txt is looked up in the current
        // directory. new File(null, name) is an ambiguous overload.
        def parent = ref.parentFile
        def sums = parent ? new File(parent, 'md5sum.txt') : new File('md5sum.txt')
        def parsed = parseSumsFile(sums)
        def want = parsed.entries[ref.name]

        def problem = formatProblem(ref)
        def actual = problem ? null : md5(ref)

        def status
        def detail
        if (problem) {
            status = 'FAIL'
            detail = problem
        }
        else {
            def broken = malformedFor(ref, parsed.malformed)
            if (broken != null) {
                status = 'FAIL'
                detail = "malformed entry in ${sums.path}: ${broken}"
            }
            else if (want == null) {
                status = 'WARN'
                detail = "no entry for ${ref.name} in ${sums.path}"
            }
            else if (actual != want) {
                status = 'FAIL'
                detail = "md5 mismatch: expected ${want}, got ${actual}"
            }
            else {
                status = 'PASS'
                detail = ''
            }
        }

        [id: id, file: ref.path, status: status,
         expected: want ?: '-', actual: actual ?: '-', detail: detail]
    }

    /** One report row: the six columns, tab separated. */
    static String row(Map r) {
        [r.id, r.file, r.status, r.expected, r.actual, r.detail].join('\t') + '\n'
    }

    /**
     * Entry point: groovy -cp lib lib/RefValidator.groovy <id> <refPath> <outFile>
     *
     * Writes the row and exits 0 whatever the verdict. A FAIL is a ROW,
     * not an exit status: a failed process produces no output, so a chain
     * that collects its outputs would lose the failure entirely and there
     * would be no report.
     */
    static void main(String[] args) {
        def r = validate(args[0], args[1])
        new File(args[2]).text = row(r)
    }
}
