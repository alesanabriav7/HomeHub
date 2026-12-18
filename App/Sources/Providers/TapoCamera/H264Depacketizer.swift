import Foundation

/// One RTP packet (RFC 3550) with its header stripped.
nonisolated struct RTPPacket: Equatable, Sendable {
    let marker: Bool
    let payloadType: UInt8
    let sequenceNumber: UInt16
    let timestamp: UInt32
    let payload: Data

    /// Nil when the packet is malformed or carries no payload.
    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, bytes[0] >> 6 == 2 else { return nil }
        var offset = 12 + Int(bytes[0] & 0x0F) * 4
        if bytes[0] & 0x10 != 0 {
            guard bytes.count >= offset + 4 else { return nil }
            offset += 4 + (Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])) * 4
        }
        var end = bytes.count
        if bytes[0] & 0x20 != 0 {
            guard let padding = bytes.last, padding > 0 else { return nil }
            end -= Int(padding)
        }
        guard offset < end else { return nil }
        marker = bytes[1] & 0x80 != 0
        payloadType = bytes[1] & 0x7F
        sequenceNumber = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        timestamp = UInt32(bytes[4]) << 24 | UInt32(bytes[5]) << 16 | UInt32(bytes[6]) << 8 | UInt32(bytes[7])
        payload = Data(bytes[offset..<end])
    }
}

nonisolated struct H264ParameterSets: Equatable, Sendable {
    let sps: Data
    let pps: Data
}

/// The slice NAL units of one video frame, without start codes or length prefixes.
nonisolated struct H264AccessUnit: Equatable, Sendable {
    let nalUnits: [Data]
    let timestamp: UInt32
    let isKeyFrame: Bool
    /// Set on the first unit after the SPS/PPS were learned or changed.
    let parameterSets: H264ParameterSets?
}

/// RFC 6184 depacketizer: single NAL, STAP-A and FU-A into access units grouped by RTP timestamp or marker bit.
nonisolated struct H264Depacketizer: Sendable {
    private var sps: Data?
    private var pps: Data?
    private var parametersChanged = false
    private var pending: [Data] = []
    private var pendingTimestamp: UInt32?
    private var fragment: Data?
    private var lastSequence: UInt16?

    mutating func setParameterSets(_ sets: H264ParameterSets) {
        sps = sets.sps
        pps = sets.pps
        parametersChanged = true
    }

    /// Feed packets in arrival order; returns the access units this packet completed.
    mutating func push(_ packet: RTPPacket) -> [H264AccessUnit] {
        var units: [H264AccessUnit] = []
        if let current = pendingTimestamp, current != packet.timestamp, let unit = flush(timestamp: current) {
            units.append(unit)
        }
        if let last = lastSequence, packet.sequenceNumber != last &+ 1 {
            fragment = nil
        }
        lastSequence = packet.sequenceNumber
        pendingTimestamp = packet.timestamp
        consume([UInt8](packet.payload))
        if packet.marker, let unit = flush(timestamp: packet.timestamp) {
            units.append(unit)
        }
        return units
    }

    private mutating func consume(_ payload: [UInt8]) {
        guard let header = payload.first else { return }
        switch header & 0x1F {
        case 1...23:
            handle(Data(payload))
        case 24:
            var offset = 1
            while offset + 2 <= payload.count {
                let size = Int(payload[offset]) << 8 | Int(payload[offset + 1])
                offset += 2
                guard size > 0, offset + size <= payload.count else { return }
                handle(Data(payload[offset..<offset + size]))
                offset += size
            }
        case 28:
            guard payload.count >= 2 else { return }
            let fuHeader = payload[1]
            if fuHeader & 0x80 != 0 {
                fragment = Data([(header & 0xE0) | (fuHeader & 0x1F)] + payload[2...])
            } else if fragment != nil {
                fragment?.append(contentsOf: payload[2...])
            }
            if fuHeader & 0x40 != 0, let complete = fragment {
                fragment = nil
                handle(complete)
            }
        default:
            break
        }
    }

    private mutating func handle(_ nal: Data) {
        guard let first = nal.first else { return }
        switch first & 0x1F {
        case 7:
            if sps != nal { sps = nal; parametersChanged = true }
        case 8:
            if pps != nal { pps = nal; parametersChanged = true }
        case 1...5:
            pending.append(nal)
        default:
            break
        }
    }

    private mutating func flush(timestamp: UInt32) -> H264AccessUnit? {
        defer { pending = []; pendingTimestamp = nil }
        guard !pending.isEmpty else { return nil }
        var sets: H264ParameterSets?
        if parametersChanged, let sps, let pps {
            sets = H264ParameterSets(sps: sps, pps: pps)
            parametersChanged = false
        }
        return H264AccessUnit(
            nalUnits: pending,
            timestamp: timestamp,
            isKeyFrame: pending.contains { $0[$0.startIndex] & 0x1F == 5 },
            parameterSets: sets
        )
    }
}
