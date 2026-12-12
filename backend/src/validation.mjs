export class APIError extends Error {
  constructor(status, code, message, headers = {}) {
    super(message);
    Object.assign(this, { status, code, headers });
  }
}

export const invalid = message => new APIError(400, "invalid_input", message);
export const alerts = new Set(["off", "grouped", "every"]);
export const durations = new Set([6, 12, 24, 48]);
export const songStatuses = new Set(["pending", "next", "played", "skipped"]);
export const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
export const guestToken = /^[A-Za-z0-9_-]{32}$/;
export const djEmail = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

export function djAccessKey(value) {
  const key = typeof value === "string" ? value.trim() : "";
  return key.length >= 5 && key.length <= 128 ? key : null;
}

export async function input(request) {
  if (!/^application\/json(?:\s*;|$)/i.test(request.headers.get("content-type") ?? "")) {
    throw new APIError(415, "unsupported_format", "Send JSON for this request.");
  }
  const reader = request.body?.getReader();
  if (!reader) throw invalid("The request is empty.");
  let size = 0;
  const decoder = new TextDecoder("utf-8", { fatal: true });
  let body = "";
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > 8192) {
        await reader.cancel();
        throw new APIError(413, "too_large", "This request is too long.");
      }
      body += decoder.decode(value, { stream: true });
    }
    body += decoder.decode();
    const value = JSON.parse(body);
    if (!value || typeof value !== "object" || Array.isArray(value)) throw invalid("Enter the request details.");
    return value;
  } catch (error) {
    if (error instanceof APIError) throw error;
    throw invalid("The request could not be read.");
  } finally {
    reader.releaseLock();
  }
}

export function cleanText(value, max, label) {
  if (value == null || value === "") return null;
  if (typeof value !== "string") throw invalid(`Enter a valid ${label}.`);
  const text = value.trim().replace(/\s+/gu, " ").normalize("NFC");
  if (text.length > max || /[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/u.test(text)) {
    throw invalid(`Enter a ${label} of ${max} characters or fewer.`);
  }
  return text || null;
}

const known = {
  youtube: new Set(["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"]),
  apple: new Set(["music.apple.com", "itunes.apple.com", "apple.co"]),
  amazon: new Set([
    "music.amazon.com", "music.amazon.co.uk", "music.amazon.ca", "music.amazon.de", "music.amazon.co.jp",
    "music.amazon.fr", "music.amazon.it", "music.amazon.es", "music.amazon.com.au", "music.amazon.com.br",
    "music.amazon.com.mx", "music.amazon.in", "amazonmusic.com", "www.amazonmusic.com", "amzn.to", "a.co"
  ]),
  spotify: new Set(["open.spotify.com", "spotify.link", "spoti.fi"]),
  pandora: new Set(["pandora.com", "www.pandora.com", "pandora.app.link"])
};
const shortHosts = new Set(["apple.co", "amzn.to", "a.co", "spotify.link", "spoti.fi", "pandora.app.link"]);
const linkError = "Use a song link from YouTube, Amazon Music, Apple Music, Spotify, or Pandora.";

function directTrack(provider, host, url) {
  const path = url.pathname.replace(/\/+$/, "");
  switch (provider) {
    case "youtube": {
      const candidate = host === "youtu.be" ? path.slice(1)
        : path === "/watch" ? url.searchParams.get("v")
        : path.match(/^\/(?:shorts|embed|live)\/([^/]+)$/)?.[1];
      return /^[\w-]{11}$/.test(candidate ?? "") ? candidate : null;
    }
    case "spotify":
      return path.match(/^\/(?:intl-[a-z]{2}\/)?track\/([a-zA-Z0-9]{22})$/)?.[1];
    case "apple": {
      if (/^\/(?:[a-z]{2}\/)?album\/[^/]+\/\d+$/i.test(path)) {
        const track = url.searchParams.get("i");
        return /^\d+$/.test(track ?? "") ? track : null;
      }
      return path.match(/^\/(?:[a-z]{2}\/)?song\/(?:[^/]+\/)?(?:id)?(\d+)$/i)?.[1];
    }
    case "amazon": {
      const track = url.searchParams.get("trackAsin");
      if (/^\/(?:[a-z]{2}\/)?(?:albums|play\/albums)\/[a-z0-9]+$/i.test(path) && /^[a-z0-9]{10}$/i.test(track ?? "")) {
        return track.toUpperCase();
      }
      return path.match(/^\/(?:[a-z]{2}\/)?(?:tracks|songs|play\/tracks)\/([a-z0-9]{10})$/i)?.[1]?.toUpperCase();
    }
    case "pandora":
      return path.match(/^\/(?:artist\/(?:[^/]+\/){2,4}|track\/)(TR[a-z0-9]+)$/i)?.[1];
  }
}

export function musicLink(value) {
  if (value == null || value === "") return { url: null, provider: null, trackKey: null };
  if (typeof value !== "string") throw invalid(linkError);
  const original = value.trim();
  if (!original) return { url: null, provider: null, trackKey: null };
  if (original.length > 2048 || /[\s\\\u0000-\u001f\u007f]/u.test(original)) throw invalid(linkError);
  let parsed;
  try { parsed = new URL(original); } catch { throw invalid(linkError); }
  const host = parsed.hostname;
  const provider = Object.keys(known).find(service => known[service].has(host));
  if (!provider || parsed.protocol !== "https:" || parsed.username || parsed.password || parsed.port) throw invalid(linkError);
  if (shortHosts.has(host)) {
    if (!/^\/[a-z0-9_-]{3,80}\/?$/i.test(parsed.pathname)) throw invalid(linkError);
    // Short links are opaque. Preserve the full input and match only the exact URL.
    return { url: original, provider, trackKey: `short:${original}` };
  }
  const track = directTrack(provider, host, parsed);
  if (!track) throw invalid(linkError);
  return { url: original, provider, trackKey: `${provider}:${track}` };
}

export function guestFields(body) {
  if (typeof body.submissionId !== "string" || !uuid.test(body.submissionId)) throw invalid("Try sending the request again.");
  const title = cleanText(body.title, 150, "song title");
  const artist = cleanText(body.artist, 120, "artist name");
  const link = musicLink(body.url);
  if (!title && !link.url) throw invalid("Enter a song title or paste a song link.");
  const matchKey = title && artist ? JSON.stringify([title.toLowerCase(), artist.toLowerCase()]) : null;
  return { title, artist, matchKey, submissionId: body.submissionId.toLowerCase(), ...link };
}

export function boundedInt(value, fallback, max) {
  const number = Number(value);
  return Number.isInteger(number) && number > 0 ? Math.min(number, max) : fallback;
}
