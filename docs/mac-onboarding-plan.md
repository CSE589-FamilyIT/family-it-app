# Plan: first run of Mamo on a Mac (download → account → family connected)

Status: proposal. Builds on FAM-35 (`CareLink`, pairing by code) and the
Supabase backend in `mamo-caregiver-app`.

## Where we are today

| Step | Works today? |
| --- | --- |
| Caregiver signs up (email code) in the caregiver app | Yes |
| Caregiver creates the person (`create_person`) and a pairing code (`create_pairing_code`) | Yes |
| Person enters code in Mac Settings → Family connection (`POST /pair`) | Yes (FAM-35) |
| Person installs Mamo **first**, with no caregiver yet | **No**: a `people` row can only be created by a signed-in caregiver |
| A second family member joins an existing person | **No**: there is no invite flow; `care_team` rows come only from `create_person` |
| First-launch guidance (welcome, permissions, AI setup) | **No**: the app opens straight to "How can I help?" |
| Download → install a signed app that keeps its permissions | **No**: ad-hoc signing, and rebuilds reset macOS permissions |
| Using the assistant without Codex/Claude CLI installed and signed in | **No**: the biggest barrier for a senior |

## Key decision: the person on the Mac does not get an email/password account

The Mac's **device token is the person's identity**. The family member's
caregiver account (email code, already built) is the only "account".

- Seniors are the users least able to manage a password or an emailed code.
- Recovery and new Macs go through the family. A caregiver generates a new
  pairing code for the same person (supported today), and the history stays.
- If nobody in the family uses the app, Mamo still works fully on the Mac
  locally. Only notifications and the recap need a family member.

Revisit this only if we need the person to sign in on several devices without
help from family. That could be added later as an optional "Protect with
email" step that attaches an `auth.users` row to `people`.

## The three first-run paths

```
Welcome → "What should I call you?" → "Is someone in your family helping you set up Mamo?"
   ├─ "Yes, I have a code"     → enter 6-char code → POST /pair            (works today)
   ├─ "No, I'm setting it up"  → POST /register → "Invite your family" code/text
   └─ "Not now"                → local only; Settings → Family connection later
→ Talk test (mic + speech) → AI setup → Try it: "Open Safari" → Home
```

1. **Family set it up (caregiver-led).** The caregiver taps *Connect a
   computer*. The app offers a link, *Send Mom the download*, that texts or
   emails `https://mamo.app/get?code=9F65ZR`. The page serves the DMG and shows
   the code. After install, the link `mamo://pair?code=9F65ZR` pre-fills it.
2. **Setting it up myself (senior-led).** The Mac registers itself. The
   person gets a family invite code. Mamo offers to text it using the existing
   Messages integration ("Text Sam your invite?"), choosing from Contacts. Sam
   installs the caregiver app and enters the code.
3. **Not now.** Everything local works. "Ask my family" explains how to
   connect (already in FAM-35). Home shows a gentle "Connect your family"
   card until the person dismisses it.

## Backend changes (`mamo-caregiver-app/supabase`)

1. **`POST /register`** (device-api, no auth):
   `{ name, deviceName, appVersion }` → `{ deviceToken, deviceId, person, inviteCode }`.
   - It creates a `people` row (`created_by` null), `assistant_preferences`, a
     `devices` row and a first family invite.
   - Abuse controls: rate-limit by IP (for example 5 per hour), and cap name
     length (already enforced). A scheduled job deletes people that have no
     `care_team` and no device activity for 90 days.
2. **`family_invites` table**: `code` (8 characters with no ambiguous
   letters), `person_id`, `created_by_device` / `created_by_user`,
   `expires_at` (7 days), `max_uses` (default 5), `uses`, `revoked_at`.
   - Its RLS matches `pairing_codes`: no direct client access, only through
     RPCs and edge functions.
3. **`POST /invites`** (device-api): the Mac makes a new invite code, for
   example when the person says "invite my daughter".
4. **RPC `claim_person(p_code, p_relationship)`** (authenticated caregiver):
   it adds a `care_team` row and logs a `setup` activity ("Sam joined").
   - The first claimer becomes `owner` and later ones become `member`.
   - The device can see who joined through `/config`.
5. **RPC `create_family_invite(p_person_id)`**: lets existing owners invite
   siblings. This also fixes the missing multi-caregiver flow on the caregiver
   side.
