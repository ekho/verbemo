# GitHub Actions checks

`ci.yml` selects jobs from the full Git diff. PR jobs check out the GitHub
merge commit and compare it with its first parent. The release workflow calls
the same CI on unverified pushes using the event's before and after commits.
Renames check both the old and new paths. Missing history,
workflow changes, unknown build inputs and manual CI runs select every check.

| Changed paths | Checks |
| --- | --- |
| `Sources/**`, `Package.swift`, `Package.resolved` | macOS tests and universal preview build |
| Libraries, resources or manifest in `Packages/CallIntegrations/` | Standalone package, transport and audio-capture tests, macOS app tests and universal preview build |
| Only tests or the diagnostic probe in `Packages/CallIntegrations/` | Standalone package, transport and audio-capture tests |
| `Tests/verbemoTests/**` | macOS tests; no package build |
| `Tests/Fixtures/MCP/contract.json` | macOS and Windows app tests |
| `windows/src/**`, Windows build configuration | Windows tests and development package build |
| Windows test projects and harness | Windows tests; no package build |
| Windows packaging scripts | Windows tests, package build and shared script checks |
| `landing/**` | Landing and shared script checks on Linux |
| Release automation and its JavaScript tests | Version/changelog tests on Linux |
| Other `scripts/**`, `Tests/scripts/**`, Python workflow tests | Shared script checks on Linux; native build inputs also select macOS |
| `Tests/macos-scripts/**` | Packaging, signing and compatibility tests on macOS |
| `VERSION`, licenses, shared release scripts | Both platforms and packaging/script checks |
| `flutter_studio/**` | Prototype only. No test or build selection, including mixed changes. |
| General documentation | No platform tests or builds; active product-policy docs still run script checks |

The product identity guard always runs on Linux. Native tests run the complete
affected platform suite: there is no reliable source-to-individual-test dependency
map. macOS tests remain serial and require the final Swift Testing report.

Windows runs both hook lifecycle scenarios in the regular Live suite.
Windows CI packaging waits for the separate Windows test job, then uses
`-Development -SkipTests`. Signed packaging rejects `-SkipTests`; automatic previews can reuse test results as described below. CPU and Unicode checks still run on the actual
packaged Windows runtime. Each selected build uploads its own artifacts. The
combined manifest check runs only when both platform builds ran successfully;
ordinary CI does not publish releases.

## Integration checks

`CI result` fails on failed or cancelled dependencies. For same-repository
PRs it also posts `Verbemo integration` on the head SHA with the tested tree
and a link to the run. Only the result job can write statuses in CI. It has
no checkout and does not execute PR code. Manual CI still selects all checks.

On a master push, `recheck.yml` compares the changed areas with each open
PR's changes since its merge base. Audio, recording, import and transcription
share an area. Appearance and landing changes are separate. General changes
use the platform and script consumers conservatively. This is path-based,
not a call graph. A match marks the PR pending and runs read-only jobs on
the pinned merge SHA after checking both parents. No contributor branch
is rewritten. Resolve conflicts or update the PR if GitHub cannot supply a
current merge ref. Forks use regular GitHub PR approval and push validation.

After rollout, require the **Verbemo integration** status for internal PRs
in the master ruleset to enforce the pending state. Workflow files alone
cannot enable this setting. Do not require this status globally for forks
without a separate trusted reporting route. Keep the release bot's ability
to push metadata commits. Strict up-to-date checks would force unrelated
PRs to update too.

## Release gate

A push skips CI only for a unique merged PR with a successful run and an
identical tested Git tree. Missing evidence, mixed history, most multi-commit
rebases, and even unrelated intervening changes that alter the tree fall back
to validation. Flutter-only pushes do not request releases. Automatic previews
reuse successful validation only when the new version commit has the event SHA
as parent and changes only version metadata. Both packages are always built
from that version commit. Manual releases retain full tests.
