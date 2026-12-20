import CommonCrypto
import CryptoKit
import Foundation
import os

nonisolated enum TapoCameraError: Error, Equatable, DeviceIssueDescribing {
    /// Wrong TP-Link password, or the camera locked sign-in for a while after too many tries.
    case loginRejected
    case deviceError(code: Int)
    case badResponse
    case cipherFailure

    var deviceIssue: DeviceIssue { self == .loginRejected ? .credentialsRejected : .noResponse }
}

/// The camera's own HTTPS API on port 443, for what ONVIF doesn't cover (privacy mode).
/// The camera signs in its "admin" user with the TP-Link account password, then wraps every request in AES-CBC
/// ("securePassthrough"). Reverse-engineered (see pytapo); firmware updates can change it.
actor TapoCameraControl {
    private let host: String
    private let password: String
    private let session: URLSession
    private var keys: TapoCameraKeys?
    private var stok: String?
    /// After a refused sign-in, stop trying: the camera locks the account for a while after repeated failures.
    private var isRejected = false

    init(host: String, password: String) {
        self.host = host
        self.password = password
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration, delegate: LocalBridgeTrustDelegate(host: host), delegateQueue: nil)
    }

    nonisolated func close() {
        session.invalidateAndCancel()
    }

    /// True while privacy mode covers the lens.
    func isPrivacyOn() async throws -> Bool {
        let result = try await execute("getLensMaskConfig", params: ["lens_mask": ["name": ["lens_mask_info"]]])
        guard let info = (result["lens_mask"] as? [String: Any])?["lens_mask_info"] as? [String: Any] else { throw TapoCameraError.badResponse }
        return info["enabled"] as? String == "on"
    }

    func setPrivacy(_ isOn: Bool) async throws {
        _ = try await execute("setLensMaskConfig", params: ["lens_mask": ["lens_mask_info": ["enabled": isOn ? "on" : "off"]]])
    }

    /// One method in a `multipleRequest`, as the Tapo app sends it; signs in again once if the session expired.
    private func execute(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        let request: [String: Any] = ["method": "multipleRequest", "params": ["requests": [["method": method, "params": params]]]]
        do {
            return try TapoCameraMessage.firstResult(of: try await send(request))
        } catch TapoCameraError.deviceError(code: -40401) {
            stok = nil
            return try TapoCameraMessage.firstResult(of: try await send(request))
        }
    }

    private func send(_ request: [String: Any]) async throws -> [String: Any] {
        if stok == nil { try await login() }
        guard let stok, let url = URL(string: "https://\(host)/stok=\(stok)/ds") else { throw TapoCameraError.badResponse }
        let plain = try JSONSerialization.data(withJSONObject: request)
        guard var keys else {
            return try TapoCameraMessage.checked(try await post(url, body: plain))
        }
        let wrapped = try JSONSerialization.data(withJSONObject: [
            "method": "securePassthrough",
            "params": ["request": try keys.encrypt(plain).base64EncodedString()],
        ])
        let headers = ["Seq": String(keys.sequence), "Tapo_tag": keys.tag(for: wrapped)]
        keys.sequence += 1
        self.keys = keys
        let reply = try TapoCameraMessage.checked(try await post(url, body: wrapped, headers: headers))
        guard let encrypted = (reply["result"] as? [String: Any])?["response"] as? String, let data = Data(base64Encoded: encrypted) else {
            throw TapoCameraError.badResponse
        }
        return try TapoCameraMessage.checked(try TapoCameraMessage.object(try keys.decrypt(data)))
    }

    private func login() async throws {
        guard !isRejected else { throw TapoCameraError.loginRejected }
        guard let url = URL(string: "https://\(host)") else { throw TapoCameraError.badResponse }
        let cnonce = TapoCameraKeys.newNonce()
        let first = try await post(url, body: TapoCameraMessage.json(["method": "login", "params": ["cnonce": cnonce, "encrypt_type": "3", "username": "admin"]]))
        do {
            if let data = (first["result"] as? [String: Any])?["data"] as? [String: Any],
               let nonce = data["nonce"] as? String, let confirm = data["device_confirm"] as? String {
                guard let hashed = TapoCameraKeys.hashedPassword(password, cnonce: cnonce, nonce: nonce, deviceConfirm: confirm) else {
                    throw TapoCameraError.loginRejected
                }
                let digest = TapoCameraKeys.digestPassword(hashed: hashed, cnonce: cnonce, nonce: nonce)
                let reply = try TapoCameraMessage.checked(try await post(url, body: TapoCameraMessage.json(["method": "login", "params": [
                    "cnonce": cnonce, "encrypt_type": "3", "digest_passwd": digest, "username": "admin",
                ]])))
                guard let result = reply["result"] as? [String: Any], let token = result["stok"] as? String, let sequence = result["start_seq"] as? Int else {
                    throw TapoCameraError.badResponse
                }
                keys = TapoCameraKeys(hashedPassword: hashed, cnonce: cnonce, nonce: nonce, sequence: sequence)
                stok = token
            } else {
                // Older firmware: a plain MD5 of the password, no encryption.
                let reply = try TapoCameraMessage.checked(try await post(url, body: TapoCameraMessage.json(["method": "login", "params": [
                    "hashed": true, "password": TapoCameraKeys.md5(password), "username": "admin",
                ]])))
                guard let token = (reply["result"] as? [String: Any])?["stok"] as? String else { throw TapoCameraError.badResponse }
                keys = nil
                stok = token
            }
            Log.camera.info("Signed in to the camera at \(self.host, privacy: .public) (\(self.keys == nil ? "plain" : "secure", privacy: .public))")
        } catch let error as TapoCameraError where error == .loginRejected || TapoCameraMessage.isLoginFailure(error) {
            isRejected = true
            Log.camera.error("The camera at \(self.host, privacy: .public) refused the TP-Link password; privacy mode stays off-limits until it's added again")
            throw TapoCameraError.loginRejected
        }
    }

    private func post(_ url: URL, body: Data, headers: [String: String] = [:]) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("true", forHTTPHeaderField: "requestByApp")
        request.setValue("https://\(host)", forHTTPHeaderField: "Referer")
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        let (data, _) = try await session.data(for: request)
        return try TapoCameraMessage.object(data)
    }
}

