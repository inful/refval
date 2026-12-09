# refval Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build `refval`, a Nextflow component that verifies pipeline reference files (existence, format, MD5 against the sibling `md5sum.txt`) and writes a report of the references used.

**Architecture:** Pure Groovy in a module-local library (`RefValidator.groovy`), wrapped by three Nextflow processes: `REFVAL` (one per reference, always exits 0 — the verdict travels in the row), `REPORT` (collects rows into a sorted TSV, always succeeds so the report survives a failure), and `GATE` (exits 1 on any `FAIL`, or on any `WARN` when `abort_on_warn` is set). The reference and its `md5sum.txt` are staged `path` inputs so they are visible inside a container; the library sits next to `main.nf` and is staged as a `path` input too, so it travels with the module.

**Tech Stack:** Nextflow DSL2 (>= 22.10), Groovy 4 (the version Nextflow ships), plain Groovy unit tests (no JUnit), `nf-test` for the workflow layer, Nextflow's built-in `md5`/`MessageDigest` — no third-party dependencies.

**Spec:** `docs/superpowers/specs/2026-12-08-refval-design.md` — the plan argues from the spec, so the spec travels with it; executors read both.

## Status: implemented (2026-12-08)

All six tasks are done, in the order below, each with its own commit.
PR: <https://github.com/inful/refval/pull/1> (branch `feat/validate-references`).

What the build changed against the plan:

- **Task 2 added a `versions.yml` output** to `REFVAL`, so the sub-workflow
  can emit `versions` as the spec's contract requires.
- **The nf-test suites were split into four files** (`main.nf.test`,
  `ref_report.nf.test`, `ref_gate.nf.test`, `validate_references.nf.test`).
  nf-test 0.9.x runs one suite per file, so a file with several
  `nextflow_process` blocks runs only the first.
- **A `mise.toml` was added**, pinning `java` and `groovy`. The tasks shell
  out to `groovy`, and the *consumer's* environment has to provide it too.
- **A `test/check_consumer.sh` was added** (a seventh task, not in the
  original plan). It vendors `subworkflows/` and `modules/` the way
  `nf-core subworkflows install` does — no `lib/` to copy — and runs the
  component from a consuming pipeline. It found two bugs every other suite
  missed: a `publishDir` of null fails the run when the consumer defines
  no `params.outdir`, and the consumer needs `groovy` on PATH. It is now
  part of `bin/test.sh`.
- **The report's `publishDir` became conditional** on `params.outdir`,
  for the reason above.

Two Nextflow behaviours worth remembering, both measured here:
`publishDir` of null is an error, and a pipe cannot carry a second
argument (`ch | PROC(value)` fails; `PROC(ch, value)` works).

## CI

Added after the implementation, in a separate commit: `.github/workflows/ci.yml`
runs a manifest lint, a structural check of the nf-core layout, the library's
unit tests, and the test suites on a matrix of Nextflow versions (22.10.8,
25.10.4, 26.04.4 — each with the Java it supports).

The matrix found two bugs the local tests could not:

- **Nextflow 22.10 only supports Java up to 18.** The job failed with
  "Cannot find Java or it's a wrong version". Each matrix entry now carries
  the Java it needs.
- **Nextflow 22.10 resolves a `publishDir` path before the `enabled` flag.**
  A null path fails the task with "Cannot invoke method toAbsolutePath() on
  null object" even when publishing is switched off. The path must never be
  null; the `enabled` flag does the switching.

Both were invisible locally: the same checks passed on macOS in a dozen
configurations and failed only on the Linux CI runner. The matrix was the
reproduction.

## Global Constraints

- **Nextflow >= 22.10** (DSL2). Same floor as the sibling repo `nextflow-reshape`.
- **Pure Groovy.** No Python, no extra runtime dependencies, no containers for the validation itself. The only tools are Nextflow and Groovy.
- **The Groovy library lives next to `main.nf` in the module directory** (`modules/nf-core/ref_validate/RefValidator.groovy`), NOT in a repo-root `lib/`. Reason: `projectDir` is the *including* pipeline's root, so a repo-root `lib/` does not travel to consumers; `moduleDir` does resolve to the module's own directory.
- **The library must be staged as a `path` input, not copied from `${moduleDir}`.** Reason: `moduleDir` is a host path that is not mounted inside a container — verified: `cp ${moduleDir}/RefValidator.groovy lib/` fails inside a container with "No such file or directory".
- **The reference and its `md5sum.txt` are staged `path` inputs.** Reason: an in-place path (a string, never staged) is invisible inside a container unless it lives under the launch directory — verified.
- **`REFVAL` always exits 0.** The verdict is row content, never the exit status. Reason: a failed `REFVAL` produces no output row, so `collect()` never completes, so `REPORT` never runs and there is **no report at all** — verified.
- **Every reference gets exactly one row**, including internal errors.
- **The report is TSV**, sorted by reference id, with **full 32-hex** MD5 values. Column order: `reference`, `file`, `status`, `expected_md5`, `actual_md5`, `detail`.
- **`WARN` does not abort by default.** `--abort_on_warn true` makes the gate abort on `WARN` too. The flag lives on the gate, not on the check: the row's verdict is `WARN` either way.
- **A malformed `md5sum.txt` line fails only the reference it names** — not every reference sharing that file.
- **An empty reference list fails loudly.**
- **No output-directory input.** The report is published with `publishDir`; the caller decides where it goes.
- **No `errorStrategy` override.** The component does not set one.
- **Commit format: Conventional Commits** — `type(scope): subject`, with `feat:`, `fix:`, `test:`, `docs:`, `chore:`, `refactor:` as appropriate.

