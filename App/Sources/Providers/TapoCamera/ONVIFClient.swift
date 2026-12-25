import CryptoKit
import Foundation
import os

nonisolated enum ONVIFError: Error, Equatable, DeviceIssueDescribing {
    case unauthorized
    case fault(String)
    case status(Int)
    case missing(String)

    var deviceIssue: DeviceIssue { self == .unauthorized ? .credentialsRejected : .noResponse }
}

/// What a camera says about itself over ONVIF.
nonisolated struct ONVIFDeviceInformation: Equatable, Sendable {
    var manufacturer: String?
    var model: String?
    var firmware: String?
    var serialNumber: String?
}

/// ONVIF (Profile S) over SOAP on the camera's port 2020: device information, pan and tilt, and motion events.
/// Signs every request with the camera account (WS-Security UsernameToken digest), timed by the camera's clock.
actor ONVIFClient {
    private let host: String
    private let port: Int
    private let username: String
    private let password: String
    private let session: URLSession
    private var clockOffset: TimeInterval?
    private var services: ONVIFServices?
    private var profileToken: String?

    init(host: String, port: Int = 2020, username: String, password: String) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration)
    }

    nonisolated func close() {
        session.invalidateAndCancel()
    }

    private var deviceService: URL { URL(string: "http://\(host):\(port)/onvif/device_service")! }

    func deviceInformation() async throws -> ONVIFDeviceInformation {
        let xml = try await call(deviceService, body: #"<GetDeviceInformation xmlns="http://www.onvif.org/ver10/device/wsdl"/>"#)
        return ONVIFMessage.deviceInformation(from: xml)
    }

    /// One step in `direction`. Tapo cameras take a relative move; a camera that refuses it gets a short continuous move.
    func move(_ direction: PanTiltDirection) async throws {
        let ptz = try await services().ptz
        let token = try await profile()
        let (x, y) = ONVIFMessage.vector(for: direction)
        do {
            _ = try await call(ptz, body: ONVIFMessage.relativeMove(profile: token, x: x * 0.1, y: y * 0.1))
        } catch ONVIFError.fault(let reason) {
            Log.camera.info("Relative move refused (\(reason, privacy: .public)); trying a continuous move")
            _ = try await call(ptz, body: ONVIFMessage.continuousMove(profile: token, x: x * 0.5, y: y * 0.5))
            try await Task.sleep(for: .milliseconds(400))
            _ = try await call(ptz, body: ONVIFMessage.stop(profile: token))
        }
    }

    /// Pulls motion events until cancelled or the camera stops answering. The subscription is renewed by replacing it
    /// before it expires, since not every camera supports Renew.
    nonisolated func motionEvents() -> AsyncThrowingStream<Bool, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.pullMotion { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func pullMotion(_ yield: @Sendable (Bool) -> Void) async throws {
        let events = try await services().events
        var lastMotion: Bool?
        while !Task.isCancelled {
            let created = try await call(events, body: ONVIFMessage.createPullPoint)
            guard let address = ONVIFMessage.subscriptionAddress(from: created).flatMap({ URL(string: $0) }).map(sameHost) else {
                throw ONVIFError.missing("SubscriptionReference")
            }
            Log.camera.info("Listening for motion at \(self.host, privacy: .public)")
            let renewAt = ContinuousClock.now + .seconds(8 * 60)
            defer { Task { [address] in try? await self.call(address, body: ONVIFMessage.unsubscribe, action: ONVIFMessage.unsubscribeAction) } }
            var drops = 0
            while !Task.isCancelled, ContinuousClock.now < renewAt {
                let pulled: String
                do {
                    pulled = try await call(address, body: ONVIFMessage.pullMessages, action: ONVIFMessage.pullMessagesAction, timeout: 45)
                    drops = 0
                } catch let error as URLError where error.code == .networkConnectionLost && drops < 3 {
                    // Tapo cameras hang up after reporting motion. The subscription is still there, so ask again
                    // instead of missing what happens next.
                    drops += 1
                    try await Task.sleep(for: .milliseconds(200))
                    continue
                }
                for motion in ONVIFMessage.motionStates(from: pulled) where motion != lastMotion {
                    lastMotion = motion
                    yield(motion)
                }
            }
        }
    }

    private func services() async throws -> ONVIFServices {
        if let services { return services }
        let xml = try await call(deviceService, body: #"<GetCapabilities xmlns="http://www.onvif.org/ver10/device/wsdl"><Category>All</Category></GetCapabilities>"#)
        let found = ONVIFMessage.services(from: xml)
        let resolved = ONVIFServices(
            media: found.media.map(sameHost) ?? deviceService,
            ptz: found.ptz.map(sameHost) ?? deviceService,
            events: found.events.map(sameHost) ?? deviceService
        )
        services = resolved
        return resolved
    }

    private func profile() async throws -> String {
        if let profileToken { return profileToken }
        let xml = try await call(services().media, body: #"<GetProfiles xmlns="http://www.onvif.org/ver10/media/wsdl"/>"#)
        guard let token = ONVIFMessage.firstProfileToken(from: xml) else { throw ONVIFError.missing("Profiles") }
        profileToken = token
        return token
    }

    /// The camera may report addresses on another interface; requests always go to the address HomeHub knows.
    private func sameHost(_ url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.host = host
        if components?.port == nil { components?.port = port }
        return components?.url ?? url
    }

    /// The UsernameToken must be dated by the camera's clock, which often drifts from ours.
    private func cameraNow() async -> Date {
        if clockOffset == nil {
            let request = Self.request(deviceService, envelope: ONVIFMessage.envelope(header: "", body: #"<GetSystemDateAndTime xmlns="http://www.onvif.org/ver10/device/wsdl"/>"#), timeout: 10)
            if let (data, _) = try? await session.data(for: request), let cameraDate = ONVIFMessage.systemDate(from: String(decoding: data, as: UTF8.self)) {
                clockOffset = cameraDate.timeIntervalSinceNow
            } else {
                clockOffset = 0
            }
        }
        return Date().addingTimeInterval(clockOffset ?? 0)
    }

    @discardableResult
    private func call(_ url: URL, body: String, action: String? = nil, timeout: TimeInterval = 10) async throws -> String {
        let nonce = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        var header = ONVIFMessage.security(username: username, password: password, nonce: nonce, created: await cameraNow())
        if let action { header = ONVIFMessage.addressing(action: action, to: url) + header }
        let request = Self.request(url, envelope: ONVIFMessage.envelope(header: header, body: body), timeout: timeout)
        let (data, response) = try await session.data(for: request)
        let xml = String(decoding: data, as: UTF8.self)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || ONVIFMessage.isNotAuthorized(xml) { throw ONVIFError.unauthorized }
        if let fault = ONVIFMessage.fault(in: xml) { throw ONVIFError.fault(fault) }
        guard (200..<300).contains(status) else { throw ONVIFError.status(status) }
        return xml
    }

    private static func request(_ url: URL, envelope: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/soap+xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(envelope.utf8)
        return request
    }
}

nonisolated struct ONVIFServices: Equatable, Sendable {
    var media: URL
    var ptz: URL
    var events: URL
}

/// Builds and reads ONVIF SOAP messages. Pure, so it's tested without a camera.
nonisolated enum ONVIFMessage {
    static let pullMessagesAction = "http://www.onvif.org/ver10/events/wsdl/PullPointSubscription/PullMessagesRequest"
    static let unsubscribeAction = "http://docs.oasis-open.org/wsn/bw-2/SubscriptionManager/UnsubscribeRequest"
    static let createPullPoint = #"<CreatePullPointSubscription xmlns="http://www.onvif.org/ver10/events/wsdl"><InitialTerminationTime>PT10M</InitialTerminationTime></CreatePullPointSubscription>"#
    static let pullMessages = #"<PullMessages xmlns="http://www.onvif.org/ver10/events/wsdl"><Timeout>PT30S</Timeout><MessageLimit>20</MessageLimit></PullMessages>"#
    static let unsubscribe = #"<Unsubscribe xmlns="http://docs.oasis-open.org/wsn/b-2"/>"#

    static func envelope(header: String, body: String) -> String {
        #"<?xml version="1.0" encoding="UTF-8"?><s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope" xmlns:a="http://www.w3.org/2005/08/addressing"><s:Header>"#
            + header + "</s:Header><s:Body>" + body + "</s:Body></s:Envelope>"
    }

    /// WS-Security UsernameToken: Base64(SHA1(nonce + created + password)).
    static func security(username: String, password: String, nonce: Data, created: Date) -> String {
        let createdText = created.formatted(.iso8601)
        let digest = Data(Insecure.SHA1.hash(data: nonce + Data(createdText.utf8) + Data(password.utf8))).base64EncodedString()
        return #"<Security s:mustUnderstand="1" xmlns="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-secext-1.0.xsd"><UsernameToken>"#
            + "<Username>\(escaped(username))</Username>"
            + #"<Password Type="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-username-token-profile-1.0#PasswordDigest">\#(digest)</Password>"#
            + #"<Nonce EncodingType="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-soap-message-security-1.0#Base64Binary">\#(nonce.base64EncodedString())</Nonce>"#
            + #"<Created xmlns="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-utility-1.0.xsd">\#(createdText)</Created>"#
            + "</UsernameToken></Security>"
    }

    static func addressing(action: String, to url: URL) -> String {
        #"<a:Action s:mustUnderstand="1">\#(action)</a:Action><a:To s:mustUnderstand="1">\#(escaped(url.absoluteString))</a:To>"#
    }

    /// Unit steps on the camera's generic pan/tilt space: right and up are positive.
    static func vector(for direction: PanTiltDirection) -> (x: Double, y: Double) {
        switch direction {
        case .left: (-1, 0)
        case .right: (1, 0)
        case .up: (0, 1)
        case .down: (0, -1)
        }
    }

    static func relativeMove(profile: String, x: Double, y: Double) -> String {
        #"<RelativeMove xmlns="http://www.onvif.org/ver20/ptz/wsdl"><ProfileToken>\#(escaped(profile))</ProfileToken><Translation><PanTilt x="\#(x)" y="\#(y)" xmlns="http://www.onvif.org/ver10/schema"/></Translation></RelativeMove>"#
    }

    static func continuousMove(profile: String, x: Double, y: Double) -> String {
        #"<ContinuousMove xmlns="http://www.onvif.org/ver20/ptz/wsdl"><ProfileToken>\#(escaped(profile))</ProfileToken><Velocity><PanTilt x="\#(x)" y="\#(y)" xmlns="http://www.onvif.org/ver10/schema"/></Velocity></ContinuousMove>"#
    }

    static func stop(profile: String) -> String {
        #"<Stop xmlns="http://www.onvif.org/ver20/ptz/wsdl"><ProfileToken>\#(escaped(profile))</ProfileToken><PanTilt>true</PanTilt><Zoom>false</Zoom></Stop>"#
    }

    static func deviceInformation(from xml: String) -> ONVIFDeviceInformation {
        ONVIFDeviceInformation(
            manufacturer: text(of: "Manufacturer", in: xml),
            model: text(of: "Model", in: xml),
            firmware: text(of: "FirmwareVersion", in: xml),
            serialNumber: text(of: "SerialNumber", in: xml)
        )
    }

    static func services(from xml: String) -> (media: URL?, ptz: URL?, events: URL?) {
        func address(_ service: String) -> URL? {
            element(service, in: xml).flatMap { text(of: "XAddr", in: $0) }.flatMap { URL(string: $0) }
        }
        return (address("Media"), address("PTZ"), address("Events"))
    }

    static func firstProfileToken(from xml: String) -> String? {
        attribute("token", ofFirst: "Profiles", in: xml)
    }

    static func subscriptionAddress(from xml: String) -> String? {
        element("SubscriptionReference", in: xml).flatMap { text(of: "Address", in: $0) }
    }

    static func systemDate(from xml: String) -> Date? {
        guard let utc = element("UTCDateTime", in: xml) else { return nil }
        let fields = ["Year", "Month", "Day", "Hour", "Minute", "Second"].map { text(of: $0, in: utc).flatMap { Int($0) } }
        guard fields.allSatisfy({ $0 != nil }) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.date(from: DateComponents(year: fields[0], month: fields[1], day: fields[2], hour: fields[3], minute: fields[4], second: fields[5]))
    }

    /// Motion states in the order the camera reported them: `IsMotion` (Tapo) or `State` on a motion topic.
    static func motionStates(from xml: String) -> [Bool] {
        elements("NotificationMessage", in: xml).compactMap { message in
            guard let topic = text(of: "Topic", in: message), topic.contains("Motion") else { return nil }
            let items = simpleItems(in: message)
            guard let value = items["IsMotion"] ?? items["State"] else { return nil }
            return value.lowercased() == "true"
        }
    }

    static func isNotAuthorized(_ xml: String) -> Bool {
        xml.contains("NotAuthorized") || xml.contains("FailedAuthentication")
    }

    static func fault(in xml: String) -> String? {
        guard let fault = element("Fault", in: xml) else { return nil }
        return element("Reason", in: fault).flatMap { text(of: "Text", in: $0) } ?? "SOAP fault"
    }

    // MARK: Namespace-agnostic XML reading. Cameras pick their own prefixes, so tags are matched by local name.

    static func elements(_ tag: String, in xml: String) -> [String] {
        let pattern = "<(?:[A-Za-z0-9_.-]+:)?\(tag)(?:\\s[^>]*)?>(.*?)</(?:[A-Za-z0-9_.-]+:)?\(tag)>"
        guard let regex = try? Regex(pattern, as: (Substring, Substring).self) else { return [] }
        return xml.matches(of: regex.dotMatchesNewlines()).map { String($0.output.1) }
    }

    static func element(_ tag: String, in xml: String) -> String? {
        elements(tag, in: xml).first
    }

    static func text(of tag: String, in xml: String) -> String? {
        element(tag, in: xml).map { unescaped($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    static func attribute(_ name: String, ofFirst tag: String, in xml: String) -> String? {
        let pattern = "<(?:[A-Za-z0-9_.-]+:)?\(tag)\\s[^>]*?\\b\(name)=\"([^\"]*)\""
        guard let regex = try? Regex(pattern, as: (Substring, Substring).self) else { return nil }
        return xml.firstMatch(of: regex).map { unescaped(String($0.output.1)) }
    }

    private static func simpleItems(in xml: String) -> [String: String] {
        guard let tag = try? Regex("<(?:[A-Za-z0-9_.-]+:)?SimpleItem\\s[^>]*>", as: Substring.self),
              let name = try? Regex("\\bName=\"([^\"]*)\"", as: (Substring, Substring).self),
              let value = try? Regex("\\bValue=\"([^\"]*)\"", as: (Substring, Substring).self)
        else { return [:] }
        var items: [String: String] = [:]
        for match in xml.matches(of: tag) {
            let item = match.output
            if let name = item.firstMatch(of: name), let value = item.firstMatch(of: value) {
                items[String(name.output.1)] = String(value.output.1)
            }
        }
        return items
    }

    private static func escaped(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\"", with: "&quot;")
    }

    private static func unescaped(_ text: String) -> String {
        text.replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&quot;", with: "\"").replacing("&apos;", with: "'").replacing("&amp;", with: "&")
    }
}
