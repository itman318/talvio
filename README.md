# Hushavia — messaging app

| Folder | What | Tech |
|---|---|---|
| `backend/` | API, realtime server, admin API **and** the admin panel (`/admin`) | Node.js 20, Express, Socket.IO, PostgreSQL |
| `backend/admin-panel/` | Admin web panel (served by the backend) | Plain HTML/CSS/JS, no build step |
| `mobile/` | User app | Flutter (Android + iOS) |

## Quick start

1. **Backend** — see `backend/README.md`: `npm install`, `npm run migrate`, `npm run create-admin`, `npm run dev`.
2. **Admin panel** — open `http://localhost:4000/admin` and log in with the admin you created.
3. **App** — see `mobile/README.md`: `flutter create .`, `dart run tool/patch_platforms.dart`,
   `flutter run --dart-define=API_BASE=http://10.0.2.2:4000`.

## Phase 1 — what's included

**User app:** phone + OTP login, profile (name, @username, bio, photo), 1-to-1 chats, Saved Messages,
groups (create, add/remove, admins, invite codes, ownership transfer), text / photo / video / file /
voice messages, reply, edit, forward, delete for me / everyone, sent-delivered-read ticks, typing and
online / last seen, unread counts, mute / pin / archive / clear history, privacy settings, contacts,
block, report, device sessions, account deletion, push notifications (FCM), maintenance & force-update screens.

**Admin panel:** dashboard (users, online, active, messages, signups chart), user search & detail
(ban with duration, unban, log out all devices, verified badge, delete), reports queue with saved
evidence (delete message, ban, suspend group), groups (suspend / delete), app settings
(registration on/off, maintenance mode, max group size, upload limit, edit window, app versions),
admin team with roles (super admin / moderator / support), activity log.

## Phase 2 — what's included

**User app:** channels (public @link or private invite, admin-only posting, optional signatures, view
counts, statistics), public search & join for groups/channels, polls & quizzes (anonymous/public,
multiple answers, correct answer + explanation, stop poll, voters list), emoji reactions, scheduled
messages (hold the send button), chat folders (tabs above the chat list), 24-hour stories (photo/video,
privacy, viewers, replies, ❤️), help & support tickets, announcement banners.

**Admin panel:** groups & channels (type filter, verified badge), restrict/mute users, automatic
moderation (banned words, new-account link limit, copy-paste spam, mass-report restriction, phone
prefix blacklist) with auto-reports, broadcast (in-app banner and/or push, targeted by country code
or platform), support desk (tickets, replies, priority, assignment), two-factor authentication for
admins with backup codes and an optional "require 2FA" policy.

## Batch A — what's included

**User app:** pinned messages (bar on top + list), @mentions with an @ badge in the chat list,
mark as unread, drafts kept per chat, silent messages (hold send), search inside all messages,
find friends from phone contacts, share location, dark mode & text size, app lock (PIN + fingerprint/
Face ID, auto-lock), media cache size & clear, download my data, Terms / Privacy / FAQ pages,
ban appeal from the login screen. Groups: slow mode, approve new members (join requests), extra
invite links with expiry and usage limit, transfer ownership.

**Admin panel:** ban appeals queue, moderator notes on users, export a user's data, set usernames
and a reserved-usernames list, group members & owner transfer, IP blacklist, feature switches
(channels, stories, polls, voice messages, location), Terms/Privacy/FAQ editor, broadcasts to app
versions below X.

## Batch B — what's included

**User app:** one-to-one voice and video calls (WebRTC) — ringing screen with ringtone, accept /
decline, mute, speaker, camera on/off, flip camera, auto-reconnect when the network changes,
"line busy", missed-call notifications, call entries inside the chat, a Calls screen (all / missed,
call back, delete), call buttons in the chat and profile, rate the call quality, privacy
"who can call me".

**Admin panel:** Calls page (calls now/today, answer rate, average length & rating, failed calls,
14-day charts, call log with filters, force-end), call settings (on/off, video on/off, ring time,
max length, STUN/TURN servers), calls on the dashboard and user page.

## Batch C — what's included

