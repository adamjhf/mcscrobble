import Foundation
import Testing
@testable import ScrobbleCore

@Suite struct ScrobbleEngineTests {
    private let clock = Clock()
    private let source = FakeSource()
    private let submitter = FakeSubmitter()
    private let store = MemoryStore()

    private func makeEngine() throws -> ScrobbleEngine {
        try ScrobbleEngine(source: source, store: store, submitter: submitter, now: { [clock] in clock.now })
    }

    /// An engine that has taken `names` (newest first) as its baseline.
    private func engine(knowing names: String) async throws -> ScrobbleEngine {
        let engine = try makeEngine()
        source.set(tracks(names))
        _ = await engine.sync()
        return engine
    }

    private func play(_ names: String, before known: String, after seconds: TimeInterval = 60) {
        source.set(tracks(names) + tracks(known))
        clock.advance(seconds)
    }

    @Test func earlierPlaysAreSentOnlyWhenAskedFor() async throws {
        let engine = try await engine(knowing: "A B C")
        #expect(submitter.batches.isEmpty)

        // 200-second tracks: A and B are taken to have started within 400 seconds of the first run.
        let report = await engine.scrobbleEarlierPlays(since: clock.now.addingTimeInterval(-400))
        #expect(report == .init(newPlays: 2, submitted: 2))
        #expect(submitter.titles == ["B", "A"])

        // The offer is taken once, also across restarts.
        #expect(await engine.scrobbleEarlierPlays(since: .distantPast) == .init())
        #expect(await (try makeEngine()).scrobbleEarlierPlays(since: .distantPast) == .init())
        #expect(submitter.titles == ["B", "A"])
    }

    @Test func detectedPlayIsScrobbledOnceAcrossRestarts() async throws {
        let engine = try await engine(knowing: "A B C")
        #expect(submitter.batches.isEmpty)

        play("D", before: "A B C")
        let report = await engine.sync()
        #expect(report == .init(newPlays: 1, submitted: 1))
        #expect(submitter.titles == ["D"])
        #expect(submitter.batches[0][0].startedAt == clock.now.addingTimeInterval(-30))

        // A new process with the same saved state sees the same history.
        let restarted = try makeEngine()
        clock.advance(60)
        #expect(await restarted.sync() == .init())
        #expect(submitter.titles == ["D"])
    }

    @Test func playsWaitThroughAnOutageAtLastFMAndGoOutInOrder() async throws {
        let engine = try await engine(knowing: "A")
        submitter.failNext(.api(code: 16, message: "The service is temporarily unavailable"))
        play("B", before: "A")
        let failed = await engine.sync()
        #expect(failed.submitted == 0)
        #expect(failed.submitError == "Last.fm error 16: The service is temporarily unavailable")
        #expect(!failed.needsLastFMAuthorization)

        // Still backing off: the next poll detects C but does not contact Last.fm.
        play("C", before: "B A", after: 30)
        _ = await engine.sync()
        #expect(submitter.batches.count == 1)

        clock.advance(60)
        let recovered = await engine.sync()
        #expect(recovered.submitted == 2)
        #expect(submitter.batches.last?.map(\.track.title) == ["B", "C"])
        // The retry carries the timestamp the play was first given.
        #expect(submitter.batches[0][0].startedAt == submitter.batches[1][0].startedAt)
    }

    @Test func backoffGrowsAndManualSyncOverridesIt() async throws {
        let engine = try await engine(knowing: "A")
        play("B", before: "A")
        submitter.failNext(.transport("offline"))
        submitter.failNext(.transport("offline"))
        _ = await engine.sync() // fails; wait 60 s
        clock.advance(61)
        _ = await engine.sync() // fails again; wait 120 s
        clock.advance(61)
        _ = await engine.sync() // too early
        #expect(submitter.batches.count == 2)
        let forced = await engine.sync(force: true)
        #expect(forced.submitted == 1)
    }

    @Test func revokedSessionKeepsPlaysAndAsksForAuthorization() async throws {
        let engine = try await engine(knowing: "A")
        submitter.failNext(.api(code: 9, message: "Invalid session key"))
        play("B", before: "A")
        let report = await engine.sync()
        #expect(report.needsLastFMAuthorization)
        #expect(await engine.state.titles(.pending) == "B")

        await engine.setSubmitter(submitter) // signed in again
        #expect(await engine.sync().submitted == 1)
    }

    @Test func appleMusicFailureLosesNothing() async throws {
        let engine = try await engine(knowing: "A")
        play("B", before: "A")
        source.setFailing(true)
        let report = await engine.sync()
        #expect(report.historyError != nil)
        #expect(report.newPlays == 0)

        // B is found once Apple answers again, placed in the middle of the longer window.
        source.setFailing(false)
        clock.advance(3600)
        #expect(await engine.sync().submitted == 1)
        #expect(submitter.batches[0][0].startedAt == clock.now.addingTimeInterval(-1830))
    }

