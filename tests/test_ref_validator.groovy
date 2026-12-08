// Unit tests for RefValidator - the reference validation library.
//
// Run with:
//
//   groovy -cp modules/nf-core/ref_validate tests/test_ref_validator.groovy
//
// The library lives in the module's own directory, not in a repo-root lib/:
// projectDir is the *including* pipeline's root, so a repo-root lib/ does
// not travel to consumers. moduleDir does.

def ctx = evaluate(new File('tests/test_runner.groovy'))
def runner = ctx.runner

// A reference directory in a temp dir, with a sibling md5sum.txt.
def makeRefDir = { Map files ->
    def dir = File.createTempDir('refval')
    files.each { name, content ->
        new File(dir, name).text = content
    }
    return dir
}

// The md5sum.txt line for a file, in GNU binary form.
def sumsLine = { String hash, String name ->
    "${hash} *./${name}\n"
}

runner.test("parses a GNU binary-mode line with the ./ prefix") {
    def e = RefValidator.parseSumsLine('c92cbc9d2ade51955efde0051436b9ce *./bedfile.bed')
    assert e.hash == 'c92cbc9d2ade51955efde0051436b9ce'
    assert e.name == './bedfile.bed'
}

runner.test("parses a line without the * marker") {
    def e = RefValidator.parseSumsLine('c92cbc9d2ade51955efde0051436b9ce  bedfile.bed')
    assert e.hash == 'c92cbc9d2ade51955efde0051436b9ce'
    assert e.name == 'bedfile.bed'
}

runner.test("lowercases the hash") {
    def e = RefValidator.parseSumsLine('C92CBC9D2ADE51955EFDE0051436B9CE *./bedfile.bed')
    assert e.hash == 'c92cbc9d2ade51955efde0051436b9ce'
}

runner.test("returns null for a blank line, a comment and a malformed line") {
    assert RefValidator.parseSumsLine('') == null
    assert RefValidator.parseSumsLine('   ') == null
    assert RefValidator.parseSumsLine('# a comment') == null
    assert RefValidator.parseSumsLine('not a checksum line') == null
    // not hex
    assert RefValidator.parseSumsLine('zzzz *./bedfile.bed') == null
    // too short
    assert RefValidator.parseSumsLine('c92cbc9d *./bedfile.bed') == null
}

runner.test("parseSumsFile keys entries by basename") {
    def dir = makeRefDir([
        'md5sum.txt': sumsLine('c92cbc9d2ade51955efde0051436b9ce', 'bedfile.bed') +
                      sumsLine('6a9915e378c9d16b4c5e5e8d237cbfeb', 'sibling.bed')
    ])
    def r = RefValidator.parseSumsFile(new File(dir, 'md5sum.txt'))
    assert r.entries['bedfile.bed'] == 'c92cbc9d2ade51955efde0051436b9ce'
    assert r.entries['sibling.bed'] == '6a9915e378c9d16b4c5e5e8d237cbfeb'
    assert r.entries.size() == 2
    assert r.malformed == []
}

runner.test("parseSumsFile keys an entry by basename even when the line carries a path") {
    // The md5sum.txt may name the file with a path prefix; the lookup key
    // is the basename, so the entry still matches.
    def dir = makeRefDir([
        'md5sum.txt': sumsLine('c92cbc9d2ade51955efde0051436b9ce', 'subdir/bedfile.bed')
    ])
    def r = RefValidator.parseSumsFile(new File(dir, 'md5sum.txt'))
    assert r.entries['bedfile.bed'] == 'c92cbc9d2ade51955efde0051436b9ce'
    assert r.entries.size() == 1
}

runner.test("parseSumsFile returns empty entries and no malformed lines for a missing file") {
    def r = RefValidator.parseSumsFile(new File('/nonexistent/md5sum.txt'))
    assert r.entries == [:]
    assert r.malformed == []
}

runner.test("parseSumsFile reports a malformed line instead of dropping it") {
    // A dropped line becomes "no entry" -> WARN -> a reference nobody
    // checked, passing quietly. It must be reported.
    def dir = makeRefDir([
        'md5sum.txt': sumsLine('c92cbc9d2ade51955efde0051436b9ce', 'bedfile.bed') +
                      'GARBAGE LINE\n'
    ])
    def r = RefValidator.parseSumsFile(new File(dir, 'md5sum.txt'))
    assert r.entries.size() == 1
    assert r.malformed.size() == 1
    assert r.malformed[0].contains('GARBAGE')
}

