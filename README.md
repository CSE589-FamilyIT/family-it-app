# Mamo

A native macOS voice assistant with immediate local actions and Codex/Claude planning for unfamiliar requests. The floating window stays beside the apps it opens.

## Run with your team

Requires macOS 14+, Xcode with Swift 6.2+, and either Codex CLI or Claude Code installed and signed in to the teammate's own account. No separate API key is required. Provider account limits still apply.

1. Clone the team repository and open `FamilyIT.xcodeproj`.
2. Select the shared **FamilyIT** scheme, **My Mac**, then press Command-R.
3. In Settings, choose Automatic, Codex, or Claude and use **Check AI setup**.
4. If setup reports a missing executable, install the provider CLI in a standard location: `~/.local/bin`, `/opt/homebrew/bin`, or `/usr/local/bin`. Sign in outside the app with `codex login` or `claude auth login`.
5. Grant permissions when the requested feature needs them. Each teammate grants permissions on their own Mac.

The checked-out working changes must be shared before another person can clone them. This implementation does not commit or push. The app uses local/ad-hoc development signing; rebuilding can invalidate macOS permissions. Use a stable Apple Development identity when available. Signed/notarized public distribution is a separate release.

## Menu bar and fn push-to-talk

Mamo puts its rock icon in the menu bar. It switches to a filled waveform while listening. The menu has Talk to Mamo / Stop and send, Open Mamo, Check my Wi-Fi, the **Hold fn to talk** toggle, Settings, and Quit. Closing the window leaves the app running in the menu bar.

- **Hold fn (🌐)** from any app to talk, then let go to send.
- **Tap fn** once for hands-free listening, then press fn again to send.
- Pressing fn as part of a shortcut (fn+arrow, fn+F-key) cancels the listen instead of sending.
- fn talk doesn't open the big window. A small black panel drops out of the camera notch instead (below the menu bar on Macs without a notch). It shows a listening waveform with your words, then “Working on it…”, then the answer, and tucks away after a few seconds. Focus stays in the app you're using.
- When Mamo needs a choice or confirmation, the panel shows **Mamo needs you** with an **Open Mamo** button. Clicking the panel opens the full window.

Hearing fn in other apps requires Accessibility permission. Mamo asks once on first launch, and the menu links to the setting until it's granted. If macOS shows the emoji picker or starts dictation on fn, set System Settings → Keyboard → “Press 🌐 key to” → **Do Nothing**. Turn the shortcut off in Settings → Talk shortcut.

## Try these requests

- “Open Safari.”
- “Open Safari then open Notes.”
- “Start a Zoom meeting.”
- “Mute me.” / “Unmute my Zoom microphone.”
- “Start a meeting then take notes.”
- “Check if I am connected to Wi-Fi.”
- “Text John that I’m joining my appointment.”
- “Open Messages and text John that I will be there soon.”
- “Draft a message to John saying see you tomorrow.”
- “Create a note called Shopping list saying milk and eggs.”
- “Help me join my doctor’s meeting.” (Have the invitation open in Safari.)
- “Can you take meeting notes?”
- “Stop recording.”
- “Send the notes to my son.”

Every spoken/typed request enters the same router, including follow-ups. Complete common commands run locally without AI. Other wording goes to one structured planner request returning up to eight ordered actions. The executor runs the plan without asking “I did it” between automated steps. Unknown tasks get an explanation or an essential question.

## First run

On first launch Mamo walks through: welcome → name → family (enter a code / set up myself / not now) → microphone check → assistant → try a request. Progress is saved after every step, and **Skip setup** is always available. Existing installs that are already connected to family skip it. Settings → Family connection → **Run setup again** restarts it.

- **I have a code:** the family member's 6-character code (`POST /pair`). Links like `mamo://pair?code=9F65ZR` (from the download page or a family message) pre-fill the code; the person still presses Connect.
- **Setting it up myself:** the Mac registers itself (`POST /register`) and shows an 8-character family invite code to send in Messages or copy. More invites: Settings → **Invite a family member**.
- **Start at login:** offered on the last screen and in Settings (uses `SMAppService`, needs a signed build).

## Assistant options

When the Mac is connected to family, **Automatic** uses the hosted Mamo assistant (`/assist/plan` and `/assist/summarize` on the device API). The server holds the instructions; the Mac sends only the request and the same safe context it gives the CLIs, with a daily limit per person. Codex and Claude Code remain available as advanced choices in Settings. Without a family connection, Automatic uses whichever CLI is signed in.

## Offline

Mamo keeps helping with no internet. Speech recognition, the natural voice, common requests ("Open Mail", "Check my Wi-Fi", notes, meeting notes) and Wi-Fi help already run on the Mac. For everything else the order is: hosted assistant → Codex/Claude on this Mac → **Apple's on-device model** (macOS 26 with Apple Intelligence on) → a plain answer saying what still works. When the Mac is offline the network steps are skipped, so nobody waits on a request that can't work. **Check AI setup** in Settings shows whether the on-device model is ready.

