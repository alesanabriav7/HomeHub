import CryptoKit
import Foundation
import Testing
@testable import HomeHub

struct RTSPSignalingTests {
    @Test func digestMatchesRFC2617Example() {
        let challenge = RTSPChallenge(scheme: .digest, realm: "testrealm@host.com", nonce: "dcd98b7102dd2f0e8b11d0f600bfb0c093", qop: "auth,auth-int", opaque: "5ccc069c403ebaf9f0171e9517f40e41")
        let header = challenge.authorization(username: "Mufasa", password: "Circle Of Life", method: "GET", uri: "/dir/index.html", nonceCount: 1, cnonce: "0a4f113b")

        #expect(header.contains("response=\"6629fae49393a05397450978507c4ef1\""))
        #expect(header.contains("qop=auth, nc=00000001, cnonce=\"0a4f113b\""))
        #expect(header.contains("opaque=\"5ccc069c403ebaf9f0171e9517f40e41\""))
    }

    @Test func digestWithoutQopUsesTheShortForm() {
        let challenge = RTSPChallenge(scheme: .digest, realm: "TP-Link IP-Camera", nonce: "abc123", qop: nil, opaque: nil)
        let header = challenge.authorization(username: "cam", password: "secret", method: "DESCRIBE", uri: "rtsp://10.0.0.5:554/stream1", nonceCount: 1, cnonce: "ignored")

        let ha1 = md5("cam:TP-Link IP-Camera:secret")
        let ha2 = md5("DESCRIBE:rtsp://10.0.0.5:554/stream1")
        #expect(header.contains("response=\"\(md5("\(ha1):abc123:\(ha2)"))\""))
        #expect(!header.contains("qop="))
        #expect(!header.contains("cnonce"))
    }

    @Test func basicAuthorization() {
        let challenge = RTSPChallenge(scheme: .basic, realm: "r", nonce: "", qop: nil, opaque: nil)
        #expect(challenge.authorization(username: "a", password: "b", method: "DESCRIBE", uri: "", nonceCount: 1, cnonce: "") == "Basic YTpi")
    }

