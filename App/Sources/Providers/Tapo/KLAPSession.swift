import CommonCrypto
import CryptoKit
import Foundation
import os

nonisolated enum KLAPError: Error, Equatable, DeviceIssueDescribing {
    case handshakeRejected
    case invalidHost
    case status(Int)
    case cipherFailure

    var deviceIssue: DeviceIssue { self == .handshakeRejected ? .credentialsRejected : .noResponse }
}

/// Key material derived from both seeds and the account hash (KLAP v2, current Tapo firmware).
nonisolated struct KLAPCipher: Sendable {
    let key: Data
    let ivPrefix: Data
    let signaturePrefix: Data
    private(set) var sequence: Int32

    init(localSeed: Data, remoteSeed: Data, authHash: Data) {
        let seeds = localSeed + remoteSeed + authHash
        key = Data(SHA256.hash(data: Data("lsk".utf8) + seeds)).prefix(16)
        let iv = Data(SHA256.hash(data: Data("iv".utf8) + seeds))
        ivPrefix = iv.prefix(12)
        sequence = iv.suffix(4).withUnsafeBytes { Int32(bigEndian: $0.loadUnaligned(as: Int32.self)) }
        signaturePrefix = Data(SHA256.hash(data: Data("ldk".utf8) + seeds)).prefix(28)
    }

    static func authHash(email: String, password: String) -> Data {
        Data(SHA256.hash(data: Data(Insecure.SHA1.hash(data: Data(email.utf8))) + Data(Insecure.SHA1.hash(data: Data(password.utf8)))))
    }

    /// Advances the sequence and returns `signature(32) + ciphertext`.
    mutating func encrypt(_ plaintext: Data) throws -> (body: Data, sequence: Int32) {
        sequence &+= 1
        let ciphertext = try Self.aes(CCOperation(kCCEncrypt), plaintext, key: key, iv: iv(for: sequence))
        let signature = Data(SHA256.hash(data: signaturePrefix + Self.bytes(sequence) + ciphertext))
        return (signature + ciphertext, sequence)
    }

    func decrypt(_ body: Data, sequence: Int32) throws -> Data {
        try Self.aes(CCOperation(kCCDecrypt), body.dropFirst(32), key: key, iv: iv(for: sequence))
    }

    private func iv(for sequence: Int32) -> Data {
        ivPrefix + Self.bytes(sequence)
    }

    private static func bytes(_ value: Int32) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    private static func aes(_ operation: CCOperation, _ input: Data, key: Data, iv: Data) throws -> Data {
        var output = Data(count: input.count + kCCBlockSizeAES128)
        var written = 0
        let outputCapacity = output.count
        let status = output.withUnsafeMutableBytes { out in
            input.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                            inBytes.baseAddress, input.count,
                            out.baseAddress, outputCapacity, &written
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw KLAPError.cipherFailure }
        return output.prefix(written)
    }
}

/// Local Tapo protocol over plain HTTP: handshake1/handshake2, then signed AES-CBC requests.
/// Reverse-engineered (see python-kasa); firmware updates can change it.
actor KLAPSession {
    private let host: String
    /// Accounts tried in order; the device's handshake reply says which one it holds.
    private let authHashes: [Data]
    private let session: URLSession
    private var cipher: KLAPCipher?
    private var cookie: String?
    /// The handshake under way, which concurrent calls wait for instead of starting their own:
    /// a second handshake would replace the session cookie the first one still needs.
    private var handshaking: Task<Void, any Error>?

    init(host: String, email: String, password: String) {
        self.init(host: host, accounts: [TapoAccount(email: email, password: password)])
    }

    init(host: String, accounts: [TapoAccount], timeout: TimeInterval = 5) {
        self.host = host
        self.authHashes = accounts.map { KLAPCipher.authHash(email: $0.email, password: $0.password) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = timeout
        self.session = URLSession(configuration: configuration)
    }

    /// A command already on its way still completes; the session goes once nothing uses it.
    nonisolated func close() {
        session.finishTasksAndInvalidate()
    }

    /// Sends one JSON request, re-handshaking once if the session expired.
    func call(_ payload: Data) async throws -> Data {
        do {
            return try await send(payload)
        } catch KLAPError.status(let code) where code == 401 || code == 403 {
            cipher = nil
            return try await send(payload)
        }
    }

    private func send(_ payload: Data) async throws -> Data {
        if cipher == nil { try await sharedHandshake() }
        guard var cipher else { throw KLAPError.handshakeRejected }
        let (body, sequence) = try cipher.encrypt(payload)
        self.cipher = cipher
        let data = try await post("/app/request?seq=\(sequence)", body: body)
        return try cipher.decrypt(data, sequence: sequence)
    }

    private func sharedHandshake() async throws {
        if let handshaking { return try await handshaking.value }
        let running = Task { try await self.handshake() }
        handshaking = running
        defer { handshaking = nil }
        try await running.value
    }

    private func handshake() async throws {
        cookie = nil
        let localSeed = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        let first = try await post("/app/handshake1", body: localSeed)
        guard first.count == 48 else {
            Log.tapo.error("Handshake 1 at \(self.host, privacy: .public): unexpected \(first.count)-byte reply")
            throw KLAPError.handshakeRejected
        }
        let remoteSeed = first.prefix(16)
        let serverHash = first.suffix(32)
        guard let authHash = authHashes.first(where: { Data(SHA256.hash(data: localSeed + remoteSeed + $0)) == serverHash }) else {
            Log.tapo.error("Handshake at \(self.host, privacy: .public) rejected: the TP-Link email or password doesn't match this device")
            throw KLAPError.handshakeRejected
        }
        _ = try await post("/app/handshake2", body: Data(SHA256.hash(data: remoteSeed + localSeed + authHash)))
        cipher = KLAPCipher(localSeed: localSeed, remoteSeed: Data(remoteSeed), authHash: authHash)
    }

    private func post(_ path: String, body: Data) async throws -> Data {
        guard let url = URL(string: "http://\(host)\(path)") else { throw KLAPError.invalidHost }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw KLAPError.status(0) }
        guard http.statusCode == 200 else { throw KLAPError.status(http.statusCode) }
        if let setCookie = http.value(forHTTPHeaderField: "Set-Cookie"),
           let session = setCookie.split(separator: ";").first(where: { $0.hasPrefix("TP_SESSIONID=") }) {
            cookie = String(session)
        }
        return data
    }
}

/// KLAP's first handshake answers any 16-byte seed with exactly 48 bytes (remote seed + hash), no credentials needed.
nonisolated enum TapoProbe {
    static func probe(host: String, session: URLSession) async -> DiscoveredDevice? {
        guard let url = URL(string: "http://\(host)/app/handshake1") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        guard let (data, response) = try? await session.data(for: request),
              isKLAPHandshake(status: (response as? HTTPURLResponse)?.statusCode, body: data)
        else { return nil }
        return DiscoveredDevice(kind: .tapo, host: host, name: "Tapo \(host)")
    }

    static func isKLAPHandshake(status: Int?, body: Data) -> Bool {
        status == 200 && body.count == 48
    }
}
