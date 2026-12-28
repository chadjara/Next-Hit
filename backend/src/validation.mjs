import { containsLink } from "../public/song-text.js";

export class APIError extends Error {
  constructor(status, code, message, headers = {}) {
    super(message);
    Object.assign(this, { status, code, headers });
  }
}

export const invalid = message => new APIError(400, "invalid_input", message);
export const alerts = new Set(["off", "grouped", "every"]);
export const durations = new Set([6, 12, 24, 48, 72, 120, 168, 240]);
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

const songFields = new Set(["submissionId", "title", "artist"]);
export function guestFields(body) {
  // Older, already-open forms sent an empty url with ordinary typed requests.
  if (Object.keys(body).some(key => !songFields.has(key) && !(key === "url" && body.url === "")))
    throw invalid("Enter the song title and optional artist only. Links aren’t accepted.");
  if (typeof body.submissionId !== "string" || !uuid.test(body.submissionId)) throw invalid("Try sending the request again.");
  const title = cleanText(body.title, 150, "song title");
  const artist = cleanText(body.artist, 120, "artist name");
  if (!title) throw invalid("Enter a song title.");
  if (containsLink(title) || containsLink(artist)) throw invalid("Remove web addresses from the song title and artist.");
  const matchKey = artist ? JSON.stringify([title.toLowerCase(), artist.toLowerCase()]) : null;
  return { title, artist, matchKey, submissionId: body.submissionId.toLowerCase() };
}

export function boundedInt(value, fallback, max) {
  const number = Number(value);
  return Number.isInteger(number) && number > 0 ? Math.min(number, max) : fallback;
}
