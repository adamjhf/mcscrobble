import Foundation

/// One page of the recently played tracks list, newest first.
public struct HistoryPage: Sendable, Equatable {
    public var tracks: [Track]
    /// Offset of the next older page, or nil at the end of the history.
    public var nextOffset: Int?

    public init(tracks: [Track], nextOffset: Int?) {
        self.tracks = tracks
        self.nextOffset = nextOffset
    }
}

/// Where plays come from. Offsets count tracks from the newest play.
public protocol HistorySource: Sendable {
    func fetchPage(offset: Int) async throws -> HistoryPage
}

/// Request and response shapes of `GET /v1/me/recent/played/tracks`.
public enum AppleMusicHistory {
    /// The endpoint's maximum.
    public static let pageSize = 30

    public static func pageURL(offset: Int) -> URL {
        var components = URLComponents(string: "https://api.music.apple.com/v1/me/recent/played/tracks")!
        components.queryItems = [
            // Without both types Apple has at times dropped library songs from the list.
            URLQueryItem(name: "types", value: "songs,library-songs"),
            URLQueryItem(name: "limit", value: String(pageSize)),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        return components.url!
    }

    public static func parsePage(_ data: Data) throws -> HistoryPage {
        let response = try JSONDecoder().decode(Response.self, from: data)
        let tracks = response.data.compactMap { item -> Track? in
            guard let attributes = item.attributes,
                  let title = attributes.name, !title.isEmpty,
                  let artist = attributes.artistName, !artist.isEmpty
            else { return nil }
            return Track(
                id: item.id,
                title: title,
                artist: artist,
                album: attributes.albumName,
                duration: attributes.durationInMillis.map { $0 / 1000 },
                isLibrary: item.type.hasPrefix("library-")
            )
        }
        let nextOffset = response.next
            .flatMap { URLComponents(string: $0)?.queryItems?.first { $0.name == "offset" }?.value }
            .flatMap { Int($0) }
        return HistoryPage(tracks: tracks, nextOffset: response.data.isEmpty ? nil : nextOffset)
    }

    private struct Response: Decodable {
        var data: [Item]
        var next: String?
    }

    private struct Item: Decodable {
        var id: String
        var type: String
        var attributes: Attributes?
    }

    private struct Attributes: Decodable {
        var name: String?
        var artistName: String?
        var albumName: String?
        var durationInMillis: Double?
    }
}
