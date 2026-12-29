import { searchCatalog, browseCollection, fold } from "/catalog-search.js?v=2";
import { collections } from "/catalog-collections.js?v=1";
import { containsLink } from "/song-text.js?v=1";

const get = id => document.getElementById(id);
const form = get("form");
const heading = get("heading");
const pageMessage = get("page-message");
const error = get("form-error");
const title = get("song-title");
const artist = get("song-artist");
const send = get("send");
const retry = get("retry");
const another = get("another");
const token = /^\/r\/([\w-]{32})\/?$/.exec(location.pathname)?.[1];
const endpoint = token ? `/api/guest/${token}` : null;

let submissionID;
let pending = false;
let waiting = false;
let checking = false;

const query = get("catalog-query"), advanced = get("advanced-search"), advancedArtist = get("advanced-artist"), advancedTitle = get("advanced-title");
const results = get("catalog-results"), catalogStatus = get("catalog-status"), manualToggle = get("manual-toggle");
const category = get("browse-category");
for (const item of collections) {
  const option=document.createElement("option"); option.value=item.id; option.textContent=item.label; category.append(option);
}
let selected = null, scope = null, manual = false, generation = 0, timer;
function clearSuggestions() { results.replaceChildren(); results.hidden = true; catalogStatus.textContent = ""; }
function invalidateSearch() { generation++; clearTimeout(timer); clearSuggestions(); }
function dropSelection() { selected = null; submissionID = null; get("selected-song").hidden = true; }
function resetCatalog() {
  invalidateSearch(); dropSelection(); scope = null; get("artist-scope").hidden = true;
  query.placeholder = "Search songs or artists"; query.value = ""; advancedArtist.value = ""; advancedTitle.value = ""; category.value = ""; advanced.open = false;
  setManual(false);
}
function setManual(value) {
  manual = value; invalidateSearch(); dropSelection(); category.value = "";
  get("catalog-fields").hidden = value; get("manual-fields").hidden = !value;
  manualToggle.setAttribute("aria-expanded", String(value));
  manualToggle.textContent = value ? "Search the music catalog instead" : "Can't find your song? Enter it manually";
  if (value && !title.value && !scope) title.value = advancedTitle.value || query.value;
  if (value && !artist.value) artist.value = scope?.name || advancedArtist.value;
}
function chooseArtist(item) {
  dropSelection(); scope = item; invalidateSearch();
  query.value = ""; advancedArtist.value = ""; advancedTitle.value = ""; category.value = ""; advanced.open = false;
  get("artist-scope-name").textContent = item.name; get("artist-scope").hidden = false;
  query.placeholder = "Search this artist’s songs";
  query.focus(); scheduleSearch();
}
function chooseSong(item) {
  invalidateSearch(); selected = item; submissionID = null;
  get("selected-title").textContent = item.title; get("selected-artist").textContent = item.artist;
  get("selected-song").hidden = false;
  showError(""); send.focus();
}
function suggestion(label, detail, action) {
  const button = document.createElement("button"); button.type = "button"; button.className = "suggestion";
  const name = document.createElement("strong"); name.textContent = label;
  const sub = document.createElement("span"); sub.textContent = detail;
  button.append(name, sub); button.addEventListener("click", action); return button;
}
function renderCollection(songs, label, visible=20) {
  results.replaceChildren();
  for(const item of songs.slice(0,visible))results.append(suggestion(item.title,item.artist,()=>chooseSong(item)));
  if(visible<songs.length){
    const more=suggestion("Show more songs",`Showing ${visible} of ${songs.length}`,()=>{
      renderCollection(songs,label,visible+20);
      results.children[visible]?.focus();
    });
    more.classList.add("collection-more");results.append(more);
  }
  results.hidden=!songs.length;
  catalogStatus.textContent=songs.length?`${label} · ${songs.length} curated picks`:"No picks available. Try another category or search by title.";
}
async function showCollection(){
  invalidateSearch();
  if(!category.value||!advanced.open||manual||selected)return;
  const id=category.value, version=generation;
  catalogStatus.textContent="Loading collection…";
  try{
    const songs=await browseCollection(id);
    if(version!==generation||manual||selected||category.value!==id||!advanced.open)return;
    renderCollection(songs,collections.find(c=>c.id===id)?.label||"Collection");
  }catch{
    if(version===generation)catalogStatus.textContent="Collection unavailable. You can still search or enter a song manually.";
  }
}
function scheduleSearch() {
  invalidateSearch(); if (manual || selected) return;
  if(category.value&&advanced.open){void showCollection();return;}
  const q = query.value.trim(), a = advanced.open ? advancedArtist.value.trim() : "", t = advanced.open ? advancedTitle.value.trim() : "";
  if (!scope && fold(a || q || t).length < 2) return;
  const version = generation;
  catalogStatus.textContent = "Searching…";
  timer = setTimeout(async () => {
    try {
      const found = await searchCatalog({query: advanced.open && (a || t) ? '' : q, artist:a, title:t, selectedArtist:scope?.id});
      if (version !== generation || manual || selected) return;
      results.replaceChildren();
      for (const item of found.artists) results.append(suggestion(item.name, "Artist · choose to browse songs", () => chooseArtist(item)));
      for (const item of found.songs) results.append(suggestion(item.title, item.artist, () => chooseSong(item)));
      results.hidden = !results.childElementCount;
      catalogStatus.textContent = results.hidden ? "No matches. Try another spelling or enter the song manually." : (a && !t || scope && !q) ? "Choose a song · curated picks first when available" : "Choose a result";
    } catch {
      if (version === generation) catalogStatus.textContent = "Catalog unavailable. You can still enter the song manually.";
    }
  }, 160);
}
manualToggle.addEventListener("click", () => { setManual(!manual); showError(""); (manual ? title : query).focus(); });
for (const control of [query, advancedArtist, advancedTitle]) control.addEventListener("input", () => { category.value=""; dropSelection(); scheduleSearch(); });
category.addEventListener("change", () => {
  dropSelection(); scope=null; get("artist-scope").hidden=true;
  query.value=""; query.placeholder="Search songs or artists"; advancedArtist.value=""; advancedTitle.value="";
  scheduleSearch();
});
advanced.addEventListener("toggle", () => { if (!advanced.open) category.value=""; if (!selected) scheduleSearch(); });
get("clear-artist").addEventListener("click", () => { scope = null; category.value=""; get("artist-scope").hidden = true; query.value = ""; query.placeholder = "Search songs or artists"; dropSelection(); invalidateSearch(); query.focus(); });
get("change-song").addEventListener("click", () => { dropSelection(); query.focus(); scheduleSearch(); });


