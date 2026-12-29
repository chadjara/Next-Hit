import { resolveCatalogSelection } from "./catalog.mjs";
import { emailAccount, appleAccount, removeAccount, registerAccount, confirmAccount, resendConfirmation, sendDueConfirmations } from "./accounts.mjs";
import { edgeAttempt } from "./limits.mjs";
import { cleanup, djProfile, Store } from "./store.mjs";
import { cleanupDue, flushDueAlerts, pushEnabled, queueAlert } from "./push.mjs";
import { APIError, guestToken, input, invalid, songStatuses, uuid } from "./validation.mjs";

const security = {
  "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
  "Referrer-Policy": "no-referrer",
  // Browsers ignore this over plain HTTP, so local development is unaffected.
  "Strict-Transport-Security": "max-age=2592000",
  "X-Content-Type-Options": "nosniff",
  "X-Robots-Tag": "noindex, nofollow",
  "Permissions-Policy": "camera=(), microphone=(), geolocation=()"
};

function json(value, status = 200, headers = {}) {
  return new Response(JSON.stringify(value), {
    status,
    headers: { ...security, "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store", ...headers }
  });
}

// PUBLIC_ORIGIN is only set on deployed Workers, so local development keeps working over HTTP.
// 308 keeps the method and body, unlike 301.
function httpsRedirect(url, env) {
  if (url.protocol !== "http:" || env.PUBLIC_ORIGIN !== `https://${url.host}`) return null;
  const headers = { ...security, Location: env.PUBLIC_ORIGIN + url.pathname + url.search, "Cache-Control": "no-store" };
  return new Response(null, { status: 308, headers });
}

const notFound = () => new APIError(404, "not_found", "This page is unavailable.");
const wrongMethod = allow => new APIError(405, "method_not_allowed", "This action is unavailable.", { Allow: allow });
const noData = () => json({ ok: true });

async function guestPage(env, request, path) {
  if (!["GET", "HEAD"].includes(request.method)) throw wrongMethod("GET, HEAD");
  const page = path === "/" || /^\/r\/[^/]+\/?$/.test(path);
  if (!page && !["/guest.css", "/guest.js", "/song-text.js", "/catalog-search.js", "/catalog-collections.js", "/mark.png"].includes(path)) throw notFound();
  const assetURL = new URL(request.url);
  if (page) assetURL.pathname = "/guest.html";
  assetURL.search = "";
  const asset = await env.ASSETS.fetch(new Request(assetURL, { method: request.method }));
  const headers = new Headers(asset.headers);
  for (const [key, value] of Object.entries(security)) headers.set(key, value);
  headers.set("Cache-Control", page ? "no-store" : "public, max-age=300");
  return new Response(asset.body, { status: asset.status, headers });
}

async function guestAPI(store, request, env, ctx, code) {
  if (!guestToken.test(code)) throw notFound();
  if (request.method === "GET") return json(await store.guest(code));
  if (request.method !== "POST") throw wrongMethod("GET, POST");
  const result = await store.submit(code, await resolveCatalogSelection(env, request, await input(request)));
  if (result.eventID && pushEnabled(env)) {
    ctx.waitUntil(queueAlert(env, result.eventID, store.now).catch(() => console.warn("Could not queue a request alert")));
  }
  return json({ saved: result.saved, title: result.title, artist: result.artist }, 201);
}

