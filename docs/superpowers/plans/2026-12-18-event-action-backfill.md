# Event Action Backfill Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Offer a confirmed, resumable import of existing meetings for one enabled event action.

**Architecture:** Implement the same deterministic selection rules and persisted run state on each platform. Feed one action directly through the existing transports, keeping live dispatch independent. Drive Flutter Studio with the same example inputs and simulated outcomes.

**Tech Stack:** SwiftPM, AppKit, SwiftUI, Swift Testing, Windows .NET, Dart/Flutter and the existing browser harness.

**Spec:** [Final specification](../../specs/2026-12-18-event-action-backfill.md) · [Terminology](../../../GLOSSARY.md) · baseline `2656963`

## Global Constraints

- macOS and Windows support scripts and webhooks. Flutter Studio simulates both. Preserve JSON v1, script arguments, live event routing, existing credentials and webhook IDs.
- Periods are 24 hours, 7 days (default), 30 days, 90 days, custom start and all time. Rates are 1 (default), 5, 10 events/second or unlimited. Retry budget is 24 active hours per queued delivery.
- No automatic new backfill, reprocessing, webhook audio or credential copies. Use isolated synthetic meetings and loopback endpoints. No external sends or release in this plan.
- Before Swift edits follow AGENTS.md and docs/agent-code-navigation.md. Inspect callers through Serena and summarize findings. Respect MainActor, existing deployment targets and native build routes. Verify the Windows host and project before relying on Windows results.
- Run each native task on both platforms. Use the same cases and compare outcomes before building dependent UI. Each commit step covers only the named task files and uses the repository co-author trailer.

## Review Focus

1. A live success races the next archive item. Only one submission should reach the receiver (T3, T4).
2. A restart occurs after a script side effect. Do not execute it again automatically (T5).
3. A changed URL or reduced selection could expose stale data. Block dispatch before network I/O (T4).
4. A missing date or daylight saving transition changes the count. Use deterministic boundaries (T2).
5. A legacy action is renamed, reordered or recreated. Preserve identity only for the original (T1).

---

## File map and execution conventions

Paths below are relative to the repository. Paired file names use these roots:

| Symbol | macOS | Windows |
| --- | --- | --- |
| S | Sources/verbemo/Sessions | windows/src/Verbemo.App |
| U | Sources/verbemo/UI | windows/src/Verbemo.App |
| T | Tests/verbemoTests | windows/tests/Verbemo.Live.Tests |

Use .swift on macOS and .cs on Windows. The signatures below describe proposed domain operations in language-neutral notation. Use native asynchronous and error propagation conventions. Keep I/O out of the selection rules. Test assertions use shared pseudocode with isolated stores, injected clocks, fake launchers and HTTP response sequences.

For each **focused check** substitute the suite name shown in the task for NAME. Run from the repository root on the respective host. Red means the new assertion fails or its new symbol is missing. Build environment failures do not count as red. Green requires the named cases to run and pass.

```sh
swift test --no-parallel --filter NAME
dotnet test windows/tests/Verbemo.Live.Tests/Verbemo.Live.Tests.csproj --configuration Release --filter "FullyQualifiedName~NAME"
```

T1 → T2 → T3 → T4/T5 → T6 → T7. T8 can proceed independently from the spec. T9 integrates all stages.

### T1. Action identity and success markers (5, 7–9, 14–16)

**Files:** Modify S/EventActions, S/TranscriptVersions on macOS, windows/src/Verbemo.Core/Processing/TranscriptVersions.cs on Windows, windows/src/Verbemo.Core/Configuration/AppSettings.cs, U/MeetingLibraryController.swift and S/VerbemoRuntime.cs. Create S/BackfillLedger. Create T/BackfillLedgerTests on both platforms.

**Interfaces:** Consumes existing action settings and meeting artifacts. Produces `identify(action) → ActionID, key(action, meeting, event, result) → SuccessKey, mark(key) → Void, contains(key) → Bool`.

- [ ] Add failing cases to `BackfillLedgerTests` with these assertions:

```text
legacy.reload().id == legacy.id; renamed.id == original.id; recreated.id != original.id
contains(keyAfterJournalPurge) == true; contains(changedSummaryKey) == false
contains(rotatedPasswordKey) == true; contains(newURLKey) == false
```

