#!/usr/bin/env python3
"""Exercise the streaming importer with a synthetic, metadata-only zstd tar."""
import csv, io, json, sqlite3, subprocess, tarfile, tempfile, uuid
from pathlib import Path
script=Path(__file__).with_name('import.py')
with tempfile.TemporaryDirectory() as temp:
    root=Path(temp)
    roster=root/'artists.txt'
    roster.write_text('Fixture English|Fixture Español\n')
    payload=io.StringIO(newline='')
    names=['artist_credit_name','recording_name','recording_mbid','score']
    writer=csv.DictWriter(payload,fieldnames=names)
    writer.writeheader()
    for n in range(10002):
        writer.writerow(dict(artist_credit_name='Fixture Español' if n%2 else 'Fixture English',recording_name=f'Example #{n}, sample',recording_mbid=str(uuid.uuid5(uuid.NAMESPACE_DNS,str(n))),score=n))
    writer.writerow(dict(artist_credit_name='Not on roster',recording_name='Excluded fixture',recording_mbid=str(uuid.uuid4()),score=1))
    data=payload.getvalue().encode()
    tar=root/'fixture.tar'
    with tarfile.open(tar,'w') as out:
        header=tarfile.TarInfo('fixture/canonical_musicbrainz_data.csv');header.size=len(data);out.addfile(header,io.BytesIO(data))
        header=tarfile.TarInfo('fixture/padding');header.size=32;out.addfile(header,io.BytesIO(b'x'*32))
    archive=root/'fixture.tar.zst'
    subprocess.run(['zstd','-q',str(tar),'-o',str(archive)],check=True)
    db_path=root/'fixture.sqlite'
    subprocess.run(['python3',str(script),str(archive),str(db_path),'--roster',str(roster)],check=True)
    db=sqlite3.connect(db_path)
    assert db.execute('PRAGMA integrity_check').fetchone()[0]=='ok'
    assert db.execute('SELECT count(*) FROM recordings').fetchone()[0]==10002
    assert db.execute('SELECT count(DISTINCT artist) FROM recordings').fetchone()[0]==2
    print('STREAMING_IMPORT_FIXTURE_PASS')
