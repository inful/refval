#!/usr/bin/env bash
# Shared helpers for the shell-level checks.
#
# Usage:  . test/lib.sh
#
# The checks need an MD5 tool to write a reference's md5sum.txt. macOS has
# md5sum in /sbin, which is not on the default PATH, and its BSD md5sum
# writes a different format - so the tool is looked up in the places it
# actually lives, and the format is written by hand so it does not depend
# on which one was found.

# The command that prints "<hash> *<file>" for a file, or empty if none is
# available.
find_md5_tool() {
    local candidate
    for candidate in md5sum /sbin/md5sum /usr/bin/md5sum gmd5sum /opt/homebrew/bin/gmd5sum; do
        if command -v "$candidate" >/dev/null 2>&1; then
            echo "$candidate"
            return 0
        fi
    done
    # macOS's /sbin is not on the default PATH for non-root shells.
    if [ -x /sbin/md5sum ]; then
        echo /sbin/md5sum
        return 0
    fi
    return 1
}

# md5_of <file> -> the hex digest on stdout
md5_of() {
    local tool
    tool=$(find_md5_tool) || return 1
    "$tool" -b "$1" 2>/dev/null | cut -d' ' -f1
}

# write_sums <dir> <file> -> writes <dir>/md5sum.txt with the file's hash
write_sums() {
    local dir="$1" name="$2" hash
    hash=$(md5_of "$dir/$name") || return 1
    [ -n "$hash" ] || return 1
    printf '%s *./%s\n' "$hash" "$name" > "$dir/md5sum.txt"
}

# require_md5_tool: fail loudly with an actionable message when no MD5 tool
# is available, rather than writing an empty md5sum.txt and letting the
# reference silently WARN instead of PASS.
require_md5_tool() {
    if ! find_md5_tool >/dev/null 2>&1; then
        cat >&2 <<EOF
error: no md5sum found - the checks need it to write a reference's
md5sum.txt.
  - Linux:   it is in coreutils
  - macOS:   it is in /sbin (brew install coreutils also works)
EOF
        return 127
    fi
    return 0
}