- [ ] Run the focused check for `BackfillLedgerTests` and verify red.
- [ ] Reuse webhook UUIDs. Persist a stable script UUID on migration without triggering enable. Default missing rate to 1. Persist manual edit evidence for future meeting.updated events independently of subscribers.
- [ ] Store action ID, recipient fingerprint, meeting ID, event and result revision in a compact ledger. Use the current completed artifact revision or a deterministic digest of relevant data, excluding unrelated file timestamps. Track delivered sections for expansion. Purge on meeting/action deletion.
- [ ] Rerun the focused check on both hosts and verify green.
- [ ] Commit `feat: track successful event results per recipient`.

### T2. Preview and eligibility (3–5, 9–10, 13–15, 18, 27–28)

**Files:** Create S/BackfillSelection. Create T/BackfillSelectionTests on both platforms.

**Interfaces:** Consumes T1 ledger, current meeting inventory, subscriptions, selected sections, calendar and clock. Produces `preview(action, meetings, period, repeatSent, excludedIDs, now) → Preview containing meeting/event pairs, reasons and counts`.

- [ ] Add failing cases to `BackfillSelectionTests` with these assertions:

```text
preview(147, delivered=82, unavailable=5, double=34).counts == (60, 94)
partialSuccess.events == [summary.ready]; archivedOnly.events == []
localMidnightOnDSTDay.included == true; missingDate.included == allTime
legacyWithoutEdit.hasUpdated == false; liveReprocessing.version == lastReady
```

- [ ] Run the focused check for `BackfillSelectionTests` and verify red.
- [ ] Build fixtures for every eligibility row, both excluded event codes, missing audio, all six periods, equal endpoints, expanded and reduced sections, unknown history and explicit resubmission.
- [ ] Implement the spec selection table. Sort by recording time with meeting ID as tie-breaker. Keep search visibility separate from exclusions. Recompute distinct meeting and event totals after each change.
- [ ] Rerun the focused check on both hosts and verify green.
- [ ] Commit `feat: preview eligible archive events`.

### T3. Durable runner (7, 11, 19, 21, 23–26, 30, 33)

**Files:** Create S/BackfillRunner and S/BackfillStore. Create T/BackfillRunnerTests on both platforms.

**Interfaces:** Consumes T2 Preview, T1 ledger, clock and injected single-action submit function. Produces `start(action, preview) → RunID, transition(runID, command) → RunState, next(runID, now) → Item?, complete(item, outcome) → RunState`.

- [ ] Add failing cases to `BackfillRunnerTests` with these assertions:

```text
startSameActionTwice.ids.unique.count == 1; differentActions.active == 2
pause(48h).remainingBudget == beforePause; disableThenEnable.manualPause == true
liveSuccessBeforeClaim.archiveAttempts == 0; cancelled.pendingAttempts == 0
atRate(5).minimumSpacing == 200ms; restored.selectedIDs == confirmedIDs
```

- [ ] Run the focused check for `BackfillRunnerTests` and verify red.
- [ ] Persist confirmed pairs, allowed sections, recipient reference, IDs, independent pause reasons, retry deadlines and item states atomically. Serialize claims per action. Recover pending work on launch. Persist dispatch intent before side effects.
- [ ] Prioritize live work. Recheck success and deletion before claiming the next ready item. Keep delayed retries out of the ready queue. Test all rates, oldest-first order, in-flight completion, partial cancellation, deletion cleanup and restart after each transition.
- [ ] Rerun the focused check on both hosts and verify green.
- [ ] Commit `feat: persist and schedule resumable backfill runs`.

### T4. Webhook transport (12, 16–19, 22–26, 32–34)

**Files:** Modify S/Webhook.swift, S/WebhookClient.cs, both S/WebhookQueue and S/EventActions. Create T/BackfillWebhookTests on both platforms.

**Interfaces:** Consumes T3 Item and existing webhook snapshot, credential lookup and queue. Produces `submitWebhook(item, action, meeting) → Outcome and T3 completion callbacks`.

- [ ] Add failing cases to `BackfillWebhookTests` with these assertions:

```text
retry.body == original.body; retry.deliveryID == original.deliveryID
intentionalRepeat.deliveryID != original.deliveryID; historyReplay.deliveryID == original.deliveryID
changedURL.requests == 0; reducedScope.requests == 0; status401.run == paused
retryAfter(120).nextDelay >= 120s; expired.attemptsAdded == 0
```

