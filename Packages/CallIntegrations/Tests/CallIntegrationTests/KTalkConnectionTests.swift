import Testing
@testable import KTalkIntegration

struct KTalkConnectionTests {
    @Test func listenerMustBelongExclusivelyToKTalkOnLoopback() {
        func check(_ output: String, _ exit: Int32 = 0) -> KTalkConnection {
            KTalkListener.classify(output: output, exit: exit, installed: true, pids: [42])
        }
        #expect(check("p42\nn127.0.0.1:9333\n") == .connected)
        #expect(check("p42\nn*:9333\n") == .portConflict)
        #expect(check("p42\nn127.0.0.1:9333\np88\nn127.0.0.1:9333\n") == .portConflict)
        #expect(check("", 1) == .portClosed)
        #expect(check("", 2) == .inspectionFailed)
        #expect(KTalkListener.classify(output: "", exit: 1, installed: true, pids: []) == .notRunning)
    }
}
