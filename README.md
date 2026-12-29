# Next Hit

Next Hit gives mobile DJs a private iPhone and iPad queue and guests a QR-linked song request form. This standalone app contains one Cloudflare Worker, one D1 schema, the guest website, and an iOS 17+ SwiftUI project. The app displays guest requests as plain text.

## DJ accounts

Choose **Create Account** and enter an email address and a password of 12–128 characters. DJs can open requests immediately. The first verification email is due 24 hours later. Use **Verify Email** in Events or Settings and enter the eight-digit code. Tap **×** on the Events reminder to dismiss it on this device. Verification remains available in Settings until the deadline, and the reminder disappears on verification. A resend queues a new code and invalidates the old one. It keeps the original deadline.

DJs can delete their own accounts in **Settings → Delete Account** after reauthentication and a final confirmation. The server also deletes unverified accounts seven days after signup, even if used. Verified accounts expire after 365 days without authenticated DJ activity. Each authenticated DJ request restarts that clock. Guest scans and song requests do not count. Existing DJs receive a full year from migration. Expiry immediately blocks DJ and guest access. The next 15-minute cleanup removes the account, sessions, recovery codes, devices, events and requests from the live database.

**Forgot Password?** sends a separate code valid for 10 minutes or five guesses. Resetting a password signs out other devices and leaves the verification deadline unchanged. A deleted account’s reset codes cannot be used after registering the same address again.

### Service configuration

- The default TestFlight build uses email and password. Keep the existing encrypted Worker secrets `AUTH_PEPPER` and `RESEND_API_KEY`. The latter needs permission to send from `Next Hit <accounts@cjaratech.com>`. The Worker checks for due emails once a minute and retries provider failures after 15 minutes. Use Resend’s delivery logs to investigate bounces.
- For optional Sign in with Apple, configure the primary App ID `com.cjaratech.nexthit`, enable the capability and add `APPLE_KEY_ID` and `APPLE_PRIVATE_KEY` as encrypted Worker secrets. Use a dedicated Sign in with Apple key. The deploy script reads `APPLE_TEAM_ID` from the iOS provisioning profile. Test on a device with `NEXT_HIT_APPLE=YES` and the Apple entitlement before enabling the option for distribution. The signing script checks the matching profile only when the feature is enabled.
- Keep local keys in ignored `backend/.dev.vars`. Automated tests simulate Resend and Apple's token, keys and revocation endpoints.

## Appearance

Use **Appearance** on the sign-in screen or in Settings to select **System**, **Light**, or **Dark**. System follows the device setting by default. Your preference is stored on this device, applies to the native iPhone and iPad app, and does not change the guest link, the request queue, or printed PDFs. The guest website keeps its independent branded dark appearance.

## Running an event

- Sign in with your DJ email and password. Existing access keys still work in the Password field.
- For a live set, tap **New Event**, choose a request window (6, 12 or 24 hours; 2, 3, 5, 7 or 10 days) and tap **Create & Open Requests**. For advance printing, use **Save as Draft**. Guests can scan the same code before and after you tap **Open Requests**. A draft has no running timer. Verify your email before the account deadline if it comes before the chosen request cutoff; account expiry still closes all invites.
- Share **Guest QR** from the queue. Guests enter a song title and optional artist. The page and the API reject web addresses. Guests who scanned early can tap **Check again** or return to the tab after requests open.
- Press and hold an event until it lifts, then drag it above or below any other event. VoiceOver offers **Move Up** and **Move Down**. Each DJ’s order is saved on that device. New events appear at the top of a custom order.
- **All** keeps songs in arrival order. **Waiting** shows pending songs, **Next** shows songs marked Play Next, and **History** shows played and skipped songs. Tap a row for status actions or swipe for shortcuts.
- Use **Pause Requests** in the queue to temporarily block guest submissions. The **Resume Requests** button reopens the same QR and queue without changing the original cutoff. Previously closed but unexpired events can also be resumed.
- To permanently delete an event, open its queue, tap the **…** menu, choose **Delete Event**, and confirm the warning. The event, song requests, and guest QR/link are removed from the live service. This cannot be undone in the app. Previously exported files and provider recovery backups are separate.

## Exporting songs

