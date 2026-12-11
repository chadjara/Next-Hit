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
    show("Requests aren’t open yet", "Check back when the DJ opens requests.", { retry: true, focus });
  } else {
    show("Requests are closed", "This event is no longer accepting song requests.", { focus });
  }
}

async function load({ focus = false } = {}) {
  if (!endpoint) {
    if (location.pathname === "/") show("Request a song", "Scan your event’s QR code to send a song to the DJ.");
    else showClosed("closed", focus);
    return;
  }
  retry.disabled = true;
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
    retry.disabled = false;
  }
}

for (const radio of form.elements.method) radio.addEventListener("change", syncMode);
form.addEventListener("input", () => { submissionID = null; showError(""); });
retry.addEventListener("click", () => void load({ focus: true }));
another.addEventListener("click", () => {
  form.reset();
  get("add-details").open = false;
  syncMode();
  show("Request a song", null, { open: true });
  link.focus();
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
  const body = JSON.stringify({
    submissionId: submissionID,
    url: typed ? "" : value,
    title: includeDetails ? title.value : "",
    artist: includeDetails ? artist.value : ""
  });
  pending = true;
  send.disabled = true;
  send.textContent = "Sending…";
  showError("");
  try {
    const response = await fetch(endpoint, { method: "POST", headers: { "Content-Type": "application/json" }, body });
    const result = await response.json();
    if (response.ok && result.saved === true) {
      show("Request sent", "Your song is in the DJ’s queue.", { another: true, focus: true });
    } else if (result.code === "draft" || result.code === "closed") {
      showClosed(result.code, true);
    } else {
      showError(result.message ?? "Couldn’t send your request. Try again.");
    }
  } catch {
    showError("Couldn’t confirm your request. Check your connection and try again.");
  } finally {
    pending = false;
    send.disabled = false;
    send.textContent = "Send Request";
  }
});

syncMode();
void load();