function showError(message, field) {
  error.textContent = message;
  error.hidden = !message;
  for (const input of [title, artist, query, advancedArtist, advancedTitle]) input.removeAttribute("aria-invalid");
  if (field) {
    field.setAttribute("aria-invalid", "true");
    field.focus();
  }
}

function show(titleText, message, options = {}) {
  waiting = options.icon === "clock";
  get("state-icon").setAttribute("href", "#" + (options.icon ?? "note"));
  heading.textContent = titleText;
  pageMessage.textContent = message ?? "";
  pageMessage.hidden = !message;
  form.hidden = !options.open;
  retry.hidden = !options.retry;
  another.hidden = !options.another;
  if (options.focus) heading.focus();
}

function showClosed(state, focus = false) {
  if (state === "draft") {
    retry.querySelector("span").textContent = "Check again";
    show("Requests aren’t open yet", "You’re in the right place. Once the DJ opens requests, tap Check again to send a song.", {
      icon: "clock", retry: true, focus
    });
  } else if (state === "paused") {
    retry.querySelector("span").textContent = "Check again";
    show("Requests are paused", "The DJ has temporarily paused requests. Tap Check again when requests resume. You can use the same link.", {
      icon: "clock", retry: true, focus
    });
  } else {
    show("Requests are closed", "This event is no longer accepting song requests.", { icon: "lock", focus });
  }
}

async function load({ focus = false } = {}) {
  if (!endpoint) {
    if (location.pathname === "/") show("Request a song", "Scan your event’s QR code to send a song to the DJ.");
    else showClosed("closed", focus);
    return;
  }
  if (checking) return;
  checking = true;
  retry.disabled = true;
  retry.querySelector("span").textContent = "Checking…";
  try {
    const response = await fetch(endpoint);
    if (!response.ok) throw new Error();
    const event = await response.json();
    get("event-name").textContent = event.name ?? "";
    get("event").hidden = !event.name;
    document.title = event.name ? `${event.name} · Next Hit` : "Next Hit · Song requests";
    if (event.state === "open") show("Request a song", null, { open: true, focus });
    else showClosed(event.state, focus);
  } catch {
    show("Couldn’t load requests", "Check your connection and try again.", { retry: true, focus });
  } finally {
    checking = false;
    retry.disabled = false;
    retry.querySelector("span").textContent = waiting ? "Check again" : "Try again";
  }
}

form.addEventListener("input", () => {
  submissionID = null;
  showError("");
});
// Guests who switch back after the DJ opens requests can use the original page.
document.addEventListener("visibilitychange", () => {
  if (waiting && document.visibilityState === "visible") void load();
});
retry.addEventListener("click", () => void load({ focus: true }));
another.addEventListener("click", () => {
  form.reset();
  resetCatalog();
  submissionID = null;
  showError("");
  show("Request a song", null, { open: true });
  query.focus();
});

form.addEventListener("submit", async event => {
  event.preventDefault();
  if (pending) return;
  // Prevent a search input’s Enter key from submitting an unselected result.
  const songTitle = manual ? title.value.trim() : selected?.title;
  const songArtist = manual ? artist.value.trim() : selected?.artist;
  if (!manual && !selected) { showError("Choose a song from the suggestions or enter it manually.", query); return; }
  if (!songTitle) {
    showError("Enter a song title.", title);
    return;
  }
  if (containsLink(songTitle)) {
    showError("Remove the web address and enter the song title.", title);
    return;
  }
  if (containsLink(songArtist)) {
    showError("Remove the web address and enter the artist name, or leave it blank.", artist);
    return;
  }
  submissionID ??= crypto.randomUUID();
  const body = JSON.stringify(manual ? { submissionId: submissionID, title: songTitle, artist: songArtist } : { submissionId: submissionID, catalogId: selected.id });
  pending = true;
  for (const control of form.elements) control.disabled = true;
  send.querySelector("span").textContent = "Sending…";
  showError("");
  try {
    const response = await fetch(endpoint, { method: "POST", headers: { "Content-Type": "application/json" }, body });
    const result = await response.json();
    if (response.ok && result.saved === true) {
      const name = result.title || songTitle;
      const credit = result.artist ? " by " + result.artist : "";
      const song = name ? "“" + name + "”" + credit : "Your song";
      show("Request sent", song + " is in the DJ’s queue.", { icon: "tick", another: true, focus: true });
    } else if (result.code === "draft" || result.code === "paused" || result.code === "closed") {
      showClosed(result.code, true);
    } else {
      showError(result.message ?? "Couldn’t send your request. Try again.");
    }
  } catch {
    showError("Couldn’t confirm your request. Check your connection and try again.");
  } finally {
    pending = false;
    for (const control of form.elements) control.disabled = false;
    send.querySelector("span").textContent = "Request Song";
  }
});

void load();
