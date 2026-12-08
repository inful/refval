# refval — reference validation for Nextflow pipelines

**Date:** 2026-12-08
**Status:** design approved (rev. 3), not yet built
**Repo:** `github.com/inful/refval` (to be created; directory currently holds only `docs/`)

## Intent

A Nextflow component that verifies the reference files a pipeline is about to
use — existence, format, and MD5 against the `md5sum.txt` that sits beside
the reference — and writes a report of the references used.

Two uses, one implementation:

1. **Pre-flight gate.** Run before a pipeline commits to its expensive work.
   A wrong reference is caught in seconds instead of after hours of compute.
2. **Provenance.** The report lists every reference with its expected and
   actual MD5, so a run can be audited after the fact.

## Why this is not built already

The pieces exist separately in nf-core; the combination does not:

| Piece | What it does | Why it is not enough |
|---|---|---|
| nf-core/modules `md5sum` | Computes MD5 | Never compares against an expectation |
| nf-core/modules `rclone/checksum` | Compares against a SUM file | Shaped for cloud sync, not a reference set |
| nf-core/modules `falint` | Lints FASTA | FASTA only; `fastavalidator` is deprecated |
| nf-core/modules `utils_references` | Resolves reference paths | Explicitly marked "should not be used in any pipeline" |
| nf-schema plugin | Validates `exists`, `pattern`, `mimetype` | **Does not do checksums** (nf-core/tools#1554) |
| nf-prov plugin | Run provenance (BCO, RO-Crate) | No flat "references used" table |

The MD5 expectation comes from a `md5sum.txt` file **in the same directory as
the reference**. The expectation therefore travels with the reference, and
there is no separate manifest to drift out of date.

## The `md5sum.txt` convention

One `md5sum.txt` per reference directory, listing every file in it:

```
c92cbc9d2ade51955efde0051436b9ce *./bedfile.bed
6a9915e378c9d16b4c5e5e8d237cbfeb *./sibling.bed
```

- 32 hex characters, then whitespace, then an optional `*` (the GNU binary
  marker), then the filename.
- The `./` prefix comes from `md5sum -b ./*`; bare `md5sum -b *` omits it.
  The parser accepts both.
- The lookup key is the **basename**. A reference is validated by finding its
  own entry in its sibling `md5sum.txt` — whether that file lists one entry or
  twenty, the same code path works.

## Architecture

```
   references (channel of tuples: id, reference, md5sum.txt)
            │
            ▼
   ┌─────────────────┐
   │ REFVAL          │  one process per reference, in parallel
   │  ALWAYS exits 0 │  the verdict is in the row, never the exit code
   └────────┬────────┘
            │ one .row.tsv per reference
            ▼
   ┌─────────────────┐
   │ REPORT          │  collects rows -> reference_report.tsv, SORTED
   │  ALWAYS SUCCEEDS│  so the report survives a failure
   └────────┬────────┘
            │
            ▼
   ┌─────────────────┐
   │ GATE            │  exits 1 if any row is FAIL -> the run fails
   └────────┬────────┘
            │
            ▼
     downstream work
```

### Why three processes and not one

**The report process must succeed even when the gate fails.** A failed
Nextflow process does not publish its outputs — verified: a `publishDir` on a
process that exits 1 publishes nothing. If one process both wrote the report
and failed, the report would be lost exactly when it matters most.

**The gate must be a separate process, not a workflow-level check.** Two
things break the obvious approaches, both verified:

- `error()` inside a channel operator closure **hangs the run forever** — it
  never exits, no error message.
- `rows.any { ... }` on a collected channel throws `StackOverflowError`.

### The validator must never fail the task

**This is the sharpest edge in the design, and it is not optional.**

The verdict travels in the **row content**, never in the process exit status.
A reference that fails validation is a `FAIL` **row**; the process still exits
0.

Why: when a REFVAL task fails, its output row is never produced, so
`collect()` never completes, so **REPORT never runs and there is no report at
all** — not a report missing one row, but *no report*. Verified: with one
reference whose validator "crashed", the run ended with zero report files and
the broken reference was invisible.

That is the exact silent pass the design forbids, reached by the most
obvious-looking implementation. So:

- REFVAL **always exits 0**, whatever happens.
- Every reference gets **exactly one row**.
- An internal failure (Groovy missing, file unreadable, the validator itself
  throwing) becomes a `FAIL` row with the error in `detail`.

The rule for the implementation: the row is written in a way that cannot be
skipped by a later failure. Write the row unconditionally; never let an
exception path exit before the row exists.

### The gate only blocks what depends on it

**Verified, and the single most important operational fact:** a failing gate
does *not* stop unrelated work. In the prototype, a `HEAVY` process that did
not consume the gate's output **ran anyway** while the gate failed.

So "run before we commit to the whole pipeline" is a property of how the
caller wires it, not of the module:

- **Standalone mode** genuinely gates: nothing else is running.
- **In-pipeline mode** gates only the downstream that consumes the gate's
  output. To make the gate total, every downstream branch must take the
  gate's output as an input.

This is why the standalone entry point exists and is the recommended way to
"run before we commit".

## How the reference reaches the task

**The reference is a `path` input, so it is staged.** This was the design's
biggest revision, and the reason is a container fact:

- An **in-place** path (a string, never staged) is **not visible inside a
  container** unless it lives under the launch directory. Verified: a
  reference at a path outside the launch dir was invisible in the container,
  while the same file *staged* was present and readable, with a matching MD5.
- A staged reference **is** readable inside a container, and its MD5 matches
  the host's. Verified.

So the reference is staged. The cost is that a large genome is copied into the
work directory rather than hashed where it lies. That is the trade:

- Staging: works everywhere, including containers; copies the file.
- In-place: no copy, but invisible in a container.

**Staging wins**, because a validator that silently cannot see the reference
under the most common deployment (Docker) is worse than one that copies a
file. The MD5 is computed on the staged copy, which is byte-identical to the
original — verified, same digest inside and outside the container.

Note that staging also resolves the basename-collision problem that in-place
reading had: two references with the same basename (e.g. `hg19.fa` under two
builds) cause Nextflow's *"input file name collision"* error when staged
under the same name. Each REFVAL task stages **one** reference and **one**
`md5sum.txt`, so each task has no collision; and the `md5sum.txt` lookup is
by basename **within the staged pair**, not against a shared directory.

### The Groovy library travels with the module

The library lives **next to `main.nf` in the module directory**, not at the
repo root. Verified: `moduleDir` resolves to the module's own directory, so
`cp ${moduleDir}/RefValidator.groovy lib/` finds the library even when the
module was copied into a consumer's repo by `nf-core subworkflows install`.

This is a deliberate departure from the sibling repo (`nextflow-reshape`),
which keeps its library in the repo-root `lib/` and copies
`${projectDir}/lib/*.groovy`. `projectDir` is the **including** pipeline's
root, so that library does not travel: the sibling's own `.nf-core.yml`
documents the resulting friction at length ("Copy lib/ too, or the pipeline
fails at compile time"). A module-local library removes that requirement.

**The library must be staged too, not copied from `moduleDir`.** Inside a
container, `moduleDir` is a host path that is not mounted. Verified: `cp
${moduleDir}/RefValidator.groovy` fails inside a container with *"No such
file or directory"*. Passing the library as a `path` input stages it and it
becomes visible.

### Where the Groovy runtime comes from

The process shells out to `groovy`, so a Groovy runtime must exist on the
worker. The house pattern (from `nextflow-reshape`) is:

```groovy
conda    { params.enable_conda    ? "groovy=4.0.21"   : null }
container { params.enable_docker ? "groovy:4.0-jdk21" : null }
```

Two traps, both verified:

- **A host `groovy` shim can shadow the container's own.** The container has
  `/usr/bin/groovy`; the host PATH leaks into the container and a mise shim
  was found first, failing with a mise error instead of running. If the
  container supplies Groovy, call it by absolute path (`/usr/bin/groovy`) or
  ensure the container's PATH wins.
- **`docker.enabled = true` is required.** A `container` directive alone does
  nothing: the process ran on the host (no `/.dockerenv`) until
  `docker.enabled = true` was set.

### `exec:` was considered and rejected

Nextflow's `exec:` runs Groovy **inside the Nextflow JVM** — no CLI, no
container, no dependency at all, and it can load the module-local library via
`GroovyClassLoader`. Verified working end to end.

Rejected because of where it runs:

- `exec:` executes in the **launch directory**, not the task work directory.
  Output files written there are **never collected** — the process appears to
  succeed and publishes nothing. Fixable by writing to `task.workDir`
  explicitly, but it is a trap with no upside.
- `exec:` **ignores the `container` directive** entirely. Verified: with
  `container = 'this-image-does-not-exist-xyz:999'` the run still succeeded.
  It also runs on the **head node**, so hashing a 3 GB genome would block
  the launcher rather than using a worker.

`exec:` is the right tool for "no dependency at all". It is the wrong tool
when the work must happen on a worker, inside a container, over a large file.

## The checks

| Check | Behaviour | Status |
|---|---|---|
| Existence | File exists, is a regular file, is non-empty | `FAIL` |
| Format | Structural, cheap, no container | `FAIL` |
| MD5 | Computed MD5 vs. the entry in the sibling `md5sum.txt` | `FAIL` on mismatch |
| No MD5 entry | File is fine but has no expectation recorded | `WARN` — does not abort by default |
| Validator error | The validator itself failed | `FAIL` — never a silent skip |

Format checks are deliberately cheap and structural:

| Extension | Check |
|---|---|
| `.gz`, `.bgz` | gzip magic bytes (`1f 8b`) |
| `.fasta`, `.fa`, `.fna` | first non-blank line starts with `>` |
| `.vcf` | contains `##fileformat=VCFv4` |
| `.bed`, `.bed.gz` | first data row has ≥3 tab-separated columns |
| anything else | not checked |

A `.gz` file is decompressed for the inner check, bounded to the first few
KB. Pure Java `GZIPInputStream` does this — no `zcat`, no `gzip -dc`
dependency. Verified: the decompressed prefix of a bgzipped BED is readable
and yields the first data row.

Deeper validation (FASTA linting, index coherence, contig naming) is
`falint`'s job and out of scope. This module answers one question: *is this
the file I think it is?*

### A silent pass is a failure

A malformed line in `md5sum.txt` (bad hex, truncated, garbage) must NOT be
silently dropped. A dropped line becomes "no entry" → `WARN` → a reference
nobody checked, passing quietly. The parser reports malformed lines, and a
reference whose sibling `md5sum.txt` has malformed lines is a `FAIL`, naming
the offending line.

**Blast radius: the narrow reading.** A malformed line is attributed to the
reference it names. Only that reference fails; its neighbours sharing the same
`md5sum.txt` are unaffected. One stray bad line must not fail an entire
reference set. (The broad reading — every reference in the directory fails —
was considered and rejected as too destructive for a shared manifest.)

## The report

`reference_report.tsv`, tab-separated, one row per reference:

```
reference	file	status	expected_md5	actual_md5	detail
bedA	/refs/Reference_b37/hg19.bed	FAIL	c92cbc9d…	7babbdbb…	md5 mismatch: expected c92cbc9d…, got 7babbdbb…
missing	/refs/Reference_b37/nope.bed	FAIL	-	-	file does not exist
good	/refs/Reference_b37/codons.txt	PASS	6a9915e3…	6a9915e3…	
```

Columns: `reference` (the caller's id), `file` (absolute path),
`status` (`PASS`/`WARN`/`FAIL`), `expected_md5`, `actual_md5`, `detail`.
MD5 values are the **full 32 hex characters** — the `…` above is illustrative
only; the ellipsis is not in the file.

**Rows are sorted by reference id.** Without sorting, the row order is
whatever order the parallel tasks happened to finish in — verified: three
runs of the same input produced three different orders. A report whose whole
purpose is diffing between runs cannot be nondeterministic. The sort happens
in REPORT, after the collection, so it does not depend on task scheduling.

The report is a TSV, not a rendered document: diffable, greppable, and
machine-readable. A human-readable rendering is a `column -t` away.

### An empty reference list is a failure

Verified: `collect()` on an empty channel emits **nothing**, so REPORT never
runs and there is no report — an empty `--refs` file would exit 0 having
validated nothing. That is a silent pass, so the standalone entry point
fails loudly on an empty list, and the report says so.

## Invocation

Both, from one repository.

### As a standalone pre-flight gate

```
nextflow run github.com/inful/refval --refs refs.tsv --outdir results/
```

`refs.tsv` lists the references to check, one per line:

```
# id	path
b37_fasta	/refs/Reference_b37/human_g1k_v37.fasta
b37_dbsnp	/refs/Reference_b37/dbsnp_138.b37_nochr.vcf.gz
```

Exit code 0 if every reference passed, 1 otherwise. The report lands in
`--outdir`.

**`--abort_on_warn` (default false).** A `WARN` — a reference with no entry in
its `md5sum.txt` — does not fail the run by default: a directory may
legitimately hold files nobody recorded, and the run should not stop for
that. Set `--abort_on_warn true` to make a `WARN` fail the gate like a
`FAIL`. The report still lists every row either way; the flag only decides
whether the gate aborts.

The flag is a parameter of the **gate**, not of the check: the verdict in the
row is the same (`WARN`), and only the gate's decision to abort changes. So
the sub-workflow takes it too, for the same reason.

### As an includable sub-workflow

```
include { VALIDATE_REFERENCES } from './subworkflows/nf-core/validate_references/main.nf'

workflow {
    VALIDATE_REFERENCES(ch_references)
    VALIDATE_REFERENCES.out.report.view { report -> /* ... */ }
}
```

The sub-workflow takes the references as a channel of
`tuple(val(id), path(reference), path(md5sum.txt))` — the caller supplies the
sibling `md5sum.txt` alongside each reference. This keeps the module free of
path arithmetic and lets the caller decide how references are discovered.

## The public contract

Fixed here, because these are the shapes consumers depend on.

**Sub-workflow `VALIDATE_REFERENCES`**

| | |
|---|---|
| `take:` | `ch_references` — channel of `tuple(val(id), path(reference), path(md5sum.txt))` |
| | `abort_on_warn` — boolean; when true a `WARN` row fails the gate (default false) |
| `emit:` | `report` — path to `reference_report.tsv` |
| | `gate` — path to a stamp file; **downstream must consume this to be gated** |
| | `versions` — path to `versions.yml` |

`versions.yml` is emitted because the sibling's CI checks for it and nf-core
convention expects it.

The `gate` emit exists so that "the gate blocks downstream" is expressible.
A process with no output gives consumers nothing to wire to, and the failure
mode — a gate that silently does not gate — is exactly what this design
exists to prevent.

**Module `REFVAL`**

| | |
|---|---|
| `take:` | `tuple(val(id), path(reference), path(md5sum.txt))` |
| `emit:` | `tuple(val(id), path('<id>.row.tsv'))` — one row per reference |

**Module `REPORT`** — `take:` rows, `emit:` `reference_report.tsv` (sorted).
**Module `GATE`** — `take:` the report and `abort_on_warn`, `emit:` a stamp
file; exits 1 if any row is `FAIL`, or — when `abort_on_warn` is true — if any
row is `WARN`.

## Where the report is written

The report is written by the REPORT process into the task work directory and
**published** with `publishDir`.

A `publishDir` publishes to the **including** pipeline's `params.outdir` —
the consumer's results directory, not a directory the consumer passed to this
sub-workflow. The sibling repo has a scar here: `SAMPLESHEET_RESHAPE`
deliberately stopped using `publishDir` and writes into a staged output
directory instead, and carries ~40 lines of symlink-resolution shell to get
it right.

refval avoids the scar by **not taking an output directory at all**. The
report is a small, well-defined artifact; the caller publishes it wherever it
wants. The standalone entry point sets `params.outdir` itself, so it lands
where the user asked; an including pipeline publishes the emitted path in
its own results directory, which is what a consumer wants. No path arithmetic
about symlinked output directories, no risk of writing to a directory the
caller did not name.

## Goals / non-goals / anti-goals

**Goals**

- Existence, format, and MD5 verified against the sibling `md5sum.txt`.
- A published, sorted report of every reference, expected and actual MD5.
- The run fails when a reference is wrong, and the report says which.
- Usable standalone and includable.
- No dependency beyond what Nextflow already ships.

**Non-goals**

- Deep format validation (that is `falint`, `bcftools`, `samtools`).
- Building or downloading references.
- Validating input data (FASTQ, samplesheets) — that is
  `reshape-samplesheet`'s job.
- A rendered HTML report.

**Anti-goals**

- A silent pass. Every reference reaches a definite `PASS`, `WARN`, or `FAIL`,
  and the report always exists — even when the run fails.
- A report that is lost when the run fails.
- A gate that looks like it blocks the pipeline when it does not.
- A validator that can fail so quietly that the report omits it.

## Constraints

- **Pure Groovy.** The repo's sibling (`nextflow-reshape`) is pure Groovy
  with no Python and no extra runtime dependencies. The validation logic
  lives in the module's own directory as a plain class, unit tested without
  Nextflow, and the process is a thin wrapper.
- **No container for validation.** A container per reference is overhead for
  a checksum. `falint` needs one; this does not. (The Groovy *runtime* may
  still come from a container — see above.)
- **Nextflow >= 22.10** (DSL2), same floor as the sibling repo.

## Approaches considered

### A. Wrap the existing nf-core modules

Compose `md5sum` + `falint` and add the comparison around them.

*Rejected.* `md5sum` computes but never compares, so the comparison — the
entire point — has to be written anyway. `falint` brings a container per
reference for FASTA only, and the reference set is mostly not FASTA. The
composition ends up needing the custom code regardless, plus two container
pulls, plus a dependency on nf-core/modules version drift.

### B. Pure Groovy, staged reference, three processes (chosen)

*Chosen.* One dependency-free implementation covering all three checks.
Three processes so the report survives the failure that the gate causes. The
reference is staged, so it is visible inside a container.

### C. A single process that writes the report and then fails

*Rejected.* The obvious design, and it is broken: a failed process publishes
nothing, so the report disappears exactly when it is needed. Verified.

### D. Gate via `error()` in the workflow body

*Rejected.* `error()` inside a channel operator closure hangs the run
forever. `rows.any { }` on a collected channel throws `StackOverflowError`.
Both verified.

### E. `exec:` — Groovy in the Nextflow JVM, zero dependencies

*Rejected.* Attractive (no CLI, no container, loads the module-local library
through `GroovyClassLoader`) but it runs on the head node, ignores the
`container` directive, and writes its output files to the launch directory
where they are never collected. Verified on all three counts.

### F. Read the reference in place, never staged

*Rejected.* No copy of a multi-GB genome, and it avoids the basename
collision. But an in-place path is invisible inside a container unless it is
under the launch directory. Verified. A validator that cannot see the
reference under Docker is worse than one that copies it.

## Decisions taken (the builder does not need to ask)

1. **Report and gate are separate processes.** The report must survive the
   failure.
2. **REFVAL always exits 0.** The verdict is row content, never an exit
   status. A failing validator would produce no report at all.
3. **Every reference gets exactly one row**, including internal errors.
4. **The reference and the `md5sum.txt` are staged `path` inputs**, so they
   are visible inside a container.
5. **The Groovy library lives next to `main.nf`** in the module directory and
   is staged as a `path` input, so it travels with the module and is visible
   in a container.
6. **`WARN`, not `FAIL`, when a reference has no `md5sum.txt` entry.** The
   gate aborts on `WARN` only when `abort_on_warn` is set (default false).
7. **Format checks are structural and cheap.** No containers.
8. **The report is TSV, sorted by reference id.** Full 32-hex MD5 values.
9. **A malformed `md5sum.txt` line fails only the reference it names.**
10. **An empty reference list fails loudly.**
11. **No output-directory input.** The report is published by the caller.
12. **The standalone entry point is the recommended gate.** In-pipeline
    gating only binds to consumers of the gate output.

## What the builder still needs to decide

Nothing. The two open questions were answered on 2026-12-08:

- **`WARN` does not abort by default**, and `--abort_on_warn true` imposes it.
  The flag lives on the gate, not on the check: the row's verdict is `WARN`
  either way, only the gate's decision to abort changes.
- **The report's column order is confirmed**: `reference`, `file`, `status`,
  `expected_md5`, `actual_md5`, `detail`.

## Layout

```
refval/
├── modules/
│   └── nf-core/
│       └── ref_validate/          # the REFVAL module
│           ├── main.nf
│           ├── meta.yml
│           └── RefValidator.groovy # the library — module-local, travels
├── subworkflows/
│   └── nf-core/
│       └── validate_references/   # REFVAL -> REPORT -> GATE
│           ├── main.nf
│           ├── meta.yml
│           └── tests/main.nf.test
├── main.nf                        # standalone entry point
├── nextflow.config
├── .nf-core.yml
├── README.md
└── tests/
    └── data/                      # fixtures: refs + md5sum.txt files
```

The library sits **inside** the module directory rather than in a repo-root
`lib/`, so that `nf-core subworkflows install` (which copies `subworkflows/`
and `modules/`) carries it. This is the deliberate difference from the
sibling repo, and it removes the "copy lib/ too" friction the sibling
documents.

Plain Groovy unit tests cover the library; `nf-test` covers the workflow.
Both layers, as in the sibling.

## Verification notes

Everything below was measured on Nextflow 26.10.7 during design, not
assumed.

| Behaviour | Result |
|---|---|
| `md5sum -c` on a whole `md5sum.txt` with unstaged files listed | fails |
| `md5sum -c` per-file (grep one line, then check) | passes |
| Same-basename references staged in one task | `input file name collision` |
| `error()` inside a channel operator closure | run hangs, never exits |
| `rows.any { }` on a collected channel | `StackOverflowError` |
| Failed process with `publishDir` | publishes nothing |
| Report process succeeds, gate process fails | report **is** published |
| Downstream consuming the gate output | blocked when the gate fails |
| Downstream *not* consuming the gate output | **runs anyway** |
| **REFVAL task fails (validator crashed)** | **no report at all** — `collect()` never fires |
| REFVAL always exits 0, writes a row | report produced, crash visible as a `FAIL` row |
| `collect()` on an empty channel | emits nothing — no report, silent pass |
| Row order across three identical runs | three different orders |
| `... \| LC_ALL=C sort` in REPORT | stable across runs |
| `groovy -cp lib RefValidator` (class as script) | `FileNotFoundException` |
| `groovy -cp lib lib/RefValidator.groovy` | works |
| `moduleDir` | resolves to the module's own directory |
| Library next to `main.nf`, copied by a consumer | found and runs |
| `cp ${moduleDir}/...` inside a container | **fails** — host path not mounted |
| Library staged as a `path` input inside a container | present and readable |
| Staged reference inside a container | readable; MD5 matches the host's |
| In-place reference inside a container | **invisible** (outside launch dir) |
| `container` directive without `docker.enabled = true` | container not used at all |
| Host `groovy` shim vs container's `/usr/bin/groovy` | host shim shadows it |
| `exec:` output files | land in the launch dir, never collected |
| `exec:` with a bogus container | container ignored, run succeeds |
| `exec:` execution location | head node, launch directory |
| GZIP prefix read via `GZIPInputStream` | decompresses correctly |

The four in bold are the ones that would have shipped a broken module.