## Review Focus

Five input classes or failure modes the spec implies that no single task's tests obviously exercise. Each line gets a test, in the task named beside it.

1. **A `md5sum.txt` with a malformed line next to a good line** (Task 1) — a reasonable person expects the good reference to still pass and the bad one to be named, not the whole file to fail.
2. **A reference whose basename appears in `md5sum.txt` under a different path** (Task 1) — e.g. the entry says `subdir/x.bed` but the file is `x.bed`; the lookup is by basename, so it must still match.
3. **A `md5sum.txt` written with the `*` binary marker vs. without** (Task 1) — both are valid GNU output and both must parse.
4. **A reference file that is a directory, or zero bytes** (Task 1) — must be a `FAIL` row, never a crash and never a `PASS`.
5. **A reference whose `md5sum.txt` does not exist at all** (Task 2) — must be `WARN` (or `FAIL` with `abort_on_warn`), never a crash, and the report must still exist.

---

### Task 1: The validation library

**Files:**
- Create: `modules/nf-core/ref_validate/RefValidator.groovy`
- Test: `tests/test_ref_validator.groovy`
- Test: `tests/test_runner.groovy`
- Create: `tests/data/` fixtures (generated by the test itself where possible)

**Interfaces:**
- Consumes: nothing (first task).
- Produces:
  - `class RefValidator` with these static methods, all used by later tasks:
    - `static Map parseSumsLine(String line)` → `null` for a blank/comment/unparseable line, else `[hash: String (32 lowercase hex), name: String]`
    - `static Map parseSumsFile(File sums)` → `{basename -> hash}`; `[:]` when the file is absent or unreadable
    - `static String md5(File f)` → 32 lowercase hex
    - `static String formatProblem(File f)` → `null` when the format is fine or not this module's business, else a human-readable problem string
    - `static Map validate(String id, String refPath)` → `[id: String, file: String, status: 'PASS'|'WARN'|'FAIL', expected: String, actual: String, detail: String]`
    - `static String row(Map r)` → one TSV line ending in `\n`
    - `static void main(String[] args)` → `args[0]`=id, `args[1]`=refPath, `args[2]`=outFile; writes `row(validate(...))` to `outFile`

**Context:** `md5sum.txt` lives in the same directory as the reference. One file per directory, listing every file in it. The lookup key is the **basename** — a reference is validated by finding its own entry in its sibling `md5sum.txt`, whether that file lists one entry or twenty.

- [ ] **Step 1: Write the failing test — the `md5sum.txt` parser**

Create `tests/test_runner.groovy` as the shared harness (a `TestRunner` class with `test(String name, Closure body)` that catches `Throwable`, counts pass/fail, prints `PASS`/`FAIL` lines, and a `summary()` that prints `Results: N passed, M failed` and returns 0 or 1; the file returns a map `[runner: new TestRunner(), dataDir: new File('tests/data')]`).

