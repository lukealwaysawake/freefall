import Darwin
import Foundation
import Testing
@testable import FreefallCore

@Suite struct BrainAuthTests {
    static let token = String(repeating: "t", count: 64)
    static let cN = String(repeating: "a", count: 64)
    static let bN = String(repeating: "b", count: 64)

    /// Same vectors as freefall.server.proof (Python), so the two halves agree.
    @Test func proofsMatchThePythonBrain() {
        #expect(BrainAuth.proof(token: Self.token, role: "brain", clientNonce: Self.cN, brainNonce: Self.bN)
            == "8fba8d55a30f6053a0fa0ee8ad7729313a2bb80f12342ba199a1a1cfdc106ffc")
        #expect(BrainAuth.proof(token: Self.token, role: "client", clientNonce: Self.cN, brainNonce: Self.bN)
            == "ff6cd40f6bfe75f2ec086de093e447c80b9986ad1a92377b5f704b6f6f672f41")
        let other = String(repeating: "x", count: 64)
        #expect(BrainAuth.proof(token: other, role: "brain", clientNonce: Self.cN, brainNonce: Self.bN)
            != BrainAuth.proof(token: Self.token, role: "brain", clientNonce: Self.cN, brainNonce: Self.bN))
    }

    @Test func tokensAndNonces() {
        let a = BrainAuth.randomHex(), b = BrainAuth.randomHex()
        #expect(a != b && a.count == 64 && BrainAuth.isValid(token: a) && BrainAuth.isValid(nonce: a))
        #expect(!BrainAuth.isValid(token: "short"))
        #expect(!BrainAuth.isValid(token: String(repeating: "a", count: 40) + " x"))
        #expect(!BrainAuth.isValid(nonce: String(repeating: "Z", count: 64)))
        #expect(BrainAuth.same("abc", "abc") && !BrainAuth.same("abc", "abd") && !BrainAuth.same("abc", "abcd"))
    }

    @Test func tokenFileMustBePrivate() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("ff-auth-\(UUID().uuidString)")
        let dir = home.appendingPathComponent(".freefall")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home) }
        let url = BrainAuth.tokenURL(port: 8765, home: home)
        try Data((Self.token + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(BrainAuth.readToken(port: 8765, home: home) == Self.token)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        #expect(BrainAuth.readToken(port: 8765, home: home) == nil)  // readable by others: not trusted
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        #expect(BrainAuth.readToken(port: 8765, home: home) == nil)  // shared folder: not trusted
        #expect(BrainAuth.readToken(port: 9999, home: home) == nil)
    }

    @Test func sessionTokenPrefersOwnBrain() {
        #expect(BrainLaunch.sessionToken(own: "mine", brainURL: "ws://127.0.0.1:8765/v1/session", read: { _ in "file" }) == "mine")
        #expect(BrainLaunch.sessionToken(own: nil, brainURL: "ws://127.0.0.1:9000/v1/session", read: { $0 == 9000 ? "file" : nil }) == "file")
        #expect(BrainLaunch.sessionToken(own: nil, brainURL: "ws://127.0.0.1:99999/v1/session", read: { _ in "file" }) == nil)
    }

    @Test func childEnvironmentCarriesTokenButNotInterpreterOverrides() {
        let env = BrainLaunch.childEnvironment(
            base: ["PATH": "/usr/bin", "PYTHONPATH": "/tmp/evil", "PYTHONSTARTUP": "/tmp/x.py",
                   "DYLD_INSERT_LIBRARIES": "/tmp/x.dylib", BrainAuth.envName: "stale"],
            keys: [:], token: Self.token)
        #expect(env["PYTHONPATH"] == nil && env["PYTHONSTARTUP"] == nil && env["DYLD_INSERT_LIBRARIES"] == nil)
        #expect(env[BrainAuth.envName] == Self.token && env["PYTHONUNBUFFERED"] == "1" && env["PATH"] == "/usr/bin")
        #expect(BrainLaunch.childEnvironment(base: [BrainAuth.envName: "stale"], keys: [:])[BrainAuth.envName] == nil)
    }

    @Test func localEndpointIsOneFamilyAndValidPort() {
        #expect(BrainLaunch.localEndpoint("ws://[::1]:8765/v1/session")?.host == "127.0.0.1")
        #expect(BrainLaunch.localEndpoint("ws://localhost:8765/v1/session")?.host == "127.0.0.1")
        #expect(BrainLaunch.localEndpoint("ws://127.0.0.1:70000/v1/session") == nil)
        #expect(BrainLaunch.localEndpoint("ws://10.0.0.2:8765/v1/session") == nil)
    }
}
