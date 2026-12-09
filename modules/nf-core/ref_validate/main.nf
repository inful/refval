// The REFVAL module: validate one reference.
//
// The verdict travels in the ROW, never in the exit status. The process
// always exits 0, whatever the reference looks like. A failed process
// produces no output at all, so a chain that collects these rows would
// lose the failure - and there would be no report. The gate downstream
// decides what to do with the verdict.
//
// The library arrives as a staged path input rather than being copied from
// ${moduleDir}: moduleDir is a host path, and it is not mounted inside a
// container, so copying from it fails there. The reference and its
// md5sum.txt are staged for the same reason: an in-place path is not
// visible inside a container either.

process REFVAL {
    tag "$id"

    input:
    tuple val(id), path(reference), path(sums)
    path library

    output:
    tuple val(id), path("${id}.row.tsv"), emit: rows
    path "versions.yml", emit: versions

    script:
    """
    mkdir -p lib
    cp ${library} lib/
    # The md5sum.txt may be absent (the caller passes an empty list then),
    # so it is copied only when there is one. It is already in the work
    # directory when the reference's own directory was staged, so the copy
    # is skipped rather than failing on 'identical files'.
    if [ -n "${sums}" ] && [ "${sums}" != "md5sum.txt" ]; then
        cp ${sums} md5sum.txt
    fi
    groovy -cp lib lib/RefValidator.groovy ${id} ${reference} ${id}.row.tsv

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        refval: ${workflow.manifest.version}
    END_VERSIONS
    """
}
