import Foundation

/// A song as Apple Music's listening history reports it.
public struct Track: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var album: String?
    /// Seconds. Missing for some library uploads.
    public var duration: TimeInterval?
    public var isLibrary: Bool

    public init(
        id: String, title: String, artist: String, album: String? = nil,
        duration: TimeInterval? = nil, isLibrary: Bool = false
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.isLibrary = isLibrary
    }

    /// Identity used to compare history snapshots.
    ///
    /// Apple reports the same song under a catalog ID or a library ID depending on the request
    /// and on server behaviour, so IDs are not stable. Artist and title are, and they are also
    /// what identifies a track on Last.fm.
    public var key: String {
        Track.normalize(artist) + "\u{1F}" + Track.normalize(title)
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Album name as Last.fm expects it: Apple appends " - Single" and " - EP" to release names.
    public var scrobbleAlbum: String? {
        guard var name = album, !name.isEmpty else { return nil }
        for suffix in [" - Single", " - EP"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
        }
        return name
    }
}
