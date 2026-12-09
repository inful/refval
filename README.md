# refval

A Nextflow component that verifies the **reference files** a pipeline is
about to use, and reports on them.

Three checks per reference:

- **existence** — the file is there, is a regular file, and is not empty
- **format** — it looks like what its extension claims (gzip magic bytes, a
  FASTA that starts with `>`, a VCF with its v4 header, a BED row with at
  least three columns)
- **MD5** — it is the file the `md5sum.txt` beside it says it is

A wrong reference is caught in seconds instead of after hours of compute,
and the run's results carry a record of exactly which reference files were
used.

No runtime dependencies beyond Nextflow itself: the validation is pure
Groovy, and there is no container to pull.

## The convention it expects

The expectation travels **with** the reference: one `md5sum.txt` per
reference directory, listing every file in that directory, in GNU's format:

```
c92cbc9d2ade51955efde0051436b9ce *./bedfile.bed
6a9915e378c9d16b4c5e5e8d237cbfeb *./sibling.bed
```

That is 32 hex characters, whitespace, an optional `*` (the binary marker
GNU writes) and the filename. The lookup is by **basename**, so the same
`md5sum.txt` serves every file in its directory, and a file the manifest
does not mention is a `WARN` rather than a silent pass.

There is no separate manifest to keep in sync with the files it
describes: the file and its expectation live side by side, so they cannot
drift apart unnoticed.

## As a pre-flight gate

Run this **before** the pipeline, and only start the pipeline if it exits
0:

```bash
nextflow run github.com/inful/refval --refs refs.tsv --outdir results/
```

`refs.tsv` lists the references to check, one per line, as
`id<TAB>path`:

```
# id	path
b37_fasta	/refs/Reference_b37/human_g1k_v37.fasta
b37_dbsnp	/refs/Reference_b37/dbsnp_138.b37_nochr.vcf.gz
```

The exit code is 0 if every reference passed and 1 otherwise. The report
lands in `<outdir>/pipeline_info/reference_report.tsv`.

This is the way to gate a pipeline. Nothing else is running, so the gate is
complete.

## As a sub-workflow in a pipeline

```groovy
include { VALIDATE_REFERENCES } from './subworkflows/nf-core/validate_references/main.nf'

workflow {
    VALIDATE_REFERENCES(ch_references, false)
}
```

`ch_references` is a channel of
`tuple(val(id), path(reference), path(md5sum.txt))` — the caller supplies
the `md5sum.txt` alongside each reference, so the component does no path
arithmetic and the caller decides how references are discovered.

It emits:

| | |
|---|---|
| `report` | the report: a header line and one row per reference |
| `gate` | a stamp file, written when the gate passes |
| `versions` | `versions.yml` |

### The gate only blocks what depends on it

**This is the one thing to know before wiring it in.** A failing gate does
*not* stop unrelated work: it fails the run, but a process that does not
take the gate's output as an input runs anyway.

So make the downstream depend on the gate:

```groovy
VALIDATE_REFERENCES(ch_references, false)
// ... and downstream, take the gate as an input:
ALIGN(VALIDATE_REFERENCES.out.gate, ch_reads)
```

Without that, the validation still fails the run, but work that had
already started keeps going.

## The report

A TSV, tab separated, one row per reference, **sorted by reference id** —
the report's purpose is to be diffed between runs, and without the sort the
row order is whatever order the parallel validation tasks finished in.

```
reference	file	status	expected_md5	actual_md5	detail
b37_fasta	/refs/Reference_b37/human_g1k_v37.fasta	FAIL	c92cbc9d…	7babbdbb…	md5 mismatch: expected c92cbc9d…, got 7babbdbb…
b37_dbsnp	/refs/Reference_b37/nope.vcf.gz	FAIL	-	-	file does not exist
b38_fasta	/refs/Reference_b38/hg38.fa	PASS	6a9915e3…	6a9915e3…	
```

| Status | Meaning |
|---|---|
| `PASS` | the file is there, its format is right, and its MD5 matches |
| `WARN` | the file is there and fine, but nothing recorded an expectation for it |
| `FAIL` | the file is missing, empty, the wrong format, or its MD5 does not match |

A `WARN` does **not** abort the run: a directory may legitimately hold
files nobody recorded. Set `--abort_on_warn true` (or pass `true` as the
sub-workflow's second argument) to make it abort as well.

The report is written whether or not the validation passed. That is
deliberate: the validation, the report and the gate are three separate
processes, because a failed Nextflow process publishes nothing — one
process that wrote the report and then failed would lose the report
exactly when it is needed.

## What it does not do

- **Deep format validation.** This checks that a file is recognisably what
  it claims to be. Linting a FASTA, checking that an index matches its
  reference, and validating contig names are other tools' jobs.
- **Building or downloading references.**
- **Validating input data** — FASTQs, sample sheets.
- **Object-store references.** The `md5sum.txt` beside a reference is a
  local-filesystem thing, so `s3://` and `gs://` paths are not supported.

## Running the tests

```bash
bin/test.sh            # everything
bin/test.sh --unit     # the library tests (fast, no Nextflow needed)
bin/test.sh --nf-test  # the module and sub-workflow suites
bin/test.sh --smoke    # the standalone entry point, end to end
bin/test.sh --consumer # the component used from a consuming pipeline
```

The unit tests need a standalone `groovy`; the rest need `nextflow` and
`nf-test`. `mise.toml` pins both.

The `--consumer` mode is the one that matters most for the "usable
standalone **and** includable" goal: it vendors the component the way
`nf-core subworkflows install` does — `subworkflows/` and `modules/` only,
with no `lib/` to copy — and runs it from a pipeline that includes it. A
consumer that has to copy a library by hand is a consumer that forgets to.

### CI

`.github/workflows/ci.yml` runs on every push and pull request: a manifest
lint, a structural check of the nf-core layout, the library's unit tests,
and the test suites above on a matrix of Nextflow versions.

The matrix is **22.10.8** (the DSL2 minimum the manifest claims), **25.10.4**
and **26.04.4**, each with the Java it supports — Nextflow 22.10 needs Java
17, the newer ones Java 21.

The matrix earns its keep: it found two bugs that no local test did. Nextflow
22.10 only supports Java up to 18, and it resolves a `publishDir` path
*before* it looks at the `enabled` flag — so a null path fails the task even
when publishing is switched off.

## Layout

```
refval/
├── modules/nf-core/
│   ├── ref_validate/       # one process per reference
│   │   ├── main.nf
│   │   ├── meta.yml
│   │   └── RefValidator.groovy   # the library - module-local, travels
│   ├── ref_report/         # collects the rows into the report
│   └── ref_gate/           # the only process that fails
├── subworkflows/nf-core/
│   └── validate_references/ # the three stages, composed
├── tests/                   # the library's unit tests
├── test/                    # the standalone check
└── main.nf                  # the standalone entry point
```

The library sits **next to the module it belongs to** rather than in a
repo-root `lib/`. That is deliberate: `projectDir` is the *including*
pipeline's root, so a repo-root `lib/` does not travel when a pipeline
installs this component — the library has to be copied by hand, and
copying it is exactly the step people forget. A module-local library
travels with the module.

A consumer that includes this component needs `groovy` on the PATH of
whatever runs the validation task — the same requirement as any pipeline
that uses Groovy. `bin/test.sh --consumer` shows the whole setup.