6. **`GET /config` adds `careTeam: [{ name, relationship }]`**, so the Mac can
   say "Sam and Priya will be told". With an empty team it says "No one has
   joined yet. Want to invite someone?" instead of silently sending alerts to
   nobody.
7. **Caregiver app:** add a *Join with invite code* entry next to *Add
   someone*, and a *Send the download link* action on the pairing screen.

## Mac app changes (this repo)

| Piece | Notes |
| --- | --- |
| `OnboardingFlow` model | A state machine like `WiFiFlow`, so it is unit-testable: `welcome → name → familyChoice → (pair \| register \| skip) → talkTest → aiSetup → tryIt → done`. Saved after each step so a quit mid-way resumes where it stopped. |
| `OnboardingView` | Large type, one question per screen, every screen voiced, always a *Not now* option, keyboard-only and VoiceOver friendly. |
| `CareLink.register(name:)`, `CareLink.createInvite()` | Same token storage and error handling as `pair`. |
| `mamo://` URL scheme | `mamo://pair?code=…` pre-fills the code. Never pairs without the person pressing Connect. |
| Invite sharing | "Text my son the invite" goes through the existing draft→confirm Messages path. Invites are never sent automatically. |
| Permissions: just in time | Upfront: Microphone + Speech only (the talk test). Later, when first needed: Contacts on the first message, Location on the first Wi-Fi check, Accessibility for the meeting helper, Screen Recording for notes. Each prompt says why, in one sentence. |
| Config sync | Poll `GET /config` on launch and after each heartbeat. Contacts and aliases ("my son") and preferences set by the family appear on the Mac without the senior touching Settings. |
| Launch at login + menu bar | `SMAppService.mainApp.register()` after onboarding (with the person's consent), so heartbeats and help stay available. |

## AI setup: the real blocker

The app now needs Codex or Claude Code CLI installed **and signed in** on the
senior's Mac. That is not realistic for a download-and-go product.

**Recommendation:** add a hosted planner, a `POST /assist/plan` edge function
that uses the Claude API. It is authenticated by the device token and has a
per-person daily quota. It becomes the default, and the CLI stays as an
*Advanced* option.
- The privacy rules stay as they are: the planner already gets no contact
  addresses, Wi-Fi details or screen content.
- Meeting-note transcripts would now go to our backend. That needs explicit
  consent in onboarding, and the family can turn it off
  (`allow_meeting_notes`).
- It needs a billing decision (see open questions).

## Distribution

1. Developer ID signing with a stable team identity, plus notarization. This
   is required so macOS permissions survive updates.
2. A DMG with drag-to-Applications, hosted on the download page.
3. Auto-update with Sparkle 2 (EdDSA-signed appcast). Updates must not reset
   permissions, which also depends on step 1.
4. Minimum macOS 14, which is already the case. Show a clear message on
   older versions.

## Milestones (suggested tickets)

1. **M1: onboarding with today's backend.** `OnboardingFlow` and the view,
   the code path plus *Not now*, the talk test, just-in-time permissions,
   `mamo://pair`, and launch at login. No backend work.
2. **M2: self-setup and invites.** `/register`, `family_invites`, `/invites`,
   `claim_person`, `create_family_invite`, and `careTeam` in `/config`. The
   Mac gets the register path and invite sharing. The caregiver app gets
   *Join with invite code*.
3. **M3: distribution.** Signing, notarization, DMG, Sparkle, the download
   page, and the caregiver app's *Send the download link*.
4. **M4: hosted AI.** `/assist/plan` with quotas, the onboarding consent
   screen, and CLI moved to Advanced.
5. **M5: config sync.** Contacts, aliases and preferences from the family
   apply on the Mac.

M1 and M3 can run in parallel. M2 needs one migration and two RPCs, and is
small given the existing schema.

## Open questions

- **Billing:** who pays (the family's subscription?), and is hosted AI
  included or metered?
- **One person, several Macs:** allowed? Today it already works, as one
  `devices` row per Mac.
- **Leaving:** if the person wants to disconnect from family, can a caregiver
  re-add them without their consent? Proposed: only through a new code typed
  on the Mac.
- **Retention:** for activity and alerts, propose 1 year by default, with
  deletion from the caregiver app.
- **Domain:** the domain for download links and the `mamo://` scheme. This
  also needs the Mamo rebrand branch (`rebrand-mamo`) merged first.
