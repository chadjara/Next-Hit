import { collectionIDs } from './catalog-collections.js';
// Static music metadata only. Search runs on the guest device; no live music API.
// Data files are public and contain no guest information.
export const catalogRoot = '/catalog/20261217';
export const fold = value => String(value ?? '').normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
export const words = value => fold(value).split(/ +/u).filter(Boolean);
function searchWord(value) {
  const tokens = words(value);
  const stop = new Set(['the','a','an','de','del','la','el','las','los','un','una','and','y']);
  const first = tokens.find(t => t.length >= 2 && !stop.has(t)) ?? tokens.find(t => t.length >= 2) ?? '';
  return /^[a-z0-9]{2}/.test(first) ? first : null;
}
export const shardKey = value => searchWord(value)?.slice(0,2) ?? null;
function oneEdit(a, b) {
  if (Math.abs(a.length - b.length) > 1) return false;
  if (a.length === b.length) {
    const diffs = [...a].map((c,i) => c !== b[i] ? i : -1).filter(i => i >= 0);
    if (diffs.length === 2 && diffs[1] === diffs[0]+1 && a[diffs[0]] === b[diffs[1]] && a[diffs[1]] === b[diffs[0]]) return true;
  }
  let i = 0, j = 0, edits = 0;
  while (i < a.length && j < b.length) {
    if (a[i] === b[j]) { i++; j++; continue; }
    if (++edits > 1) return false;
    if (a.length >= b.length) i++;
    if (b.length >= a.length) j++;
  }
  return edits + (a.length - i) + (b.length - j) <= 1;
}
function matchScore(query, candidate) {
  const q = fold(query), c = fold(candidate);
  if (!q) return 1;
  if (q === c) return 100;
  if (c.startsWith(q)) return 80;
  if (c.includes(q)) return 60;
  const tokens = words(q), hay = words(c);
  if (tokens.every(t => hay.some(w => w.startsWith(t)))) return 50;
  if (tokens.every(t => hay.some(w => w.startsWith(t) || (t.length >= 4 && oneEdit(t, w.slice(0, t.length))) || (t.length >= 4 && oneEdit(t, w))))) return 20;
  return 0;
}
export function rankRows(rows, query, artist = '', title = '', limit = 12, preferred = new Map()) {
  const results = new Map();
  for (const row of rows) {
    if (!Array.isArray(row) || row.length !== 3) continue;
    const [id, name, credit] = row;
    const a = matchScore(artist, credit), t = matchScore(title, name);
    const q = Math.max(matchScore(query, name), matchScore(query, credit), matchScore(query, `${credit} ${name}`), matchScore(query, `${name} ${credit}`));
    if (!a || !t || !q) continue;
    const key = `${fold(name)}\u0000${fold(credit)}`;
    const score = q + (artist ? a : 0) + (title ? t : 0);
    if (!results.has(key) || score > results.get(key).score) results.set(key, { id, title: name, artist: credit, score });
  }
  return [...results.values()].sort((a,b) => b.score - a.score || (preferred.get(a.id) ?? Infinity) - (preferred.get(b.id) ?? Infinity) || a.title.localeCompare(b.title)).slice(0, limit);
}
const cache = new Map();
async function file(path) {
  if (!cache.has(path)) {
    const pending = fetch(`${catalogRoot}/${path}`, { credentials: 'omit' }).then(async r => {
      if (r.status === 404) return [];
      if (!r.ok) throw new Error('Catalog unavailable');
      const value = await r.json();
      if (!Array.isArray(value)) throw new Error('Invalid catalog');
      return value;
    }).catch(error => { cache.delete(path); throw error; });
    cache.set(path, pending);
    if (cache.size > 8) cache.delete(cache.keys().next().value);
  }
  return cache.get(path);
}
export async function browseCollection(id){
  if(!collectionIDs.has(id))return [];
  const rows=await file(`categories/${id}.json`);
  return rows.filter(r=>Array.isArray(r)&&r.length===3).map(([id,title,artist])=>({id,title,artist}));
}
export async function searchCatalog({ query = '', artist = '', title = '', selectedArtist = null } = {}) {
  const preferred=new Map(await file('categories/picks.json').catch(()=>[]));
  if (selectedArtist) {
    const rows = await file(`artists/${selectedArtist}.json`);
    return { artists: [], songs: rankRows(rows, '', '', title || query, 24, preferred) };
  }
  const token = searchWord(title || query || artist);
  if (!token) return { artists: [], songs: [] };
  const [splits, artistRows] = await Promise.all([file('search/splits.json'), file('artist-directory/all.json')]);
  const artistQuery = artist || query;
  const artists = artistQuery && !title ? artistRows.map(([id, name]) => ({ id, name, score: matchScore(artistQuery, name) })).filter(x => x.score).sort((a,b) => b.score - a.score || a.name.localeCompare(b.name)).slice(0, 5) : [];
  // When the guest types the exact artist name, search that artist's full list
  // rather than an alphabetic broad-prefix preview. Featured picks break ties.
  const exactArtist = !title && artists.find(item => fold(item.name)===fold(artistQuery));
  if(exactArtist){
    const rows=await file(`artists/${exactArtist.id}.json`);
    return {artists,songs:rankRows(rows,'','','',12,preferred)};
  }
  let key = token.slice(0,2);
  const splitSet = new Set(splits);
  while (key.length < token.length && key.length < 4 && splitSet.has(key)) key = token.slice(0,key.length+1);
  const rows = await file(`search/${key}.json`);
  return { artists, songs: rankRows(rows, query, artist, title, 12, preferred) };
}
