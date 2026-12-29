import { readFileSync } from 'node:fs';
import { fold } from '../public/catalog-search.js';
import { collections, collectionIDs } from '../public/catalog-collections.js';

const identity=(artist,title)=>fold(artist)+'\u0000'+fold(title);
export function parsePicks(source) {
  const picks=[];
  const seen=new Set();
  for(const line of source.split(/\r?\n/)){
    if(!line.trim()||line.startsWith('#'))continue;
    const [tags,artist,titles,...rest]=line.split('|');
    const [genre,era]=tags.split(';');
    if(rest.length||!collectionIDs.has(genre)||genre==='essentials'||!['classic','80s90s','00s10s','recent'].includes(era)||!artist||!titles)throw Error('Malformed editorial pick list');
    for(const title of titles.split('~')){
      if(!title.trim())throw Error('Empty editorial pick title');
      const key=identity(artist,title);
      if(seen.has(key))continue;
      seen.add(key);picks.push({genre,era,artist,title,key});
    }
  }
  return picks;
}
export function createEditorialIndex(picks) {
  const wanted=new Set(picks.map(p=>p.key));
  const selected=new Map();
  return {
    consider(row,groups=[]){
      // Prefer exact normalized credit, then accept an existing collaboration
      // only when the curated artist really is credited by the source roster.
      const [id,title,artist]=row;
      for(const [name,exact] of [[artist,true],...groups.map(g=>[g,false])]){
        const key=identity(name,title);
        if(!wanted.has(key))continue;
        const prior=selected.get(key);
        if(!prior||(exact&&!prior.exact))selected.set(key,{row,exact});
      }
    },
    finish(){
      const matches=picks.flatMap(p=>selected.has(p.key)?[{...p,row:selected.get(p.key).row}]:[]);
      const perArtist=new Map(),preferred=new Map();
      for(const p of matches){
        const key=fold(p.artist), n=(perArtist.get(key)||0)+1;
        perArtist.set(key,n);
        preferred.set(p.row[0],Math.min(preferred.get(p.row[0])??Infinity,n));
      }
      function diverse(list){
        const artistLists=new Map(), used=new Set(), out=[];
        for(const p of list){const key=fold(p.artist);if(!artistLists.has(key))artistLists.set(key,[]);artistLists.get(key).push(p.row);}
        for(let i=0;out.length<100;i++){
          let any=false;
          for(const rows of artistLists.values()){
            if(!rows[i])continue;
            any=true;
            if(used.has(rows[i][0]))continue;
            used.add(rows[i][0]);out.push(rows[i]);
            if(out.length===100)break;
          }
          if(!any)break;
        }
        return out;
      }
      const lists={};
      for(const {id} of collections){
        const subset=id==='essentials'?matches:matches.filter(p=>p.genre===id||p.era===id);
        // Mix genres for the general party list instead of taking the first 100.
        if(id==='essentials'){
          const byGenre=collections.filter(c=>!['essentials','80s90s','00s10s'].includes(c.id)).map(c=>diverse(matches.filter(p=>p.genre===c.id)));
          const mixed=[],used=new Set();
          for(let i=0;mixed.length<100&&i<100;i++)for(const rows of byGenre){if(!rows[i]||used.has(rows[i][0]))continue;used.add(rows[i][0]);mixed.push(rows[i]);if(mixed.length===100)break;}
          lists[id]=mixed;
        }else lists[id]=diverse(subset);
      }
      return {lists,preferred:[...preferred.entries()],matched:matches.length,candidates:picks.length,coveredArtists:perArtist.size};
    }
  };
}
export const editorialPicks=()=>createEditorialIndex(parsePicks(readFileSync(new URL('./editorial-picks.txt',import.meta.url),'utf8')));