    @Test func pollReadsOnePageUnlessTheKnownHistoryIsFurtherDown() async throws {
        let known = (0..<90).map { "K\($0)" }.joined(separator: " ")
        let engine = try await engine(knowing: known)
        #expect(source.requestedOffsets == [0, 30, 60]) // the first run reads everything

        play("N1", before: known)
        _ = await engine.sync()
        #expect(source.requestedOffsets == [0])

        // 70 plays during an outage push the known history to the third page.
        let missed = (0..<70).map { "M\($0)" }
        source.set(missed.reversed().map { track($0) } + tracks("N1 " + known))
        clock.advance(6 * 3600)
        let report = await engine.sync()
        #expect(source.requestedOffsets == [0, 30, 60])
        #expect(report.newPlays == 70)
        #expect(report.submitted == 70)
        #expect(submitter.batches.map(\.count) == [1, 50, 20])
        #expect(Array(submitter.titles.dropFirst()) == missed)
    }

    @Test func dailyLimitStopsSendingAndKeepsThePlays() async throws {
        let engine = try await engine(knowing: "A")
        submitter.setVerdict { _ in .ignored(.dailyLimitExceeded) }
        play("C B", before: "A", after: 600)
        #expect(await engine.sync().submitted == 0)
        clock.advance(60)
        _ = await engine.sync()
        #expect(submitter.batches.count == 1)

        submitter.setVerdict { _ in .accepted }
        clock.advance(15 * 60)
        #expect(await engine.sync().submitted == 2)
    }

    @Test func pausingStopsDetectionFromScrobblingAndHoldsTheQueue() async throws {
        let engine = try await engine(knowing: "A")
        submitter.failNext(.transport("offline"))
        play("B", before: "A")
        _ = await engine.sync() // B stays pending

        try await engine.setPaused(true)
        play("C", before: "B A")
        _ = await engine.sync(force: true)
        #expect(submitter.batches.count == 1)

        try await engine.setPaused(false)
        clock.advance(60)
        #expect(await engine.sync(force: true).submitted == 1)
        #expect(submitter.batches.last?.map(\.track.title) == ["B"])
        #expect(await engine.state.titles(.skipped) == "C")
    }

    @Test func stateSurvivesOnDiskAndUnreadableFilesAreSetAside() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = JSONFileStore(url: directory.appendingPathComponent("state.json"))
        #expect(try file.load() == nil)

        var state = ScrobblerState.knowing("A B")
        state.isPaused = true
        try file.save(state)
        let loaded = try #require(try file.load())
        #expect(loaded.titles == "A B")
        #expect(loaded.isPaused)
        #expect(loaded.plays[0].startedAt == state.plays[0].startedAt)

        try Data("not json".utf8).write(to: file.url)
        #expect(try file.load() == nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names.count == 1 && names[0].hasPrefix("state.unreadable-"))
    }
}

@Suite struct AppleMusicHistoryTests {
    @Test func pageRequestAsksForCatalogAndLibrarySongs() {
        #expect(
            AppleMusicHistory.pageURL(offset: 60).absoluteString
                == "https://api.music.apple.com/v1/me/recent/played/tracks?types=songs,library-songs&limit=30&offset=60"
        )
    }

    @Test func pageIsParsedIntoTracks() throws {
        let json = """
        {"next":"/v1/me/recent/played/tracks?offset=30&types=songs%2Clibrary-songs",
         "data":[
          {"id":"1440833098","type":"songs","attributes":{"name":"Hoppípolla","artistName":"Sigur Rós",
            "albumName":"Takk...","durationInMillis":268773,"playParams":{"id":"1440833098","kind":"song"}}},
          {"id":"i.eoD8YY7F69M2gA","type":"library-songs","attributes":{"name":"Demo","artistName":"Me"}},
          {"id":"broken","type":"songs"}
         ]}
        """
        let page = try AppleMusicHistory.parsePage(Data(json.utf8))
        #expect(page.nextOffset == 30)
        #expect(page.tracks == [
            Track(id: "1440833098", title: "Hoppípolla", artist: "Sigur Rós", album: "Takk...", duration: 268.773),
            Track(id: "i.eoD8YY7F69M2gA", title: "Demo", artist: "Me", isLibrary: true),
        ])
    }

    @Test func lastPageHasNoNextOffset() throws {
        #expect(try AppleMusicHistory.parsePage(Data(#"{"data":[]}"#.utf8)) == HistoryPage(tracks: [], nextOffset: nil))
    }

    @Test func sameSongUnderCatalogAndLibraryIDsIsOneTrack() {
        let catalog = Track(id: "1440833098", title: "Hoppípolla", artist: "Sigur Rós")
        let library = Track(id: "i.abc", title: "hoppipolla ", artist: "SIGUR  RÓS", isLibrary: true)
        #expect(catalog.key == library.key)
        #expect(catalog.key != Track(id: "1", title: "Hoppípolla (Live)", artist: "Sigur Rós").key)
    }
}
