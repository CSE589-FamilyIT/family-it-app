# FAM-13: Zoom voice controls

## Supported requests

- “Start a Zoom meeting” / “Start meeting”
- “Mute me” / “Mute my Zoom microphone”
- “Unmute me” / “Unmute my mic in Zoom”
- “Start a Zoom meeting then mute me”

These requests route locally with every assistant backend, including Automatic.
The CLI planner also understands the three dedicated Zoom actions. The separate
hosted planner has not been changed; unfamiliar paraphrases that reach that
backend may still be unsupported.

Starting a meeting is distinct from taking meeting notes. Notes capture requires
an explicit recording/notes request. Starting Zoom never starts notes capture.

## Execution and limitations

The adapter uses Accessibility and Zoom's `us.zoom.xos` process, without generated
scripts, keyboard toggles, coordinates, credentials, or captured screen images.
Each inspection is bounded to 800 nodes, depth 24, and one second with a 50 ms AX
messaging timeout. Incomplete inspection cannot authorize an action. Verification
polls at most 32 times, 250 ms apart, plus bounded inspection time.

The initial English desktop layout was inspected on the user's installed Zoom:
Home exposes “Start new meeting”; the preview exposes “Start,” window identifier
`zm.meeting.window.main`, and self-audio identifier `Audio` with its current mute
state. The preview is not treated as an active call. Live in-call controls still
need the acceptance checks below; unrecognized versions/layouts fail explicitly.

The service handles home → preview → meeting, home → meeting, and an already open
preview. An active meeting is not started again. Mute/unmute sets a requested
state, verifies it, and does nothing when already in that state. Only the local
self-audio control qualifies; participant-row controls are excluded.

Missing permissions, sign-in, disconnected audio, disabled controls, host
restrictions, ambiguous meetings, changed controls, and verification failures are
reported without guessing. No potentially successful press is automatically
repeated. A successful Start/Unmute follows Zoom's existing camera/audio settings;
Mamo does not change those preferences, connect audio, or bypass prompts.

## Automated validation

```sh
swift test
xcodebuild -project FamilyIT.xcodeproj -scheme FamilyIT -configuration Debug build
```

Tests inject an Accessibility adapter and verify routing, strict decoding,
start transitions, replacement preview windows, state-setting microphone
behavior, permissions, ambiguity, host restrictions, cancellation, stale-control
revalidation, timeout without retries, and FAM-27 spoken coordinator integration.
No automated test launches a meeting or changes an actual microphone.

Native smoke observations: “Please don't start a Zoom meeting” produced the
no-action reply. “Mute me” with Zoom at Home produced the Accessibility-denied
recovery message in the unsigned test build; no Zoom control was changed. The
test build needs its own Accessibility authorization before live acceptance.

## Live acceptance (pending)

Use a consenting test call and the installed English Zoom desktop app. Record
Zoom/macOS versions and any failure wording when reporting results.

- [ ] From Zoom Home, use fn/talk: “Start a Zoom meeting.” Verify the meeting
      starts, Mamo reports success, and meeting notes remain off.
- [ ] From an existing preview, request “Start meeting.” Verify Start is pressed
      once and the meeting becomes active, including when the preview is replaced.
- [ ] While already in a call, repeat “Start meeting.” Verify no second meeting.
- [ ] Say “Mute me” twice, then “Unmute me” twice. Check the actual self-audio
      indicator each time; repeated requests must not flip the state.
- [ ] Run a sequence such as “Start a Zoom meeting then mute me.” Check the final
      state and the spoken outcomes without using the mouse.
- [ ] With Zoom at Home or closed, say “mute me.” Verify Mamo explains that it
      cannot find an active Zoom meeting and changes no microphone settings.
- [ ] Check disconnected audio, denied Accessibility permission, and a host that
      prevents unmuting. Mamo must report the condition, not success.
- [ ] Cancel while Zoom is connecting; verify no later Start press. If a press
      was already submitted, check Zoom before requesting another start.
- [ ] Verify ordinary app opening, invitation links, and explicit meeting notes
      requests still work; do not record a call without participants' consent.

Keep the PR draft and FAM-13 open until live acceptance passes. After merge is
authorized and verified, mark the ticket Done with the merged PR linked.
