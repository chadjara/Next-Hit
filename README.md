# Next Hit

Next Hit gives mobile DJs a private iPhone queue and guests a QR-linked song request form. This standalone app contains one Cloudflare Worker, one D1 schema, the guest website, and an iOS 17+ SwiftUI project. It reads public song metadata without playing audio.

## DJ accounts

Choose **Create Account** and enter an email and a password (12–128 characters). DJs can open requests immediately. The Worker queues the first verification email 24 hours later; the account and its events are deleted if the email is still unverified after seven days. A resend replaces the previous code, not the deadline. Verified DJs are deleted after 365 days without authenticated DJ activity; guest scans and requests do not count. Existing DJs receive a full year when the migration runs.

**Forgot Password?** uses a separate 8-digit code that expires after 10 minutes or five guesses and signs out other devices on reset. Resetting a password doesn’t confirm an account or extend its verification deadline. Apple accounts use **Continue with Apple**; accounts never merge by email.

In **Settings → Delete Account**, confirm the password or authenticate again with the same Apple account, then confirm permanent deletion. This removes sessions, devices, events, guest links, requests and queues. Apple authorization is revoked during deletion.

### Service configuration

1. The sender is `Next Hit <accounts@cjaratech.com>` in `backend/wrangler.jsonc`. On Cloudflare Worker `next-hit-pilot`, set `RESEND_API_KEY` as an encrypted secret with sending permission limited to `cjaratech.com`.
2. Enable Sign in with Apple for `com.cjaratech.nexthit` in Apple Developer. Create a Sign in with Apple key for that primary App ID. The backend workflow reads `APPLE_TEAM_ID` from the original signing profile. Save `APPLE_KEY_ID` and `APPLE_PRIVATE_KEY` (the complete multiline .p8) as encrypted Worker secrets. The App Store Connect upload key is a separate credential.
3. The archive script fetches the active `Next Hit App Store Apple Sign In` profile from Apple and checks its team, certificate and entitlement against the original signing identity in `IOS_PROVISIONING_PROFILE_BASE64`. For manual builds set `NEXT_HIT_APPLE=YES` and use `NextHit/Apple.entitlements` with the appropriate signed profile.
4. On an isolated Worker and D1 database, apply migrations through `0004_account_lifecycle.sql` and verify one real scheduled invocation and email delivery before releasing the iOS update. Check the sender, reset, Apple sign-in and deletion using test accounts. Review the account deletion policy and backup the live D1 database before applying the migration and deploying the Worker. Keep the existing production AUTH_PEPPER. Never commit secrets or include codes in logs.

Local development uses the same names including `APPLE_TEAM_ID` in ignored `backend/.dev.vars`. Automated tests mock Resend and Apple's token, keys and revocation endpoints.

## Running an event

- Sign in with your DJ email and password. Existing access keys still work in the Password field.
- For a live set, tap **New Event**, choose a request window and tap **Create & Open Requests**. For advance printing, use **Save as Draft**. Guests can scan the same code before and after you tap **Open Requests**. A draft has no running timer.
- Link requests are saved before looking up the title and artist. The Worker checks public provider metadata for up to three seconds. Guest-entered details take priority. If a service blocks the lookup or omits credits, the DJ can still open the original link.
- Share **Guest QR** from the queue. Guests can type a song title and optional artist, or switch to **Paste a link**. If they scanned early, they can tap **Check again** or return to the tab after requests open.
- **All** keeps songs in arrival order. **Waiting** shows pending songs, **Next** shows songs marked Play Next, and **History** shows played and skipped songs. Tap a row for its original links and status actions, or swipe for shortcuts.
- Use the queue’s **…** menu for alerts or **Close Requests**. Closing early is permanent. The queue remains available to the DJ until the original cutoff.

## Run locally

With Node.js 24, run from the project root:

```sh
cd backend
npm ci
printf 'AUTH_PEPPER=%s\n' "$(openssl rand -hex 32)" > .dev.vars
npx wrangler d1 migrations apply DB --local
npm run invite -- dj@example.com
npm run dev
```

Keep the printed access key private. Invite another DJ by running the same command with a different email. To replace an exposed key and revoke its sessions, append `--rotate`. An access key is reusable until rotated, and the app stores only the 30-day session token in Keychain. Existing invite keys continue to work alongside verified registration.

Open `ios/NextHit.xcodeproj` in Xcode 16 or newer and run the **NextHit** scheme on an iPhone simulator. The project defaults to `http://localhost:3000`. Change the app target’s `NEXT_HIT_API_ORIGIN` build setting for an approved HTTPS Worker. Sign in, save a draft, and open **Guest Link & QR** to copy the link or share a printable PDF. The localhost URLs are suitable for the simulator and the Mac browser. A second device needs a reachable host and a matching Worker `PUBLIC_ORIGIN`.

## D1 and expiration

