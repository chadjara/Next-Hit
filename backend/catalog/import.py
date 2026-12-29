#!/usr/bin/env python3
"""Build a user-owned SQLite catalog from the CC0 canonical MusicBrainz snapshot.
No API calls, audio, album art, lyrics, ratings or proprietary data. The source archive
is pinned and checksum-verified by the caller. Read only the canonical metadata CSV.
"""
import argparse, csv, functools, hashlib, io, json, re, sqlite3, subprocess, tarfile, unicodedata
from pathlib import Path

def fold(s):
    return ' '.join(''.join(c if c.isalnum() else ' ' for c in unicodedata.normalize('NFKD', s).casefold() if not unicodedata.combining(c)).split())
def clean(s):
    return unicodedata.normalize('NFC',' '.join(s.split()))
class StreamingMember(io.RawIOBase):
    """Adapt a tarfile streaming member to a non-seekable RawIOBase."""
    def __init__(self, member):
        super().__init__()
        self.member=member
    def readable(self):
        return True
    def readinto(self, buffer):
        data=self.member.read(len(buffer))
        buffer[:len(data)]=data
        return len(data)
    def close(self):
        if not self.closed:
            self.member.close()
        super().close()
def main():
    csv.field_size_limit(5_000_000)
    p=argparse.ArgumentParser()
    p.add_argument('archive',type=Path)
    p.add_argument('output',type=Path)
    p.add_argument('--roster',type=Path,default=Path(__file__).with_name('artists.txt'))
    a=p.parse_args()
    roster={}
    for line in a.roster.read_text().splitlines():
        if line.startswith('#') or not line.strip(): continue
        for name in line.split('|'):
            roster[fold(name)]=name
    @functools.lru_cache(maxsize=20000)
    def groups(credit):
        full=fold(credit)
        if full in roster:return (full,)
        parts=re.split(r'\s+(?:feat\.?|ft\.?|featuring|with|con|x|&|and|y|vs\.?)\s+|,\s+',credit,flags=re.I)
        return tuple(dict.fromkeys(fold(part) for part in parts if fold(part) in roster))
    a.output.parent.mkdir(parents=True,exist_ok=True)
    if a.output.exists(): raise SystemExit('Output already exists, choose a new filename')
    db=sqlite3.connect(a.output)
    db.executescript('PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF; CREATE TABLE recordings(id TEXT PRIMARY KEY, title TEXT NOT NULL, artist TEXT NOT NULL, title_key TEXT NOT NULL, artist_key TEXT NOT NULL, groups_json TEXT NOT NULL, priority INTEGER NOT NULL, UNIQUE(title_key,artist_key)); CREATE TABLE artist_roster(key TEXT PRIMARY KEY,name TEXT NOT NULL); CREATE TABLE provenance(key TEXT PRIMARY KEY,value TEXT NOT NULL);')
    db.executemany('INSERT INTO artist_roster VALUES (?,?)',roster.items())
    db.executemany('INSERT INTO provenance VALUES (?,?)',[('source','MusicBrainz canonical data 2026-12-17 (CC0)'),('source_url','https://musicbrainz.org/doc/Canonical_MusicBrainz_data'),('archive_sha256',hashlib.file_digest(a.archive.open('rb'),'sha256').hexdigest()),('scope','Editorial artist roster and exact credited recordings; not complete or ranked by popularity; song language not inferred.')])
    batch=[]; total=0; matched=0; member_found=False
    process=subprocess.Popen(['zstd','-dc',str(a.archive)],stdout=subprocess.PIPE)
    with tarfile.open(fileobj=process.stdout,mode='r|') as tf:
        for member in tf:
            if not member.name.endswith('/canonical_musicbrainz_data.csv'): continue
            member_found=True
            with io.TextIOWrapper(io.BufferedReader(StreamingMember(tf.extractfile(member))),encoding='utf-8',newline='') as text:
                for row in csv.DictReader(text):
                    total+=1
                    if total%3_000_000==0: print(f'Read {total:,} source rows, matched {matched:,}',flush=True)
                    credit=row['artist_credit_name'] or ''; g=groups(credit)
                    if not g: continue
                    title=clean(row['recording_name'] or ''); artist=clean(credit); id=(row['recording_mbid'] or '').lower()
                    if not title or not artist or len(title)>150 or len(artist)>120 or not re.fullmatch(r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}',id):continue
                    if re.search(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',title+artist): continue
                    try: priority=int(row['score'] or 0)
                    except ValueError: priority=0
                    batch.append((id,title,artist,title.lower(),artist.lower(),json.dumps(g,ensure_ascii=False),priority))
                    matched+=1
                    if len(batch)>=5000:
                        db.executemany('INSERT OR IGNORE INTO recordings VALUES (?,?,?,?,?,?,?)',batch); batch.clear()
                db.executemany('INSERT OR IGNORE INTO recordings VALUES (?,?,?,?,?,?,?)',batch)
            # Read remaining archive members to ensure the decompressor exits cleanly.
    # Drain tar padding so zstd verifies the complete archive, not just the selected member.
    while process.stdout.read(1024*1024): pass
    if process.wait()!=0 or not member_found:raise SystemExit('Archive not completely read')
    count=db.execute('SELECT count(*) FROM recordings').fetchone()[0]
    db.execute('CREATE INDEX recording_artist ON recordings(artist_key)')
    db.execute('CREATE INDEX recording_title ON recordings(title_key)')
    db.commit()
    print(json.dumps({'source_rows':total,'matched':matched,'unique_recordings':count,'roster_artists':len(roster)},ensure_ascii=False))
    if count < 10000: raise SystemExit('Catalog unexpectedly small')
if __name__=='__main__':main()
