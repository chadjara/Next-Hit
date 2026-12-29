#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Rebuild the static metadata from the verified owner-controlled snapshot.
# Optional explicit pinned-source rebuild is only a build-time network request.
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
checksum=dba749e479dd109c872bd634ffd13925c1e921827eb5683b98fbe0291d35f13f
if [[ -n "${NEXT_HIT_CATALOG_SNAPSHOT:-}" ]]; then
  cp -- "$NEXT_HIT_CATALOG_SNAPSHOT" "$scratch/catalog.sqlite.zst"
elif compgen -G 'catalog/snapshot/catalog.sqlite.zst.part-*' >/dev/null; then
  cat catalog/snapshot/catalog.sqlite.zst.part-* > "$scratch/catalog.sqlite.zst"
elif [[ "${1:-}" == "--fetch-pinned" ]]; then
  source='https://data.metabrainz.org/pub/musicbrainz/canonical_data/musicbrainz-canonical-dump-20261217-080002/musicbrainz-canonical-dump-20261217-080002.tar.zst'
  for attempt in 1 2 3; do
    if curl --silent --show-error --fail --location --continue-at - --max-time 1800 --output "$scratch/canonical.tar.zst" "$source"; then break; fi
    sleep 30
  done
  printf '%s  %s\n' '1f303a2afc2527dda97bed8081c900182265d46d829f52baa905d8df42b48dd9' "$scratch/canonical.tar.zst" | sha256sum -c -
  python3 catalog/import.py "$scratch/canonical.tar.zst" "$scratch/catalog.sqlite"
else
  echo 'Supply the verified catalog snapshot (NEXT_HIT_CATALOG_SNAPSHOT=/absolute/path/catalog.sqlite.zst) or explicitly use --fetch-pinned.' >&2
  exit 1
fi
if [[ -f "$scratch/catalog.sqlite.zst" ]]; then
  printf '%s  %s\n' "$checksum" "$scratch/catalog.sqlite.zst" | sha256sum -c -
  zstd -d "$scratch/catalog.sqlite.zst" -o "$scratch/catalog.sqlite"
fi
python3 - "$scratch/catalog.sqlite" <<'PYCODE'
import sqlite3,sys
db=sqlite3.connect(sys.argv[1])
assert db.execute("PRAGMA integrity_check").fetchone()[0]=="ok"
assert db.execute("SELECT count(*) FROM recordings").fetchone()[0]==730106
assert db.execute("SELECT value FROM provenance WHERE key='archive_sha256'").fetchone()[0]=='1f303a2afc2527dda97bed8081c900182265d46d829f52baa905d8df42b48dd9'
PYCODE
out=public/catalog/20261217
if [[ -e "$out" ]]; then echo "Catalog output exists; use a fresh checkout or remove generated files." >&2; exit 1; fi
node catalog/build.mjs "$scratch/catalog.sqlite" "$out"
