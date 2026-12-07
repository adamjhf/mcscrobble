import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Last.fm's verdict on one submitted scrobble.
public enum ScrobbleResult: Equatable, Sendable {
    case accepted
    case ignored(IgnoredReason)
}

public enum IgnoredReason: Equatable, Sendable, CustomStringConvertible {
    case artistFiltered
    case trackFiltered
    case timestampTooOld
    case timestampTooNew
    case dailyLimitExceeded
    case other(code: Int, message: String)

    init(code: Int, message: String) {
        switch code {
        case 1: self = .artistFiltered
        case 2: self = .trackFiltered
        case 3: self = .timestampTooOld
        case 4: self = .timestampTooNew
        case 5: self = .dailyLimitExceeded
        default: self = .other(code: code, message: message)
        }
    }

    public var description: String {
        switch self {
        case .artistFiltered: "Last.fm ignores this artist"
        case .trackFiltered: "Last.fm ignores this track"
        case .timestampTooOld: "Too old for Last.fm"
        case .timestampTooNew: "Last.fm says the play time is in the future"
        case .dailyLimitExceeded: "Last.fm's daily scrobble limit is reached"
        case .other(let code, let message): message.isEmpty ? "Ignored by Last.fm (code \(code))" : message
        }
    }
}

public enum LastFMError: Error, Equatable, Sendable, CustomStringConvertible {
    case api(code: Int, message: String)
    case http(status: Int)
    case transport(String)
    case malformedResponse

    /// Whether sending the same request again later can succeed.
    public var isRetryable: Bool {
        switch self {
        // 8 operation failed, 11 service offline, 16 temporarily unavailable, 29 rate limited
        case .api(let code, _): [8, 11, 16, 29].contains(code)
        case .http(let status): status >= 500 || status == 429
        case .transport, .malformedResponse: true
        }
    }

    /// Whether the user must authorise the app again.
    public var needsAuthorization: Bool {
        // 4 authentication failed, 9 invalid session key, 14 unauthorised token, 15 token expired
        if case .api(let code, _) = self { return [4, 9, 14, 15].contains(code) }
        return false
    }

    public var description: String {
        switch self {
        case .api(let code, let message): "Last.fm error \(code): \(message)"
        case .http(let status): "Last.fm returned HTTP \(status)"
        case .transport(let message): message
        case .malformedResponse: "Last.fm sent a response that could not be read"
        }
    }
}

public struct LastFMCredentials: Equatable, Sendable {
    public var apiKey: String
    public var sharedSecret: String

    public init(apiKey: String, sharedSecret: String) {
        self.apiKey = apiKey
        self.sharedSecret = sharedSecret
    }
}

public struct LastFMSession: Codable, Equatable, Sendable {
    public var username: String
    public var key: String

    public init(username: String, key: String) {
        self.username = username
        self.key = key
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

/// The scrobbling and authentication methods of the Last.fm API: the ones that stay free of
/// charge for existing API keys under the December 2026 policy.
public struct LastFMClient: Sendable {
    public var credentials: LastFMCredentials
    public var transport: any HTTPTransport
    public var endpoint = URL(string: "https://ws.audioscrobbler.com/2.0/")!
    public var userAgent = "McScrobble/1.0"

    public init(credentials: LastFMCredentials, transport: any HTTPTransport) {
        self.credentials = credentials
        self.transport = transport
    }

    // MARK: Authentication (desktop flow)

    /// A request token, valid for 60 minutes, that the user approves in the browser.
    public func requestToken() async throws -> String {
        try await call(["method": "auth.getToken"], as: TokenResponse.self).token
    }

    public func authorizationURL(token: String) -> URL {
        var components = URLComponents(string: "https://www.last.fm/api/auth/")!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: credentials.apiKey),
            URLQueryItem(name: "token", value: token),
        ]
        return components.url!
    }

    /// Exchanges an approved token for a session key, which does not expire.
    /// Fails with API error 14 until the user has approved the token.
    public func session(token: String) async throws -> LastFMSession {
        let session = try await call(["method": "auth.getSession", "token": token], as: SessionResponse.self).session
        return LastFMSession(username: session.name, key: session.key)
    }

    // MARK: Scrobbling

