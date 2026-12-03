# FAM-27: spoken feedback and confirmation

Mamo now announces a task before executing it, speaks necessary choices and
confirmation prompts, and reports actual outcomes with an invitation to continue.
The existing fn/talk controls answer prompts; the microphone never opens automatically.
Explicit sends retain their existing behavior and family review preferences. Draft
prompts do not repeat message bodies; the draft remains visible before confirmation.

## Automated validation

Run the same core suite as the app and build the native UI:

```sh
swift test
xcodebuild -project FamilyIT.xcodeproj -scheme FamilyIT -configuration Debug build
```

In a restricted workspace, the equivalent checks can use temporary module caches
and `swift test --disable-sandbox --cache-path /private/tmp/mamo-review-cache`.
The local build was verified with `CODE_SIGNING_ALLOWED=NO`; this verifies
compilation, not signed distribution or retention of macOS permissions.

`SpokenFeedbackTests` uses injected speech, recognition, planner, and executor
services. It exercises announcement ordering, delayed planning feedback, voice
and typed confirmations, ambiguous input, partial failure, cancellation during
speech and execution, stale callbacks, recording suppression, and caregiver reply
ordering. No test sends a message or starts actual audio capture. The pre-existing
live-provider tests remain opt-in.

## Observed native UI smoke checks

- A typed “Open Safari” request opened Safari and displayed “Opened Safari” with
  an invitation to continue. The UI entered the speaking state.
- A draft to `mamo-test@example.invalid` showed the draft and Send it / Cancel
  controls. “yes maybe” left it pending; typed “cancel” dismissed the prompt.
  No Send it action was taken.
- Opening a nonexistent app displayed an error and a recovery option.

These checks verify visible behavior. They do not certify audible quality,
physical fn-key events, recognition accuracy, message delivery, or Zoom capture.

## Live acceptance checklist (pending)

Use an installed build with its normal permissions. Keep design-system changes
outside this validation; this PR retains the current visual styling.

- [ ] With the screen out of view, use fn/talk to request an app, understand the
      spoken outcome, and make a follow-up request.
- [ ] With consenting test contacts, distinguish matching names by spoken option
      number/name, and verify the correct recipient is selected.
- [ ] Draft a harmless message; answer an ambiguous phrase, then cancel. Repeat
      and explicitly confirm with a consenting recipient. Verify one submission.
- [ ] Exercise denied microphone/Speech permissions and an unavailable target;
      confirm the spoken error and typed recovery route are understandable.
- [ ] Check the natural voice, system fallback, voice output off, and interruption
      by fn/talk. Verify speech is not captured as a confirmation.
- [ ] With the main window closed, verify fn hold/tap, notch question state,
      opening Mamo, repeat, cancel, and completion.
- [ ] Start meeting notes in a consenting Zoom call. Hear the announcement before
      capture, verify silence during capture, then stop and hear the saved result.
- [ ] Receive a caregiver reply during speech, listening, and recording; verify it
      waits and does not replace the active question or interrupt capture.

Open the PR for review with any unchecked items explicitly pending. Mark FAM-27
Done only after acceptance and merge are verified. FAM-14 and design-system
integration remain separate work.