- [ ] Run the focused check for `BackfillWebhookTests` and verify red.
- [ ] Send only to the selected action. Capture current data on first dispatch. Add the five mapped fields from the spec, preserve event_id, omit audio and bind success to the actual recipient and captured version. Feed live successes into T1.
- [ ] Guard every archive attempt including manual retry and restart. Test explicit redirect/cancel, credential rotation, 403, 408, 429, 5xx, permanent 4xx, lost response, retention purge, stable UTC timestamps and unchanged live routing. Reuse existing retry delays with active-time accounting.
- [ ] Rerun the focused check on both hosts and verify green.
- [ ] Commit `feat: deliver archive webhook snapshots safely`.

### T5. Script transport (12, 19, 22–23, 31–34)

**Files:** Modify S/EventActions. Create S/BackfillScript. Create T/BackfillScriptTests on both platforms.

**Interfaces:** Consumes T3 Item and existing script launcher. Produces `submitScript(item, action, directory) → Outcome, recoverScript(item) → Outcome`.

- [ ] Add failing cases to `BackfillScriptTests` with these assertions:

```text
args == [eventCode, realFolder]; environment.VERBEMO_BACKFILL == "1"
crashAfterLaunch.outcome == unknown; restored.launchCount == 0
manualRetry.deliveryID == original.deliveryID; exit0.marker == true; timeout.autoRetries == 0
```

- [ ] Run the focused check for `BackfillScriptTests` and verify red.
- [ ] Extract a single-target launcher preserving script timeout, argument order, working directory and inherited environment. Inject the five mapped variables only in the archive child process. Mark live and archive exit 0 in T1.
- [ ] Recover unacknowledged starts as unknown. Exclude unknown items from retry-all. Test changed files on explicit retry, nonzero exit, path change pause, deleted folder and continuation of unrelated work.
- [ ] Rerun the focused check on both hosts and verify green.
- [ ] Commit `feat: recover archive script runs without silent repeats`.

### T6. Settings and confirmation (1–3, 6–7, 13, 16–18, 21, 26–28, 30)

**Files:** Modify U/EventActionsControl.swift, U/SettingsController.swift, U/EventActionsEditor.cs and U/AdvancedSettings.cs. Create U/BackfillDialog. Create T/BackfillDialogTests on both platforms.

**Interfaces:** Consumes T2 preview and T3 start/transition. Produces `offer(previous, saved, activeRun, libraryIsEmpty) → DialogRoute, confirm(preview) → RunID`.

- [ ] Add failing cases to `BackfillDialogTests` with these assertions:

```text
failedSave.prompts == 0; createEnabled.prompts == 1; ordinaryEdit.prompts == 0
closeDialog.action.enabled == true; resumePaused.route == existingRun
emptyLibrary.autoPrompt == false; zeroEvents.confirmEnabled == false
```

- [ ] Run the focused check for `BackfillDialogTests` and verify red.
- [ ] Wire list and editor switches after persistence. Add manual menu entry, advanced rate setting, address-change confirmation, expansion offer and deletion count warning. Never let a settings refresh trigger the dialog.
- [ ] Build the localized period picker, scope preview, duplicate warning, collapsed searchable checklist, repeat toggle and pluralized totals. Verify toggle, search, deselection, recipient change, empty states and keyboard dismissal with no archive dispatch.
- [ ] Rerun the focused check on both hosts and verify green.
- [ ] Commit `feat: offer selected meeting history on action enable`.

### T7. Processing and notifications (11, 19–21, 24–25, 29–33)

**Files:** Modify U/ApplicationWindow and U/WebhookHistory. Create U/BackfillHistory. Create T/BackfillHistoryTests on both platforms.

**Interfaces:** Consumes T3 RunState and T4/T5 outcomes. Produces `present(run) → RunSummary, notifyCompletion(runID, foreground) → Void`.

- [ ] Add failing cases to `BackfillHistoryTests` with these assertions:

```text
background.completed.notifications == 1; foreground.notifications == 0
retryFailed.includesUnknown == false; cancelled.successes == actualSuccesses
resumeAfterRestart.duplicateNotifications == 0
```

- [ ] Run the focused check for `BackfillHistoryTests` and verify red.
- [ ] Connect settings status links to shared Processing history. Show period, action, separate live/archive activity, progress, counts, item reasons and pause/resume/cancel controls. Show retry warnings for mutable script files.
- [ ] Wire manual failures, explicit unknown retry, authorization recovery and a single background completion notification. Verify denied notification permission leaves a readable final result.
- [ ] Rerun the focused check on both hosts and verify green.
- [ ] Commit `feat: show archive progress and recovery in processing`.