    /// Sends up to 50 plays. The results are in the order of `plays`.
    public func scrobble(_ plays: [Play], sessionKey: String) async throws -> [ScrobbleResult] {
        precondition(plays.count <= ScrobblerState.batchSize)
        guard !plays.isEmpty else { return [] }
        var parameters = ["method": "track.scrobble", "sk": sessionKey]
        for (index, play) in plays.enumerated() {
            parameters["artist[\(index)]"] = play.track.artist
            parameters["track[\(index)]"] = play.track.title
            parameters["timestamp[\(index)]"] = String(Int(play.startedAt.timeIntervalSince1970))
            if let album = play.track.scrobbleAlbum { parameters["album[\(index)]"] = album }
            if let duration = play.track.duration { parameters["duration[\(index)]"] = String(Int(duration)) }
        }
        let response = try await call(parameters, as: ScrobbleResponse.self)
        let results = response.scrobbles.scrobble.map { scrobble -> ScrobbleResult in
            let code = scrobble.ignoredMessage?.code ?? 0
            return code == 0 ? .accepted : .ignored(IgnoredReason(code: code, message: scrobble.ignoredMessage?.text ?? ""))
        }
        // Without one verdict per play there is no telling which play a verdict belongs to.
        guard results.count == plays.count else { throw LastFMError.malformedResponse }
        return results
    }

    // MARK: Requests

    /// The `api_sig` for `parameters`: MD5 of the name-value pairs, sorted by name in byte order
    /// and concatenated, followed by the shared secret.
    public static func signature(_ parameters: [String: String], sharedSecret: String) -> String {
        let sorted = parameters.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
        return MD5.hexDigest(sorted.map { $0.key + $0.value }.joined() + sharedSecret)
    }

    func request(_ parameters: [String: String]) -> URLRequest {
        var parameters = parameters
        parameters["api_key"] = credentials.apiKey
        parameters["api_sig"] = LastFMClient.signature(parameters, sharedSecret: credentials.sharedSecret)
        parameters["format"] = "json" // not part of the signature

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(LastFMClient.formEncode(parameters).utf8)
        return request
    }

    static func formEncode(_ parameters: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        return parameters.sorted { $0.key < $1.key }
            .map { encode($0.key) + "=" + encode($0.value) }
            .joined(separator: "&")
    }

    private func call<Response: Decodable>(_ parameters: [String: String], as type: Response.Type) async throws -> Response {
        let data: Data, status: Int
        do {
            (data, status) = try await transport.send(request(parameters))
        } catch {
            throw LastFMError.transport(error.localizedDescription)
        }
        // Last.fm reports errors in the body, sometimes with HTTP 200.
        if let failure = try? JSONDecoder().decode(Failure.self, from: data) {
            throw LastFMError.api(code: failure.error, message: failure.message ?? "")
        }
        guard (200..<300).contains(status) else { throw LastFMError.http(status: status) }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw LastFMError.malformedResponse
        }
        return response
    }
}

private struct TokenResponse: Decodable {
    var token: String
}

private struct SessionResponse: Decodable {
    struct Session: Decodable {
        var name: String
        var key: String
    }

    var session: Session
}

private struct Failure: Decodable {
    var error: Int
    var message: String?
}

/// `track.scrobble` returns an object for one scrobble and an array for several, and encodes
/// numbers as strings.
private struct ScrobbleResponse: Decodable {
    struct Scrobbles: Decodable {
        var scrobble: [Scrobble]

        enum CodingKeys: CodingKey { case scrobble }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let many = try? container.decode([Scrobble].self, forKey: .scrobble) {
                scrobble = many
            } else {
                scrobble = [try container.decode(Scrobble.self, forKey: .scrobble)]
            }
        }
    }

    struct Scrobble: Decodable {
        var ignoredMessage: IgnoredMessage?
    }

    struct IgnoredMessage: Decodable {
        var code: Int
        var text: String

        enum CodingKeys: String, CodingKey {
            case code
            case text = "#text"
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let number = try? container.decode(Int.self, forKey: .code) {
                code = number
            } else {
                code = Int(try container.decode(String.self, forKey: .code)) ?? 0
            }
            text = (try? container.decode(String.self, forKey: .text)) ?? ""
        }
    }

    var scrobbles: Scrobbles
}

/// Sends requests with `URLSession`.
public struct URLSessionTransport: HTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        try await withCheckedThrowingContinuation { continuation in
            URLSession.shared.dataTask(with: request) { data, response, error in
                if let data, let response = response as? HTTPURLResponse {
                    continuation.resume(returning: (data, response.statusCode))
                } else {
                    continuation.resume(throwing: error ?? URLError(.badServerResponse))
                }
            }.resume()
        }
    }
}
