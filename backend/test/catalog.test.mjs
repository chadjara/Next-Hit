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
