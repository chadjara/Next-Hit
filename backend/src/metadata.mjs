import { cleanText, musicLink } from "./validation.mjs";

async function lookup(link, signal) {
  // Only follow validated music redirects. Never forward guest headers or cookies.
  for (let hop = 0; link.trackKey.startsWith("short:"); hop++) {
    if (hop >= 3) return;
    const response = await fetch(link.url, { redirect: "manual", signal });
    const location = response.headers.get("location");
    await response.body?.cancel();
    if (!location || response.status < 300 || response.status >= 400) return;
    const next = musicLink(new URL(location, link.url).href);
    if (next.provider !== link.provider) return;
    link = next;
  }

  const id = link.trackKey.split(":")[1];
  const url = new URL(link.url);
  const json = async endpoint => {
    const response = await fetch(endpoint, { signal, redirect: "error" });
    return response.ok ? response.json() : null;
  };
  if (link.provider === "spotify") {
    const response = await fetch("https://open.spotify.com/embed/track/" + id, { signal, redirect: "error" });
    if (!response.ok) return;
    const state = (await response.text()).match(/<script[^>]+id="__NEXT_DATA__"[^>]*>([^<]+)<\/script>/)?.[1];
    if (!state) return;
    const track = JSON.parse(state).props?.pageProps?.state?.data?.entity;
    if (track?.type === "track" && track.id === id) {
      return [track.name, track.artists.map(artist => artist.name).join(", ")];
    }
    return;
  }
  if (link.provider === "apple") {
    const country = url.pathname.match(/^\/([a-z]{2})\//i)?.[1] ?? "us";
    const data = await json(`https://itunes.apple.com/lookup?id=${id}&country=${country}`);
    const track = data?.results?.find(item => String(item.trackId) === id);
    return [track?.trackName, track?.artistName];
  }
  if (link.provider === "youtube") {
    const video = encodeURIComponent("https://www.youtube.com/watch?v=" + id);
    const data = await json(`https://www.youtube.com/oembed?format=json&url=${video}`);
    const title = data?.title?.replace(/\s*[(\[]official (?:music )?(?:video|audio)[)\]]$/i, "");
    if (data?.author_name?.endsWith(" - Topic")) return [title, data.author_name.slice(0, -8)];
    const parts = title?.match(/^(.+?)\s+[-–—]\s+(.+)$/);
    return parts ? [parts[2], parts[1]] : [title, null];
  }

  // Send only the public track locator, without referral or share parameters.
  url.hash = "";
  url.search = "";
  if (link.provider === "amazon" && /\/albums\//i.test(url.pathname)) url.searchParams.set("trackAsin", id);
  const response = await fetch(url, { signal, redirect: "error", headers: { "Accept-Language": "en" } });
  if (!response.ok) return;
  const tags = new Map();
  const page = new HTMLRewriter().on("meta[property]", {
    element(element) {
      tags.set(element.getAttribute("property"), element.getAttribute("content"));
    }
  }).transform(response);
  await page.body.pipeTo(new WritableStream());
  const title = tags.get("og:title");
  const artist = tags.get("music:musician") || tags.get("music:artist");
  if (artist && !/^https?:/i.test(artist)) return [title, artist];
  const credit = title?.match(/^(?:Listen to )?(.+?) by (.+?)(?: on (?:Amazon Music|Pandora).*| \| Pandora)?$/i);
  if (credit) return [credit[1], credit[2]];
  if (link.provider === "pandora") {
    const slug = url.pathname.match(/^\/artist\/([^/]+)\/[^/]+\/([^/]+)\/TR/i);
    const readable = value => decodeURIComponent(value).replace(/-/g, " ").replace(/\b\w/g, c => c.toUpperCase());
    if (slug) return [readable(slug[2]), readable(slug[1])];
  }
}

export async function songDetails(link) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 3000);
  try {
    const [title, artist] = await lookup(link, controller.signal) ?? [];
    return { title: cleanText(title, 150, "title"), artist: cleanText(artist, 120, "artist") };
  } catch {
    return {};
  } finally {
    clearTimeout(timer);
  }
}