/// Session keys and request signing for the camera's secure sign-in. Pure, so it's tested without a camera.
nonisolated struct TapoCameraKeys: Sendable {
    let hashedPassword: String
    let cnonce: String
    let key: Data
    let iv: Data
    var sequence: Int

    init(hashedPassword: String, cnonce: String, nonce: String, sequence: Int) {
        self.hashedPassword = hashedPassword
        self.cnonce = cnonce
        self.sequence = sequence
        let hashedKey = Self.sha256Hex(cnonce + hashedPassword + nonce)
        key = Data(SHA256.hash(data: Data(("lsk" + cnonce + nonce + hashedKey).utf8))).prefix(16)
        iv = Data(SHA256.hash(data: Data(("ivb" + cnonce + nonce + hashedKey).utf8))).prefix(16)
    }

    static func newNonce() -> String {
        (0..<8).map { _ in String(format: "%02X", UInt8.random(in: .min ... .max)) }.joined()
    }

    /// The camera proves it knows the password; its proof also tells which hash (SHA-256, or MD5 on older firmware) it keeps.
    static func hashedPassword(_ password: String, cnonce: String, nonce: String, deviceConfirm: String) -> String? {
        [sha256Hex(password), md5(password)].first { hashed in
            deviceConfirm == sha256Hex(cnonce + hashed + nonce) + nonce + cnonce
        }
    }

    static func digestPassword(hashed: String, cnonce: String, nonce: String) -> String {
        sha256Hex(hashed + cnonce + nonce) + cnonce + nonce
    }

    /// `Tapo_tag` header: SHA256(SHA256(hashed password + cnonce) + body + sequence), uppercase hex.
    func tag(for body: Data) -> String {
        let first = Self.sha256Hex(hashedPassword + cnonce)
        return Self.hex(SHA256.hash(data: Data(first.utf8) + body + Data(String(sequence).utf8)))
    }

    func encrypt(_ plaintext: Data) throws -> Data {
        try Self.aes(CCOperation(kCCEncrypt), plaintext, key: key, iv: iv)
    }

    func decrypt(_ ciphertext: Data) throws -> Data {
        try Self.aes(CCOperation(kCCDecrypt), ciphertext, key: key, iv: iv)
    }

    static func md5(_ text: String) -> String {
        hex(Insecure.MD5.hash(data: Data(text.utf8)))
    }

    static func sha256Hex(_ text: String) -> String {
        hex(SHA256.hash(data: Data(text.utf8)))
    }

    private static func hex<D: Digest>(_ digest: D) -> String {
        digest.map { String(format: "%02X", $0) }.joined()
    }

    private static func aes(_ operation: CCOperation, _ input: Data, key: Data, iv: Data) throws -> Data {
        var output = Data(count: input.count + kCCBlockSizeAES128)
        var written = 0
        let capacity = output.count
        let status = output.withUnsafeMutableBytes { out in
            input.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                            inBytes.baseAddress, input.count,
                            out.baseAddress, capacity, &written
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw TapoCameraError.cipherFailure }
        return output.prefix(written)
    }
}

nonisolated enum TapoCameraMessage {
    static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw TapoCameraError.badResponse }
        return object
    }

    static func checked(_ reply: [String: Any]) throws -> [String: Any] {
        let code = reply["error_code"] as? Int ?? 0
        guard code == 0 else { throw TapoCameraError.deviceError(code: code) }
        return reply
    }

    /// The result of the single request inside a `multipleRequest` reply.
    static func firstResult(of reply: [String: Any]) throws -> [String: Any] {
        guard let first = ((reply["result"] as? [String: Any])?["responses"] as? [[String: Any]])?.first else { throw TapoCameraError.badResponse }
        let code = first["error_code"] as? Int ?? 0
        guard code == 0 else { throw TapoCameraError.deviceError(code: code) }
        return first["result"] as? [String: Any] ?? [:]
    }

    /// -40401 is a bad password on sign-in; -40404 means the camera locked sign-in after too many tries.
    static func isLoginFailure(_ error: TapoCameraError) -> Bool {
        error == .deviceError(code: -40401) || error == .deviceError(code: -40404) || error == .deviceError(code: -40411)
    }
}

/// A Tapo camera answers an unsigned "login" on port 443 with a challenge (nonce, accepted encryptions), no credentials needed.
nonisolated enum TapoCameraProbe {
    static func probe(host: String, session: URLSession) async -> DiscoveredDevice? {
        guard let url = URL(string: "https://\(host)") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? TapoCameraMessage.json(["method": "login", "params": ["cnonce": TapoCameraKeys.newNonce(), "encrypt_type": "3", "username": "admin"]])
        guard let (data, _) = try? await session.data(for: request), isCameraChallenge(data) else { return nil }
        return DiscoveredDevice(kind: .tapoCamera, host: host, name: "Tapo Camera \(host)")
    }

    static func isCameraChallenge(_ body: Data) -> Bool {
        guard let reply = try? TapoCameraMessage.object(body), reply["error_code"] is Int,
              let data = (reply["result"] as? [String: Any])?["data"] as? [String: Any]
        else { return false }
        return data["nonce"] != nil || data["encrypt_type"] != nil
    }
}