The migration creates DJ, event, song, and individual request records. Each guest link is scoped to one event. All DJ reads and mutations check the authenticated owner. Requests match by an explicit track ID or a unique, normalized title-and-artist pair. Remixes and live versions keep their qualifiers. Links without a known track ID are treated as opaque, and every original submitted link is retained.

Opening requests sets the cutoff from the server clock. **Create & Open Requests** saves a draft and immediately calls the same open action. If the opening response is lost, check the saved queue before retrying. Closing early blocks submissions while retaining the DJ queue until that cutoff. The default event cap is 150 accepted requests, configurable up to 250. Defaults are eight accepted requests per IP and event per rolling minute, with a 30-per-IP rolling limit across events. Rate and capacity messages preserve the guest’s entry for a retry. D1 stores a keyed IP digest, without storing the raw IP address.

One Cron Trigger runs each minute. Every 15 minutes it deletes expired events and cascades to their songs, requests, and alert batches. It also removes expired sessions and old log-in counters. Cutoff enforcement is immediate in the API, independent of cleanup timing. Deletion applies to the live database. Cloudflare backup retention follows Cloudflare’s policy. Draft events have no clock until opened.

## Optional push

Alerts default to Off. The iPhone prompts for iOS permission when a DJ enables alerts. Dismissing or denying permission leaves the queue usable. The visible queue refreshes silently about every 30 seconds, and a matching foreground alert triggers a silent refresh. Other events can present a banner. Tapping an alert routes to the authenticated event.

The Worker sends directly to APNs when configured. Grouped Alerts wait at least 30 seconds and drain on the next available minute tick. Every New Request sends immediately when possible and groups bursts. Each drain handles up to five events and three current devices per event. Push is best effort and the queue works with push left off.

For a signed build, enable the Push Notifications capability for the App ID, set the app target’s `NEXT_HIT_PUSH_ENTITLEMENTS` to `NextHit/Push.entitlements`, and match `NEXT_HIT_APS_ENVIRONMENT` to the provisioning profile. Configure `APNS_TEAM_ID`, `APNS_KEY_ID`, `APNS_TOPIC` (the app bundle ID), and the `APNS_PRIVATE_KEY` secret on the Worker. Set `APNS_SANDBOX` to the string `"true"` for development device tokens. Keep the `.p8` file and credentials outside this project.

## Cloudflare Free deployment

1. Select the intended Cloudflare account with `npx wrangler login`. Create a Free D1 database with `npx wrangler d1 create next-hit-pilot` and replace the placeholder ID in `backend/wrangler.jsonc`.
2. Set `PUBLIC_ORIGIN` to the approved guest/API HTTPS origin when it is known. Set `EVENT_REQUEST_CAP` and `GUEST_RATE_PER_MINUTE` in the same configuration if changing the defaults.
3. Run `npx wrangler d1 migrations apply DB --remote`, then `npm run build`. On approval to deploy, run `npx wrangler deploy` and configure a production secret at least 32 characters long with `npx wrangler secret put AUTH_PEPPER`. The included configuration has public routes and preview URLs disabled. Use the same pepper for Worker and invitations.
4. Issue pilot access keys with `AUTH_PEPPER` supplied securely in the current shell and `npm run invite -- dj@example.com --remote`. Confirm the single Cron Trigger in the Worker settings. Attach or enable a public guest endpoint only after approval. No DNS changes are required for the local pilot.

## Verification

- `npm test` tests the Worker against an isolated local D1 instance. It covers simultaneous same-name events, account isolation, provider links, idempotent retries, duplicate counts, distinct versions, rate limits and capacity, early closure, all cutoff durations, cleanup using a test clock, and alert preferences and delivery rules with a mock APNs response.
- With local D1 and the Worker running, `CHROMIUM_BIN=/path/to/chromium npm run test:browser` exercises draft QR access, tab returns, opening, saving after a lost response, typed entry, and closing in a 320px viewport at 125% text. It also checks the header at 150%.
- Swift core tests cover stable row order, queue filters, the New marker, alert routing and foreground suppression. The portable Swift API client was also exercised against the running Worker.
- Run Product → Test on an available small iPhone simulator. In Larger Text settings, enable Larger Accessibility Sizes and repeat the sign-in, create, QR share, queue, and song-action flows. With enough requests to scroll, stop partway down, submit a new song and a repeat from the guest page, then compare the visible row before and after the next update. Verify that a locked phone stops polling and that airplane mode preserves the last queue with a stale message. Decode the shared PDF’s QR using a second camera.
- The iPhone simulator workflow builds and runs XCTest on macOS. Its **NextHit-screens** artifact captures sample screens with synthetic data at standard and larger text sizes. A signed iPhone is needed to verify notification permission, real APNs delivery from Cloudflare, foreground suppression, and tap routing end to end.

The original prototype informed the `/r/…` guest URL pattern, provider coverage, and request confirmation flow.