async function djAPI(store, request, route) {
  const method = request.method;
  // Enforce a coarse per-location service budget before hitting D1, plus a
  // per-network budget for pre-authentication and per-account after auth.
  const scope = store.origin;
  await edgeAttempt(store.env.DJ_GLOBAL_LIMIT, scope);
  const { near, site } = await store.network("dj-api");
  await edgeAttempt(store.env.DJ_RATE_LIMIT, scope + ":near:" + near);
  if (near !== site) await edgeAttempt(store.env.DJ_RATE_LIMIT, scope + ":site:" + site);
  if (route === "sign-in") {
    if (method !== "POST") throw wrongMethod("POST");
    return json(await store.signIn(await input(request)));
  }

  if (method === "POST") {
    if (route === "account/register") return json(await registerAccount(store, await input(request)), 201);
    if (route === "account/code" || route === "account/verify")
      return json(await emailAccount(store, await input(request), route === "account/code"));
    if (route === "account/apple") return json(await appleAccount(store, await input(request)));
  }
  const dj = await store.auth();
  if (route === "account/confirm" && method === "POST")
    return json(djProfile(await confirmAccount(store, dj, await input(request))));
  if (route === "account/resend" && method === "POST") return json(await resendConfirmation(store, dj));
  if (route === "account/delete" && method === "POST") return json(await removeAccount(store, dj, await input(request)));
  if (route === "me") {
    if (method === "GET") return json(djProfile(dj));
    if (method === "PATCH") return json(await store.preferences(dj, (await input(request)).alerts));
    throw wrongMethod("GET, PATCH");
  }
  if (route === "sign-out" && method === "POST") {
    await store.signOut(dj);
    return json({ ok: true });
  }
  if (route === "device" && method === "PUT") {
    await store.registerDevice(dj, await input(request));
    return noData();
  }
  if (route === "events") {
    if (method === "GET") return json({ events: await store.events(dj) });
    if (method === "POST") return json(await store.create(dj, await input(request)), 201);
    throw wrongMethod("GET, POST");
  }

  const deletion = /^events\/([^/]+)$/.exec(route);
  if (deletion) {
    if (!uuid.test(deletion[1])) throw notFound();
    if (method !== "DELETE") throw wrongMethod("DELETE");
    await store.deleteEvent(dj, deletion[1]);
    return noData();
  }

  const [, eventID, action, songID] = /^events\/([^/]+)\/(queue|open|close|resume|alerts|songs)(?:\/([^/]+))?$/.exec(route) ?? [];
  if (!eventID || !uuid.test(eventID) || Boolean(songID) !== (action === "songs")) throw notFound();
  if (action === "queue" && method === "GET") return json(await store.queue(dj, eventID));
  if (action === "open" && method === "POST") return json(await store.open(dj, eventID));
  if (action === "close" && method === "POST") return json(await store.close(dj, eventID));
  if (action === "resume" && method === "POST") return json(await store.resume(dj, eventID));
  if (action === "alerts" && method === "PATCH") return json(await store.override(dj, eventID, (await input(request)).alerts));
  if (action === "songs" && method === "PATCH" && uuid.test(songID)) {
    const { status } = await input(request);
    if (!songStatuses.has(status)) throw invalid("Select a valid song status.");
    await store.mark(dj, eventID, songID, status);
    return noData();
  }
  throw notFound();
}

export function makeWorker(clock = Date.now) {
  return {
    async fetch(request, env, ctx) {
      try {
        const url = new URL(request.url);
        const redirect = httpsRedirect(url, env);
        if (redirect) return redirect;
        const path = url.pathname;
        if (!path.startsWith("/api/")) return await guestPage(env, request, path);
        const store = new Store(env, clock, request);
        if (path.startsWith("/api/guest/")) return await guestAPI(store, request, env, ctx, path.slice(11));
        if (path.startsWith("/api/dj/")) return await djAPI(store, request, path.slice(8));
        throw notFound();
      } catch (error) {
        if (error instanceof APIError) return json({ code: error.code, message: error.message }, error.status, error.headers);
        console.error("Request failed", error?.name ?? "Error");
        return json(
          { code: "unavailable", message: "Next Hit is temporarily unavailable. Please try again." },
          503,
          { "Retry-After": "30" }
        );
      }
    },
    async scheduled(controller, env) {
      const now = clock();
      if (cleanupDue(controller.scheduledTime)) await cleanup(env.DB, now);
      await Promise.all([
        sendDueConfirmations(env.DB, env, now),
        pushEnabled(env) ? flushDueAlerts(env, now, clock) : undefined
      ]);
    }
  };
}

export default makeWorker();
