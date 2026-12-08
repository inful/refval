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

System.exit(runner.summary())