Then create `tests/test_ref_validator.groovy`, which loads the harness with `def ctx = evaluate(new File('tests/test_runner.groovy'))`, uses `ctx.runner`, and calls `ctx.runner.summary()` at the end (its exit code is the file's exit code).

Its first tests, on `RefValidator.parseSumsLine`:

```groovy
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
runner.test("returns null for a blank line, a comment and a malformed line") {
    assert RefValidator.parseSumsLine('') == null
    assert RefValidator.parseSumsLine('   ') == null
    assert RefValidator.parseSumsLine('# a comment') == null
    assert RefValidator.parseSumsLine('not a checksum line') == null
    assert RefValidator.parseSumsLine('zzzz *./bedfile.bed') == null   // not hex
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `groovy -cp modules/nf-core/ref_validate tests/test_ref_validator.groovy`
Expected: FAIL — `RefValidator` is not found (the class does not exist yet).

- [ ] **Step 3: Implement `parseSumsLine` in `modules/nf-core/ref_validate/RefValidator.groovy`**

The class header and this method only — nothing else yet:

```groovy
class RefValidator {
    static Map parseSumsLine(String line) {
        def t = line?.trim()
        if (!t || t.startsWith('#')) return null
        def m = (t =~ /^([0-9a-fA-F]{32})\s+[*]?(.+)$/)
        if (!m.matches()) return null
        [hash: m.group(1).toLowerCase(), name: m.group(2).trim()]
    }
}
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `groovy -cp modules/nf-core/ref_validate tests/test_ref_validator.groovy`
Expected: `Results: 4 passed, 0 failed`.

- [ ] **Step 5: Extend the test — `parseSumsFile` (basename keying) and malformed-line reporting**

Add to `tests/test_ref_validator.groovy`, writing a temporary `md5sum.txt` into a `File.createTempDir()`:

```groovy
runner.test("parseSumsFile keys entries by basename") {
    def dir = File.createTempDir()
    def sums = new File(dir, 'md5sum.txt')
    sums.text = 'c92cbc9d2ade51955efde0051436b9ce *./bedfile.bed\n6a9915e378c9d16b4c5e5e8d237cbfeb *./sibling.bed\n'
    def m = RefValidator.parseSumsFile(sums)
    assert m['bedfile.bed'] == 'c92cbc9d2ade51955efde0051436b9ce'
    assert m['sibling.bed'] == '6a9915e378c9d16b4c5e5e8d237cbfeb'
    assert m.size() == 2
}
runner.test("parseSumsFile returns an empty map for a missing file") {
    assert RefValidator.parseSumsFile(new File('/nonexistent/md5sum.txt')) == [:]
}
```

Then add the **`parseSumsFileMalformed`** behaviour: the parser must not silently drop a malformed line, because a dropped line becomes "no entry" → `WARN` → a reference nobody checked, passing quietly. Extend `parseSumsFile` to return `[entries: Map, malformed: List<String>]` — the entries keyed by basename, and `malformed` holding the offending lines verbatim.

**Interfaces (revised for Task 1):**
- `static Map parseSumsFile(File sums)` → `[entries: {basename -> hash}, malformed: List<String>]`; `entries` is `[:]` and `malformed` is `[]` when the file is absent.

Update the parser test to the new shape:
```groovy
runner.test("parseSumsFile keys entries by basename") {
    ...
    def r = RefValidator.parseSumsFile(sums)
    assert r.entries['bedfile.bed'] == 'c92cbc9d2ade51955efde0051436b9ce'
    assert r.entries.size() == 2
    assert r.malformed == []
}
runner.test("parseSumsFile reports a malformed line instead of dropping it") {
    def dir = File.createTempDir()
    def sums = new File(dir, 'md5sum.txt')
    sums.text = 'c92cbc9d2ade51955efde0051436b9ce *./bedfile.bed\nGARBAGE LINE\n'
    def r = RefValidator.parseSumsFile(sums)
    assert r.entries.size() == 1
    assert r.malformed.size() == 1
    assert r.malformed[0].contains('GARBAGE')
}
```

- [ ] **Step 6: Run the test to verify it fails**

Run: `groovy -cp modules/nf-core/ref_validate tests/test_ref_validator.groovy`
Expected: FAIL — `parseSumsFile` returns a flat Map, so `r.entries` is null.

- [ ] **Step 7: Implement `parseSumsFile` returning entries and malformed lines**

```groovy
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
```

- [ ] **Step 8: Run the test to verify it passes**

Run: `groovy -cp modules/nf-core/ref_validate tests/test_ref_validator.groovy`
Expected: `Results: 7 passed, 0 failed`.

- [ ] **Step 9: Extend the test — `md5`, `formatProblem`, `validate`**

Add tests that build a small reference directory in a temp dir:

```groovy
// A helper in the test file:
def makeRef = { String name, String content ->
    def dir = File.createTempDir()
    def f = new File(dir, name)
    f.text = content
    [dir: dir, file: f]
}
```

Tests:
- `md5` of a known-content file equals the known digest (compute the expected value with `md5 -q` at build time and paste it in).
- `formatProblem` returns null for a `.bed` with 3+ tab-separated columns, and a non-null message for one with 2 columns.
- `formatProblem` returns null for a `.fasta` starting with `>`, and non-null for one that does not.
- `formatProblem` returns null for a `.vcf` containing `##fileformat=VCFv4`, and non-null for one without it.
- `formatProblem` returns null for a `.gz` with gzip magic bytes, and non-null for a `.gz` whose first two bytes are not `1f 8b`.
- `formatProblem` returns non-null for a zero-byte file and for a directory.
- `validate` on a good reference with a matching entry returns `status == 'PASS'` and `actual == expected`.
- `validate` on a reference whose content changed returns `status == 'FAIL'` and `detail` containing "md5 mismatch".
- `validate` on a reference with **no entry** in `md5sum.txt` returns `status == 'WARN'`.
- `validate` on a **missing** file returns `status == 'FAIL'` and `detail` containing "does not exist".
- `validate` on a reference whose `md5sum.txt` has a **malformed line naming it** returns `status == 'FAIL'` and `detail` naming the malformed line.
- `validate` on a reference whose `md5sum.txt` has a malformed line naming a **different** file still returns `status == 'PASS'` (the narrow blast radius).

- [ ] **Step 10: Run the test to verify it fails**

Run: `groovy -cp modules/nf-core/ref_validate tests/test_ref_validator.groovy`
Expected: FAIL — `md5`, `formatProblem` and `validate` are not defined.

- [ ] **Step 11: Implement `md5`, `formatProblem` and `validate`**

`md5` streams the file through `java.security.MessageDigest.getInstance('MD5')` with a 64 KiB buffer and returns `digest().encodeHex().toString()`.

`formatProblem` checks, in order: not exists → "file does not exist"; is a directory → "is a directory, not a file"; zero length → "file is empty". Then, by extension:
- `.gz`/`.bgz`: read the first 18 bytes; if the first two are not `1f 8b` → "not gzip (bad magic bytes)"; else null.
- `.fasta`/`.fa`/`.fna`: first non-blank line must start with `>`.
- `.vcf`: must contain `##fileformat=VCFv4`.
- `.bed`: first non-blank, non-`#` line must have ≥3 tab-separated columns.
- anything else: null (not this module's business).

`validate` resolves the sibling `md5sum.txt` as `new File(ref.parentFile, 'md5sum.txt')`, then decides:
1. `formatProblem(ref)` non-null → `FAIL` with that problem, `actual` = `'-'`.
2. the reference's own entry is named by a malformed line → `FAIL`, `detail` naming the malformed line. (A malformed line is attributed to the reference it names: match the malformed line's trailing token against the reference's basename.)
3. no entry at all → `WARN`, `detail` "no entry for <name> in <md5sum.txt path>", `actual` = the computed MD5 (so the report can carry the fingerprint of an unrecorded file), `expected` = `'-'`.
4. entry present but the MD5 differs → `FAIL`, `detail` "md5 mismatch: expected <x>, got <y>".
5. otherwise → `PASS`, `detail` = `''`.

`row(Map r)` joins `[id, file, status, expected, actual, detail]` with tabs and appends `\n`.

`main(String[] args)` writes `row(validate(args[0], args[1]))` to `args[2]`.

- [ ] **Step 12: Run the test to verify it passes**

Run: `groovy -cp modules/nf-core/ref_validate tests/test_ref_validator.groovy`
Expected: `Results: N passed, 0 failed` with N the number of tests added.

- [ ] **Step 13: Commit**

```bash
git add modules/nf-core/ref_validate/RefValidator.groovy tests/test_runner.groovy tests/test_ref_validator.groovy
git commit -m "feat(refval): add the reference validation library"
```

---

### Task 2: The REFVAL module

**Files:**
- Create: `modules/nf-core/ref_validate/main.nf`
- Create: `modules/nf-core/ref_validate/meta.yml`
- Test: `subworkflows/nf-core/validate_references/tests/main.nf.test` (the nf-test file is created in Task 5; Task 2's behaviour is covered by the library tests plus the module's own smoke run)

**Interfaces:**
- Consumes: `RefValidator` from Task 1 — `static void main(String[] args)` with `args[0]`=id, `args[1]`=refPath, `args[2]`=outFile.
- Produces: the process `REFVAL`:
  - `take:` `tuple val(id), path(reference), path(sums)` — plus `path library` (the staged `RefValidator.groovy`)
  - `emit:` `tuple val(id), path('<id>.row.tsv')` — one row per reference

- [ ] **Step 1: Write the failing test — the module's process definition**

Because `REFVAL` is a Nextflow process, its "test" is an nf-test case. Create the nf-test file now with the first case, so the workflow suite exists from the start:

`subworkflows/nf-core/validate_references/tests/main.nf.test`:

```groovy
nextflow_process {

    name "Test REFVAL"
    script "../../../modules/nf-core/ref_validate/main.nf"
    process "REFVAL"

    tag "modules"
    tag "modules/nfcore"
    tag "modules/ref_validate"

    test("a reference with a matching md5sum entry passes") {

        when {
            params { }
            process {
                """
                input[0] = [
                    'bedA',
                    file('${projectDir}/../../../../tests/data/refs/good/bedfile.bed'),
                    file('${projectDir}/../../../../tests/data/refs/good/md5sum.txt')
                ]
                input[1] = file('${projectDir}/../../../../modules/nf-core/ref_validate/RefValidator.groovy')
                """
            }
        }

        then {
            assert process.success
            assert process.out.rows.size() == 1
            def row = process.out.rows[0][1].readLines()[0].split('\t')
            assert row[0] == 'bedA'
            assert row[2] == 'PASS'
        }
    }
}
```

Create the fixture `tests/data/refs/good/` with `bedfile.bed` (three tab-separated columns) and an `md5sum.txt` holding its real MD5 in GNU binary form (`<hash> *./bedfile.bed`).

- [ ] **Step 2: Run the test to verify it fails**

Run: `nf-test test subworkflows/nf-core/validate_references/tests/main.nf.test`
Expected: FAIL — the module file `modules/nf-core/ref_validate/main.nf` does not exist.

- [ ] **Step 3: Create `modules/nf-core/ref_validate/main.nf`**

```groovy
process REFVAL {
    tag "$id"

    input:
    tuple val(id), path(reference), path(sums)
    path library

    output:
    tuple val(id), path("${id}.row.tsv"), emit: rows

    script:
    """
    mkdir -p lib
    cp ${library} lib/
    groovy -cp lib lib/RefValidator.groovy ${id} ${reference} ${id}.row.tsv
    """
}
```

Note the two things this body must get right, both verified during design:
- The library comes in as a **staged `path` input**, not `cp ${moduleDir}/...`. Inside a container `moduleDir` is a host path that is not mounted.
- The process **exits 0 whatever the verdict**. `RefValidator.main` writes the row and returns normally; a `FAIL` is a row, not an exit status. (Do not add `set -e` logic that fails on a non-zero from the validator.)

- [ ] **Step 4: Run the test to verify it passes**

Run: `nf-test test subworkflows/nf-core/validate_references/tests/main.nf.test`
Expected: PASS — one process, one row, status `PASS`.

- [ ] **Step 5: Add the remaining nf-test cases for `REFVAL`**

Add fixtures under `tests/data/refs/`:
- `good/` — `bedfile.bed` + `md5sum.txt` with the right hash.
- `mismatch/` — `bedfile.bed` (content differs from the recorded hash) + `md5sum.txt`.
- `noentry/` — `onlyfile.bed` + an `md5sum.txt` that lists a *different* file.
- `missing/` — a `md5sum.txt` only (the reference itself is absent).
- `malformed/` — `bedfile.bed` + an `md5sum.txt` whose line for `bedfile.bed` is malformed, plus a good line for `other.bed`.

Cases:
- a reference whose md5 differs → `status == 'FAIL'`, `detail` contains "md5 mismatch".
- a reference with no entry → `status == 'WARN'`.
- a missing reference → `status == 'FAIL'`, `detail` contains "does not exist".
- a reference whose own entry is malformed → `status == 'FAIL'`, `detail` names the malformed line.
- **the process succeeds in every one of those cases** — assert `process.success` alongside the status. This is the behaviour that keeps the report alive.
- the row's `actual_md5` column is the full 32 hex characters, not a truncated form.

- [ ] **Step 6: Run the test to verify it passes**

Run: `nf-test test subworkflows/nf-core/validate_references/tests/main.nf.test`
Expected: PASS for every case.

- [ ] **Step 7: Write `modules/nf-core/ref_validate/meta.yml`**

The nf-core module spec, following the sibling repo's shape: `name`, `description`, `keywords`, `input` (the tuple and the library, with types and descriptions), `output` (the rows), `authors`, `maintainers`.

- [ ] **Step 8: Commit**

```bash
git add modules/nf-core/ref_validate/main.nf modules/nf-core/ref_validate/meta.yml subworkflows/nf-core/validate_references/tests/main.nf.test tests/data/refs
git commit -m "feat(refval): add the REFVAL module"
```

---

### Task 3: The REPORT and GATE modules

**Files:**
- Create: `modules/nf-core/ref_report/main.nf`
- Create: `modules/nf-core/ref_report/meta.yml`
- Create: `modules/nf-core/ref_gate/main.nf`
- Create: `modules/nf-core/ref_gate/meta.yml`
- Test: `subworkflows/nf-core/validate_references/tests/main.nf.test` (extended)

**Interfaces:**
- Consumes: `REFVAL.out.rows` from Task 2 — `tuple val(id), path('<id>.row.tsv')`.
- Produces:
  - process `REPORT`: `take:` `path rows` (the collected row files); `emit:` `path 'reference_report.tsv', emit: report`
  - process `GATE`: `take:` `path report`, `val abort_on_warn`; `emit:` `path 'gate.ok', emit: ok`

- [ ] **Step 1: Write the failing test — REPORT sorts and GATE aborts**

Extend `subworkflows/nf-core/validate_references/tests/main.nf.test` with an nf-test for the `REPORT` process: feed it three row files whose ids are `zeta`, `alpha`, `mid` (in that order on disk) and assert the report's rows come out sorted by id, and that the header is exactly `reference\tfile\tstatus\texpected_md5\tactual_md5\tdetail`.

And an nf-test for `GATE`: feed it a report containing one `FAIL` row and assert the process **fails**; feed it a report with only `PASS` rows and assert it succeeds; feed it a report with a `WARN` row and assert it succeeds when `abort_on_warn` is false and **fails** when it is true.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `nf-test test subworkflows/nf-core/validate_references/tests/main.nf.test`
Expected: FAIL — the module files do not exist.

- [ ] **Step 3: Create `modules/nf-core/ref_report/main.nf`**

```groovy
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
```

The `LC_ALL=C sort` is not cosmetic: without it the row order is whatever order the parallel tasks finished in — verified, three runs of the same input produced three different orders — and a report whose purpose is diffing between runs cannot be nondeterministic.

- [ ] **Step 4: Create `modules/nf-core/ref_gate/main.nf`**

```groovy
process GATE {
    input:
    path report
    val abort_on_warn

    output:
    path "gate.ok", emit: ok

    script:
    """
    # awk, not grep -v: the ANSI-C quoting grep needs (\$'...') is not valid
    # inside a Nextflow script block.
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
```

Note the `abort_on_warn` value arrives as the string `"true"`/`"false"` — Nextflow 26 turns `--abort_on_warn true` into the String `"true"`, which is **true** in Groovy. Pass it through as a string and compare against `"true"`; do not rely on Groovy truthiness.

- [ ] **Step 5: Run the tests to verify they pass**

Run: `nf-test test subworkflows/nf-core/validate_references/tests/main.nf.test`
Expected: PASS for every case.

- [ ] **Step 6: Write the two `meta.yml` files**

The nf-core module spec for each, matching the sibling repo's shape.

- [ ] **Step 7: Commit**

```bash
git add modules/nf-core/ref_report modules/nf-core/ref_gate subworkflows/nf-core/validate_references/tests/main.nf.test
git commit -m "feat(refval): add the REPORT and GATE modules"
```

---

### Task 4: The VALIDATE_REFERENCES sub-workflow

**Files:**
- Create: `subworkflows/nf-core/validate_references/main.nf`
- Create: `subworkflows/nf-core/validate_references/meta.yml`
- Test: `subworkflows/nf-core/validate_references/tests/main.nf.test` (extended with a workflow-level suite)

**Interfaces:**
- Consumes: `REFVAL` (Task 2), `REPORT` and `GATE` (Task 3).
- Produces: workflow `VALIDATE_REFERENCES`:
  - `take:` `ch_references` — channel of `tuple val(id), path(reference), path(sums)`; `abort_on_warn` — boolean
  - `emit:` `report` — path to `reference_report.tsv`; `gate` — path to the stamp file; `versions` — path to `versions.yml`

- [ ] **Step 1: Write the failing test — the sub-workflow's emits**

Add an `nf-test` block to `subworkflows/nf-core/validate_references/tests/main.nf.test`:

```groovy
nextflow_workflow {
    name "Test Subworkflow VALIDATE_REFERENCES"
    script "../main.nf"
    workflow "VALIDATE_REFERENCES"

    tag "subworkflows"
    tag "subworkflows_nfcore"
    tag "subworkflows/validate_references"

    test("every reference passes and the report is emitted") {
        when {
            params { }
            workflow {
                """
                input[0] = Channel.of([
                    'bedA',
                    file('${projectDir}/../../../../tests/data/refs/good/bedfile.bed'),
                    file('${projectDir}/../../../../tests/data/refs/good/md5sum.txt')
                ])
                input[1] = false
                """
            }
        }
        then {
            assert workflow.success
            assert workflow.out.report != null
            assert workflow.out.gate != null
            assert workflow.out.versions != null
        }
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `nf-test test subworkflows/nf-core/validate_references/tests/main.nf.test`
Expected: FAIL — the sub-workflow file does not exist.

- [ ] **Step 3: Create `subworkflows/nf-core/validate_references/main.nf`**

```groovy
include { REFVAL }  from '../../../modules/nf-core/ref_validate/main.nf'
include { REPORT }  from '../../../modules/nf-core/ref_report/main.nf'
include { GATE }    from '../../../modules/nf-core/ref_gate/main.nf'

workflow VALIDATE_REFERENCES {
    take:
    ch_references
    abort_on_warn

    main:
    ch_references | REFVAL
    REFVAL.out.rows.map { it[1] }.collect() | REPORT
    REPORT.out.report | GATE

    emit:
    report   = REPORT.out.report
    gate     = GATE.out.ok
    versions = REFVAL.out.versions
}
```

`REFVAL` must also emit a `versions` channel for `versions.yml` (nf-core convention, and the sibling repo's CI checks for it) — add `path "versions.yml", emit: versions` to `REFVAL`'s outputs and write the file in its script body.

- [ ] **Step 4: Run the test to verify it passes**

Run: `nf-test test subworkflows/nf-core/validate_references/tests/main.nf.test`
Expected: PASS.

- [ ] **Step 5: Add the failure-case workflow tests**

Add workflow-level cases:
- one reference with a mismatching hash → `assert workflow.failed`, and the error report names the reference.
- one reference with no entry → `assert workflow.success` (a `WARN` does not abort by default) and the report lists the row with status `WARN`.
- the same case with `input[1] = true` → `assert workflow.failed`.

- [ ] **Step 6: Run the test to verify it passes**

Run: `nf-test test subworkflows/nf-core/validate_references/tests/main.nf.test`
Expected: PASS for every case.

- [ ] **Step 7: Write `subworkflows/nf-core/validate_references/meta.yml`**

The nf-core sub-workflow spec: `name`, `description`, `keywords`, `components` (the three module names), `input`, `output`, `authors`, `maintainers`.

- [ ] **Step 8: Commit**

```bash
git add subworkflows/nf-core/validate_references
git commit -m "feat(refval): add the VALIDATE_REFERENCES sub-workflow"
```

---

### Task 5: The standalone entry point

**Files:**
- Create: `main.nf`
- Create: `nextflow.config`
- Create: `.nf-core.yml`
- Test: `test/check_standalone.sh` (a shell-level check, following the sibling repo's `test/check_*.sh` pattern)

**Interfaces:**
- Consumes: `VALIDATE_REFERENCES` (Task 4).
- Produces: the command-line entry point:
  - `--refs <file>` — a TSV of `id<TAB>path` rows (a `#` comment line is allowed)
  - `--outdir <dir>` — where the report is published
  - `--abort_on_warn <true|false>` — default false
  - Exit code 0 if every reference passed, 1 otherwise.

- [ ] **Step 1: Write the failing test — the standalone entry point**

Create `test/check_standalone.sh` following the sibling repo's pattern: a shell script that creates fixture references in a temp dir, runs `nextflow run main.nf --refs <file> --outdir <dir>`, and asserts on the exit code and the report's contents. Cases:
- all references good → exit 0, and `reference_report.tsv` exists in `--outdir` with the right header and one `PASS` row per reference.
- one reference with a wrong hash → exit 1, and the report **still exists** and names the failing reference. (This is the case that motivates the three-process design: a single process that wrote the report and then failed would publish nothing.)
- an empty `--refs` file → exit non-zero, and the run says so. An empty list must not exit 0 having validated nothing — `collect()` on an empty channel emits nothing, so no report would be produced.
- a reference with no `md5sum.txt` entry → exit 0 by default, and the row's status is `WARN`.
- the same with `--abort_on_warn true` → exit 1.

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash test/check_standalone.sh`
Expected: FAIL — `main.nf` does not exist.

- [ ] **Step 3: Create `main.nf`**

```groovy
include { VALIDATE_REFERENCES } from './subworkflows/nf-core/validate_references/main.nf'

workflow {
    def refsFile = file(params.refs ?: 'refs.tsv')
    ...
    VALIDATE_REFERENCES(ch_references, abort_on_warn)
}
```

The entry point reads `params.refs` as a TSV of `id<TAB>path`, skips blank and `#` lines, and fails loudly when the list is empty. For each row it resolves the sibling `md5sum.txt` as `new File(path).parentFile/md5sum.txt` and passes it as the third tuple element.

- [ ] **Step 4: Run the test to verify it passes**

Run: `bash test/check_standalone.sh`
Expected: PASS for every case.

- [ ] **Step 5: Create `nextflow.config`**

The manifest (`name`, `author`, `description`, `version`, `nextflowVersion = '>=22.10.0'`, `mainScript`), the `params` block (`refs`, `outdir`, `abort_on_warn`), and the `report`/`timeline` blocks pointing under `params.outdir`.

- [ ] **Step 6: Create `.nf-core.yml`**

Following the sibling repo's: `nf_core_version`, `repository_type: pipeline`, and a `lint` block that skips the pipeline-level checks (this is a component, not a standalone pipeline) — `pipeline: false`, `schema_params: false`, `config: false`, `files: false`, `readme: false`.

- [ ] **Step 7: Commit**

```bash
git add main.nf nextflow.config .nf-core.yml test/check_standalone.sh
git commit -m "feat(refval): add the standalone pre-flight entry point"
```

---

### Task 6: The README and the test runner script

**Files:**
- Create: `README.md`
- Create: `bin/test.sh`
- Modify: `subworkflows/nf-core/validate_references/tests/main.nf.test` (add the report-published assertion if not already covered)

**Interfaces:**
- Consumes: everything from Tasks 1-5.
- Produces: `bin/test.sh` with modes `--unit` (the Groovy library tests), `--nf-test` (the workflow suite) and `--smoke` (the standalone check), defaulting to running all three that are available.

- [ ] **Step 1: Write the failing test — the runner script exists and works**

Run: `bash bin/test.sh --unit`
Expected: FAIL — the script does not exist.

- [ ] **Step 2: Create `bin/test.sh`**

Following the sibling repo's script: a mode switch (`--unit`, `--nf-test`, `--smoke`, `--auto`), a clear error when `groovy` or `nf-test` is not on PATH (with install instructions), and a non-zero exit if any suite fails. The unit mode runs `groovy -cp modules/nf-core/ref_validate tests/test_ref_validator.groovy` and tallies the `Results: N passed, M failed` line.

- [ ] **Step 3: Run the test to verify it passes**

Run: `bash bin/test.sh --unit`
Expected: PASS.

- [ ] **Step 4: Write `README.md`**

Cover: what the component does and why (the reference-validation gap), the `md5sum.txt` convention it expects (one per directory, listing every file, GNU format with the optional `*` marker), the standalone usage with `--refs`/`--outdir`/`--abort_on_warn`, the includable usage with the exact `include` line and the exact tuple shape, **the fact that a failing gate only blocks the downstream that consumes `out.gate`** (so a consumer must wire it), the `PASS`/`WARN`/`FAIL` semantics, and the report's columns. Mirror the sibling repo's tone: explain the why, not just the what.

- [ ] **Step 5: Run every suite**

Run: `bash bin/test.sh`
Expected: unit, nf-test and smoke all pass.

- [ ] **Step 6: Commit**

```bash
git add README.md bin/test.sh
git commit -m "docs(refval): add the README and the test runner"
```

---

## Self-Review

**1. Spec coverage.** Every section of the spec maps to a task:

| Spec section | Task |
|---|---|
| The `md5sum.txt` convention (parser, basename lookup) | 1 |
| Existence, format, MD5 checks | 1 |
| Malformed-line handling, narrow blast radius | 1 |
| `REFVAL` always exits 0, one row per reference | 1 (library), 2 (process) |
| REPORT collects and sorts; GATE aborts | 3 |
| `abort_on_warn` | 3 (GATE), 4 (sub-workflow take), 5 (flag) |
| Empty reference list fails loudly | 5 |
| Sub-workflow contract (`take:`/`emit:`, `versions`) | 4 |
| Standalone entry point | 5 |
| Module-local library, staged as a `path` input | 1 (location), 2 (staging) |
| Report columns and sort order | 3 |
| `publishDir` for the report; no output-dir input | 5 |
| Nextflow >= 22.10 floor | 5 (`nextflow.config`) |
| nf-core layout (`.nf-core.yml`, `meta.yml`) | 2, 3, 4, 5 |

No gaps.

**2. Step scan.** Every step names one action with a checkable result. The only code bodies in the plan are the ones the spec pins exactly: the parser regex (fixed by the `md5sum.txt` format), the three process script bodies (fixed by the verified Nextflow mechanics), the awk gate condition (fixed by the `abort_on_warn` semantics), and the report header (fixed by the confirmed column order). The `formatProblem` body is described by its rules rather than transcribed, because the tests determine it.

**3. Type consistency.** `parseSumsFile` returns `[entries, malformed]` in Task 1 and every later use goes through `validate()`, which consumes it — no other task calls `parseSumsFile` directly. `validate` returns `[id, file, status, expected, actual, detail]`, and `row()` joins exactly those six fields, which is the report's six columns. `REFVAL.out.rows` is `tuple val(id), path('<id>.row.tsv')`; Task 3's `REPORT` takes `path rows` and `GATE` takes `path report`; Task 4's sub-workflow wires `REFVAL.out.rows.map { it[1] }.collect() | REPORT`. `abort_on_warn` is a boolean in the sub-workflow's `take:`, a `val` in `GATE`, and the string `"true"`/`"false"` inside the awk comparison — one place converts, one place compares.

**4. Review Focus.** All five lines are covered: malformed-line blast radius (Task 1, narrow and broad cases), basename lookup with a path prefix (Task 1, `parseSumsFile` keys by basename), the `*` marker present and absent (Task 1, both parser cases), a directory and a zero-byte file (Task 1, `formatProblem` cases), and a missing `md5sum.txt` (Task 2's `noentry` and Task 5's WARN cases).

**5. Proportion.** The plan is about the same length as the spec's behaviour sections. It does not transcribe the library: `md5`, `formatProblem` and `validate` are given as signatures plus the decision rules, and their tests determine the bodies.