Open **Settings → Export Songs**. Leave **All Events** on to export every available queue with requests, or switch it off and select one event. **Include Song Status** adds the DJ’s decisions. Tap **Save PDF to Files** and choose a folder. The iPhone builds the report locally from fresh queue data and stops if any selected queue fails to load.

The PDF groups requests by event, lists songs in arrival order and shows repeat counts. It excludes QR codes, guest URLs and DJ account details. Export before the original request window ends, even when you pause an event. Expired queues cannot be recovered in the app. Files you save remain in your chosen folder after expiry or account deletion.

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

Keep the printed access key private. Invite another DJ by running the same command with a different email. To replace an exposed key and revoke its sessions, append `--rotate`. An access key is reusable until rotated, and the app stores only the 30-day session token in Keychain. A key you supply yourself needs at least 12 characters. Invites are optional. DJs can also register in the app.

Open `ios/NextHit.xcodeproj` in Xcode 16 or newer and run the **NextHit** scheme on an iPhone simulator. The project defaults to `http://localhost:3000`. Change the app target’s `NEXT_HIT_API_ORIGIN` build setting for an approved HTTPS Worker. Sign in, save a draft, and open **Guest Link & QR** to copy the link or share a printable PDF. The localhost URLs are suitable for the simulator and the Mac browser. A second device needs a reachable host and a matching Worker `PUBLIC_ORIGIN`.

## D1 and expiration

The migration creates DJ, event, song, and individual request records. Each guest link is scoped to one event. All DJ reads and mutations check the authenticated owner. Requests with an artist match by a unique, normalized title-and-artist pair. Title-only requests stay separate. Remixes and live versions keep their qualifiers. Legacy link fields are ignored and expire with their event.

Opening requests sets the cutoff from the server clock (up to 10 days, or 240 hours). Existing active events keep their original cutoff. The additive extended-duration migration does not rewrite existing records or change child foreign keys. Deploy that migration and the compatible Worker before offering longer windows in the iPhone app. Do not roll back to an older Worker while longer drafts remain: it would open them for 48 hours instead of their selected duration; existing opened events retain their stored cutoff. **Create & Open Requests** saves a draft and immediately calls the same open action. If the opening response is lost, check the saved queue before retrying. Pausing blocks submissions while retaining the DJ queue until that cutoff. The authenticated owner can explicitly resume requests without extending expiration. The old open and close endpoints remain compatible with existing app builds; only the explicit resume endpoint can reopen a paused event. The 15-event rolling hourly creation budget keeps only DJ ID and a creation timestamp until the one-hour window ends and scheduled cleanup runs; deletion cannot reset it. The default event cap is 150 accepted requests, configurable up to 250. Skipping a song gives its places back, up to twice the cap in total. Defaults are 20 accepted requests per network and event per rolling minute, with a 30-per-network rolling limit across events. One connection can use at most two thirds of an event, so guests elsewhere can always send songs. Rate and capacity messages preserve the guest’s entry for a retry. A network is an IPv4 address or an IPv6 /64, with a wider /48 limit. D1 stores keyed digests of both, without storing the raw IP address. Sign-in is also limited to 30 attempts per account every ten minutes. Forgot Password keeps working when that limit is reached.

One Cron Trigger runs each minute. Every 15 minutes it deletes expired events and cascades to their songs, requests, and alert batches. It also removes expired sessions and old log-in counters. Cutoff enforcement is immediate in the API, independent of cleanup timing. Deletion applies to the live database. Cloudflare backup retention follows Cloudflare’s policy. Draft events have no clock until opened.

## Optional push

Alerts default to Off. The iPhone prompts for iOS permission when a DJ enables alerts. Dismissing or denying permission leaves the queue usable. The visible queue refreshes silently about every 30 seconds, and a matching foreground alert triggers a silent refresh. Other events can present a banner. Tapping an alert routes to the authenticated event.

The Worker sends directly to APNs when configured. Grouped Alerts wait at least 30 seconds and drain on the next available minute tick. Every New Request sends immediately when possible and groups bursts. Each drain handles up to five events and three current devices per event. Push is best effort and the queue works with push left off.

For a signed build, enable the Push Notifications capability for the App ID, set the app target’s `NEXT_HIT_PUSH_ENTITLEMENTS` to `NextHit/Push.entitlements`, and match `NEXT_HIT_APS_ENVIRONMENT` to the provisioning profile. Configure `APNS_TEAM_ID`, `APNS_KEY_ID`, `APNS_TOPIC` (the app bundle ID), and the `APNS_PRIVATE_KEY` secret on the Worker. Set `APNS_SANDBOX` to the string `"true"` for development device tokens. Keep the `.p8` file and credentials outside this project.