### T8. Flutter Studio parity (1–35)

**Files:** Under `flutter_studio/` modify `lib/webhooks.dart`, `lib/webhook_ui.dart`, `lib/lab.dart`, `lib/services.dart`, `test/webhooks_test.dart` and `tool/browser/webhooks.cjs`. Create `lib/backfill.dart` and `test/backfill_test.dart`.

**Interfaces:** Consume T2/T3 examples. Produce `simulate(state, command, now) → state` for the preview and run screens. No network, real script, credential storage or native acceptance claims.

- [ ] Resolve the prototype baseline first. At planning time it is absent from 2656963. The main checkout at `/Users/ekho/d/tools/verbemo/flutter_studio` has untracked sources. Inventory them, work from an isolated copy and record the baseline separately. Do not stage unrelated local work. Keep T8 changes as a scoped patch if no tracked base exists.
- [ ] Add assertions `expect(preview.events, 94)`, `expect(recovered.unknown, 1)`, `expect(simulatedNetworkRequests, 0)`. Run `flutter test test/backfill_test.dart` from the prototype root and confirm red.
- [ ] Model both action types, selection, enabled/disabled state, simulated clocks, live races, credential errors, recipient changes, cancellation, restarts and final notifications. Reuse T6/T7 copy and controls.
- [ ] Run `flutter analyze`, `flutter test`, `flutter build web` and `WEBHOOKS=1 NARROW=1 WORKERS=6 node tool/browser/explore.cjs` against the corresponding served preview. Check both themes at 520 px, existing retention tests and every new scenario. Require no failing assertions. Record browser evidence separately.
- [ ] Commit or export only the prototype delta as `feat: simulate event action backfill in studio`.

### T9. Integration, documentation and acceptance (1–35)

**Files:** Modify `docs/configuration.md` and `docs/webhooks.md`. Create `docs/testing/2026-12-18-event-action-backfill.md` and T/BackfillIntegrationTests.

**Interfaces:** Exercise T6/T7 through native settings and Processing using the T4 JSON and T5 environment contracts. Compare with T8 simulated behavior.

- [ ] Build an isolated fixture with two subscribed actions and a meeting with transcript and summary. Assert `target.requests == 2`, `other.archiveRequests == 0`, `secondPreview.events == 0`, `changedSummary.events == 1`. Run the focused integration check before final wiring. Trace any failure to the owning stage.
- [ ] Verify runtime startup restores T3 once and settings saves route to T6 once. Exercise a loopback receiver recording IDs and body hashes, then a script recording arguments and IDs. Simulate a lost HTTP acknowledgment and a crash after a script side effect. Require one logical webhook ID and zero automatic script reruns. Rerun the focused check.
- [ ] Document configuration, migration, privacy, missing historical evidence, pause semantics, script variables and retry warnings. Add an n8n example using the Webhook trigger, a durable unique delivery_id, a branch on backfill, grouping by backfill_id and acknowledgment after storage. Keep live notifications on the ordinary branch.
- [ ] On macOS run `swift test --no-parallel` and `make app`. Require green tests and a built application. Follow docs/ci.md for prerequisites and any additional checks triggered by changed files.
- [ ] On the connected Windows host run `dotnet build windows/src/Verbemo.App/Verbemo.App.csproj --configuration Release` and `dotnet test windows/tests/Verbemo.Live.Tests/Verbemo.Live.Tests.csproj --configuration Release` plus `dotnet test windows/tests/Verbemo.Core.Tests/Verbemo.Core.Tests.csproj --configuration Release`. Require a successful build and zero failing tests.
- [ ] Launch both native apps. Record evidence for create, decline, re-enable, manual selection, live priority, address change, pause/restart, explicit repeat, unknown outcome, deletion and completion. Check narrow windows, light/dark, keyboard, VoiceOver on macOS and Narrator on Windows. Verify localized counts and no secret leakage.
- [ ] Record revision, host, commands, actual counts, UI evidence and gaps in the testing document. Missing Windows or Flutter evidence remains open. Loopback results do not verify a real n8n installation. Report external n8n checks only if separately authorized and performed.
- [ ] Run `git diff --check` and commit the focused tests and docs as `test: verify backfill across native event actions`. Publication and deployment remain separate.

