import Darwin
import Foundation
import Testing

@testable import verbemo

@Suite(.serialized)
@MainActor
struct FileBufferMemoryTests {
    // Measure live malloc bytes, not RSS: the allocator may keep freed pages.
    // The outer pool deliberately remains alive across the assertion, like
    // startup work performed before NSApplication.run().
    private func retainedBytes(_ work: () throws -> Void) rethrows -> Int {
        try autoreleasepool {
            var before = malloc_statistics_t()
            malloc_zone_statistics(nil, &before)
            try work()
            var after = malloc_statistics_t()
            malloc_zone_statistics(nil, &after)
            return Int(after.size_in_use) - Int(before.size_in_use)
        }
    }

    private func fixture(bytes: Int, path: String = "audio.bin") throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("verbemo-memory-\(UUID().uuidString)")
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(bytes))
        return (root, file)
    }

    @Test("Audio hashing releases chunks before the caller's autorelease pool drains")
    func audioHashMemory() throws {
        let (root, file) = try fixture(bytes: 32 * 1_048_576)
        defer { try? FileManager.default.removeItem(at: root) }
        let retained = try retainedBytes {
            let digest = try DiarizationArtifacts.fileHash(file)
            #expect(digest == "83ee47245398adee79bd9c0a8bc57b821e92aba10f5f9ade8a5d1fae4d8c4302")
        }
        #expect(retained < 8 * 1_048_576, "Hashing retained \(retained) bytes")
    }

    @Test("Model readiness rejects corrupt weights without retaining a model-sized buffer")
    func modelReadinessMemory() throws {
        // Follow the pinned manifest so a renamed asset cannot turn this into
        // a missing-file test that never reads the fixture.
        let asset = try #require(DiarizationModelStore.assets(for: .nemotron3).first)
        let (root, _) = try fixture(bytes: asset.size, path: asset.path)
        defer { try? FileManager.default.removeItem(at: root) }
        let retained = retainedBytes {
            #expect(!DiarizationModelStore.isReady(at: root, model: .nemotron3))
        }
        #expect(retained < 8 * 1_048_576, "Readiness retained \(retained) bytes")
    }
}
