# feat: validate reference files and report on them

A Nextflow component that verifies the reference files a pipeline is about
to use — existence, format, and MD5 against the `md5sum.txt` that sits
beside the reference — and writes a report of the references used.

## Why

A reference that is wrong, stale, or a corrupted copy passes every
existence check and then produces wrong variants silently. The expectation
already exists: one `md5sum.txt` per reference directory, listing every
file in it. Nothing was reading it.

The expectation travels **with** the reference, so there is no separate
manifest to keep in sync with the files it describes — the file and its
expectation live side by side and cannot drift apart unnoticed.

## What it does

Three checks per reference:

- **existence** — the file is there, is a regular file, is not empty
- **format** — gzip magic bytes, a FASTA that starts with `>`, a VCF with
  its v4 header, a BED row with at least three columns
- **MD5** — the file is the one the `md5sum.txt` beside it says it is

Each reference gets a row: `PASS`, `WARN` (no expectation recorded) or
`FAIL`. The report is a sorted TSV, so two runs can be diffed.

## Both ways to use it

As a **pre-flight gate**, before the pipeline:

```bash
nextflow run github.com/inful/refval --refs refs.tsv --outdir results/
```

Exit code 0 if every reference passed. Nothing else is running, so the
gate is complete.

As a **sub-workflow**, inside a pipeline:

```groovy
include { VALIDATE_REFERENCES } from './subworkflows/nf-core/validate_references/main.nf'

workflow {
    VALIDATE_REFERENCES(ch_references, false)
}
```

## Design notes worth knowing

**The verdict is the row's content, never the exit status.** The validating
process always exits 0. A failed Nextflow process produces no output, so
a chain that collects the rows would lose the failure — and `collect()`
would never fire, so there would be *no report at all*, not a report
missing one row. The gate is a separate process that does the failing,
and the report is a third process that always succeeds, so the report
survives the failure.

**The gate only blocks what depends on it.** A failing gate fails the
run, but work that does not consume the gate's output runs anyway.
Downstream must take `VALIDATE_REFERENCES.out.gate` as an input to be
gated. The README says so prominently.

**The library is module-local.** It sits next to `main.nf` in
`modules/nf-core/ref_validate/`, not in a repo-root `lib/`. `projectDir`
is the *including* pipeline's root, so a repo-root `lib/` does not travel
when a pipeline installs this component — the library has to be copied by
hand, and copying it is the step people forget.

**References and the library are staged `path` inputs.** An in-place path
is not visible inside a container, and `moduleDir` is a host path that is
not mounted inside one either. So both are staged rather than read in
place or copied from `moduleDir`.

**A malformed `md5sum.txt` line fails only the reference it names.** A
dropped line would become "no entry" for that file, which is a `WARN` — a
reference nobody checked, passing quietly. One stray bad line must not
fail a whole reference set.

## Tests

```
bin/test.sh            # everything
bin/test.sh --unit     # the library tests (fast, no Nextflow needed)
bin/test.sh --nf-test  # the module and sub-workflow suites
bin/test.sh --smoke    # the standalone entry point, end to end
```

29 unit tests, 14 nf-test cases, and the standalone check. The unit tests
cover the parsing and validation edge cases; the nf-test suites cover the
Nextflow wire (staging, the Groovy subprocess, the emit channels); the
smoke check covers the command-line entry point end to end, including that
the report is published even when the run fails.

## Not included

- Deep format validation (FASTA linting, index coherence, contig naming) —
  other tools' jobs.
- Object-store references: the `md5sum.txt` beside a reference is a
  local-filesystem thing, so `s3://` and `gs://` are not supported.
