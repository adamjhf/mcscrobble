import Foundation
import Testing
@testable import ScrobbleCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite struct LastFMClientTests {
    private let credentials = LastFMCredentials(apiKey: "KEY", sharedSecret: "SECRET")

    private func play(_ artist: String, _ title: String, at offset: Int, album: String? = nil, duration: TimeInterval? = nil) -> Play {
        Play(
            id: UUID(), track: Track(id: title, title: title, artist: artist, album: album, duration: duration),
            detectedAt: start, startedAt: start.addingTimeInterval(TimeInterval(offset)), uncertainty: 0, status: .pending
        )
    }

    /// The form fields of the request the client sends for `plays`.
    private func sentFields(_ plays: [Play], body: String) async throws -> [String: String] {
        let captured = Captured()
        let transport = StubTransport(body: body) { captured.set($0) }
        _ = try await LastFMClient(credentials: credentials, transport: transport).scrobble(plays, sessionKey: "SK")
        let form = String(decoding: captured.request!.httpBody!, as: UTF8.self)
        return Dictionary(uniqueKeysWithValues: form.split(separator: "&").map { pair in
            let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding! }
            return (parts[0], parts.count > 1 ? parts[1] : "")
        })
    }

    private func accepted(_ count: Int) -> String {
        let one = ##"{"ignoredMessage":{"code":"0","#text":""},"timestamp":"1"}"##
        let list = count == 1 ? one : "[" + Array(repeating: one, count: count).joined(separator: ",") + "]"
        return #"{"scrobbles":{"scrobble":\#(list),"@attr":{"accepted":\#(count),"ignored":0}}}"#
    }

    @Test func md5MatchesTheRFCTestSuite() {
        #expect(MD5.hexDigest("") == "d41d8cd98f00b204e9800998ecf8427e")
        #expect(MD5.hexDigest("abc") == "900150983cd24fb0d6963f7d28e17f72")
        #expect(MD5.hexDigest("message digest") == "f96b697d7cb7938d525a2f31aaf161d0")
        #expect(
            MD5.hexDigest("12345678901234567890123456789012345678901234567890123456789012345678901234567890")
                == "57edf4a22be3c955ac49da2e2107b67a"
        )
    }

    @Test func signatureMatchesTheDocumentedExample() {
        // https://www.last.fm/api/desktopauth: md5("api_keyxxxxxxxxxxmethodauth.getSessiontokenyyyyyyilovecher")
        let signature = LastFMClient.signature(
            ["method": "auth.getSession", "token": "yyyyyy", "api_key": "xxxxxxxxxx"], sharedSecret: "ilovecher"
        )
        #expect(signature == "b87d61da3cda91a8b6746c4aef55d6f8")
    }

    @Test func batchIsSignedWithParametersInByteOrder() async throws {
        // With eleven plays, "artist[10]" must sort before "artist[1]". Expected value computed
        // independently with Python's hashlib.
        let plays = (0..<11).map { play("A\($0)", "T\($0)", at: $0) }
        let fields = try await sentFields(plays, body: accepted(11))
        #expect(fields["api_sig"] == "bf86c010ce878a5a0caff99bfac453f4")
        #expect(fields["format"] == "json")
    }

    @Test func scrobbleSendsTrackDetailsAndSignsUnencodedValues() async throws {
        let fields = try await sentFields([play("Sigur Rós", "Hoppípolla & more", at: 0)], body: accepted(1))
        #expect(fields["artist[0]"] == "Sigur Rós")
        #expect(fields["track[0]"] == "Hoppípolla & more")
        #expect(fields["timestamp[0]"] == "1800000000")
        #expect(fields["method"] == "track.scrobble")
        #expect(fields["sk"] == "SK")
        #expect(fields["api_sig"] == "0a7290ef782178fd9371d0efca16b379")
    }

    @Test func albumAndDurationAreSentInLastFMsForm() async throws {
        let fields = try await sentFields(
            [play("A", "T", at: 0, album: "Night Drive - Single", duration: 215.9)], body: accepted(1)
        )
        #expect(fields["album[0]"] == "Night Drive")
        #expect(fields["duration[0]"] == "215")
    }

    @Test func formBodyEscapesReservedCharacters() {
        #expect(LastFMClient.formEncode(["track[0]": "a&b=c d+é"]) == "track%5B0%5D=a%26b%3Dc%20d%2B%C3%A9")
    }

    @Test func verdictsAreReadPerScrobble() async throws {
        let body = """
        {"scrobbles":{"scrobble":[
          {"artist":{"corrected":"0","#text":"A"},"ignoredMessage":{"code":"0","#text":""},"timestamp":"1800000000"},
          {"artist":{"corrected":"0","#text":"B"},"ignoredMessage":{"code":"1","#text":"Artist name failed filter: B"},"timestamp":"1800000001"},
          {"artist":{"corrected":"0","#text":"C"},"ignoredMessage":{"code":5,"#text":""},"timestamp":"1800000002"}
        ],"@attr":{"accepted":1,"ignored":2}}}
        """
        let client = LastFMClient(credentials: credentials, transport: StubTransport(body: body))
        let results = try await client.scrobble([play("A", "1", at: 0), play("B", "2", at: 1), play("C", "3", at: 2)], sessionKey: "SK")
        #expect(results == [.accepted, .ignored(.artistFiltered), .ignored(.dailyLimitExceeded)])
    }

    @Test func singleScrobbleResponseIsAnObjectNotAnArray() async throws {
        let client = LastFMClient(credentials: credentials, transport: StubTransport(body: accepted(1)))
        #expect(try await client.scrobble([play("A", "1", at: 0)], sessionKey: "SK") == [.accepted])
    }

    @Test func responseWithTheWrongNumberOfVerdictsIsRejected() async {
        let client = LastFMClient(credentials: credentials, transport: StubTransport(body: accepted(1)))
        await #expect(throws: LastFMError.malformedResponse) {
            try await client.scrobble([play("A", "1", at: 0), play("B", "2", at: 1)], sessionKey: "SK")
        }
    }

    @Test func errorInTheBodyWinsOverTheHTTPStatus() async {
        let body = #"{"error":9,"message":"Invalid session key - Please re-authenticate"}"#
        let client = LastFMClient(credentials: credentials, transport: StubTransport(status: 200, body: body))
        let error = await #expect(throws: LastFMError.self) {
            try await client.scrobble([play("A", "1", at: 0)], sessionKey: "SK")
        }
        #expect(error == .api(code: 9, message: "Invalid session key - Please re-authenticate"))
        #expect(error?.needsAuthorization == true)
        #expect(error?.isRetryable == false)
    }

    @Test func serverFailureWithoutABodyIsRetryable() async {
        let client = LastFMClient(credentials: credentials, transport: StubTransport(status: 503, body: "<html>"))
        let error = await #expect(throws: LastFMError.self) {
            try await client.scrobble([play("A", "1", at: 0)], sessionKey: "SK")
        }
        #expect(error == .http(status: 503))
        #expect(error?.isRetryable == true)
    }

    @Test func onlyTransientErrorsAreRetryable() {
        for code in [8, 11, 16, 29] { #expect(LastFMError.api(code: code, message: "").isRetryable) }
        for code in [4, 6, 9, 10, 13, 26] { #expect(!LastFMError.api(code: code, message: "").isRetryable) }
    }

    @Test func desktopAuthenticationFlow() async throws {
        let tokenClient = LastFMClient(credentials: credentials, transport: StubTransport(body: #"{"token":"TOKEN"}"#))
        let token = try await tokenClient.requestToken()
        #expect(token == "TOKEN")
        #expect(tokenClient.authorizationURL(token: token).absoluteString == "https://www.last.fm/api/auth/?api_key=KEY&token=TOKEN")

        let pending = LastFMClient(
            credentials: credentials,
            transport: StubTransport(status: 403, body: #"{"error":14,"message":"Unauthorized Token"}"#)
        )
        await #expect(throws: LastFMError.api(code: 14, message: "Unauthorized Token")) {
            try await pending.session(token: token)
        }

        let approved = LastFMClient(
            credentials: credentials,
            transport: StubTransport(body: #"{"session":{"name":"adam-test","key":"SESSION","subscriber":0}}"#)
        )
        #expect(try await approved.session(token: token) == LastFMSession(username: "adam-test", key: "SESSION"))
    }
}

private final class Captured: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: URLRequest?

    var request: URLRequest? { lock.withLock { stored } }
    func set(_ request: URLRequest) { lock.withLock { stored = request } }
}
