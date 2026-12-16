import Foundation
import os

nonisolated struct TapoAccount: Hashable, Sendable {
    let email: String
    let password: String

    /// What a factory-reset Tapo device accepts before it has an owner (from python-kasa).
    static let factoryDefaults = [
        TapoAccount(email: "kasa@tp-link.net", password: "kasaSetup"),
        TapoAccount(email: "test@tp-link.net", password: "test"),
        TapoAccount(email: "", password: ""),
    ]

    static let localEmail = "homehub@local"

    /// HomeHub's own account for devices it sets up, so they never need a TP-Link cloud account.
    /// Created once and kept in the Keychain.
    static func local(in secrets: any SecretStore) throws -> TapoAccount {
        let key = "tapo.local-account"
        if case .tapoAccount(let email, let password) = try secrets.secret(for: key) {
            return TapoAccount(email: email, password: password)
        }
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        let password = String((0..<24).map { _ in alphabet.randomElement()! })
        let account = TapoAccount(email: localEmail, password: password)
        try secrets.setSecret(.tapoAccount(email: account.email, password: account.password), for: key)
        return account
    }
}

nonisolated struct TapoWiFiNetwork: Identifiable, Hashable, Sendable {
    let ssid: String
    let keyType: String
    /// 1 (weak) ... 3 (strong), as the device reports it.
    let signalLevel: Int
    var id: String { ssid }
}

nonisolated struct TapoSetupDevice: Hashable, Sendable {
    let deviceID: String
    let model: String
    let isHub: Bool
}

nonisolated enum TapoSetupError: Error, Equatable {
    case notOnSetupNetwork
    case notFoundOnHomeNetwork
}

/// First-time setup of a factory-reset Tapo device, over its own `Tapo_…` Wi-Fi: no Tapo app, no TP-Link cloud.
/// The device gets the home Wi-Fi and HomeHub's local account in one `set_qs_info` request, then leaves its setup network.
nonisolated struct TapoOnboarding: Sendable {
    /// Where every Tapo device answers while it hosts its setup network.
    static let setupHost = "192.168.0.1"
    static let setupNetworkPrefix = "Tapo_"

    let account: TapoAccount
    private let session: KLAPSession

    init(account: TapoAccount, host: String = setupHost) {
        self.account = account
        session = KLAPSession(host: host, accounts: [account] + TapoAccount.factoryDefaults, timeout: 4)
    }

    func identify() async throws -> TapoSetupDevice {
        let info = try await TapoMessage.deviceInfo(from: session.call(TapoMessage.request("get_device_info")))
        return TapoSetupDevice(deviceID: info.device_id, model: info.model ?? "Tapo", isHub: info.isHub)
    }

    /// The networks the device itself can hear: only those it can join (Tapo devices use 2.4 GHz), strongest first.
    func networks() async throws -> [TapoWiFiNetwork] {
        let result = try await TapoMessage.result(from: session.call(TapoMessage.request("get_wireless_scan_info", params: ["start_index": 0])))
        let list = result["ap_list"] as? [[String: Any]] ?? []
        var strongest: [String: TapoWiFiNetwork] = [:]
        for entry in list {
            guard let encoded = entry["ssid"] as? String, let ssid = TapoMessage.name(encoded) else { continue }
            let network = TapoWiFiNetwork(ssid: ssid, keyType: entry["key_type"] as? String ?? "wpa2_psk", signalLevel: entry["signal_level"] as? Int ?? 0)
            if network.signalLevel > strongest[ssid]?.signalLevel ?? -1 { strongest[ssid] = network }
        }
        return strongest.values.sorted { ($0.signalLevel, $1.ssid) > ($1.signalLevel, $0.ssid) }
    }

    /// Sends the home Wi-Fi and the account. The device switches networks at once, so it often never answers.
    func join(_ network: TapoWiFiNetwork, password: String) async throws {
        let time = try await TapoMessage.result(from: session.call(TapoMessage.request("get_device_time")))
        let params = Self.joinParams(network: network, password: password, account: account, time: time)
        do {
            try TapoMessage.checkResult(try await session.call(TapoMessage.request("set_qs_info", params: params)))
        } catch is URLError {
            Log.tapo.info("Setup: device left its setup network while answering, as expected")
        } catch KLAPError.status {
            Log.tapo.info("Setup: device closed the session while switching networks, as expected")
        }
    }

    static func joinParams(network: TapoWiFiNetwork, password: String, account: TapoAccount, time: [String: Any]) -> [String: Any] {
        func encoded(_ text: String) -> String { Data(text.utf8).base64EncodedString() }
        return [
            "account": ["username": encoded(account.email), "password": encoded(account.password)],
            "wireless": ["ssid": encoded(network.ssid), "password": encoded(password), "key_type": network.keyType],
            "time": time,
        ]
    }

    /// True when the device at `host` completes a handshake with `account` and answers a request.
    static func accepts(_ account: TapoAccount, host: String) async -> Bool {
        let session = KLAPSession(host: host, accounts: [account], timeout: 3)
        guard let data = try? await session.call(TapoMessage.request("get_device_info")) else { return false }
        return (try? TapoMessage.deviceInfo(from: data)) != nil
    }

    /// After joining, the device takes a new address on the home network; this finds it by its device ID.
    static func locate(deviceID: String, account: TapoAccount, hosts: [String]) async -> String? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1.5
        let probeSession = URLSession(configuration: configuration)
        defer { probeSession.invalidateAndCancel() }
        return await withTaskGroup(of: String?.self) { group in
            var iterator = hosts.makeIterator()
            func enqueue() {
                guard let host = iterator.next() else { return }
                group.addTask {
                    guard await TapoProbe.probe(host: host, session: probeSession) != nil else { return nil }
                    let session = KLAPSession(host: host, accounts: [account], timeout: 3)
                    guard let data = try? await session.call(TapoMessage.request("get_device_info")),
                          let info = try? TapoMessage.deviceInfo(from: data),
                          info.device_id == deviceID
                    else { return nil }
                    return host
                }
            }
            for _ in 0..<48 { enqueue() }
            for await found in group {
                if let found {
                    group.cancelAll()
                    return found
                }
                enqueue()
            }
            return nil
        }
    }
}

