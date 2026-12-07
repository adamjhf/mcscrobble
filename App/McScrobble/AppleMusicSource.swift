import Foundation
import MusicKit
import ScrobbleCore

/// Reads the recently played tracks of the signed-in Apple Music account.
///
/// `MusicDataRequest` adds the developer token and the music user token itself and renews
/// them, so there are no tokens to store or refresh here.
struct AppleMusicSource: HistorySource {
    func fetchPage(offset: Int) async throws -> HistoryPage {
        let request = MusicDataRequest(urlRequest: URLRequest(url: AppleMusicHistory.pageURL(offset: offset)))
        let response = try await request.response()
        return try AppleMusicHistory.parsePage(response.data)
    }
}
