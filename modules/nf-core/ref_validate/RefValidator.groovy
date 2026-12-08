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
}