    @Test func parsesChallengesAndPrefersDigest() throws {
        let digest = try #require(RTSPChallenge.parse([
            #"Basic realm="TP-Link IP-Camera""#,
            #"Digest realm="TP-Link IP-Camera", nonce="n1", qop="auth,auth-int", opaque="o""#,
        ]))
        #expect(digest.scheme == .digest)
        #expect(digest.realm == "TP-Link IP-Camera")
        #expect(digest.nonce == "n1")
        #expect(digest.qop == "auth,auth-int")
        #expect(digest.opaque == "o")

        let basic = try #require(RTSPChallenge.parse(#"Basic realm="x""#))
        #expect(basic.scheme == .basic)
    }

    @Test func parsesA401WithItsChallenge() throws {
        let text = "RTSP/1.0 401 Unauthorized\r\nCSeq: 1\r\nWWW-Authenticate: Digest realm=\"TP-Link IP-Camera\", nonce=\"abc\"\r\nContent-Length: 0\r\n\r\n"
        let (response, consumed) = try #require(try RTSPResponse.parse(Data(text.utf8)))

        #expect(response.status == 401)
        #expect(consumed == text.utf8.count)
        #expect(RTSPChallenge.parse(response.values("WWW-Authenticate"))?.nonce == "abc")
    }

    @Test func responseWaitsForTheFullBody() throws {
        let text = "RTSP/1.0 200 OK\r\nCSeq: 2\r\nContent-Length: 5\r\n\r\nhel"
        #expect(try RTSPResponse.parse(Data(text.utf8)) == nil)

        let (response, consumed) = try #require(try RTSPResponse.parse(Data((text + "lo+more").utf8)))
        #expect(String(decoding: response.body, as: UTF8.self) == "hello")
        #expect(consumed == text.utf8.count + 2)
    }

    @Test func rejectsGarbageStatusLine() {
        #expect(throws: RTSPError.badResponse) { try RTSPResponse.parse(Data("HTTP/1.1 200 OK\r\n\r\n".utf8)) }
    }

    @Test func parsesVideoTrackFromSDP() throws {
        let sdp = """
        v=0\r
        s=RTSP Session\r
        m=video 0 RTP/AVP 96\r
        a=rtpmap:96 H264/90000\r
        a=fmtp:96 packetization-mode=1;profile-level-id=640032;sprop-parameter-sets=Z0IAKpY1QPAET8s3AQEBQAAA,aM4xEg==\r
        a=control:streamid=0\r
        m=audio 0 RTP/AVP 8\r
        a=rtpmap:8 PCMA/8000\r
        a=control:streamid=1\r

        """
        let video = try SDPVideo.parse(sdp)

        #expect(video.payloadType == 96)
        #expect(video.control == "streamid=0")
        let sets = try #require(video.parameterSets)
        #expect(sets.sps.first == 0x67)
        #expect(sets.pps == Data([0x68, 0xCE, 0x31, 0x12]))
    }

    @Test func rejectsNonH264Video() {
        let sdp = "m=video 0 RTP/AVP 96\r\na=rtpmap:96 H265/90000\r\na=control:streamid=0\r\n"
        #expect(throws: RTSPError.unsupportedCodec("H265")) { try SDPVideo.parse(sdp) }
    }

    @Test func resolvesControlAgainstTheBase() throws {
        let base = try #require(URL(string: "rtsp://10.0.0.5:554/stream1/"))
        #expect(SDPVideo.resolve(control: "streamid=0", base: base).absoluteString == "rtsp://10.0.0.5:554/stream1/streamid=0")
        #expect(SDPVideo.resolve(control: "rtsp://10.0.0.5:554/other", base: base).absoluteString == "rtsp://10.0.0.5:554/other")
        #expect(SDPVideo.resolve(control: nil, base: base) == base)
        #expect(SDPVideo.resolve(control: "*", base: base) == base)
        let plain = try #require(URL(string: "rtsp://10.0.0.5:554/stream1"))
        #expect(SDPVideo.resolve(control: "trackID=1", base: plain).absoluteString == "rtsp://10.0.0.5:554/stream1/trackID=1")
    }

    @Test func readsTheInterleavedChannel() {
        #expect(RTSPSession.interleavedChannel(in: "RTP/AVP/TCP;unicast;interleaved=2-3") == 2)
        #expect(RTSPSession.interleavedChannel(in: "RTP/AVP/TCP;unicast") == nil)
    }

    @Test func unauthorizedMapsToRejectedCredentials() {
        #expect(RTSPError.unauthorized.deviceIssue == .credentialsRejected)
        #expect(RTSPError.timedOut.deviceIssue == .noResponse)
    }

    private func md5(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct H264DepacketizerTests {
    private func packet(seq: UInt16, ts: UInt32 = 1000, marker: Bool = false, header: [UInt8] = [0x80], payload: [UInt8]) -> RTPPacket? {
        var bytes = header
        bytes[0] |= 0x80
        bytes += [(marker ? 0x80 : 0) | 96, UInt8(seq >> 8), UInt8(seq & 0xFF)]
        bytes += [UInt8(ts >> 24), UInt8((ts >> 16) & 0xFF), UInt8((ts >> 8) & 0xFF), UInt8(ts & 0xFF)]
        bytes += [0, 0, 0, 1]
        return RTPPacket(Data(bytes + payload))
    }

    private func raw(_ headerByte: UInt8, extra: [UInt8], payload: [UInt8], padding: [UInt8] = []) -> Data {
        Data([headerByte, 96, 0, 7, 0, 0, 0, 1, 0, 0, 0, 1] + extra + payload + padding)
    }

    @Test func parsesCSRCExtensionAndPadding() throws {
        let plain = try #require(RTPPacket(raw(0x80, extra: [], payload: [0x41, 9])))
        #expect(plain.sequenceNumber == 7 && plain.payload == Data([0x41, 9]))

        let csrc = try #require(RTPPacket(raw(0x82, extra: [0, 0, 0, 1, 0, 0, 0, 2], payload: [0x41, 9])))
        #expect(csrc.payload == Data([0x41, 9]))

        let ext = try #require(RTPPacket(raw(0x90, extra: [0xBE, 0xDE, 0, 1, 1, 2, 3, 4], payload: [0x41, 9])))
        #expect(ext.payload == Data([0x41, 9]))

        let padded = try #require(RTPPacket(raw(0xA0, extra: [], payload: [0x41, 9], padding: [0, 0, 3])))
        #expect(padded.payload == Data([0x41, 9]))

        #expect(RTPPacket(Data([0x80, 96, 0])) == nil)
    }

    @Test func reassemblesFUAAcrossThreePackets() throws {
        var depacketizer = H264Depacketizer()
        let start = try #require(packet(seq: 1, payload: [0x7C, 0x85, 0xAA, 0xBB]))
        let middle = try #require(packet(seq: 2, payload: [0x7C, 0x05, 0xCC]))
        let end = try #require(packet(seq: 3, marker: true, payload: [0x7C, 0x45, 0xDD]))

        #expect(depacketizer.push(start).isEmpty)
        #expect(depacketizer.push(middle).isEmpty)
        let units = depacketizer.push(end)

        #expect(units.count == 1)
        #expect(units[0].nalUnits == [Data([0x65, 0xAA, 0xBB, 0xCC, 0xDD])])
        #expect(units[0].isKeyFrame)
    }

    @Test func dropsAnFUAThatLostAFragment() throws {
        var depacketizer = H264Depacketizer()
        let start = try #require(packet(seq: 1, payload: [0x7C, 0x85, 0xAA]))
        let end = try #require(packet(seq: 3, marker: true, payload: [0x7C, 0x45, 0xDD]))

        #expect(depacketizer.push(start).isEmpty)
        #expect(depacketizer.push(end).isEmpty)

        let next = try #require(packet(seq: 4, ts: 2000, marker: true, payload: [0x41, 0x01]))
        #expect(depacketizer.push(next).map(\.nalUnits) == [[Data([0x41, 0x01])]])
    }

    @Test func splitsSTAPAAndKeepsParameterSets() throws {
        var depacketizer = H264Depacketizer()
        let sps: [UInt8] = [0x67, 1, 2, 3]
        let pps: [UInt8] = [0x68, 4]
        let idr: [UInt8] = [0x65, 9, 9]
        let stap = try #require(packet(seq: 1, marker: true, payload: [0x18, 0, 4] + sps + [0, 2] + pps + [0, 3] + idr))

        let unit = try #require(depacketizer.push(stap).first)

        #expect(unit.nalUnits == [Data(idr)])
        #expect(unit.parameterSets == H264ParameterSets(sps: Data(sps), pps: Data(pps)))

        let again = try #require(packet(seq: 2, ts: 2000, marker: true, payload: [0x41, 5]))
        #expect(depacketizer.push(again).first?.parameterSets == nil)
        let changed = try #require(packet(seq: 3, ts: 3000, marker: true, payload: [0x18, 0, 4, 0x67, 7, 7, 7, 0, 3, 0x41, 1, 1]))
        #expect(depacketizer.push(changed).first?.parameterSets?.sps == Data([0x67, 7, 7, 7]))
    }

    @Test func groupsSlicesIntoOneAccessUnitPerMarkerOrTimestamp() throws {
        var depacketizer = H264Depacketizer()
        depacketizer.setParameterSets(H264ParameterSets(sps: Data([0x67, 1]), pps: Data([0x68, 1])))

        #expect(try depacketizer.push(#require(packet(seq: 1, payload: [0x41, 1]))).isEmpty)
        let byMarker = depacketizer.push(try #require(packet(seq: 2, marker: true, payload: [0x41, 2])))
        #expect(byMarker.count == 1)
        #expect(byMarker[0].nalUnits == [Data([0x41, 1]), Data([0x41, 2])])
        #expect(byMarker[0].isKeyFrame == false)
        #expect(byMarker[0].parameterSets != nil)

        #expect(try depacketizer.push(#require(packet(seq: 3, ts: 2000, payload: [0x41, 3]))).isEmpty)
        let byTimestamp = depacketizer.push(try #require(packet(seq: 4, ts: 3000, marker: true, payload: [0x41, 4])))
        #expect(byTimestamp.map(\.nalUnits) == [[Data([0x41, 3])], [Data([0x41, 4])]])
    }
}
