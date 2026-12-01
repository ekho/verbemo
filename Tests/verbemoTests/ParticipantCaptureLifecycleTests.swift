import AVFoundation
import CallIntegrations
import Foundation
import Testing
@testable import verbemo

actor FakeCallAudioCapture: CallAudioCapture {
    nonisolated let events: AsyncThrowingStream<CallAudioEvent, Error>
    nonisolated let continuation: AsyncThrowingStream<CallAudioEvent, Error>.Continuation
    let error: CallAudioFailure?
    let stopGate: Gate?
    let startGate: Gate?
    let clockOrigin: Date?
    private(set) var starts = 0
    private(set) var stops = 0
    init(error: CallAudioFailure? = nil, stopGate: Gate? = nil, startGate: Gate? = nil, clockOrigin: Date? = nil) {
        let pair = AsyncThrowingStream<CallAudioEvent, Error>.makeStream()
        events = pair.stream; continuation = pair.continuation
        self.error = error; self.stopGate = stopGate
        self.startGate = startGate; self.clockOrigin = clockOrigin
    }
    func start() async throws { starts += 1; await startGate?.pass(); if let error { throw error } }
    func stop() async {
        guard stops == 0 else { return }
        stops += 1
        await stopGate?.pass()
        continuation.finish()
    }
}

@MainActor
struct ParticipantCaptureLifecycleTests {
    @Test func capturedTracksDisappearDuringFallbackPreparationWithoutLiveTranscription() async throws {
        let root = try ParticipantAudioRecorderTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let stopped = Gate(), ready = Gate()
        let capture = FakeCallAudioCapture(stopGate: stopped, startGate: ready)
        let session = try RecordingSession(root: root, mic: FakeMicRecorder(), system: FakeSystemRecorder())
        try session.start(callAudio: { capture }, fallbackPermission: { true })
        #expect(session.captureSource == .preparing)
        #expect(session.capturedParticipantTracks.isEmpty)
        ready.open()
        try await wait { session.captureSource == .direct }
        capture.continuation.yield(.track(ParticipantAudioRecorderTests.descriptor()))
        try await wait { session.participantSnapshot?.tracks.count == 1 }
        #expect(session.capturedParticipantTracks.isEmpty)
        capture.continuation.yield(.audio(.init(trackID: "p1", generation: 1, frameStart: 0,
            sampleRate: 48000, samples: [0.5])))
        try await wait { session.capturedParticipantTracks.count == 1 }
        capture.continuation.finish(throwing: CallAudioFailure.timedOut)
        try await wait { session.captureSource == .preparing }
        #expect(session.sourceError != nil)
        #expect(session.capturedParticipantTracks.isEmpty)
        stopped.open()
        try await wait { session.captureSource == .fallback }
        #expect(session.capturedParticipantTracks.isEmpty)
        session.pause()
        session.resume()
        session.stop(); await session.finishCapture()
        let meta = try SessionMeta.read(from: session.dir)
        #expect(meta.callAudio?.tracks.count == 1)
        let track = try #require(meta.tracks.first { $0.participant != nil })
        #expect(try AVAudioFile(forReading: session.dir.appendingPathComponent(track.file)).length == 1)
    }

