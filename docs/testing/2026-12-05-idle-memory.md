# macOS idle memory: autoreleased file buffers

## Scope and cause

Baseline: Verbemo 0.29.2 (802), source `7050662`. A running user instance
had a 1.1 GiB physical footprint (1.4 GiB peak). `heap -s` attributed
965,435,360 bytes to `NSConcreteData (Bytes Storage)`. `leaks
--autoreleasePools --noContent` reported 679.1 MiB held exclusively by
pools and their content blocks; this is a subset, not additional memory.
A reverse reference trace confirmed a 1 MiB buffer retained by the main
thread's autorelease pool.

`SetupForm.refreshDiarization` calls `DiarizationModelStore.isReady` for
all model cards. SHA256 verification reads Foundation `FileHandle` chunks.
Swift variable lifetime alone does not drain their autoreleased NSData
storage. Work performed before `NSApplication.run` can therefore retain
multiple complete passes through model files throughout idle operation.

The fix drains a pool for each chunk in diarization model verification,
ordinary model verification and diarization audio-file hashing. Full size
and SHA256 verification remains intact. No model cache policy, UI behavior,
recording, Windows source or persisted data format changes.

## Automated regression

`FileBufferMemoryTests` measures live malloc bytes inside an outer pool
that deliberately remains alive across the operation and measurement.
It uses isolated sparse files, no real recordings or model download.
Run serially with `swift test --no-parallel`.

Before the fix, both tests failed the 8 MiB retained-memory limit:

- 32 MiB audio hash: 33,573,616 bytes retained, with the expected SHA256.
- Corrupt 107,012,128-byte Nemotron weights: 107,029,024 bytes retained;
  readiness correctly rejected the file.

After the fix, both pass. The model fixture follows the pinned manifest's
path and size to prevent a rename from silently bypassing the actual read.
The targeted run (memory, verified model store and diarization model tests)
passed 24 tests across 4 suites. Existing verification tests continue to
cover download sharing, cancellation, interrupted downloads and resumption.

The complete macOS run passed **1,555 tests across 214 suites** (237 seconds).
Opt-in audio/gallery tests remained skipped. The full product-independence
guard also passed.

## Running application comparison

An isolated copy of the installed app used a separate bundle identifier
and `CFFIXED_USER_HOME`, disabled automatic recording/live transcription/
final transcription/summary/MCP, an empty recording library, and one sparse
corrupt Nemotron model fixture of 107,012,128 bytes. No user settings,
recordings or installed app were modified. Both copies used the same
fixture home. Each was terminated normally after measurement.

| Application | Physical footprint | Peak |
| --- | ---: | ---: |
| Published 0.29.2 binary, copied/ad-hoc signed | 925.8 MiB | 987.3 MiB |
| Fixed local debug binary in equivalent bundle, 23 seconds after launch | 50.3 MiB | 51.9 MiB |
| Same fixed process, 98 seconds after launch | 50.4 MiB | 51.9 MiB |

Measured with `vmmap -summary` on Apple Silicon, macOS 26.7.3, Swift 6.4.2.
The comparison establishes removal of retained file buffers on this startup
path. It does not promise a universal 50 MiB budget: real meeting libraries,
loaded recognition models and active audio processing have their own costs.
Baseline is a release binary and the local fixed binary is debug; exact
published Preview acceptance is reported separately after publication.

## Boundaries

No real-audio, Windows GUI, Intel hardware or signed/notarized stable
acceptance is claimed. Windows source is unchanged; common release CI still
builds and tests both platforms from the same version commit. Other file
copy/import paths are outside this focused model-readiness fix.