runner.test("parseSumsFile skips blank lines and comments without calling them malformed") {
    def dir = makeRefDir([
        'md5sum.txt': '\n# a comment\n' +
                      sumsLine('c92cbc9d2ade51955efde0051436b9ce', 'bedfile.bed') +
                      '\n'
    ])
    def r = RefValidator.parseSumsFile(new File(dir, 'md5sum.txt'))
    assert r.entries.size() == 1
    assert r.malformed == []
}

// --- md5 -------------------------------------------------------------------

runner.test("md5 of a known file is its digest") {
    def dir = makeRefDir(['bedfile.bed': 'chr1\t100\t200\n'])
    assert RefValidator.md5(new File(dir, 'bedfile.bed')) == 'c92cbc9d2ade51955efde0051436b9ce'
}

// --- formatProblem ---------------------------------------------------------

runner.test("formatProblem accepts a BED with three columns") {
    def dir = makeRefDir(['x.bed': 'chr1\t100\t200\n'])
    assert RefValidator.formatProblem(new File(dir, 'x.bed')) == null
}

runner.test("formatProblem rejects a BED with fewer than three columns") {
    def dir = makeRefDir(['x.bed': 'chr1\t100\n'])
    def p = RefValidator.formatProblem(new File(dir, 'x.bed'))
    assert p != null
    assert p.contains('3')
}

runner.test("formatProblem skips a BED comment line when looking for the first data row") {
    def dir = makeRefDir(['x.bed': '# a comment\nchr1\t100\t200\n'])
    assert RefValidator.formatProblem(new File(dir, 'x.bed')) == null
}

runner.test("formatProblem accepts a FASTA that starts with >") {
    def dir = makeRefDir(['x.fasta': '>chr1\nACGT\n'])
    assert RefValidator.formatProblem(new File(dir, 'x.fasta')) == null
}

runner.test("formatProblem rejects a FASTA that does not start with >") {
    def dir = makeRefDir(['x.fasta': 'ACGT\n'])
    def p = RefValidator.formatProblem(new File(dir, 'x.fasta'))
    assert p != null
    assert p.contains('>')
}

runner.test("formatProblem accepts a VCF with the v4 header") {
    def dir = makeRefDir(['x.vcf': '##fileformat=VCFv4\n#CHROM\tPOS\n'])
    assert RefValidator.formatProblem(new File(dir, 'x.vcf')) == null
}

runner.test("formatProblem rejects a VCF without the v4 header") {
    def dir = makeRefDir(['x.vcf': '#CHROM\tPOS\n'])
    def p = RefValidator.formatProblem(new File(dir, 'x.vcf'))
    assert p != null
    assert p.contains('VCFv4')
}

runner.test("formatProblem accepts a gzip file and rejects one without the magic bytes") {
    def dir = File.createTempDir('refval')
    // gzip magic 1f 8b, written by hand so the fixture does not need gzip
    new File(dir, 'good.gz').bytes = [0x1f, 0x8b, 0x08, 0x00] as byte[]
    new File(dir, 'bad.gz').bytes = [0x00, 0x01, 0x02, 0x03] as byte[]
    assert RefValidator.formatProblem(new File(dir, 'good.gz')) == null
    def p = RefValidator.formatProblem(new File(dir, 'bad.gz'))
    assert p != null
    assert p.contains('gzip')
}

runner.test("formatProblem rejects a missing file, a directory and an empty file") {
    def dir = File.createTempDir('refval')
    def missing = new File(dir, 'nope.bed')
    assert RefValidator.formatProblem(missing).contains('does not exist')
    assert RefValidator.formatProblem(dir).contains('directory')
    new File(dir, 'empty.bed').text = ''
    assert RefValidator.formatProblem(new File(dir, 'empty.bed')).contains('empty')
}

runner.test("formatProblem does not check an extension it does not know") {
    def dir = makeRefDir(['x.txt': 'anything at all\n'])
    assert RefValidator.formatProblem(new File(dir, 'x.txt')) == null
}

