import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { execFileSync } from "node:child_process";
import { test } from "node:test";
import { chromium } from "playwright-core";

const origin = process.env.NEXT_HIT_TEST_ORIGIN || "http://localhost:3000";
const browserPath = process.env.CHROMIUM_BIN;
const email = `browser-${randomBytes(4).toString("hex")}@example.test`;
const invitation = () => execFileSync("npm", ["run", "invite", "--", email], { encoding: "utf8" })
  .match(/Pilot access key: ([\w-]{43})/)?.[1];

async function api(path, method, body, token) {
  const response = await fetch(`${origin}/api/dj/${path}`, {
    method,
    headers: { "Content-Type": "application/json", ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: body && JSON.stringify(body)
  });
  const result = await response.json();
  assert.ok(response.ok, `${path}: ${response.status} ${result.message ?? ""}`);
  return result;
}

test("small iPhone guest flow accepts song text and preserves draft, retry and pause/resume states", async () => {
  assert.ok(browserPath, "Set CHROMIUM_BIN to an installed Chromium executable.");
  const { token } = await api("sign-in", "POST", { email, accessKey: invitation() });
  const draft = await api("events", "POST", { name: "Harper & Miles", duration: 240 }, token);
  assert.equal(draft.duration, 240);
  assert.equal(draft.closesAt, null);
  const path = new URL(draft.guestURL).pathname;
  const browser = await chromium.launch({ executablePath: browserPath, args: ["--no-sandbox"] });
  try {
    const page = await browser.newPage({
      viewport: { width: 320, height: 568 },
      deviceScaleFactor: 2,
      isMobile: true,
      hasTouch: true
    });
    const errors = [];
    page.on("pageerror", error => errors.push(error));
    await page.goto(origin + path);
    await page.evaluate(() => { document.documentElement.style.fontSize = "125%"; });
    await page.getByRole("heading", { name: "Requests aren’t open yet" }).waitFor();
    assert.equal(await page.getByText(draft.name).count(), 1);
    await page.evaluate(() => { document.documentElement.style.fontSize = "150%"; });
    const brand = await page.locator(".brand").boundingBox();
    const record = await page.locator(".vinyl").boundingBox();
    assert.ok(brand.x + brand.width <= record.x);
    await page.evaluate(() => { document.documentElement.style.fontSize = "125%"; });

    // Both a guest who returns to the tab and one who taps Check again can use the same QR.
    const returning = await browser.newPage();
    await returning.goto(origin + path);
    await returning.getByRole("heading", { name: "Requests aren’t open yet" }).waitFor();
    await api(`events/${draft.id}/open`, "POST", undefined, token);
    await returning.evaluate(() => document.dispatchEvent(new Event("visibilitychange")));
    await returning.getByRole("heading", { name: "Request a song" }).waitFor();
    await returning.close();
    await page.getByRole("button", { name: "Check again" }).click();
    await page.getByRole("heading", { name: "Request a song" }).waitFor();
    const send = page.getByRole("button", { name: "Send Request" });
    const title = page.getByLabel("Song title");
    const artist = page.getByLabel("Artist");
    assert.equal(await page.locator(".footnote, #link-fields, input[type=url]").count(), 0);
    assert.equal(await page.getByText(/the DJ decides what plays/i).count(), 0);
    assert.deepEqual(await page.locator("#form input").evaluateAll(inputs => inputs.map(input => input.id)),
      ["song-title", "song-artist"]);
    assert.ok((await send.boundingBox()).height >= 44);
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    if (process.env.NEXT_HIT_GUEST_SCREENSHOT) await page.screenshot({ path: process.env.NEXT_HIT_GUEST_SCREENSHOT, fullPage: true });

    const apiPath = `/api/guest/${path.split("/").at(-1)}`;
    const apiRoute = `**${apiPath}`;
    const submissions = [];
    page.on("request", request => {
      if (request.method() === "POST" && new URL(request.url()).pathname === apiPath) {
        submissions.push(request.postDataJSON());
      }
    });
    await send.click();
    await page.getByRole("alert").getByText("Enter a song title.").waitFor();
    await title.fill("https://youtu.be/Gs069dndIYk");
    await send.click();
    await page.getByRole("alert").getByText("Remove the web address and enter the song title.").waitFor();
    assert.equal(await title.getAttribute("aria-invalid"), "true");
    await title.fill("  Get Lucky  ");
    await artist.fill("open.spotify.com/artist/example");
    await send.click();
    await page.getByRole("alert").getByText("Remove the web address and enter the artist name, or leave it blank.").waitFor();
    assert.equal(await artist.getAttribute("aria-invalid"), "true");
    assert.equal(submissions.length, 0);
    await artist.fill("");

    // Let the first POST arrive, but lose the successful response. A retry must not create a second request.
    await page.route(apiRoute, async route => {
      await route.fetch();
      await route.abort("failed");
    }, { times: 1 });
    await send.click();
    await page.getByRole("alert").getByText("Couldn’t confirm your request.").waitFor();
    assert.equal(await page.getByRole("heading", { name: "Request sent" }).count(), 0);
    await send.click();
    await page.getByRole("heading", { name: "Request sent" }).waitFor();
    await page.getByText("“Get Lucky” is in the DJ’s queue.").waitFor();
    assert.equal(submissions.length, 2);
    assert.deepEqual(submissions[0], { submissionId: submissions[1].submissionId, title: "Get Lucky", artist: "" });
    assert.deepEqual(submissions[0], submissions[1]);

    await page.getByRole("button", { name: "Request another song" }).click();
    assert.equal(await title.inputValue(), "");
    assert.equal(await artist.inputValue(), "");
    await title.fill("September");
    await artist.fill("Earth, Wind & Fire");
    await send.click();
    await page.getByRole("heading", { name: "Request sent" }).waitFor();
    await page.getByText("“September” by Earth, Wind & Fire is in the DJ’s queue.").waitFor();
    const queue = await api(`events/${draft.id}/queue`, "GET", undefined, token);
    assert.equal(queue.event.requestCount, 2);
    assert.ok(queue.songs.some(song => song.title === "September" && song.artist === "Earth, Wind & Fire"));
    await page.getByRole("button", { name: "Request another song" }).click();
    await api(`events/${draft.id}/close`, "POST", undefined, token);
    await title.fill("Around the World");
    await send.click();
    await page.getByRole("heading", { name: "Requests are paused" }).waitFor();
    const retry = page.getByRole("button", { name: "Check again" });
    await retry.click();
    await page.getByRole("heading", { name: "Requests are paused" }).waitFor();
    const resumed = await api(`events/${draft.id}/resume`, "POST", undefined, token);
    assert.equal(resumed.guestURL, draft.guestURL);
    assert.equal(resumed.closesAt, queue.event.closesAt);
    await retry.click();
    await page.getByRole("heading", { name: "Request a song" }).waitFor();
    assert.equal(await title.inputValue(), "Around the World");
    await send.click();
    await page.getByRole("heading", { name: "Request sent" }).waitFor();
    assert.equal((await api(`events/${draft.id}/queue`, "GET", undefined, token)).event.requestCount, 3);
    await api(`events/${draft.id}`, "DELETE", undefined, token);
    await page.reload();
    await page.getByRole("heading", { name: "Requests are closed" }).waitFor();
    assert.equal(await page.getByRole("button", { name: "Send Request" }).isVisible(), false);
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});
