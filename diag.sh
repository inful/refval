#!/usr/bin/env bash
# Diagnostic: what does the CI environment actually look like?
echo "== PATH =="; echo "$PATH" | tr ':' '\n'
echo "== which groovy =="; which groovy || echo NONE
echo "== which nextflow =="; which nextflow || echo NONE
echo "== nextflow -version =="; nextflow -version 2>&1 | head -3
echo "== java =="; java -version 2>&1 | head -2
echo "== TMPDIR =="; echo "${TMPDIR:-unset}"
echo "== HOME =="; echo "$HOME"
echo "== ~/.nextflow =="; ls -la "$HOME/.nextflow" 2>&1 | head -5
