// A CI-only Worker. The real guest and DJ Worker entry point remains index.mjs.
import worker from "./index.mjs";

export default {
  fetch(request, env, ctx) {
    const route = new URL(request.url).pathname;
    if (route.startsWith("/api/") && (!env.STAGE_SMOKE_KEY ||
        request.headers.get("Authorization-Stage") !== env.STAGE_SMOKE_KEY)) {
      return new Response("Unlisted test environment", { status: 401, headers: { "Cache-Control": "no-store" } });
    }
    return worker.fetch(request, env, ctx);
  },
  scheduled: worker.scheduled
};