// --- validate --------------------------------------------------------------

runner.test("validate passes a reference whose md5 matches the entry") {
    def dir = makeRefDir([
        'bedfile.bed': 'chr1\t100\t200\n',
        'md5sum.txt': sumsLine('c92cbc9d2ade51955efde0051436b9ce', 'bedfile.bed')
    ])
    def r = RefValidator.validate('bedA', new File(dir, 'bedfile.bed').path)
    assert r.id == 'bedA'
    assert r.status == 'PASS'
    assert r.expected == 'c92cbc9d2ade51955efde0051436b9ce'
    assert r.actual == 'c92cbc9d2ade51955efde0051436b9ce'
    assert r.detail == ''
}

runner.test("validate fails a reference whose content changed") {
    def dir = makeRefDir([
        'bedfile.bed': 'chr1\t100\t200\nDIFFERENT\n',
        'md5sum.txt': sumsLine('c92cbc9d2ade51955efde0051436b9ce', 'bedfile.bed')
    ])
    def r = RefValidator.validate('bedA', new File(dir, 'bedfile.bed').path)
    assert r.status == 'FAIL'
    assert r.detail.contains('md5 mismatch')
    assert r.expected == 'c92cbc9d2ade51955efde0051436b9ce'
    assert r.actual != r.expected
}

runner.test("validate warns a reference that has no entry in its md5sum.txt") {
    def dir = makeRefDir([
        'onlyfile.bed': 'chr1\t100\t200\n',
        'md5sum.txt': sumsLine('c92cbc9d2ade51955efde0051436b9ce', 'other.bed')
    ])
    def r = RefValidator.validate('only', new File(dir, 'onlyfile.bed').path)
    assert r.status == 'WARN'
    assert r.detail.contains('no entry')
    assert r.expected == '-'
}

runner.test("validate fails a reference that does not exist") {
    def dir = makeRefDir(['md5sum.txt': ''])
    def r = RefValidator.validate('gone', new File(dir, 'gone.bed').path)
    assert r.status == 'FAIL'
    assert r.detail.contains('does not exist')
    assert r.actual == '-'
}

runner.test("validate fails a reference whose own md5sum.txt line is malformed") {
    def dir = makeRefDir([
        'bedfile.bed': 'chr1\t100\t200\n',
        'md5sum.txt': 'GARBAGE *./bedfile.bed\n'
    ])
    def r = RefValidator.validate('bedA', new File(dir, 'bedfile.bed').path)
    assert r.status == 'FAIL'
    assert r.detail.contains('GARBAGE')
}

runner.test("validate passes a reference when a DIFFERENT file's line is malformed") {
    // The narrow blast radius: one stray bad line must not fail the
    // references that are fine.
    def dir = makeRefDir([
        'bedfile.bed': 'chr1\t100\t200\n',
        'md5sum.txt': sumsLine('c92cbc9d2ade51955efde0051436b9ce', 'bedfile.bed') +
                      'GARBAGE *./other.bed\n'
    ])
    def r = RefValidator.validate('bedA', new File(dir, 'bedfile.bed').path)
    assert r.status == 'PASS'
}

runner.test("validate warns a reference whose md5sum.txt does not exist at all") {
    def dir = makeRefDir(['bedfile.bed': 'chr1\t100\t200\n'])
    def r = RefValidator.validate('bedA', new File(dir, 'bedfile.bed').path)
    assert r.status == 'WARN'
    assert r.detail.contains('no entry')
}

runner.test("validate handles a reference path with no directory part") {
    // A staged path inside a task's work directory has no parent, so the
    // sibling md5sum.txt is looked up in the current directory. Resolving
    // the parent must not blow up on a null.
    def r = RefValidator.validate('bare', 'no-such-file-here.bed')
    assert r.status == 'FAIL'
    assert r.detail.contains('does not exist')
}

// --- row -------------------------------------------------------------------

runner.test("row writes the six columns tab separated") {
    def r = [id: 'bedA', file: '/refs/x.bed', status: 'PASS',
             expected: 'aaa', actual: 'aaa', detail: '']
    assert RefValidator.row(r) == "bedA\t/refs/x.bed\tPASS\taaa\taaa\t\n"
}

System.exit(runner.summary())
