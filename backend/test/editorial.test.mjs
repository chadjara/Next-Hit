import assert from 'node:assert/strict';
import {test} from 'node:test';
import {parsePicks,createEditorialIndex} from '../catalog/editorial.mjs';
test('editorial lists use only verified catalog IDs, favor exact credit, and deduplicate',()=>{
  const p=parsePicks('pop;80s90s|Uno|Canción~Other\nlatin;00s10s|Dos|Cancion\npop;80s90s|Uno|Canción');
  const e=createEditorialIndex(p);
  e.consider(['collaboration','Canción','Uno & Dos'],['uno','dos']);
  e.consider(['exact','Canción','Uno'],['uno']);
  e.consider(['unrelated','Other','Another'],['another']);
  const result=e.finish();
  assert.equal(p.length,3);
  assert.deepEqual(result.lists.pop,[['exact','Canción','Uno']]);
  assert.deepEqual(result.lists.latin,[['collaboration','Canción','Uno & Dos']]);
  assert.equal(result.lists.essentials.length,2);
  assert.equal(result.preferred.length,2);
  assert.throws(()=>parsePicks('unknown;classic|Artist|Song'));
});
