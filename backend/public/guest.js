const get = id => document.getElementById(id);
const form = get("form");
const heading = get("heading");
const pageMessage = get("page-message");
const error = get("form-error");
const title = get("song-title");
const artist = get("song-artist");
const link = get("music-link");
const send = get("send");
const retry = get("retry");
const another = get("another");
const token = /^\/r\/([\w-]{32})\/?$/.exec(location.pathname)?.[1];
const endpoint = token ? `/api/guest/${token}` : null;

let submissionID;
let pending = false;
let waiting = false;
let checking = false;

function mode() {
  return get("choose-song").checked ? "song" : "link";
}

function syncMode() {
  const typed = mode() === "song";
  get("link-fields").hidden = typed;
  get("song-slot").hidden = !typed;
  get(typed ? "song-slot" : "detail-slot").append(get("song-fields"));
  showError("");
  submissionID = null;
}

function showError(message, field) {
  error.textContent = message;
  error.hidden = !message;
  for (const input of [title, link]) input.removeAttribute("aria-invalid");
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

for (const radio of form.elements.method) radio.addEventListener("change", syncMode);
form.addEventListener("input", () => { submissionID = null; showError(""); });
// Guests who switch back after the DJ opens requests can use the original page.
document.addEventListener("visibilitychange", () => {
  if (waiting && document.visibilityState === "visible") void load();
});
retry.addEventListener("click", () => void load({ focus: true }));
another.addEventListener("click", () => {
  form.reset();
  get("add-details").open = false;
  syncMode();
  show("Request a song", null, { open: true });
  title.focus();
});

form.addEventListener("submit", async event => {
  event.preventDefault();
  if (pending) return;
  const typed = mode() === "song";
  const value = typed ? title.value.trim() : link.value.trim();
  if (!value) {
    showError(typed ? "Enter a song title." : "Paste a song link.", typed ? title : link);
    return;
  }
  if (!typed && !/^https:\/\//i.test(value)) {
    showError("Paste a full link that starts with https://.", link);
    return;
  }
  const includeDetails = typed || get("add-details").open;
  submissionID ??= crypto.randomUUID();
  const songTitle = includeDetails ? title.value.trim() : "";
  const body = JSON.stringify({
    submissionId: submissionID,
    url: typed ? "" : value,
    title: songTitle,
    artist: includeDetails ? artist.value : ""
  });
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
    } else if (result.code === "draft" || result.code === "closed") {
      showClosed(result.code, true);
    } else {
      showError(result.message ?? "Couldn’t send your request. Try again.");
    }
  } catch {
    showError("Couldn’t confirm your request. Check your connection and try again.");
  } finally {
    pending = false;
    for (const control of form.elements) control.disabled = false;
    send.querySelector("span").textContent = "Send Request";
  }
});

syncMode();
void load();