- **"Help me get online"** (or "my internet isn't working", "I'm offline") checks Wi-Fi and makes one real internet request, then walks the person through the step that fits: turn Wi-Fi on, join a network, or restart the router when Wi-Fi is joined but nothing gets through.
- Messages can't go out offline, so sends become drafts.
- A help request made offline is held and sent to family as soon as the Mac is back online; Mamo tells the person to phone if it's urgent.
- Text the on-device model writes into messages and notes must come from the person's own words, and questions ("what can you do?") are answered, never acted on.

## Settings from family

On launch and with each heartbeat, Mamo reads `/config`. Contacts and aliases the family adds (for example **my son**) work without Contacts access. The family can also set: send right away vs review first (when off, explicit sends become drafts that need Continue), meeting notes on or off, notes folder, and AI choice. Disconnecting removes these values.

## Releases and updates

`Scripts/release.sh` archives with a Developer ID certificate, notarizes and staples the app and DMG, and writes `appcast.json` (see the script header for one-time setup). Use the same team and bundle id for every release, or macOS will drop granted permissions. The app checks `FamilyITUpdateFeedURL` (Info.plist) on launch and daily and shows **A new version is ready**, which downloads the DMG. `site/` is the download page (`/get?code=…` shows the family's code).

## Family connection (caregiver alerts and recap)

Mamo can tell a family member when the person asks for help, and keeps a recap they can open in the caregiver app (`mamo-caregiver-app`). It talks to the Supabase device API described in that repo's `docs/device-api.md`.

1. In the caregiver app, the family member chooses **Connect a computer** and gets a 6-character code.
2. On the Mac, open Settings → **Family connection**, enter the code, and choose Connect. The device token is stored in the Keychain.

What reaches the caregiver:

- **Urgent help request:** the **Ask my family** button, saying something like “get my son” or “I need a real person”, or the assistant failing (or “I need more help” being pressed) twice in one session. The alert carries a short recap of the session. Caregiver replies appear on screen and are read aloud.
- **Failed task (info):** the first time a task can’t be finished.
- **Recap only:** completed tasks (opened apps, sent/drafted messages, notes, Wi-Fi outcomes) show up in the caregiver's Activity tab.

Only safe action descriptions are sent. Message bodies, contact addresses, note text, transcripts and screen content are never included; the person's own request is included only when it can't contain any of those. Recap events are queued while offline and sent later. If the caregiver revokes the device, Mamo returns to the pairing screen. Set the `careLinkBaseURL` default to point at another Supabase project.

## Natural voice (on-device)

Settings → Reading and speech → **Natural (on this Mac)** uses the open Kokoro-82M neural voice instead of the robotic system voice. Choose **Download natural voice** once (about 350 MB, SHA-256 verified, stored in `~/Library/Application Support/FamilyIT/Voice`). Requires [`uv`](https://docs.astral.sh/uv/) (`brew install uv`); the first start lets uv fetch the Python packages, later starts take a few seconds.

- A small helper (`FamilyIT/Resources/familyit_voice_server.py`) runs Kokoro locally, binds to 127.0.0.1 only, requires a per-launch secret, and exits when Mamo quits or crashes. Text and audio never leave the Mac.
- Responses are split into sentences: the first sentence plays while the next one is generated, so speech starts in about a second.
- Ten curated voices (warm, calm, deep, playful, UK) with preview. The speed slider applies to both engines.
- Until the natural voice is ready, or if it fails mid-response, the system voice speaks the rest. Download a Premium system voice for the best fallback.

## Contacts and Messages

Contacts are looked up locally by full name, unique first name, or nickname. Multiple people or multiple destinations produce a choice. The selected name/destination is remembered locally and revalidated against Contacts. Configure relationships such as **my son** in Settings → Notes and contacts: enter the alias, load contacts, and choose a person/destination.

An explicit send/text/tell request submits immediately when recipient and message are clear. A draft/write request opens the conversation and displays the draft in Mamo; choosing Continue submits it. Mamo never converts a draft request into an automatic send.

The fixed Messages implementation currently submits through an iMessage service. Availability of SMS relay depends on the user's Mac/iPhone setup and is not guaranteed. A successful script means submission to Messages, not delivery. If submission is uncertain, inspect the conversation before requesting another send. No automatic mutation retries occur.

## Telehealth and notes

The real workflow is flexible; it has no predetermined next act or hardcoded meeting URL.

- Zoom meeting controls start the person's own meeting (from Home or the preview) and set their own microphone to muted or unmuted, through Accessibility. Mamo checks the result, keeps the requested state on repeats, and never presses again automatically. If Zoom's controls can't be read and nothing was pressed, Mamo finishes the request on the screen instead; the screen agent uses the same checked `zoom_start_meeting` / `zoom_set_microphone` tools rather than clicking the mute toggle. Sign-in, disconnected audio and host restrictions get an explanation. Starting a meeting never starts notes. Live checklist: [docs/fam-13-validation.md](docs/fam-13-validation.md).
- Wi-Fi checks open settings and read CoreWLAN locally. Hidden/redacted network names are reported as unavailable. Joining a network remains a separate guided flow; passwords are entered only in System Settings.
- Safari invitation lookup reads accessible URLs from the front Safari window, bounded by a time/node limit. It recognizes Zoom, Google Meet, and Teams meeting URLs. Multiple links produce a choice; inaccessible Gmail content produces an honest request to open/paste the link. It does not search the Gmail account or require Safari JavaScript automation.
- Notes work for **any conversation**: in person (microphone) or a call in any app or browser (FaceTime, Zoom, Meet, Teams, WhatsApp, iPhone calls on the Mac). Mamo captures the microphone with AVAudioEngine plus everything the Mac plays (except Mamo) with ScreenCaptureKit. Say “take notes”, “record this call” or “take notes for my visit with Dr. Patel”. Without Screen & System Audio Recording permission, notes use the microphone only. Joining a call never starts capture automatically.
- Notes are titled with who it was with or the call app and the date (“Notes with Dr. Patel – Dec 9, 2026”). Medications, measurements and follow-ups in a saved summary go into what Mamo remembers.
- A persistent **Taking meeting notes** indicator and **Stop notes** control remain visible. Response speech is suppressed during recording. Headphones reduce duplicate transcription when the microphone would otherwise hear speaker audio.
- English recognition runs on-device. Each audio source rolls its recognition requests every 45 seconds and retains late final updates by segment identifier. Notes include source labels and timestamps, not verified speaker identities.
- Stop ends capture, summarizes the actual transcript through the selected AI, and opens the saved Apple Note. Long transcripts are summarized in chunks rather than silently dropping the end. Empty capture never creates invented care instructions.
- Notes are saved in the configured folder, default **Mamo**. Sharing uses the same cached summary; it does not summarize a second time or duplicate the saved note.
- Raw audio is never saved. Transcript data remains in memory until a new recording/app termination; summaries persist in Apple Notes. A 200,000-character visit limit stops capture with a visible status.

The current recorder targets Zoom. Other meeting apps can have their links opened but are not audio capture sources in this release.

## Permissions and privacy

- **Microphone / Speech Recognition:** requested when dictating or taking meeting notes.
- **Contacts:** requested for a named recipient or loading contacts in Settings.
- **Accessibility:** needed for hold-fn-to-talk from other apps, Safari invitation lookup, and the retained Zoom preview hover explanations. The fn monitor only checks modifier changes and whether another key was pressed during a hold; typed characters are never read.
- **Screen & System Audio Recording:** needed to capture the other side of calls (the Mac's sound output). No screen image output is registered.
- **Automation:** macOS prompts when Mamo controls Messages or Notes.
- **Location:** optional to expose Wi-Fi SSIDs; coordinates are not requested.

Permission links/status are available under Settings & help → Permissions. Contact addresses, Wi-Fi status, and Safari accessibility trees are not automatically sent to the planner. Request text is sent when AI interpretation is needed; actual meeting transcripts are sent for summarization. Provider account data policies apply.

The model selects typed actions and parameters. It has no execution tools. App-owned script templates receive literal arguments, not generated executable source. Validation rejects unknown actions, unsupported URL schemes/embedded credentials, and unbounded plans. External page/transcript text is treated as data.

The runner uses fixed argument arrays/stdin, isolated temporary directories, disabled CLI tools/customizations, deadlines, and cancellation. Temporary schema/results are removed after requests. Accounts are used through their own installed CLI; credentials are not read by Mamo.

## Verification

```bash
swift test
xcodebuild -project FamilyIT.xcodeproj -scheme FamilyIT -configuration Debug build
```

The package compiles the same native services as Xcode so coordinator tests can inject fake planners/executors. Offline tests do not send messages or start meeting capture.

Opt-in provider tests generate plans only:

```bash
FAMILY_IT_LIVE_PLANNER=1 FAMILY_IT_BACKEND=codex swift test --filter livePlannerReturnsCompleteMessageTask
FAMILY_IT_LIVE_PLANNER=1 FAMILY_IT_BACKEND=claude swift test --filter livePlannerReturnsCompleteMessageTask
```

Help & privacy shows recent local routing, AI planning, and action durations. Local routing and app-launch latency are measured separately. A local-routing benchmark is included; AI/network timing is not promised to be sub-second.

Before a team release, perform a fresh-user walkthrough with each provider, a consenting message recipient, Contacts denied/duplicate-name cases, an actual Gmail invitation, and a Zoom call with headphones lasting longer than 45 seconds. Verify both audio sources, Stop, summary contents, note foregrounding, and no duplicate sends. Automated success alone does not certify these live integrations.

## Restore the original scripted demo

The exact original source snapshot is stored locally in the ignored archive:

`.demo-snapshots/telehealth-demo-2026-11-20.tar.gz`

SHA-256: `bbfd43cdef1a68239a44a9d868ef32561a417bd34bceaa9a1ad9954cc898b1df`

Extract into a separate folder and open its Xcode project. Keep the current project untouched. The archive is intentionally not included in Git clones; share it separately when teammates need the original recording workflow.