## Cloudflare deployment

Use **Deploy Next Hit backend** on `main` to update the existing service. Check the [isolated staging workflow](backend/TESTFLIGHT-STAGING.md) first. The production workflow verifies the current Worker, its D1 binding and its encrypted secrets. It checks that D1 Time Travel is available, applies pending migrations and deploys to `nexthit.cjaratech.com`. It cannot provision a replacement database or rotate the account pepper.

Select **verify_accounts** to check the service after deployment, or **verification_only** to run the same check without redeploying. It creates a new DJ at a unique Resend simulator address, checks the 24-hour and seven-day timestamps, opens a 48-hour event, submits a guest request and tests password reset. It advances just this test account's first email so a real scheduled invocation can send to the simulator. The check allows time for new cron triggers to propagate, deletes the synthetic account through the app API and verifies session revocation. Provider acceptance does not establish delivery to a particular inbox.

## Verification
- The universal iOS 17+ app uses native iPad sizing in all four orientations. On a wide iPad window the event/queue lists stay readable, while compact multitasking windows use the original phone layout. The QR preview scales up without changing its contents.
- `bash ios/test-simulators.sh` runs XCTest against installed iPhone and iPad simulators on a Mac runner. Keep both passing before shipping a universal build. The iPad-only test captures portrait, landscape, compact-window, large-text paused-queue, QR, settings, export, creation, and sign-in layouts. On an actual iPad, additionally check rotation, multitasking, sharing and saving a PDF in Files.

- `npm test` tests the Worker against an isolated local D1 instance. It covers simultaneous same-name events, account isolation, rejection of web addresses, handling of old requests, idempotent retries, duplicate counts, distinct versions, rate limits and capacity, reversible pause/resume, all cutoff durations, cleanup using a test clock, and alert preferences and delivery rules with a mock APNs response.
- With local D1 and the Worker running, `CHROMIUM_BIN=/path/to/chromium npm run test:browser` exercises draft QR access, tab returns, opening, saving after a lost response, typed entry, and closing in a 320px viewport at 125% text. It also checks the header at 150%.
- Swift core tests cover event reordering, stable queue order, queue filters, the New marker, alert routing and foreground suppression. The portable Swift API client was also exercised against the running Worker.
- Run Product → Test on an available small iPhone simulator. In Larger Text settings, enable Larger Accessibility Sizes and repeat the sign-in, create, QR share, queue, and song-action flows. With enough requests to scroll, stop partway down, submit a new song and a repeat from the guest page, then compare the visible row before and after the next update. Verify that a locked phone stops polling and that airplane mode preserves the last queue with a stale message. Decode the shared PDF’s QR using a second camera.
- The iPhone simulator workflow builds and runs XCTest on macOS. Its **NextHit-screens** artifact captures sample screens with synthetic data at standard and larger text sizes. A signed iPhone is needed to verify notification permission, real APNs delivery from Cloudflare, foreground suppression, and tap routing end to end.

Simulator tests also check account-specific reminder dismissal, PDF pagination, status visibility and the absence of link annotations.

### Fair-use limits

Next Hit's DJ API uses location-based admission limits before database work and
per-account limits after authentication. These limits allow normal queue refresh
and can return a temporary 429 during bursts. They are approximate, not a
guarantee against distributed abuse or a guarantee of provider charges.

Unverified DJs can create and open requests immediately, with up to three
retained events. Verified DJs can keep up to 50 unexpired events, including
drafts. A draft QR remains valid for up to 365 days from creation (the event's
selected duration starts only when opened). The usual event expiry and account
retention rules still apply. These limits do not change already-open event
deadlines or guest access to valid QR links.

New account attempts and mail delivery attempts have conservative shared UTC-day
budgets. Verification emails wait for the next available day when capacity is
reached; recovery has its own allowance. Delivery attempts, including ambiguous
provider failures, consume budget. These are Next Hit-specific controls, not an
account-wide guarantee of zero cost. Confirm that the rate-limit namespaces are
unique within the account and that the existing provider plans/limits remain
suitable before deployment. The code does not create paid services; verify the existing account supports the bindings before deploying.
