import CryptoKit
import Foundation
import Network

nonisolated enum RTSPError: Error, Equatable, DeviceIssueDescribing {
    /// The camera refused the camera-account login.
    case unauthorized
    case unsupportedCodec(String)
    case timedOut
    case closed
    case badResponse

    var deviceIssue: DeviceIssue { self == .unauthorized ? .credentialsRejected : .noResponse }
}

nonisolated struct RTSPResponse: Equatable, Sendable {
    struct Header: Equatable, Sendable {
        /// Lowercased.
        let name: String
        let value: String
    }

    let status: Int
    let headers: [Header]
    let body: Data

    func header(_ name: String) -> String? { values(name).first }

    func values(_ name: String) -> [String] {
        headers.filter { $0.name == name.lowercased() }.map(\.value)
    }

    /// Nil while the response is incomplete; `consumed` is how many bytes of `data` it used.
    static func parse(_ data: Data) throws -> (response: RTSPResponse, consumed: Int)? {
        let bytes = [UInt8](data)
        guard let terminator = bytes.firstRange(of: [13, 10, 13, 10]) else { return nil }
        let head = String(decoding: bytes[..<terminator.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let statusParts = lines[0].split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard statusParts.count >= 2, statusParts[0].hasPrefix("RTSP/"), let status = Int(statusParts[1]) else {
            throw RTSPError.badResponse
        }
        let headers = lines.dropFirst().compactMap { line -> Header? in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return Header(
                name: line[..<colon].trimmingCharacters(in: .whitespaces).lowercased(),
                value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            )
        }
        let length = headers.first { $0.name == "content-length" }.flatMap { Int($0.value) } ?? 0
        let bodyStart = terminator.upperBound
        guard length >= 0, bytes.count >= bodyStart + length else { return nil }
        let response = RTSPResponse(status: status, headers: headers, body: Data(bytes[bodyStart..<bodyStart + length]))
        return (response, bodyStart + length)
    }
}

/// A `WWW-Authenticate` challenge (Basic or Digest/MD5) and the `Authorization` header that answers it.
nonisolated struct RTSPChallenge: Equatable, Sendable {
    enum Scheme: Equatable, Sendable { case basic, digest }

    let scheme: Scheme
    let realm: String
    let nonce: String
    let qop: String?
    let opaque: String?

    /// Digest wins over Basic when the camera offers both.
    static func parse(_ headers: [String]) -> RTSPChallenge? {
        let challenges = headers.compactMap(parse)
        return challenges.first { $0.scheme == .digest } ?? challenges.first
    }

    static func parse(_ header: String) -> RTSPChallenge? {
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        let scheme = trimmed.prefix { $0 != " " }
        let parameters = parameters(of: trimmed.dropFirst(scheme.count))
        switch scheme.lowercased() {
        case "digest":
            guard let nonce = parameters["nonce"] else { return nil }
            return RTSPChallenge(scheme: .digest, realm: parameters["realm"] ?? "", nonce: nonce, qop: parameters["qop"], opaque: parameters["opaque"])
        case "basic":
            return RTSPChallenge(scheme: .basic, realm: parameters["realm"] ?? "", nonce: "", qop: nil, opaque: nil)
        default:
            return nil
        }
    }

    func authorization(username: String, password: String, method: String, uri: String, nonceCount: Int, cnonce: String) -> String {
        switch scheme {
        case .basic:
            return "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        case .digest:
            let ha1 = Self.md5("\(username):\(realm):\(password)")
            let ha2 = Self.md5("\(method):\(uri)")
            var fields = ["username=\"\(username)\"", "realm=\"\(realm)\"", "nonce=\"\(nonce)\"", "uri=\"\(uri)\""]
            let offersAuth = qop?.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "auth" } ?? false
            if offersAuth {
                let count = String(format: "%08x", nonceCount)
                let response = Self.md5("\(ha1):\(nonce):\(count):\(cnonce):auth:\(ha2)")
                fields += ["response=\"\(response)\"", "qop=auth", "nc=\(count)", "cnonce=\"\(cnonce)\""]
            } else {
                fields.append("response=\"\(Self.md5("\(ha1):\(nonce):\(ha2)"))\"")
            }
            if let opaque { fields.append("opaque=\"\(opaque)\"") }
            return "Digest " + fields.joined(separator: ", ")
        }
    }

    private static func md5(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// `key="quoted, value", key=bare` pairs; keys lowercased.
    private static func parameters(of text: Substring) -> [String: String] {
        let chars = Array(text)
        var result: [String: String] = [:]
        var i = 0
        while i < chars.count {
            while i < chars.count, chars[i] == "," || chars[i] == " " { i += 1 }
            var key = ""
            while i < chars.count, chars[i] != "=", chars[i] != "," { key.append(chars[i]); i += 1 }
            guard i < chars.count, chars[i] == "=" else { continue }
            i += 1
            var value = ""
            if i < chars.count, chars[i] == "\"" {
                i += 1
                while i < chars.count, chars[i] != "\"" { value.append(chars[i]); i += 1 }
                i += 1
            } else {
                while i < chars.count, chars[i] != "," { value.append(chars[i]); i += 1 }
            }
            result[key.trimmingCharacters(in: .whitespaces).lowercased()] = value.trimmingCharacters(in: .whitespaces)
        }
        return result
    }
}

/// The first video track of an SDP description.
nonisolated struct SDPVideo: Equatable, Sendable {
    let control: String?
    let payloadType: Int
    let parameterSets: H264ParameterSets?

    static func parse(_ text: String) throws -> SDPVideo {
        var inVideo = false
        var foundVideo = false
        var finished = false
        var control: String?
        var payloadType = 96
        var codec: String?
        var parameterSets: H264ParameterSets?

        for line in text.split(whereSeparator: \.isNewline) where !finished {
            if line.hasPrefix("m=") {
                if inVideo { finished = true; continue }
                inVideo = line.hasPrefix("m=video")
                if inVideo {
                    foundVideo = true
                    payloadType = line.split(separator: " ").dropFirst(3).first.flatMap { Int($0) } ?? 96
                }
            } else if inVideo {
                if line.hasPrefix("a=control:") {
                    control = String(line.dropFirst("a=control:".count))
                } else if line.hasPrefix("a=rtpmap:") {
                    codec = line.split(separator: " ").dropFirst().first?.split(separator: "/").first.map(String.init)
                } else if line.hasPrefix("a=fmtp:"), let range = line.range(of: "sprop-parameter-sets=") {
                    let value = line[range.upperBound...].prefix { $0 != ";" && $0 != " " }
                    parameterSets = Self.parameterSets(from: String(value))
                }
            }
        }
        guard foundVideo else { throw RTSPError.unsupportedCodec("none") }
        guard let codec, codec.uppercased() == "H264" else { throw RTSPError.unsupportedCodec(codec ?? "unknown") }
        return SDPVideo(control: control, payloadType: payloadType, parameterSets: parameterSets)
    }

    /// Absolute `rtsp://` controls stand alone; relative ones are appended to the base.
    static func resolve(control: String?, base: URL) -> URL {
        guard let control, control != "*" else { return base }
        if control.lowercased().hasPrefix("rtsp://"), let url = URL(string: control) { return url }
        var prefix = base.absoluteString
        if prefix.hasSuffix("/") { prefix.removeLast() }
        return URL(string: prefix + "/" + control) ?? base
    }

    private static func parameterSets(from value: String) -> H264ParameterSets? {
        let nals = value.split(separator: ",").compactMap { Data(base64Encoded: String($0)) }
        guard let sps = nals.first(where: { $0.first.map { $0 & 0x1F == 7 } ?? false }),
              let pps = nals.first(where: { $0.first.map { $0 & 0x1F == 8 } ?? false })
        else { return nil }
        return H264ParameterSets(sps: sps, pps: pps)
    }
}

/// RTSP over TCP with interleaved RTP: DESCRIBE, SETUP, PLAY, keep-alive. One session plays once.
actor RTSPSession {
    private static let responseTimeout: Duration = .seconds(10)
    private static let stallLimit: Duration = .seconds(15)
    private static let watchdogTick: Duration = .seconds(5)

    private let stream: CameraStream
    private let queue = DispatchQueue(label: "HomeHub.RTSP")
    private var connection: NWConnection?
    private var buffer = Data()
    private var cseq = 0
    private var challenge: RTSPChallenge?
    private var nonceCount = 0
    private var sessionID: String?
    private var timedOut = false
    private var stopped = false
    private var lastReceive = ContinuousClock.now
    private var runTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    private var output: AsyncThrowingStream<H264AccessUnit, any Error>.Continuation?

    init(stream: CameraStream) {
        self.stream = stream
    }

    /// Connects and yields one access unit per frame. The stream throws `RTSPError` and ends when `stop()` is called.
    func play() -> AsyncThrowingStream<H264AccessUnit, any Error> {
        let (units, continuation) = AsyncThrowingStream<H264AccessUnit, any Error>.makeStream()
        output = continuation
        continuation.onTermination = { _ in Task { await self.stop() } }
        if stopped {
            continuation.finish()
        } else {
            runTask = Task { await self.run(continuation) }
        }
        return units
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        runTask?.cancel()
        watchdogTask?.cancel()
        if let connection {
            if sessionID != nil, connection.state == .ready {
                connection.send(content: makeRequest("TEARDOWN", stream.url), completion: .contentProcessed { _ in connection.cancel() })
            } else {
                connection.cancel()
            }
        }
        output?.finish()
    }

    // MARK: - Handshake

    private func run(_ continuation: AsyncThrowingStream<H264AccessUnit, any Error>.Continuation) async {
        do {
            try await connect()
            let describe = try await request("DESCRIBE", stream.url, ["Accept: application/sdp"])
            let video = try SDPVideo.parse(String(decoding: describe.body, as: UTF8.self))
            let base = describe.header("content-base").flatMap { URL(string: $0) } ?? stream.url

            let setup = try await request(
                "SETUP",
                SDPVideo.resolve(control: video.control, base: base),
                ["Transport: RTP/AVP/TCP;unicast;interleaved=0-1"]
            )
            let timeout = try adoptSession(from: setup)
            let channel = Self.interleavedChannel(in: setup.header("transport")) ?? 0

            _ = try await request("PLAY", base, ["Range: npt=0.000-"])
            watchdogTask = Task { await self.watch(base: base, keepAliveEvery: timeout.map { min(25, $0 / 2) } ?? 25) }
            try await demux(channel: channel, video: video, continuation: continuation)
        } catch {
            if stopped {
                continuation.finish()
            } else {
                Log.camera.error("RTSP stopped: \(String(describing: error), privacy: .public)")
                continuation.finish(throwing: timedOut ? RTSPError.timedOut : error)
            }
        }
        stop()
    }

    private func connect() async throws {
        guard let host = stream.url.host,
              let port = NWEndpoint.Port(rawValue: UInt16(exactly: stream.url.port ?? 554) ?? 554)
        else { throw RTSPError.badResponse }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        self.connection = connection
        let queue = queue
        try await withTimeout {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let gate = ResumeGate()
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready where gate.claim():
                        continuation.resume()
                    case .failed, .cancelled:
                        if gate.claim() { continuation.resume(throwing: RTSPError.closed) }
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        }
    }

    private func adoptSession(from response: RTSPResponse) throws -> Int? {
        guard let header = response.header("session") else { return nil }
        let parts = header.split(separator: ";")
        sessionID = parts.first.map { $0.trimmingCharacters(in: .whitespaces) }
        let timeout = parts.dropFirst().compactMap { part -> Int? in
            let pair = part.split(separator: "=", maxSplits: 1)
            return pair.count == 2 && pair[0].trimmingCharacters(in: .whitespaces) == "timeout" ? Int(pair[1]) : nil
        }
        return timeout.first
    }

    nonisolated static func interleavedChannel(in transport: String?) -> UInt8? {
        guard let transport, let range = transport.range(of: "interleaved=") else { return nil }
        return UInt8(transport[range.upperBound...].prefix { $0.isNumber })
    }

    // MARK: - Requests

    private func request(_ method: String, _ url: URL, _ headers: [String] = []) async throws -> RTSPResponse {
        var response = try await exchange(method, url, headers)
        if response.status == 401 {
            guard let fresh = RTSPChallenge.parse(response.values("www-authenticate")) else { throw RTSPError.unauthorized }
            challenge = fresh
            nonceCount = 0
            response = try await exchange(method, url, headers)
            if response.status == 401 { throw RTSPError.unauthorized }
        }
        guard (200..<300).contains(response.status) else { throw RTSPError.badResponse }
        return response
    }

    private func exchange(_ method: String, _ url: URL, _ headers: [String]) async throws -> RTSPResponse {
        let data = makeRequest(method, url, headers)
        return try await withTimeout {
            try await write(data)
            while true {
                if case .response(let response)? = try takeIncoming() { return response }
                try await fill()
            }
        }
    }

    private func makeRequest(_ method: String, _ url: URL, _ headers: [String] = []) -> Data {
        cseq += 1
        var lines = ["\(method) \(url.absoluteString) RTSP/1.0", "CSeq: \(cseq)", "User-Agent: HomeHub"]
        if let challenge {
            nonceCount += 1
            let cnonce = (0..<8).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
            let value = challenge.authorization(
                username: stream.username, password: stream.password,
                method: method, uri: url.absoluteString, nonceCount: nonceCount, cnonce: cnonce
            )
            lines.append("Authorization: \(value)")
        }
        if let sessionID { lines.append("Session: \(sessionID)") }
        lines += headers
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    // MARK: - Streaming

    private func demux(
        channel: UInt8,
        video: SDPVideo,
        continuation: AsyncThrowingStream<H264AccessUnit, any Error>.Continuation
    ) async throws {
        var depacketizer = H264Depacketizer()
        if let sets = video.parameterSets { depacketizer.setParameterSets(sets) }
        while !Task.isCancelled {
            while let incoming = try takeIncoming() {
                guard case .interleaved(let received, let payload) = incoming, received == channel, let packet = RTPPacket(payload)
                else { continue }
                for unit in depacketizer.push(packet) { continuation.yield(unit) }
            }
            try await fill()
        }
    }

    private enum Incoming {
        case interleaved(channel: UInt8, payload: Data)
        case response(RTSPResponse)
    }

    private func takeIncoming() throws -> Incoming? {
        guard let first = buffer.first else { return nil }
        if first == 0x24 {
            guard buffer.count >= 4 else { return nil }
            let start = buffer.startIndex
            let length = Int(buffer[start + 2]) << 8 | Int(buffer[start + 3])
            guard buffer.count >= 4 + length else { return nil }
            let channel = buffer[start + 1]
            let payload = buffer.subdata(in: start + 4..<start + 4 + length)
            buffer.removeFirst(4 + length)
            return .interleaved(channel: channel, payload: payload)
        }
        guard let (response, consumed) = try RTSPResponse.parse(buffer) else { return nil }
        buffer.removeFirst(consumed)
        return .response(response)
    }

    /// Keep-alive every `interval` seconds, and drops the connection when nothing arrives for too long.
    private func watch(base: URL, keepAliveEvery interval: Int) async {
        var sinceKeepAlive: Duration = .zero
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.watchdogTick)
            if ContinuousClock.now - lastReceive > Self.stallLimit {
                timedOut = true
                connection?.cancel()
                return
            }
            sinceKeepAlive += Self.watchdogTick
            if sinceKeepAlive >= .seconds(interval) {
                sinceKeepAlive = .zero
                try? await write(makeRequest("GET_PARAMETER", base))
            }
        }
    }

    // MARK: - Transport

    private func withTimeout<T>(_ body: () async throws -> T) async throws -> T {
        let timer = Task {
            try await Task.sleep(for: Self.responseTimeout)
            timedOut = true
            connection?.cancel()
        }
        defer { timer.cancel() }
        do {
            return try await body()
        } catch {
            throw timedOut ? RTSPError.timedOut : error
        }
    }

    private func write(_ data: Data) async throws {
        guard let connection else { throw RTSPError.closed }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if error == nil { continuation.resume() } else { continuation.resume(throwing: RTSPError.closed) }
            })
        }
    }

    private func fill() async throws {
        guard let connection else { throw RTSPError.closed }
        let chunk: Data = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: RTSPError.closed)
                }
            }
        }
        lastReceive = .now
        buffer.append(chunk)
    }
}

private nonisolated final class ResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}
