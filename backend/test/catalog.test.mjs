import assert from 'node:assert/strict';
import { test } from 'node:test';
import { fold, shardKey, rankRows } from '../public/catalog-search.js';
test('accent and case insensitive search, mild typos, no accidental variant merging',()=>{
  const songs=[
    ['one','Canción de prueba','Los Músicos'],
    ['two','Canción de prueba (remix)','Los Músicos'],
    ['three','Canción de prueba','Cover Artist'],
    ['four','Bidi Bidi Bom Bom','Selena'],
  ];
  assert.equal(fold('  CANCIÓN  '),'cancion');
  assert.equal(shardKey('Los Músicos'),'mu');
  assert.equal(rankRows(songs,'cancion de prueba','los musicos')[0].id,'one');
  assert.equal(rankRows(songs,'selna')[0].id,'four');
  assert.equal(rankRows(songs,'cancion de prueba').length,3);
  assert.equal(rankRows(songs,'','Cover Artist','cancion')[0].id,'three');
});


test('large prefix lookup uses specific split shards and scoped artist lists', async()=>{
  const {searchCatalog}=await import('../public/catalog-search.js');
  const old=globalThis.fetch,paths=[];
  globalThis.fetch=async url=>{
    paths.push(url);
    const response=url.endsWith('search/splits.json')?['ma','mar']:
      url.endsWith('artist-directory/all.json')?[['demo','Marc Anthony']]:
      url.endsWith('search/marc.json')?[['id1','Vivir Mi Vida','Marc Anthony']]:
      url.endsWith('search/vi.json')?[['id1','Vivir Mi Vida','Marc Anthony']]:
      url.endsWith('artists/demo.json')?[['id1','Vivir Mi Vida','Marc Anthony']]:[];
    return new Response(JSON.stringify(response),{status:200});
  };
  try {
    const byArtist=await searchCatalog({query:'Marc'});
    assert.equal(byArtist.artists[0].name,'Marc Anthony');
    assert.equal(byArtist.songs[0].title,'Vivir Mi Vida');
    assert(paths.some(x=>x.endsWith('search/marc.json')));
    const selected=await searchCatalog({selectedArtist:'demo',query:'vivir'});
    assert.equal(selected.songs[0].id,'id1');
    const combined=await searchCatalog({artist:'Marc Anthony',title:'vi'});
    assert.equal(combined.songs[0].id,'id1');
    assert(paths.some(x=>x.endsWith('search/vi.json')));
  } finally {globalThis.fetch=old;}
});

test('curated picks break ties without outranking an exact title match',()=>{
  const rows=[['a','A lesser known song','Artist'],['b','Popular song','Artist'],['c','Popular song remix','Artist']];
  const preferred=new Map([['b',1],['c',2]]);
  assert.equal(rankRows(rows,'','Artist','',12,preferred)[0].id,'b');
  assert.equal(rankRows(rows,'','','A lesser known song',12,preferred)[0].id,'a');
});
