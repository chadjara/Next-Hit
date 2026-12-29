#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Use the immutable, user-owned data snapshot committed as compressed parts.
# Never make a live request to a provider and never expose the SQLite file itself.
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cat catalog/snapshot/catalog.sqlite.zst.part-* > "$scratch/catalog.sqlite.zst"
(cd "$scratch"; sha256sum -c "$OLDPWD/catalog/snapshot/catalog.sqlite.zst.sha256")
zstd -d "$scratch/catalog.sqlite.zst" -o "$scratch/catalog.sqlite"
out=public/catalog/20261217
if [[ -e "$out" ]]; then echo "Catalog output exists; use a fresh checkout or remove generated files." >&2; exit 1; fi
node catalog/build.mjs "$scratch/catalog.sqlite" "$out"