    @Test func pauseCompletedDuringPreparationRedactsQueuedAudio() async throws {
        let root = try ParticipantAudioRecorderTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try RecordingSession(root: root, mic: FakeMicRecorder(), system: FakeSystemRecorder())
        let ready = Gate(), origin = session.startedAt
        let capture = FakeCallAudioCapture(startGate: ready, clockOrigin: origin)
        try session.start(callAudio: { capture }, fallbackPermission: { false })
        session.pause()
        let frame = Int64(Date().timeIntervalSince(origin) * 48000) + 480
        capture.continuation.yield(.track(ParticipantAudioRecorderTests.descriptor()))
        capture.continuation.yield(.audio(.init(trackID: "p1", generation: 1, frameStart: frame,
            sampleRate: 48000, samples: Array(repeating: 0.5, count: 200))))
        try await Task.sleep(for: .milliseconds(30))
        session.resume()
        ready.open()
        try await wait { session.participantSnapshot?.offsets.values.first.map { $0 > 0 } == true }
        session.stop(); await session.finishCapture()
        let meta = try SessionMeta.read(from: session.dir)
        let track = try #require(meta.tracks.first)
        let file = try AVAudioFile(forReading: session.dir.appendingPathComponent(track.file))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 200))
        try file.read(into: buffer)
        #expect(buffer.frameLength == 200)
        #expect(Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: 200)).allSatisfy { $0 == 0 })
    }

    @Test func queuedLiveStartKeepsParticipantModeWhenCaptureBecomesDirect() async throws {
        let root = try ParticipantAudioRecorderTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try RecordingSession(root: root, mic: FakeMicRecorder(), system: FakeSystemRecorder())
        let capture = FakeCallAudioCapture(), transitions = LiveTranscriptionTransitions()
        let retiring = Gate(), retired = Gate()
        transitions.append { retiring.open(); await retired.pass() }
        await retiring.pass()
        try session.start(callAudio: { capture }, fallbackPermission: { false })
        #expect(session.captureSource == .preparing)
        var participants = false
        let begin = transitions.append { participants = session.captureSource.usesParticipantAudio }
        try await wait { session.captureSource == .direct }
        retired.open()
        await begin.value
        session.stop(); await session.finishCapture()
        #expect(participants)
    }

    private func wait(attempts: Int = 200, _ condition: () -> Bool) async throws {
        for _ in 0..<attempts {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition(), "Capture transition did not complete")
    }

    @Test func directCaptureNeedsNoDevicePermissionAndMuteDoesNotFallback() async throws {
        let root = try ParticipantAudioRecorderTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let mic = FakeMicRecorder(), system = FakeSystemRecorder(), capture = FakeCallAudioCapture()
        let session = try RecordingSession(root: root, mic: mic, system: system)
        try session.start(callAudio: { capture }, fallbackPermission: { false })
        try await wait { session.captureSource == .direct }
        capture.continuation.yield(.track(ParticipantAudioRecorderTests.descriptor()))
        capture.continuation.yield(.audio(.init(trackID: "p1", generation: 1, frameStart: 0, sampleRate: 48000, samples: [0, 0])))
        capture.continuation.yield(.heartbeat(frame: 48000, sampleRate: 48000))
        try await wait { session.participantSnapshot?.tracks.count == 1 }
        #expect(!mic.started && !system.started)
        #expect(session.captureSource == .direct)
        session.stop()
        await session.finishCapture()
        let meta = try SessionMeta.read(from: session.dir)
        #expect(meta.tracks.count == 1)
        #expect(meta.tracks.allSatisfy { $0.participant != nil })
        #expect(await capture.stops == 1)
    }

    @Test func failedSetupFallsBackAndIgnoresKTalkMute() async throws {
        let root = try ParticipantAudioRecorderTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let mic = FakeMicRecorder(), system = FakeSystemRecorder(), capture = FakeCallAudioCapture(error: .unavailable)
        let observation = CallIntegrationRecordingTests().observation(muted: true)
        var context = MeetingContext(); context.applyCall(observation)
        let session = try RecordingSession(root: root, context: context, mic: mic, system: system)
        try session.start(callAudio: { capture }, fallbackPermission: { true })
        try await wait { session.captureSource == .fallback }
        #expect(mic.started && system.started)
        #expect(mic.startCount == 1 && system.startCount == 1)
        #expect(mic.privacyGate == nil)
        session.updateCallObservation([observation])
        session.pause(); session.resume()
        #expect(!mic.isMuted && mic.privacyGate == nil)
        session.stop(); await session.finishCapture()
        #expect(try SessionMeta.read(from: session.dir).callAudio?.periods.last?.mode == .fallback)
    }

    @Test(arguments: [RecordingSession.Trigger.manual, .micActivity])
    func lossPreservesDirectTracksAndPauseThroughFallback(trigger: RecordingSession.Trigger) async throws {
        let root = try ParticipantAudioRecorderTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let mic = FakeMicRecorder(), system = FakeSystemRecorder(), capture = FakeCallAudioCapture()
        let reading = CallIntegrationRecordingTests()
        var context = MeetingContext()
        context.applyCall(reading.observation())
        let session = try RecordingSession(root: root, context: context, trigger: trigger, mic: mic, system: system)
        try session.start(callAudio: { capture }, fallbackPermission: { true })
        try await wait { session.captureSource == .direct }
        capture.continuation.yield(.track(ParticipantAudioRecorderTests.descriptor()))
        capture.continuation.yield(.audio(.init(trackID: "p1", generation: 1, frameStart: 0, sampleRate: 48000, samples: [0.5])))
        try await wait { session.participantSnapshot?.tracks.count == 1 }
        session.pause()
        capture.continuation.finish(throwing: CallAudioFailure.timedOut)
        session.updateCallObservation([reading.observation(.unknown)])
        try await wait(attempts: 600) { session.captureSource == .fallback }
        #expect(mic.isMuted && system.isMuted)
        #expect(mic.privacyGate == nil)
        session.stop(); await session.finishCapture()
        let meta = try SessionMeta.read(from: session.dir)
        #expect(meta.tracks.count == 3)
        #expect(meta.callAudio?.periods.map(\.mode) == [.direct, .fallback])
        #expect(await capture.starts == 1)
    }

    @Test func closedCallSocketDoesNotOpenDevicesWhenCallExitArrivesNext() async throws {
        let root = try ParticipantAudioRecorderTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let mic = FakeMicRecorder(), system = FakeSystemRecorder(), capture = FakeCallAudioCapture()
        let reading = CallIntegrationRecordingTests()
        var context = MeetingContext()
        context.applyCall(reading.observation())
        let session = try RecordingSession(root: root, context: context, trigger: .micActivity, mic: mic, system: system)
        try session.start(callAudio: { capture }, fallbackPermission: { true })
        try await wait { session.captureSource == .direct }
        capture.continuation.yield(.track(ParticipantAudioRecorderTests.descriptor()))
        try await wait { session.participantSnapshot?.tracks.count == 1 }

        capture.continuation.finish(throwing: POSIXError(.ENOTCONN))
        try await wait { session.captureSource != .direct }
        // The call monitor is independent of the audio socket and can report
        // the closed room on its next poll.
        try await Task.sleep(for: .milliseconds(50))
        session.updateCallObservation([reading.observation(.idle)])
        try await wait { session.captureSource == .ended || session.captureSource == .fallback }
        #expect(session.captureSource == .ended)
        #expect(mic.startCount == 0 && system.startCount == 0)
        session.stop(reason: "call-ended-confirmed")
        await session.finishCapture()
        let meta = try SessionMeta.read(from: session.dir)
        #expect(meta.callAudio?.periods.map(\.mode) == [.direct])
        #expect(meta.tracks.count == 1)
    }

    @Test func stopWhilePreparingOrClosingDoesNotStartFallback() async throws {
        let root = try ParticipantAudioRecorderTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let entered = Gate(), release = Gate(), capture = FakeCallAudioCapture()
        let mic = FakeMicRecorder(), system = FakeSystemRecorder()
        let session = try RecordingSession(root: root, mic: mic, system: system)
        try session.start(callAudio: { entered.open(); await release.pass(); return capture }, fallbackPermission: { true })
        await entered.pass()
        session.stop()
        release.open()
        await session.finishCapture()
        #expect(await capture.starts == 0)
        #expect(await capture.stops == 1)
        #expect(!mic.started && !system.started)

        let stopGate = Gate(), nextCapture = FakeCallAudioCapture(stopGate: stopGate)
        let next = try RecordingSession(root: root, mic: mic, system: system)
        try next.start(callAudio: { nextCapture }, fallbackPermission: { true })
        try await wait { next.captureSource == .direct }
        nextCapture.continuation.finish(throwing: CallAudioFailure.unavailable)
        for _ in 0..<200 where await nextCapture.stops == 0 { try await Task.sleep(for: .milliseconds(5)) }
        next.stop()
        stopGate.open()
        await next.finishCapture()
        #expect(!mic.started && !system.started)
    }

    @Test func callExitDoesNotFallbackAndDeniedFallbackKeepsPartialAudio() async throws {
        let root = try ParticipantAudioRecorderTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for ended in [true, false] {
            let capture = FakeCallAudioCapture(), mic = FakeMicRecorder(), system = FakeSystemRecorder()
            let session = try RecordingSession(root: root, mic: mic, system: system)
            try session.start(callAudio: { capture }, fallbackPermission: { false })
            try await wait { session.captureSource == .direct }
            capture.continuation.yield(.track(ParticipantAudioRecorderTests.descriptor()))
            try await wait { session.participantSnapshot?.tracks.count == 1 }
            if ended { capture.continuation.yield(.ended); capture.continuation.finish() }
            else { capture.continuation.finish(throwing: CallAudioFailure.unavailable) }
            try await wait { session.captureSource == (ended ? .ended : .failed) }
            #expect(!mic.started && !system.started)
            session.stop(); await session.finishCapture()
            #expect(try SessionMeta.read(from: session.dir).tracks.count == 1)
        }
    }
    @Test func fallbackDeviceFailurePreservesParticipantFilesAndStopsBothDevices() async throws {
        let root = try ParticipantAudioRecorderTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let capture = FakeCallAudioCapture(), mic = FakeMicRecorder(), system = FakeSystemRecorder()
        mic.startError = RefusedToStart()
        let session = try RecordingSession(root: root, mic: mic, system: system)
        try session.start(callAudio: { capture }, fallbackPermission: { true })
        try await wait { session.captureSource == .direct }
        capture.continuation.yield(.track(ParticipantAudioRecorderTests.descriptor()))
        capture.continuation.yield(.audio(.init(trackID: "p1", generation: 1, frameStart: 4800, sampleRate: 48000, samples: [0.5])))
        try await wait { session.participantSnapshot?.offsets.values.first.map { $0 >= 100 } == true }
        capture.continuation.finish(throwing: CallAudioFailure.timedOut)
        try await wait { session.captureSource == .failed }
        #expect(system.stopped)
        session.stop(); await session.finishCapture()
        let meta = try SessionMeta.read(from: session.dir)
        let saved = try #require(meta.tracks.first(where: { $0.participant != nil }))
        #expect(FileManager.default.fileExists(atPath: session.dir.appendingPathComponent(saved.file).path))
        let json = try #require(SessionState.read(session.dir))
        #expect(json["capture_failure"] as? String != nil)
        #expect(mic.startCount == 1 && system.startCount == 1)
    }

    @Test func onlyAFreshUniqueApplicationCallCanBypassDevicePermissions() {
        let observed = CallIntegrationRecordingTests().observation()
        #expect(CallIntegrationMonitor.directCandidate(in: [observed]) == observed)
        #expect(CallIntegrationMonitor.directCandidate(in: [observed, observed]) == nil)
        #expect(CallIntegrationMonitor.directCandidate(in: [observed], now: observed.observedAt.addingTimeInterval(6)) == nil)
        var accessibility = observed; accessibility.source = .accessibility
        #expect(CallIntegrationMonitor.directCandidate(in: [accessibility]) == nil)
        var access = ActivityAccess(microphone: .denied, systemAudio: nil, calendar: nil, directCallReady: true)
        #expect(access.ready && access.automaticBlockReason == nil)
        access.directCallReady = false
        #expect(!access.ready && access.automaticBlockReason != nil)
    }

}