**Secret chats** — end-to-end encrypted (X25519 + AES-256-GCM with a ratchet), on one phone per person.
Start from a profile or chat menu; green lock in the chat list; self-destruct timer (5 s … 1 week);
encrypted photos and files; delete for both; screenshots blocked; no forwarding; encryption-key
emoji to compare; nothing stays on the server after delivery; closed automatically on logout.
Admin panel: on/off switch and counts only (content can't be read by anyone but the two phones).

## Batch D — what's included

**Bots & mini apps:** create bots in the app (Settings → My bots), Hushavia Bot API at `/api/bot/v1/<method>` (long polling
or webhooks), commands menu, START screen, inline buttons (callback / link / mini app), mini apps in an
in-app web view with signed user data. **Channel comments** under posts. **Topics** in groups.
**Premium** (⭐ badge, bigger uploads, more folders, no ads) with **JazzCash**, **Easypaisa** and
**manual transfer + screenshot** payments. **Sponsored messages** in big public channels.

**Admin panel:** Bots (disable/enable), Revenue (by month & method), Payments (review screenshots,
approve/reject), Premium plans editor, Sponsored message campaigns with views/clicks/CTR, give/remove
Premium on the user page, new switches in Settings.

## Batch E — what's included

**Web & desktop app** at `/web` (installable from Chrome/Edge as a desktop app) with **QR login**:
open it on a computer, scan with the phone (Settings → Devices → Link a device), confirm, done.
**Multiple accounts** on one phone (Settings → Add account, tap to switch; up to 3, configurable).
**Photo editor** before sending (crop, rotate, draw, text), **albums** (pick up to 10 photos → one
grid bubble), **auto-download** setting for photos (always / Wi-Fi only / never).

## Design — "Ember" (our own look)

- **Palette:** coral `#F2603D` → rose `#E9447A` gradient, mint `#12B3A3` for online, warm neutrals (`#FBF8F5`), deep ink dark mode (`#121120`). All in `mobile/lib/theme/brand.dart` (`Brand`), `backend/web-client/web.css` and `backend/admin-panel/style.css` — change once, re-skins everything.
- **Shapes:** squircle avatars with gradients, "pebble" message bubbles (round, soft inner corner, no tail), dotted warm chat wallpaper, rounded-square send button with an up-arrow, gradient story rings.
- **Navigation:** bottom bar (Chats · Calls · Settings) in the app (`screens/root_shell.dart`); brand mark (`BrandMark`) on splash, login and chat list header; new app icon (`web-client/icon.svg`).
- App name comes from `AppConfig.appName`. Flutter now needs Dart ≥ 3.6 (Flutter 3.27+).
- Fixes in this pass: web sender-name colour crash after palette change, login background height, attach button styling, dark-mode tile subtitles.

## Batch F — premium look + new features

- **Design "Ink & Coral":** deep ink `#151A2E` + coral `#EF5A3C`, mint `#10B39A`, champagne gold for Hushavia Plus, Plus Jakarta Sans font. My bubbles are ink; new app icon, splash, store graphics (`mobile/branding/`).
- **Push notifications** (Firebase — add `GOOGLE_SERVICES_JSON` secret), **crash reports** (admin → App crashes), **Play Store release** (see `docs/PLAY_STORE.md`).
- **Stickers & GIFs** (official "Tali the Fox" pack (20 character stickers), own packs; GIFs via Tenor key in admin settings), **link previews**, **disappearing messages** (1h / 24h / 7d / 90d), **live location** (15 min / 1 h / 8 h on a map), **contact sharing**, **chat export** (.txt).
- **Screen sharing** in video calls (Share button; Android shows a "sharing" notification).
- **Prayer times** (Settings → Prayer times): calculated on the phone, Karachi/MWL/Makkah/ISNA/Egypt methods, Hanafi/Shafi Asr, Hijri date with ±2 day adjust, fasting times card, reminders for 7 days ahead, **Qibla compass**.
- **Data saver** (Settings → Data & storage): smaller uploads, no auto-download, 480p calls.
- Each feature can be switched off in admin → Settings.

## Batch G — security, backup, themes, Tali

- **Two-step verification:** optional account password after the login code (Settings → Two-step verification). Forgot it → reset after 7 days, owner can cancel. Admin can remove it (user page).
- **Chat backup:** Settings → Chat backup — one file with every cloud chat (optionally photos/files, up to 300 MB), optional AES-256 password; save to Google Drive / anywhere; "Open a backup" to read it. Vault chats are never backed up.
- **Shared media:** chat menu → Shared media (Media · Files · Links · Voice tabs). API: `GET /chats/:id/messages?filter=media|files|links|voice`, `GET /chats/:id/media-counts`.
- **Round video messages** (`video_note`, ≤60 s): attach → Video note, or hold the mic button.
- **Chat themes & wallpapers:** 7 themes (bubble + background colours), doodle/dots/plain patterns or your own photo (dim, blur); per chat or for all chats (Settings → Appearance).
- **Animated stickers:** "Tali the Fox" pack is animated WebP (20 stickers, `mobile/tool/branding/fox_stickers.js`). **Tali emoji:** 20 custom emoji in the emoji panel; stored as one Private Use Area character each (U+E900+), shown as 🦊 elsewhere.

## Build the Android app on GitHub (no Flutter on your PC needed)

1. Push this project to a GitHub repo (private recommended).
2. Repo → **Settings → Secrets and variables → Actions → Variables** → add `API_BASE` = your server, e.g. `https://chat.yourdomain.com`.
3. Repo → **Actions → Android APK → Run workflow** (it also runs on every push to `main` that touches `mobile/`).
4. When it finishes (~15 min), open the repo's **Releases → android-latest** and download `hushavia.apk` (64-bit phones — nearly all phones from the last 6+ years).

The APK is signed with the debug key — fine for testing; set up a release key before publishing on Play Store.

## Login: email code or phone (SMS)

- **Email (default, free):** the app asks for an email address and sends a 6-digit code. Set `MAIL_PROVIDER`
  (`brevo` free plan, `resend`, or `smtp`/Gmail) in `backend/.env`. Accounts made this way have no phone number.
- **Phone (SMS):** same flow by SMS — needs an SMS provider (`SMS_PROVIDER`) and costs per message.
- Admin → Settings → General turns each method on/off; the app and web show only what is enabled.

## Our own names (not a copy of any other messenger)

Vault chats (end-to-end encrypted), My Notes (chat with yourself), Hushavia Plus (premium), the Hushavia Bot API
(`/api/bot/v1/<method>`, `Authorization: Bearer hsv_…`), `hushavia://` links, `window.Hushavia` for mini apps.

## Next

All planned batches are done (Urdu was skipped on request). Ideas: group calls (LiveKit), CallKit, Urdu/RTL, iPad layout.
