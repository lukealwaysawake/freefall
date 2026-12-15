import CryptoKit
import Darwin
import Foundation

/// Mutual proof between the app and its brain, so neither a process squatting
/// on the brain port nor a stray client is trusted.
///
/// 1. client -> `session.create` with `auth.nonce` (random, no secret)
/// 2. brain  -> `session.challenge` {nonce, proof = HMAC(token, brain|cN|bN)}
/// 3. client checks the proof, then -> `session.auth` {proof = HMAC(token, client|cN|bN)}
/// 4. brain  -> `session.created`; only now do frames, audio and commands flow.
///
/// The token never crosses the socket. The app hands a fresh one to the brain
/// it starts (environment of that child only); a brain started by hand writes
/// its own to ~/.freefall/brain-<port>.token (0600 in a 0700 folder).
public enum BrainAuth {
    public static let envName = "FREEFALL_BRAIN_TOKEN"

    public static func randomHex(bytes: Int = 32) -> String {
        var g = SystemRandomNumberGenerator()  // arc4random: cryptographically secure on Apple platforms
        return (0..<bytes).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    public static func isValid(token: String) -> Bool {
        (32...256).contains(token.count) && token.allSatisfy { $0.isASCII && !$0.isWhitespace && ($0.asciiValue ?? 0) >= 0x21 && ($0.asciiValue ?? 0) < 0x7f }
    }

    public static func isValid(nonce: String) -> Bool {
        (32...128).contains(nonce.count) && nonce.allSatisfy { "0123456789abcdef".contains($0) }
    }

    /// HMAC-SHA256 over both nonces, hex. `role` is "brain" or "client".
    public static func proof(token: String, role: String, clientNonce: String, brainNonce: String) -> String {
        let key = SymmetricKey(data: Data(token.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data("freefall-\(role)\n\(clientNonce)\n\(brainNonce)".utf8), using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    /// Constant-time comparison of two proofs.
    public static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    public static func tokenURL(port: Int, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".freefall/brain-\(port).token")
    }

    /// The token a brain on `port` wrote, if the file and its folder are
    /// private to this user. A file anyone else could have written is ignored.
    public static func readToken(port: Int, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let url = tokenURL(port: port, home: home)
        guard ownerOnly(url.deletingLastPathComponent().path, mask: 0o077),
              ownerOnly(url.path, mask: 0o077),
              let d = try? Data(contentsOf: url), d.count <= 256 else { return nil }
        let t = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return isValid(token: t) ? t : nil
    }

    /// True when `path` exists (not a symlink), belongs to this user, and has
    /// none of the `mask` permission bits.
    public static func ownerOnly(_ path: String, mask: mode_t) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else { return false }
        return st.st_uid == getuid() && (st.st_mode & mask) == 0
    }
}
