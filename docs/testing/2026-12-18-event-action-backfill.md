# Event action backfill acceptance, 18 December 2026

[Specification](../specs/2026-12-18-event-action-backfill.md) · [Plan](../superpowers/plans/2026-12-18-event-action-backfill.md) · [Studio evidence and patch](../ux/2026-12-18-flutter-backfill.md)

## Reproduction

Use an isolated native profile with three synthetic meeting folders. Give each a title, recording date and summary. Set the ages to 1, 5 and 21 days. Use a disabled script subscribed to summary.ready that appends the event code, meeting path, archive flag and delivery ID to a local receipt. Keep real user data, cloud models and external workflows out of the test.

1. Enable the script. Check 7 days selects two meetings. Change to 30 days and expect three.
2. Expand the list and exclude the five-day meeting. Confirm two events. Expect the 21-day meeting first and the one-day meeting second.
3. Disable and enable again. Expect two meetings in the week, one already sent and one selected. Decline and check the switch stays on.
4. Open the action menu manually and turn on repeat. Expect two events, including the one-day meeting with a new delivery ID.
5. For recovery tests, run BackfillIntegrationTests with the test receiver bound to loopback. Compare the raw first and retry bodies after a lost response. Verify adding sections after confirmation never adds them to the outgoing JSON. For scripts, terminate the simulation after the child writes its marker but before the runner records completion. Recover from disk and check for exactly one marker and an unknown outcome.

## Native UI observations

On macOS a separately identified, ad-hoc signed debug copy built at c686501 ran with HOME and CFFIXED_USER_HOME pointing at a synthetic profile. Computer Use showed one sheet on activation and all six periods. Steps 1–4 passed. History progressed to two successes with zero failures and the settings link showed 2/2. Disk receipts were Demo-21, Demo-1, then Demo-5, Demo-1. All four carried the archive flag and four different delivery IDs. The initially excluded Demo-5 appeared only on the second run. Accessibility tree inspection confirmed switch, menu, period, selection and progress labels.

Windows 11 in Parallels ran a Debug build with VERBEMO_TEST_DATA pointing at an isolated profile. Its visible library contained the three synthetic titles. Computer Use could inspect the guest window but did not navigate to settings on click. Distinguish the automated WPF checks below from a manual guest desktop walkthrough.

## Verification scope

Each implementation stage received independent review. The branch review identified generic speaker labels, macOS folder permissions, late success after deletion and corrupt manifests. The fixes in da2f004 and the shared script deadline change in aced6bc received follow-up review.

The initial Windows Release build succeeded with .NET SDK 10.0.405. The pre-integration suites passed 226 Core and 281 Live tests. The initial Swift suite ran 1,613 tests with one failure in summaryActionsShareDeadline. Two WPF tests hit 20-second timeouts during concurrent builds. These runs precede the final sequential checks.

Both native loopback suites exercised successful delivery and a lost acknowledgment. The integration checks also used real temporary scripts with simulated interruption. No external n8n instance, paid model, production endpoint, microphone or system audio was used to verify delivery. Actual notification appearance, VoiceOver and Narrator speech, exhaustive native theme and width combinations and restart of an installed app remain outside the observed UI evidence. See the separate Studio report for simulated light/dark coverage at 520 px.


## Sequential verification

Source revision aced6bcb03c057e0d963129a3421970dd5d37f73. The macOS UI observations above were made before the final review fixes.

- SwiftPM built the updated test bundle with `swift test --no-parallel --jobs 3`. The deadline regression passed. In that run one unrelated MCP transport test using fixed port 55302 failed with dataUnreadable while another Verbemo checkout was testing. The cause was not confirmed. Its isolated rerun passed. The full `swift test --skip-build --no-parallel` rerun of the same bundle passed in 288.853 seconds with 1,617 tests in 224 suites, including 27 skipped tests. All eight Backfill suites ran.
- `make app` succeeded and verified the ad-hoc signature, macOS 14.2 compatibility and both x86_64 and arm64 slices. Local build 0.32.2 (852). No installed app was replaced.
- Independent review of the integration tests added a real marker write before simulated interruption. Both the Swift and Windows tests verified that automatic recovery does not repeat that side effect. Runtime startup was also inspected for a single recovery invocation.
- Windows 11 ARM64 with the existing x64 .NET 10.0.405 SDK in Parallels ran the final source in a dedicated directory. Release build passed, 226/226 Verbemo.Core.Tests and 286/286 Verbemo.Live.Tests passed with zero skips. Used `dotnet build` and `dotnet test` with `--configuration Release -p:NuGetAudit=false` and cached dependencies. No package audit was performed.
- Windows EventActionEditorTests exercised actual WPF controls on an STA thread. The decline case verified the saved action stays enabled with no archive run. The confirmation case selected all time, excluded one of two meetings and verified a real script receipt for the selected meeting only. It used the real worker with a test callback replacing navigation to history. This does not establish that the guest desktop accepted mouse input or displayed the Processing page.
