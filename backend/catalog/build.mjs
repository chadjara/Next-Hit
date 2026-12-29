import { editorialPicks } from './editorial.mjs';
import { DatabaseSync } from 'node:sqlite';
import { mkdirSync, writeFileSync, existsSync, createWriteStream, statSync, readdirSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { fold, words, shardKey } from '../public/catalog-search.js';
import { containsLink } from '../public/song-text.js';
import { cleanText } from '../src/validation.mjs';
const [file, root, exportCSV] = process.argv.slice(2);
if (!file || !root || existsSync(root)) throw new Error('Usage: build.mjs catalog.sqlite NEW-output-directory [export.csv]');
const db = new DatabaseSync(file, { readOnly: true });
const stop = new Set(['the','a','an','de','del','la','el','las','los','un','una','and','y']);
const searchWords = value => {
  const all = words(value).filter(t => /^[a-z0-9]{2}/.test(t));
  const filtered = all.filter(t => !stop.has(t));
  return filtered.length ? filtered : all;
};
const keys = value => new Set(searchWords(value).map(t => t.slice(0,2)));
const artists = new Map(db.prepare('SELECT key,name FROM artist_roster').all().map(({key,name})=>[key,{id:createHash('sha256').update(key).digest('hex').slice(0,24),name,rows:[]} ]));
const search = new Map(), lookup = new Map(), ai = new Map();
const add = (map,key,row) => { if (!map.has(key)) map.set(key,[]); map.get(key).push(row); };
const editorial=editorialPicks();
let count = 0, excluded = 0;
const csv = exportCSV ? createWriteStream(exportCSV,{encoding:'utf8',flags:'wx'}) : null;
function csvEscape(x) {
  // CSV backup safe to open in a spreadsheet, not used for serving data.
  let v = String(x); if (/^[=+\-@\t\r]/.test(v)) v = "'"+v;
  return '"'+v.replaceAll('"','""')+'"';
}
if(csv)csv.write('recording_id,song_title,artist\n');
for (const entry of db.prepare('SELECT id,title,artist,groups_json FROM recordings ORDER BY artist_key,title_key,id').iterate()) {
  let title,artist;
  try { title=cleanText(entry.title,150,'song title');artist=cleanText(entry.artist,120,'artist name'); } catch { excluded++; continue; }
  if(!title || !artist || containsLink(title) || containsLink(artist)){excluded++;continue;}
  const row=[entry.id,title,artist]; count++;
  add(lookup,entry.id.slice(0,3),row);
  const groups=JSON.parse(entry.groups_json);
  editorial.consider(row,groups);
  const allKeys=new Set([...keys(title),...keys(artist)]);
  for(const group of groups){const item=artists.get(group);if(item){item.rows.push(row);for(const k of keys(item.name))allKeys.add(k);}}
  for(const k of allKeys)add(search,k,row);
  if(csv) await new Promise((resolve,reject)=>{if(csv.write(row.map(csvEscape).join(',')+'\n'))resolve();else csv.once('drain',resolve).once('error',reject);});
}
if(csv)await new Promise((resolve,reject)=>csv.end(resolve).once('error',reject));
for(const item of artists.values())if(item.rows.length){for(const k of keys(item.name))add(ai,k,[item.id,item.name]);}
let files=0, totalBytes=0, maxSearch=0,maxLookup=0,maxArtist=0;
function save(dir,key,rows,max){
  const data=JSON.stringify(rows);const bytes=Buffer.byteLength(data);
  if(bytes>max)throw Error('Oversized catalog shard: '+dir+'/'+key+' ('+bytes+')');
  mkdirSync(join(root,dir),{recursive:true});writeFileSync(join(root,dir,key+'.json'),data);files++;totalBytes+=bytes;return bytes;
}
// Adaptive prefix buckets keep autocomplete payloads small. When a prefix is
// broad, its preview is intentionally limited; a more specific word or selecting
// an artist exposes the full catalog. Artist lists and ID lookup remain complete.
const SEARCH_BUDGET=1024*1024, PREVIEW_LIMIT=1200, MAX_DEPTH=4;
const splitKeys=[];
let previewCount=0;
function pickPreview(rows,key) {
  const score=r=>{const title=fold(r[1]),artist=fold(r[2]);return title===key?0:artist===key?1:title.startsWith(key)?2:artist.startsWith(key)?3:4;};
  // Sort only when a shard is broad; deterministic selection and stable title ranking.
  return rows.map(r=>[score(r),r]).sort((a,b)=>a[0]-b[0]||a[1][1].localeCompare(b[1][1],'en')||a[1][0].localeCompare(b[1][0])).slice(0,PREVIEW_LIMIT).map(x=>x[1]);
}
function writeSearch(key,rows) {
  const size=Buffer.byteLength(JSON.stringify(rows));
  if(size <= SEARCH_BUDGET){maxSearch=Math.max(maxSearch,save('search',key,rows,SEARCH_BUDGET));return;}
  previewCount++;
  maxSearch=Math.max(maxSearch,save('search',key,pickPreview(rows,key),SEARCH_BUDGET));
  if(key.length>=MAX_DEPTH)return;
  const children=new Map();
  for(const row of rows){
    const suffixes=new Set([...searchWords(row[1]),...searchWords(row[2])].filter(t=>t.startsWith(key)&&t.length>key.length).map(t=>t.slice(0,key.length+1)));
    for(const prefix of suffixes)add(children,prefix,row);
  }
  if(children.size){splitKeys.push(key);for(const [prefix,items] of children)writeSearch(prefix,items);}
}
for(const [key,rows] of search)writeSearch(key,rows);
save('search','splits',splitKeys,400_000);
for(const [key,rows] of lookup)maxLookup=Math.max(maxLookup,save('lookup',key,rows,230_000));
for(const [key,rows] of ai)save('artist-index',key,rows,400_000);
for(const item of artists.values())if(item.rows.length)maxArtist=Math.max(maxArtist,save('artists',item.id,item.rows,4*1024*1024));
const represented=[...artists.values()].filter(x=>x.rows.length);
save('artist-directory','all',represented.map(x=>[x.id,x.name]),400_000);
const curated=editorial.finish();
for(const [key,rows] of Object.entries(curated.lists))save('categories',key,rows,100_000);
save('categories','picks',curated.preferred,100_000);
const collectionCounts=Object.fromEntries(Object.entries(curated.lists).map(([id,rows])=>[id,rows.length]));
save('categories','counts',Object.entries(collectionCounts),10_000);
const manifest={collections:collectionCounts,curatedMatches:curated.matched,curatedCandidates:curated.candidates,curatedArtists:curated.coveredArtists,source:'MusicBrainz canonical 2026-12-17',license:'CC0',recordings:count,artists:represented.length,excluded,files:files+1,totalBytes,maxSearch,maxLookup,maxArtist,previewCount,coverage:'Curated multilingual artist roster; not all songs or a definitive popularity ranking.',dataset:'https://musicbrainz.org/doc/Canonical_MusicBrainz_data'};
if(files+1>19500)throw Error('Free tier file limit would be exceeded');
mkdirSync(root,{recursive:true});writeFileSync(join(root,'manifest.json'),JSON.stringify(manifest,null,2));console.log(JSON.stringify(manifest));

