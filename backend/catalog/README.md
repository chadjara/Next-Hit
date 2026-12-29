# Next Hit music catalog
The catalog consists only of recording titles, artist credits, and MusicBrainz recording IDs.
It uses an editorial artist roster spanning English and Spanish popular music, classics, Latin regional traditions and other genres; it is *not* a comprehensive catalog of all songs. We do not infer song language from artist names. Explicit remixes, live recordings, covers and other clearly differently titled versions are retained.

Source: [MusicBrainz canonical data](https://musicbrainz.org/doc/Canonical_MusicBrainz_data), CC0, snapshot dated 2026-12-17. [Data license](https://musicbrainz.org/doc/About/Data_License). We gratefully acknowledge the MetaBrainz Foundation; it encourages commercial supporters to contribute financially. No live API or paid integration is used. No recordings, lyrics, album art, tags or ratings are included. 
Source archive: https://data.metabrainz.org/pub/musicbrainz/canonical_data/musicbrainz-canonical-dump-20261217-080002/musicbrainz-canonical-dump-20261217-080002.tar.zst
SHA-256: 1f303a2afc2527dda97bed8081c900182265d46d829f52baa905d8df42b48dd9

`import.py ARCHIVE OUTPUT.sqlite` constructs a portable SQLite database; `build.mjs OUTPUT.sqlite NEW_ASSET_DIR [CSV_EXPORT]` makes public static JSON indexes with a strict file-count and size budget; `prepare.sh` verifies/decompresses the owned snapshot and rebuilds the static indexes. Keep the compressed snapshot, checksum, and roster backups. The site searches on guest phones and only reads a bounded immutable lookup shard on actual selected-song submission. SQL parameters and existing quotas/authorization remain in force. No catalog writes, external search requests, D1 migration, or paid service.

The snapshot is not refreshed automatically: updates require a separately reviewed replacement. Manual entry is always available.