/// Pairs new sensors with a Tapo hub (H100, H200): the person presses the sensor's button while the hub listens.
nonisolated struct TapoHubPairing: Sendable {
    let session: KLAPSession

    init(host: String, account: TapoAccount) {
        session = KLAPSession(host: host, accounts: [account])
    }

    func isHub() async -> Bool {
        guard let data = try? await session.call(TapoMessage.request("get_device_info")) else { return false }
        return (try? TapoMessage.deviceInfo(from: data))?.isHub == true
    }

    /// Listens for up to `window`, adds whatever the hub heard, and returns how many sensors were added.
    func pairSensors(window: Duration = .seconds(60), pollInterval: Duration = .seconds(3)) async throws -> Int {
        let categories = try await TapoMessage.result(from: session.call(TapoMessage.request("get_support_child_device_category")))
        let scanList = categories["device_category_list"] as? [[String: Any]] ?? []
        try TapoMessage.checkResult(try await session.call(TapoMessage.request("begin_scanning_child_device")))
        let deadline = ContinuousClock.now + window
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: pollInterval)
            let scan = try await TapoMessage.result(from: session.call(TapoMessage.request("get_scan_child_device_list", params: ["scan_list": scanList])))
            let found = scan["child_device_list"] as? [[String: Any]] ?? []
            guard !found.isEmpty else { continue }
            try TapoMessage.checkResult(try await session.call(TapoMessage.request("add_child_device_list", params: scan)))
            Log.tapo.info("Hub paired \(found.count) sensors")
            return found.count
        }
        return 0
    }
}

extension TapoMessage {
    /// The `result` object of a reply, for messages whose shape HomeHub passes back to the device unchanged.
    static func result(from data: Data) throws -> [String: Any] {
        guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw TapoError.deviceError(code: -1) }
        let code = reply["error_code"] as? Int ?? -1
        guard code == 0 else { throw TapoError.deviceError(code: code) }
        return reply["result"] as? [String: Any] ?? [:]
    }
}
