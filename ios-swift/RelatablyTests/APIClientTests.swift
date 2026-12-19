import XCTest
@testable import Relatably

// MARK: - URLProtocol stub

/// Intercepts every request on sessions whose configuration registers it.
/// Static state is reset per test in `setUp`.
final class StubURLProtocol: URLProtocol {
    static var statusCode = 200
    static var responseData = Data()
    static var queuedPages: [Data] = []
    /// When true, never calls back on the client — exercises the timeout path.
    static var neverComplete = false
    private(set) static var requests: [URLRequest] = []
    private(set) static var lastBody: Data?

    static var lastRequest: URLRequest? { requests.last }

    static func reset() {
        statusCode = 200
        responseData = Data()
        queuedPages = []
        neverComplete = false
        requests = []
        lastBody = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        StubURLProtocol.requests.append(request)
        StubURLProtocol.lastBody = Self.readBody(of: request)
        if StubURLProtocol.neverComplete { return }
        guard let url = request.url,
              let response = HTTPURLResponse(
                url: url,
                statusCode: StubURLProtocol.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = Self.queuedPages.isEmpty ? Self.responseData : Self.queuedPages.removeFirst()
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// URLSession converts `httpBody` into `httpBodyStream` before the protocol sees it.
    private static func readBody(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: bufferSize)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

// MARK: - API client tests (fixtures: rn-extraction/core-libs.md §1 + §9.1)

final class APIClientTests: XCTestCase {

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
    }

    // MARK: Helpers

    private func makeClient(
        token: String? = nil,
        socialOwner: VoteOwner? = nil,
        identity: (() -> String?)? = nil,
        refresh: (() async -> String?)? = nil,
        requestTimeout: TimeInterval = 10,
        resourceTimeout: TimeInterval = 15
    ) -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        return APIClient(
            baseURL: "https://api.test",
            configuration: config,
            socialOwner: socialOwner,
            identityProvider: identity,
            voteTokenProvider: { _, forceRefresh in
                if forceRefresh { return await refresh?() }
                return token
            },
            tokenProvider: { token }
        )
    }

    private func stub(_ status: Int, _ body: String = "") {
        StubURLProtocol.statusCode = status
        StubURLProtocol.responseData = Data(body.utf8)
    }

    private var lastRequest: URLRequest? { StubURLProtocol.lastRequest }
    private var lastURL: String { lastRequest?.url?.absoluteString ?? "" }
    private var lastBodyString: String? {
        StubURLProtocol.lastBody.map { String(decoding: $0, as: UTF8.self) }
    }
    private var authHeader: String? { lastRequest?.value(forHTTPHeaderField: "authorization") }
    private var contentTypeHeader: String? { lastRequest?.value(forHTTPHeaderField: "content-type") }

    private func lastBodyJSON(file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        let data = try XCTUnwrap(StubURLProtocol.lastBody, "expected a request body", file: file, line: line)
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "body is not a JSON object", file: file, line: line
        )
    }

    private func expectAPIError<T>(
        _ expected: APIError,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ op: () async throws -> T
    ) async {
        do {
            _ = try await op()
            XCTFail("expected \(expected), got success", file: file, line: line)
        } catch let error as APIError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("expected APIError, got \(error)", file: file, line: line)
        }
    }

    // MARK: Configuration contract (2.1a hardening)

    func testProductionDefaultConfigurationTimeouts() {
        let config = APIClient.makeDefaultConfiguration()
        XCTAssertEqual(config.timeoutIntervalForRequest, 10)
        XCTAssertEqual(config.timeoutIntervalForResource, 15)

        let client = APIClient()
        XCTAssertEqual(client.session.configuration.timeoutIntervalForRequest, 10)
        XCTAssertEqual(client.session.configuration.timeoutIntervalForResource, 15)
    }

    func testProductionEndpointIgnoresUserDefaultsOutsideDebug() throws {
        let suite = "APIClientTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(APIClient.resolveBaseURL(defaults: defaults), "https://relatably.vercel.app")
        defaults.set("http://127.0.0.1:9", forKey: "apiBaseURL")
        #if DEBUG
        XCTAssertEqual(APIClient.resolveBaseURL(defaults: defaults), "http://127.0.0.1:9")
        #else
        XCTAssertEqual(APIClient.resolveBaseURL(defaults: defaults), APIClient.productionBaseURL)
        #endif
    }

    // MARK: fetchTodayQuestion (#1)

    func testFetchTodayQuestion() async throws {
        stub(200, #"{"id":"q1","text":"what's the best excuse?"}"#)
        let question = try await makeClient(token: "id-token-1").fetchTodayQuestion()
        XCTAssertEqual(lastRequest?.httpMethod, "GET")
        XCTAssertTrue(lastURL.hasSuffix("/api/questions/today"), lastURL)
        XCTAssertNil(authHeader, "fetchTodayQuestion must not send auth")
        XCTAssertEqual(question, TodayQuestion(id: "q1", text: "what's the best excuse?"))
    }

    // MARK: fetchAuthMe (#5) — §9.1 rows 1–2

    func testFetchAuthMeUsesReadOnlyGETWithAuthAndNoBody() async throws {
        stub(200, #"{"uid":"u1","handle":null,"is_public":true,"locale":"en","shadowbanned":false}"#)
        let me = try await makeClient(token: "id-token-1").fetchAuthMe()

        XCTAssertEqual(lastRequest?.httpMethod, "GET")
        XCTAssertTrue(lastURL.hasSuffix("/api/auth/me"), lastURL)
        XCTAssertEqual(authHeader, "Bearer id-token-1")
        XCTAssertNil(StubURLProtocol.lastBody)
        XCTAssertNil(contentTypeHeader, "no JSON body → no content-type header")
        XCTAssertEqual(me.uid, "u1")
        XCTAssertNil(me.handle)
        XCTAssertTrue(me.isPublic)
        XCTAssertEqual(me.locale, "en")
        XCTAssertFalse(me.shadowbanned)
    }

    func testAuthorizationHeaderResolvableViaLowercaseName() async throws {
        // The client sets the header with the lowercase name "authorization"
        // (core-libs.md red flag 10). Foundation canonicalizes known header keys
        // ("authorization" → "Authorization") inside URLRequest.setValue itself, so the
        // literal key casing is unobservable at any URLSession layer — for the RN app
        // (fetch → NSURLSession) exactly as for this port. Over HTTP/2 (Vercel) the
        // name is lowercased on the wire by protocol mandate, so server-visible
        // semantics are identical. Strongest observable contract: exactly one
        // authorization header, exact value, resolvable via the lowercase name.
        stub(200, #"{"uid":"u1","handle":null,"is_public":true,"locale":"en","shadowbanned":false}"#)
        _ = try await makeClient(token: "id-token-1").fetchAuthMe()
        XCTAssertEqual(lastRequest?.value(forHTTPHeaderField: "authorization"), "Bearer id-token-1")
        let authKeys = (lastRequest?.allHTTPHeaderFields ?? [:]).keys
            .filter { $0.caseInsensitiveCompare("authorization") == .orderedSame }
        XCTAssertEqual(authKeys.count, 1, "exactly one authorization header, got \(Array(authKeys))")
    }

    func testFetchAuthMeWithoutTokenStillSendsRequestAndThrows() async {
        stub(401, #"{"error":"unauthorized"}"#)
        await expectAPIError(.http(401)) {
            try await self.makeClient(token: nil).fetchAuthMe()
        }
        XCTAssertEqual(StubURLProtocol.requests.count, 1, "request must still be sent without a token")
        XCTAssertNil(authHeader, "no token → no authorization header")
    }

    func testProfileSettingRequiresBoundAccountAndEchoedVisibility() async throws {
        let client = makeClient(token: "test", socialOwner: VoteOwner(userID: "u1"), identity: { "u1" })
        stub(200, #"{"uid":"u1","handle":null,"is_public":true,"locale":"en","shadowbanned":false}"#)
        await expectAPIError(.http(401)) {
            try await self.makeClient(token: "test").setProfileVisibility(isPublic: true)
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
        let me = try await client.setProfileVisibility(isPublic: true)
        XCTAssertTrue(me.isPublic)
        XCTAssertEqual(lastRequest?.httpMethod, "POST")
        XCTAssertTrue(lastURL.hasSuffix("/api/auth/me"))
        XCTAssertEqual(lastBodyString, #"{"is_public":true}"#)
        XCTAssertEqual(authHeader, "Bearer test")
        await expectAPIError(.invalidResponse) {
            try await client.setProfileVisibility(isPublic: false)
        }
        XCTAssertEqual(lastBodyString, #"{"is_public":false}"#)
        stub(200, #"{"uid":"u2","handle":null,"is_public":false,"locale":"en","shadowbanned":false}"#)
        await expectAPIError(.invalidResponse) {
            try await client.setProfileVisibility(isPublic: false)
        }
    }

    // MARK: friends (#6–#9) — §9.1 rows 3–6

    func testRequestFriendBodyAndResult() async throws {
        stub(200, #"{"id":"fid","status":"pending"}"#)
        let result = try await makeClient(token: "id-token-1").requestFriend(targetUserId: "u2")

        XCTAssertEqual(lastRequest?.httpMethod, "POST")
        XCTAssertTrue(lastURL.hasSuffix("/api/friends/request"), lastURL)
        XCTAssertEqual(lastBodyString, #"{"target_user_id":"u2"}"#)
        XCTAssertEqual(contentTypeHeader, "application/json")
        XCTAssertEqual(authHeader, "Bearer id-token-1")
        XCTAssertEqual(result, FriendMutationResponse(id: "fid", status: "pending"))
    }

    func testAcceptFriendBody() async throws {
        stub(200, #"{"id":"fid","status":"accepted"}"#)
        let result = try await makeClient(token: "id-token-1").acceptFriend(friendshipId: "fid")

        XCTAssertEqual(lastRequest?.httpMethod, "POST")
        XCTAssertTrue(lastURL.hasSuffix("/api/friends/accept"), lastURL)
        XCTAssertEqual(lastBodyString, #"{"friendship_id":"fid"}"#)
        XCTAssertEqual(result.status, "accepted")
    }

    func testRemoveFriendUsesDELETE() async throws {
        stub(200, #"{"ok":true}"#)
        try await makeClient(token: "id-token-1").removeFriend(friendshipId: "fid")
        XCTAssertEqual(lastRequest?.httpMethod, "DELETE")
        XCTAssertTrue(lastURL.hasSuffix("/api/friends/fid"), lastURL)
        XCTAssertEqual(authHeader, "Bearer id-token-1")
    }

    func testFetchFriendsReturnsFriendships() async throws {
        stub(200, #"{"friendships":[{"id":"f1","friend_user_id":"u9","handle":null,"locale":"en","status":"pending","direction":"incoming"}]}"#)
        let response = try await makeClient(token: "id-token-1").fetchFriends()

        XCTAssertEqual(lastRequest?.httpMethod, "GET")
        XCTAssertTrue(lastURL.hasSuffix("/api/friends"), lastURL)
        XCTAssertEqual(authHeader, "Bearer id-token-1")
        XCTAssertEqual(response.friendships.count, 1)
        XCTAssertEqual(response.friendships[0].id, "f1")
        XCTAssertEqual(response.friendships[0].friendUserId, "u9")
        XCTAssertNil(response.friendships[0].handle)
        XCTAssertEqual(response.friendships[0].status, .pending)
        XCTAssertEqual(response.friendships[0].direction, .incoming)
        XCTAssertNil(response.nextCursor)
    }

    func testFriendPagesKeepOpaqueCursorOutOfURLsAndOnlySendItWhenRequested() async throws {
        let client = makeClient(token: "test", socialOwner: VoteOwner(userID: "me"), identity: { "me" })
        stub(200, #"{"friendships":[],"next_cursor":"Ab_-01"}"#)
        let first = try await client.fetchFriends()
        XCTAssertEqual(first.nextCursor, "Ab_-01")
        XCTAssertEqual(lastURL, "https://api.test/api/friends")
        XCTAssertNil(lastRequest?.value(forHTTPHeaderField: "X-Friends-After"))
        stub(200, #"{"friendships":[],"next_cursor":null}"#)
        let second = try await client.fetchFriends(after: first.nextCursor)
        XCTAssertNil(second.nextCursor)
        XCTAssertEqual(lastURL, "https://api.test/api/friends")
        XCTAssertEqual(lastRequest?.value(forHTTPHeaderField: "X-Friends-After"), "Ab_-01")
        XCTAssertNil(lastRequest?.value(forHTTPHeaderField: "X-Blocked-After"))
        XCTAssertEqual(authHeader, "Bearer test")
        stub(400)
        await expectAPIError(.http(400)) { try await client.fetchFriends(after: "stale") }
        for invalid in ["", "abc\r\nextra", String(repeating: "A", count: 2049)] {
            await expectAPIError(.invalidResponse) { try await client.fetchFriends(after: invalid) }
        }
        XCTAssertEqual(StubURLProtocol.requests.count, 3)
    }

    func testLeaderboardPartialIsOptionalForOlderServers() async throws {
        let client = makeClient(token: "test", socialOwner: VoteOwner(userID: "me"), identity: { "me" })
        stub(200, #"{"entries":[],"partial":true}"#)
        let partial = try await client.fetchLeaderboard(period: .daily, scope: .friends)
        XCTAssertEqual(partial.partial, true)
        stub(200, #"{"entries":[]}"#)
        let legacy = try await client.fetchLeaderboard(period: .daily, scope: .friends)
        XCTAssertNil(legacy.partial)
    }

    // MARK: fetchLeaderboard (#10) — §9.1 rows 7–8

    func testGuestGlobalBoardOmitsAuthAndGuestCannotFetchFriends() async throws {
        stub(200, #"{"entries":[]}"#)
        let client = makeClient(token: "ignored", socialOwner: VoteOwner(userID: nil), identity: { nil })
        let response = try await client.fetchLeaderboard(period: .daily, scope: .global)

        XCTAssertTrue(lastURL.contains("period=daily"), lastURL)
        XCTAssertTrue(lastURL.contains("scope=global"), lastURL)
        XCTAssertFalse(lastURL.contains("limit="), "limit only when provided: \(lastURL)")
        XCTAssertNil(authHeader)
        XCTAssertTrue(response.entries.isEmpty)
        await expectAPIError(.http(401)) {
            try await client.fetchLeaderboard(period: .daily, scope: .friends)
        }
        await expectAPIError(.http(401)) { try await client.fetchFriends() }
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }

    func testBothBoardScopesSendBoundAccountAuthWithoutCaching() async throws {
        stub(200, #"{"entries":[]}"#)
        let client = makeClient(token: "test", socialOwner: VoteOwner(userID: "me"), identity: { "me" })
        for scope in [LeaderboardScope.global, .friends] {
            _ = try await client.fetchLeaderboard(period: .daily, scope: scope)
            XCTAssertEqual(authHeader, "Bearer test")
            XCTAssertEqual(lastRequest?.cachePolicy, .reloadIgnoringLocalCacheData)
            XCTAssertEqual(lastRequest?.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        }
    }

    func testSocialClientNeverDowngradesToGuestOrUsesTheNextAccountsCredentials() async {
        let signedIn = VoteOwner(userID: "first")
        let missing = makeClient(socialOwner: signedIn, identity: { "first" })
        let changed = makeClient(token: "next", socialOwner: signedIn, identity: { "next" })
        let guest = makeClient(token: "next", socialOwner: VoteOwner(userID: nil), identity: { "next" })
        for client in [missing, changed, guest] {
            await expectAPIError(.http(401)) {
                try await client.fetchLeaderboard(period: .daily, scope: .global)
            }
            await expectAPIError(.http(401)) { try await client.fetchAuthMe() }
            await expectAPIError(.http(401)) { try await client.blockUser(targetUserId: "other") }
            await expectAPIError(.http(401)) { try await client.unblockUser(targetUserId: "other") }
            await expectAPIError(.http(401)) { try await client.deleteAccount() }
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testSignOutAfterNetworkRequestDiscardsPrivateResult() async {
        stub(200, #"{"friendships":[]}"#)
        let client = makeClient(token: "test", socialOwner: VoteOwner(userID: "me"), identity: {
            StubURLProtocol.requests.isEmpty ? "me" : nil
        })
        await expectAPIError(.http(401)) { try await client.fetchFriends() }
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }

    func testRefreshingFriendshipMutationRetainsTheOriginalRevisionOnlyForTheSameUser() async throws {
        let id = String(repeating: "a", count: 40) + "~" + String(repeating: "1", count: 32)
        stub(401)
        var user = "one"
        let client = makeClient(token: "expired", socialOwner: VoteOwner(userID: "one"), identity: { user }, refresh: {
            user = "two"
            return "next"
        })
        await expectAPIError(.http(401)) { try await client.removeFriend(friendshipId: id) }
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
        XCTAssertTrue(lastURL.hasSuffix("/api/friends/" + id))
        XCTAssertEqual(authHeader, "Bearer expired")
        let same = makeClient(token: "expired", socialOwner: VoteOwner(userID: "one"), identity: { "one" }, refresh: {
            "renewed"
        })
        await expectAPIError(.http(401)) { try await same.acceptFriend(friendshipId: id) }
        XCTAssertEqual(StubURLProtocol.requests.count, 3)
        XCTAssertEqual(authHeader, "Bearer renewed")
        XCTAssertEqual(try lastBodyJSON()["friendship_id"] as? String, id)
    }

    func testLeaderboardFriendsSendsAuth() async throws {
        stub(200, #"{"entries":[]}"#)
        _ = try await makeClient(token: "id-token-1")
            .fetchLeaderboard(period: .weekly, scope: .friends)

        XCTAssertTrue(lastURL.contains("period=weekly"), lastURL)
        XCTAssertTrue(lastURL.contains("scope=friends"), lastURL)
        XCTAssertEqual(authHeader, "Bearer id-token-1", "friends scope must send auth")
    }

    func testLeaderboardLimitParamOnlyWhenProvided() async throws {
        stub(200, #"{"entries":[]}"#)
        _ = try await makeClient().fetchLeaderboard(period: .alltime, scope: .global, limit: 25)
        XCTAssertTrue(lastURL.contains("period=alltime"), lastURL)
        XCTAssertTrue(lastURL.contains("limit=25"), lastURL)
    }

    // MARK: fetchArchive (#12) — §9.1 rows 9–11

    func testFetchArchiveNoCursor() async throws {
        stub(200, #"{"tiles":[],"next_cursor":null}"#)
        let page = try await makeClient().fetchArchive()

        XCTAssertTrue(lastURL.hasSuffix("/api/archive"), lastURL)
        XCTAssertFalse(lastURL.contains("?"), "no cursor → no query string: \(lastURL)")
        XCTAssertNil(authHeader)
        XCTAssertTrue(page.tiles.isEmpty)
        XCTAssertNil(page.nextCursor)
    }

    func testFetchArchiveCursorEncoding() async throws {
        stub(200, #"{"tiles":[],"next_cursor":null}"#)
        _ = try await makeClient().fetchArchive(cursor: "2026-05-08T00:00:00.000Z")
        XCTAssertTrue(
            lastURL.contains("cursor=2026-05-08T00%3A00%3A00.000Z"),
            "cursor must be percent-encoded like encodeURIComponent: \(lastURL)"
        )
    }

    func testFetchArchive500Throws() async {
        stub(500, "oops")
        await expectAPIError(.http(500)) { try await self.makeClient().fetchArchive() }
    }

    // MARK: fetchArchiveDetail (#13) — §9.1 rows 12–13

    func testFetchArchiveDetail() async throws {
        stub(200, #"{"id":"q1","text":"?","created_at":"x","top_clusters":[]}"#)
        let detail = try await makeClient().fetchArchiveDetail(questionId: "q1")
        XCTAssertTrue(lastURL.hasSuffix("/api/archive/q1"), lastURL)
        XCTAssertNil(authHeader)
        XCTAssertEqual(detail.id, "q1")
    }

    func testFetchArchiveDetail404Throws() async {
        stub(404, #"{"error":"not found"}"#)
        await expectAPIError(.http(404)) {
            try await self.makeClient().fetchArchiveDetail(questionId: "missing")
        }
    }

    // MARK: fetchYesterday (#4) — 404 → nil semantics

    func testFetchYesterday404ReturnsNil() async throws {
        stub(404, #"{"error":"not found"}"#)
        let result = try await makeClient().fetchYesterday(deviceToken: "fixture", owner: VoteOwner(userID: nil))
        XCTAssertNil(result, "fetchYesterday must return nil on 404, not throw")
    }

    func testFetchYesterdayKeepsDeviceAndAccountOutOfURL() async throws {
        stub(200, #"{"id":"q9","text":"coffee?","top_clusters":[{"id":"c1","canonical_text":"latte","submission_count":42,"final_rank":1,"final_pct_of_total":0.31}],"self_cluster_id":"c1"}"#)
        let yesterday = try await makeClient(token: "account-token", identity: { "user" })
            .fetchYesterday(deviceToken: "dt-1", owner: VoteOwner(userID: "user"))

        XCTAssertEqual(lastRequest?.httpMethod, "GET")
        XCTAssertEqual(lastURL, "https://api.test/api/yesterday")
        XCTAssertEqual(lastRequest?.value(forHTTPHeaderField: "X-Device-Token"), "dt-1")
        XCTAssertEqual(authHeader, "Bearer account-token")
        XCTAssertEqual(lastRequest?.cachePolicy, .reloadIgnoringLocalCacheData)
        let unwrapped = try XCTUnwrap(yesterday)
        XCTAssertEqual(unwrapped.id, "q9")
        XCTAssertEqual(unwrapped.selfClusterId, "c1")
        XCTAssertEqual(unwrapped.topClusters.count, 1)
        XCTAssertEqual(unwrapped.topClusters[0].canonicalText, "latte")
        XCTAssertEqual(unwrapped.topClusters[0].finalPctOfTotal, 0.31, accuracy: 1e-9)
    }

    func testFetchYesterdayOmitsQueryWithoutDeviceToken() async throws {
        stub(200, #"{"id":"q9","text":"coffee?","top_clusters":[],"self_cluster_id":null}"#)
        let yesterday = try await makeClient(token: "test", identity: { "user" })
            .fetchYesterday(owner: VoteOwner(userID: "user"))
        XCTAssertTrue(lastURL.hasSuffix("/api/yesterday"), lastURL)
        XCTAssertFalse(lastURL.contains("?"), "device_token only if provided: \(lastURL)")
        XCTAssertNil(yesterday?.selfClusterId ?? nil)
        XCTAssertNotNil(yesterday)
        XCTAssertNil(lastRequest?.value(forHTTPHeaderField: "X-Device-Token"))
        XCTAssertEqual(authHeader, "Bearer test")
    }

    func testGuestSendsDeviceHeaderAndNeverRefreshesAnAccount() async {
        stub(401)
        let client = makeClient(identity: { nil }, refresh: { XCTFail("Guest refresh"); return nil })
        await expectAPIError(.http(401)) {
            try await client.fetchYesterday(deviceToken: "device", owner: VoteOwner(userID: nil))
        }
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
        XCTAssertEqual(lastRequest?.value(forHTTPHeaderField: "X-Device-Token"), "device")
        XCTAssertNil(authHeader)
    }

    func testSignedInMissingTokenDoesNotSendGuestRequest() async {
        let client = makeClient(identity: { "user" })
        await expectAPIError(.http(401)) {
            try await client.fetchYesterday(deviceToken: "device", owner: VoteOwner(userID: "user"))
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testUnauthorizedRetriesAtMostOnceWithTheSameAccount() async {
        stub(401)
        let client = makeClient(token: "expired", identity: { "one" }, refresh: { "renewed" })
        await expectAPIError(.http(401)) {
            try await client.fetchYesterday(deviceToken: "device", owner: VoteOwner(userID: "one"))
        }
        XCTAssertEqual(StubURLProtocol.requests.map { $0.value(forHTTPHeaderField: "authorization") },
                       ["Bearer expired", "Bearer renewed"])
        XCTAssertTrue(StubURLProtocol.requests.allSatisfy {
            $0.value(forHTTPHeaderField: "X-Device-Token") == "device" && $0.url?.query == nil
        })
    }

    func testSwitchDuringRefreshDoesNotReplayDeletionUnderOtherAccount() async {
        stub(401)
        var user = "one"
        let client = makeClient(token: "expired", identity: { user }, refresh: {
            user = "two"
            return "other-account"
        })
        await expectAPIError(.http(401)) {
            try await client.deleteOwnSubmission(submissionId: "vote", deviceToken: "device", owner: VoteOwner(userID: "one"))
        }
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
        XCTAssertEqual(authHeader, "Bearer expired")
    }

    func testFetchYesterdayOtherErrorThrows() async {
        stub(500, "")
        await expectAPIError(.http(500)) {
            try await self.makeClient().fetchYesterday(deviceToken: "fixture", owner: VoteOwner(userID: nil))
        }
    }

    // MARK: submitAnswer (#2) — §1.3 error path

    func testAccountChangesBeforeTokenLookupNeverSendTheDraft() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let changes: [(String?, String?)] = [("one", "two"), ("one", nil), (nil, "two")]
        for (original, current) in changes {
            let client = APIClient(
                baseURL: "https://api.test", configuration: config, identityProvider: { current },
                voteTokenProvider: { _, _ in XCTFail("Should reject before touching credentials"); return nil }
            )
            let draft = SubmitRequest(questionId: "q", deviceToken: "d", rawText: "draft", dwellMs: 3001)
            await expectAPIError(.http(401)) {
                try await client.submitAnswer(draft, owner: VoteOwner(userID: original))
            }
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testCurrentVoteChecksTheOwnerAndOnlySendsPublicQuestionInURL() async throws {
        stub(200, #"{"question_id":"q 1","submission_id":"s","cluster_id":"c"}"#)
        let client = makeClient(token: "id-token", identity: { "one" })
        let vote = try await client.fetchCurrentVote(
            questionId: "q 1", deviceToken: "device", owner: VoteOwner(userID: "one")
        )
        XCTAssertEqual(vote, CurrentVote(submissionId: "s", clusterId: "c"))
        XCTAssertEqual(lastURL, "https://api.test/api/questions/today/vote?question_id=q%201")
        XCTAssertEqual(lastRequest?.httpMethod, "GET")
        XCTAssertEqual(lastRequest?.value(forHTTPHeaderField: "X-Device-Token"), "device")
        XCTAssertEqual(lastRequest?.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertEqual(authHeader, "Bearer id-token")
    }

    func testOnlyMatchingQuestionAndTwoExplicitNullsClearAnExistingVote() async throws {
        let client = makeClient()
        func checkVote() async throws -> CurrentVote? {
            try await client.fetchCurrentVote(questionId: "q", deviceToken: "d", owner: VoteOwner(userID: nil))
        }
        stub(200, #"{"question_id":"q","submission_id":null,"cluster_id":null}"#)
        let vote = try await checkVote()
        XCTAssertNil(vote)
        XCTAssertNil(authHeader)
        for malformed in [
            #"{"question_id":"q"}"#,
            #"{"question_id":"other","submission_id":null,"cluster_id":null}"#,
            #"{"question_id":"q","submission_id":"s","cluster_id":null}"#,
            #"{"question_id":"q","submission_id":"s","cluster_id":"demo-cl-1"}"#
        ] {
            stub(200, malformed)
            await expectAPIError(.invalidResponse) { try await checkVote() }
        }
        stub(404)
        await expectAPIError(.http(404)) { try await checkVote() }
    }

    func testSubmitReusesEntireBodyAndUUIDAfterTokenRefresh() async throws {
        stub(401)
        let nonce = UUID()
        var firstBody: Data?
        let client = makeClient(token: "old", identity: { "one" }, refresh: {
            firstBody = StubURLProtocol.lastBody
            self.stub(200, #"{"cluster_id":"c1","submission_count":7,"normalized_text":"flowers","submission_id":"s1"}"#)
            return "new"
        })
        let result = try await client.submitAnswer(SubmitRequest(
            questionId: "q", deviceToken: "d", rawText: "flowers", dwellMs: 3001, submissionNonce: nonce
        ), owner: VoteOwner(userID: "one"))
        XCTAssertEqual(result.submissionId, "s1")
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
        XCTAssertEqual(authHeader, "Bearer new")
        XCTAssertEqual(StubURLProtocol.lastBody, firstBody)
        XCTAssertEqual(try lastBodyJSON()["submission_nonce"] as? String, nonce.uuidString)
    }

    func testSubmitAnswerRequestShapeAndDecode() async throws {
        stub(200, #"{"cluster_id":"c1","submission_count":7,"normalized_text":"flowers","submission_id":"s1"}"#)
        let request = SubmitRequest(questionId: "q1", deviceToken: "d1", rawText: "  flowers ", dwellMs: 3200)
        let response = try await makeClient(token: "id-token-1", identity: { "user" })
            .submitAnswer(request, owner: VoteOwner(userID: "user"))

        XCTAssertEqual(lastRequest?.httpMethod, "POST")
        XCTAssertTrue(lastURL.hasSuffix("/api/submit"), lastURL)
        XCTAssertEqual(contentTypeHeader, "application/json")
        XCTAssertEqual(authHeader, "Bearer id-token-1")
        let body = try lastBodyJSON()
        XCTAssertEqual(body["question_id"] as? String, "q1")
        XCTAssertEqual(body["device_token"] as? String, "d1")
        XCTAssertEqual(body["raw_text"] as? String, "  flowers ", "raw_text must be sent untrimmed")
        XCTAssertEqual(body["dwell_ms"] as? Int, 3200)
        XCTAssertEqual(body.count, 4)
        XCTAssertEqual(response, SubmitResponse(
            clusterId: "c1", submissionCount: 7, normalizedText: "flowers", submissionId: "s1"
        ))
    }

    func testSubmitAnswerPrefersServerErrorString() async {
        stub(429, #"{"error":"slow down, one drop per day"}"#)
        await expectAPIError(.server("slow down, one drop per day")) {
            try await self.makeClient().submitAnswer(
                SubmitRequest(questionId: "q1", deviceToken: "d1", rawText: "x", dwellMs: 3000), owner: VoteOwner(userID: nil)
            )
        }
    }

    func testSubmitAnswerFallsBackToStatusMessage() async {
        stub(500, "<html>gateway error</html>")
        await expectAPIError(.server("submit: 500")) {
            try await self.makeClient().submitAnswer(
                SubmitRequest(questionId: "q1", deviceToken: "d1", rawText: "x", dwellMs: 3000), owner: VoteOwner(userID: nil)
            )
        }
    }

    // MARK: registerDevice (#3) — never authenticated

    func testRegisterDeviceNoAuthEvenWithToken() async throws {
        stub(200)
        try await makeClient(token: "id-token-1").registerDevice(
            DeviceRegisterPayload(deviceToken: "d1", fcmToken: "f1")
        )
        XCTAssertEqual(lastRequest?.httpMethod, "POST")
        XCTAssertTrue(lastURL.hasSuffix("/api/devices/register"), lastURL)
        XCTAssertNil(authHeader, "registerDevice is unauthenticated even when a token exists")
        XCTAssertEqual(contentTypeHeader, "application/json")
        let body = try lastBodyJSON()
        XCTAssertEqual(body["device_token"] as? String, "d1")
        XCTAssertEqual(body["fcm_token"] as? String, "f1")
    }

    // MARK: deleteOwnSubmission (#15) — DELETE with JSON body

    func testGuestOwnershipNeverIssuesAnAnonymousRequestWithoutAToken() async {
        let client = makeClient()
        let owner = VoteOwner(userID: nil)
        for token in [nil, ""] as [String?] {
            do {
                _ = try await client.fetchYesterday(deviceToken: token, owner: owner)
                XCTFail("No guest proof")
            } catch VoteTokenError.unavailable {} catch { XCTFail("Unexpected error") }
            do {
                _ = try await client.fetchCurrentVote(questionId: "q", deviceToken: token, owner: owner)
                XCTFail("No guest proof")
            } catch VoteTokenError.unavailable {} catch { XCTFail("Unexpected error") }
            do {
                try await client.deleteOwnSubmission(submissionId: "vote", deviceToken: token, owner: owner)
                XCTFail("No guest proof")
            } catch VoteTokenError.unavailable {} catch { XCTFail("Unexpected error") }
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testAccountOnlyVoteLookupAndDeletionRequireAuthenticatedIdentity() async throws {
        let owner = VoteOwner(userID: "user")
        let client = makeClient(token: "test", identity: { "user" })
        stub(200, #"{"question_id":"q","submission_id":"s","cluster_id":"c"}"#)
        let vote = try await client.fetchCurrentVote(questionId: "q", deviceToken: nil, owner: owner)
        XCTAssertEqual(vote?.submissionId, "s")
        XCTAssertNil(lastRequest?.value(forHTTPHeaderField: "X-Device-Token"))
        XCTAssertEqual(authHeader, "Bearer test")
        stub(200, #"{"ok":true}"#)
        try await client.deleteOwnSubmission(submissionId: "s", deviceToken: nil, owner: owner)
        XCTAssertEqual(lastBodyString, "{}")
        XCTAssertEqual(authHeader, "Bearer test")
        await expectAPIError(.http(401)) {
            try await self.makeClient(identity: { "user" }).deleteOwnSubmission(
                submissionId: "s", deviceToken: nil, owner: owner
            )
        }
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
    }

    func testDeleteOwnSubmissionDELETEWithJSONBody() async throws {
        stub(200, #"{"ok":true}"#)
        try await makeClient(token: "id-token-1", identity: { "user" })
            .deleteOwnSubmission(submissionId: "s1", deviceToken: "d1", owner: VoteOwner(userID: "user"))

        XCTAssertEqual(lastRequest?.httpMethod, "DELETE")
        XCTAssertTrue(lastURL.hasSuffix("/api/submissions/s1"), lastURL)
        XCTAssertEqual(lastBodyString, #"{"device_token":"d1"}"#)
        XCTAssertEqual(contentTypeHeader, "application/json")
        XCTAssertEqual(authHeader, "Bearer id-token-1")
    }

    func testVoteDeleteOnlyAcceptsConfirmedSuccessOrExplicitMissingVote() async throws {
        let client = makeClient()
        let guest = VoteOwner(userID: nil)
        stub(404, #"{"error":"not found"}"#)
        try await client.deleteOwnSubmission(submissionId: "vote", deviceToken: "d1", owner: guest)
        for body in ["", "<html>Not found</html>", #"{"error":"missing route"}"#, #"{"error":"not found","path":"other"}"#] {
            stub(404, body)
            await expectAPIError(.http(404)) {
                try await client.deleteOwnSubmission(submissionId: "vote", deviceToken: "d1", owner: guest)
            }
        }
        for body in ["", "<html>OK</html>", #"{"ok":false}"#, #"{"error":"not found"}"#] {
            stub(200, body)
            await expectAPIError(.invalidResponse) {
                try await client.deleteOwnSubmission(submissionId: "vote", deviceToken: "d1", owner: guest)
            }
        }
        stub(403, #"{"error":"not found"}"#)
        await expectAPIError(.http(403)) {
            try await client.deleteOwnSubmission(submissionId: "vote", deviceToken: "d1", owner: guest)
        }
    }

    func testMalformedVoteIDsCannotAppearAlreadyDeleted() async {
        stub(404, #"{"error":"not found"}"#)
        let client = makeClient()
        for id in ["", ".", "..", "a/b"] {
            await expectAPIError(.invalidResponse) {
                try await client.deleteOwnSubmission(submissionId: id, deviceToken: "d1", owner: VoteOwner(userID: nil))
            }
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    // MARK: blockUser (#16) / deleteAccount (#17)

    func testBlockUserPathAndNoBody() async throws {
        stub(200, #"{"ok":true}"#)
        try await makeClient(token: "id-token-1").blockUser(targetUserId: "u2")
        XCTAssertEqual(lastRequest?.httpMethod, "POST")
        XCTAssertTrue(lastURL.hasSuffix("/api/users/u2/block"), lastURL)
        XCTAssertNil(StubURLProtocol.lastBody)
        XCTAssertEqual(authHeader, "Bearer id-token-1")
    }

    func testAccountBlockPagesArePrivateDeduplicatedAndOrderedNewestFirst() async throws {
        let client = makeClient(token: "test", socialOwner: VoteOwner(userID: "me"), identity: { "me" })
        StubURLProtocol.queuedPages = [
            Data(#"{"blocked":[{"user_id":"a","handle":null,"blocked_at":5}],"next_cursor":"opaque"}"#.utf8),
            Data(#"{"blocked":[{"user_id":"a","handle":null,"blocked_at":5},{"user_id":"b","handle":null,"blocked_at":7}],"next_cursor":null}"#.utf8)
        ]
        let users = try await client.fetchBlockedUsers()
        XCTAssertEqual(users.map(\.user_id), ["b", "a"])
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
        XCTAssertTrue(StubURLProtocol.requests.allSatisfy {
            $0.url?.absoluteString == "https://api.test/api/users/blocked"
                && $0.value(forHTTPHeaderField: "authorization") == "Bearer test"
        })
        XCTAssertNil(StubURLProtocol.requests.first?.value(forHTTPHeaderField: "X-Blocked-After"))
        XCTAssertEqual(lastRequest?.value(forHTTPHeaderField: "X-Blocked-After"), "opaque")
        stub(200, #"{"ok":true}"#)
        try await client.unblockUser(targetUserId: "a")
        XCTAssertEqual(lastRequest?.httpMethod, "DELETE")
        XCTAssertTrue(lastURL.hasSuffix("/api/users/a/block"))
        XCTAssertNil(lastRequest?.value(forHTTPHeaderField: "X-Blocked-After"))
    }

    func testEmptyFilteredBlockPagesContinueToTheNextCursor() async throws {
        let client = makeClient(token: "test", socialOwner: VoteOwner(userID: "me"), identity: { "me" })
        StubURLProtocol.queuedPages = [
            Data(#"{"blocked":[],"next_cursor":"opaque"}"#.utf8),
            Data(#"{"blocked":[{"user_id":"a","handle":null,"blocked_at":5}],"next_cursor":null}"#.utf8)
        ]
        let users = try await client.fetchBlockedUsers()
        XCTAssertEqual(users.map(\.user_id), ["a"])
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
    }

    func testRepeatedBlockCursorAndUnconfirmedRemovalFailClosed() async {
        let client = makeClient(token: "test", socialOwner: VoteOwner(userID: "me"), identity: { "me" })
        stub(200, #"{"blocked":[{"user_id":"a","handle":null,"blocked_at":5}],"next_cursor":"same"}"#)
        await expectAPIError(.invalidResponse) { try await client.fetchBlockedUsers() }
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
        stub(200, #"{"ok":false}"#)
        await expectAPIError(.invalidResponse) { try await client.unblockUser(targetUserId: "a") }
        await expectAPIError(.invalidResponse) { try await client.blockUser(targetUserId: "a") }
        await expectAPIError(.invalidResponse) { try await client.removeFriend(friendshipId: "a") }
        stub(200, "<html></html>")
        await expectAPIError(.invalidResponse) { try await client.deleteAccount() }
        await expectAPIError(.invalidResponse) {
            try await client.reportContent(ReportPayload(targetType: .user, targetId: "a", reason: nil, deviceToken: nil))
        }
    }

    func testDeleteAccountPOSTAuth() async throws {
        stub(200, #"{"ok":true}"#)
        try await makeClient(token: "id-token-1").deleteAccount()
        XCTAssertEqual(lastRequest?.httpMethod, "POST")
        XCTAssertTrue(lastURL.hasSuffix("/api/account/delete"), lastURL)
        XCTAssertNil(StubURLProtocol.lastBody)
        XCTAssertEqual(authHeader, "Bearer id-token-1")
    }

    func testOnlyAnAcknowledgedDeletionCanFinishAfterSignOutAndNeverForANewUser() async throws {
        func deletingClient(next: String?) -> APIClient {
            makeClient(token: "test", socialOwner: VoteOwner(userID: "me"), identity: {
                StubURLProtocol.requests.isEmpty ? "me" : next
            })
        }
        stub(200, #"{"ok":true}"#)
        try await deletingClient(next: nil).deleteAccount()
        StubURLProtocol.reset()
        stub(200, #"{"ok":false}"#)
        await expectAPIError(.invalidResponse) { try await deletingClient(next: nil).deleteAccount() }
        StubURLProtocol.reset()
        stub(200, #"{"ok":true}"#)
        await expectAPIError(.http(401)) { try await deletingClient(next: "other").deleteAccount() }
    }

    // MARK: trackShare (#11) / reportContent (#14)

    func testTrackShare() async throws {
        stub(200, #"{"referral_code":"r123"}"#)
        let response = try await makeClient(token: "id-token-1").trackShare(
            ShareTrackRequest(bannerType: .calledIt, questionId: "q1", shareTarget: .igStory)
        )
        XCTAssertEqual(lastRequest?.httpMethod, "POST")
        XCTAssertTrue(lastURL.hasSuffix("/api/share/track"), lastURL)
        XCTAssertEqual(authHeader, "Bearer id-token-1")
        let body = try lastBodyJSON()
        XCTAssertEqual(body["banner_type"] as? String, "called_it")
        XCTAssertEqual(body["question_id"] as? String, "q1")
        XCTAssertEqual(body["share_target"] as? String, "ig_story")
        XCTAssertEqual(response.referralCode, "r123")
    }

    func testReportContentOmitsNilFields() async throws {
        stub(200, #"{"ok":true}"#)
        try await makeClient(token: "id-token-1").reportContent(
            ReportPayload(targetType: .cluster, targetId: "c1", reason: nil, deviceToken: "dt")
        )
        XCTAssertEqual(lastRequest?.httpMethod, "POST")
        XCTAssertTrue(lastURL.hasSuffix("/api/report"), lastURL)
        let body = try lastBodyJSON()
        XCTAssertEqual(body["target_type"] as? String, "cluster")
        XCTAssertEqual(body["target_id"] as? String, "c1")
        XCTAssertEqual(body["device_token"] as? String, "dt")
        XCTAssertNil(body["reason"], "nil optional fields must be omitted from the JSON body")
        XCTAssertEqual(body.count, 3)
    }

    func testReportContentFullPayload() async throws {
        stub(200, #"{"ok":true}"#)
        try await makeClient(token: "id-token-1").reportContent(
            ReportPayload(targetType: .cluster, targetId: "c1", reason: "blocked contributor", deviceToken: "dt")
        )
        let body = try lastBodyJSON()
        XCTAssertEqual(body["reason"] as? String, "blocked contributor")
        XCTAssertEqual(body.count, 4)
    }

    // MARK: path param percent-encoding

    func testPathParamsPercentEncoded() async throws {
        stub(200, #"{"id":"q 1/x","text":"?","created_at":"x","top_clusters":[]}"#)
        _ = try await makeClient().fetchArchiveDetail(questionId: "q 1/x")
        XCTAssertTrue(
            lastURL.hasSuffix("/api/archive/q%201%2Fx"),
            "path params must be percent-encoded incl. '/': \(lastURL)"
        )

        stub(200, #"{"ok":true}"#)
        try await makeClient(token: "t").blockUser(targetUserId: "u 2")
        XCTAssertTrue(lastURL.hasSuffix("/api/users/u%202/block"), lastURL)
    }

    // MARK: timeout (2.1a — the app must never hang)

    func testTimeoutWhenServerNeverReplies() async {
        StubURLProtocol.neverComplete = true
        // 2 s request timeout via the injectable configuration keeps the suite fast;
        // testProductionDefaultConfigurationTimeouts pins the production 10/15 values.
        let client = makeClient(requestTimeout: 2, resourceTimeout: 3)
        let start = Date()
        do {
            _ = try await client.fetchTodayQuestion()
            XCTFail("expected a timeout error")
        } catch {
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertGreaterThanOrEqual(elapsed, 1.0, "should not fail instantly")
            XCTAssertLessThan(elapsed, 8.0, "must time out promptly, took \(elapsed)s")
            XCTAssertEqual((error as? URLError)?.code, .timedOut, "got \(error)")
        }
    }
}

// MARK: - Model decode/encode fixtures (core-libs.md §2 verbatim)

final class ModelsCodableTests: XCTestCase {

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func encodeSorted<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    func testDecodeTodayQuestion() throws {
        let q = try decode(TodayQuestion.self, #"{"id":"q1","text":"hi"}"#)
        XCTAssertEqual(q, TodayQuestion(id: "q1", text: "hi"))
    }

    func testDecodeSubmitResponse() throws {
        let r = try decode(SubmitResponse.self, #"{"cluster_id":"c1","submission_count":7,"normalized_text":"ai","submission_id":"s1"}"#)
        XCTAssertEqual(r, SubmitResponse(clusterId: "c1", submissionCount: 7, normalizedText: "ai", submissionId: "s1"))
    }

    func testDecodeYesterdayNullSelfClusterId() throws {
        let y = try decode(Yesterday.self, #"{"id":"q9","text":"t","top_clusters":[{"id":"c1","canonical_text":"latte","submission_count":42,"final_rank":1,"final_pct_of_total":0.31}],"self_cluster_id":null}"#)
        XCTAssertNil(y.selfClusterId)
        XCTAssertEqual(y.topClusters[0].finalRank, 1)
        XCTAssertEqual(y.topClusters[0].submissionCount, 42)
    }

    func testDecodeAuthMeNullHandle() throws {
        let me = try decode(AuthMeResponse.self, #"{"uid":"u1","handle":null,"is_public":false,"locale":"de","shadowbanned":true}"#)
        XCTAssertEqual(me.uid, "u1")
        XCTAssertNil(me.handle)
        XCTAssertFalse(me.isPublic)
        XCTAssertTrue(me.shadowbanned)
    }

    func testDecodeFriendship() throws {
        let f = try decode(Friendship.self, #"{"id":"f1","friend_user_id":"u9","handle":"leo","locale":"en","status":"accepted","direction":"outgoing"}"#)
        XCTAssertEqual(f.handle, "leo")
        XCTAssertEqual(f.status, .accepted)
        XCTAssertEqual(f.direction, .outgoing)
    }

    func testDecodeLeaderboardEntryOptionalDailyRank() throws {
        let withRank = try decode(LeaderboardEntry.self, #"{"user_id":"u1","handle":"maya","score":1840,"daily_rank":1,"locale":"en-US"}"#)
        XCTAssertEqual(withRank.dailyRank, 1)
        XCTAssertEqual(withRank.score, 1840)

        let withoutRank = try decode(LeaderboardEntry.self, #"{"user_id":"u2","handle":null,"score":10,"locale":"de"}"#)
        XCTAssertNil(withoutRank.dailyRank)
        XCTAssertNil(withoutRank.handle)
    }

    func testDecodeArchivePage() throws {
        let page = try decode(ArchivePage.self, #"{"tiles":[{"question_id":"q1","question_text":"?","verdict_text":"the world said — X","top_clusters":["a","b"],"created_at":"2026-05-08T00:00:00.000Z"}],"next_cursor":"2026-05-07T00:00:00.000Z"}"#)
        XCTAssertEqual(page.nextCursor, "2026-05-07T00:00:00.000Z")
        XCTAssertEqual(page.tiles.count, 1)
        XCTAssertEqual(page.tiles[0].questionId, "q1")
        XCTAssertEqual(page.tiles[0].topClusters, ["a", "b"])
        XCTAssertEqual(page.tiles[0].createdAt, "2026-05-08T00:00:00.000Z")

        let empty = try decode(ArchivePage.self, #"{"tiles":[],"next_cursor":null}"#)
        XCTAssertNil(empty.nextCursor)
    }

    func testDecodeArchiveDetail() throws {
        let detail = try decode(ArchiveDetail.self, #"{"id":"q1","text":"?","created_at":"x","top_clusters":[{"id":"c1","canonical_text":"AI","submission_count":10,"final_rank":1,"final_pct_of_total":0.5}]}"#)
        XCTAssertEqual(detail.id, "q1")
        XCTAssertEqual(detail.createdAt, "x")
        XCTAssertEqual(detail.topClusters[0].canonicalText, "AI")
        XCTAssertEqual(detail.topClusters[0].finalPctOfTotal, 0.5, accuracy: 1e-9)
    }

    func testDecodeShareTrackResponse() throws {
        let r = try decode(ShareTrackResponse.self, #"{"referral_code":"r1"}"#)
        XCTAssertEqual(r.referralCode, "r1")
    }

    func testDecodeFriendMutationResponse() throws {
        let r = try decode(FriendMutationResponse.self, #"{"id":"fid","status":"pending"}"#)
        XCTAssertEqual(r, FriendMutationResponse(id: "fid", status: "pending"))
    }

    func testEncodeSubmitRequestSnakeCase() throws {
        let json = try encodeSorted(SubmitRequest(questionId: "q1", deviceToken: "d1", rawText: " hi ", dwellMs: 3200))
        XCTAssertEqual(json, #"{"device_token":"d1","dwell_ms":3200,"question_id":"q1","raw_text":" hi "}"#)
    }

    func testEncodeDeviceRegisterPayload() throws {
        let json = try encodeSorted(DeviceRegisterPayload(deviceToken: "d1", fcmToken: "f1"))
        XCTAssertEqual(json, #"{"device_token":"d1","fcm_token":"f1"}"#)
    }

    func testEncodeShareTrackRequest() throws {
        let json = try encodeSorted(ShareTrackRequest(bannerType: .todaysTake, questionId: "q1", shareTarget: .system))
        XCTAssertEqual(json, #"{"banner_type":"todays_take","question_id":"q1","share_target":"system"}"#)
    }

    func testEncodeReportPayloadOmitsNils() throws {
        let json = try encodeSorted(ReportPayload(targetType: .user, targetId: "u1", reason: nil, deviceToken: nil))
        XCTAssertEqual(json, #"{"target_id":"u1","target_type":"user"}"#)
    }

    func testEnumRawValues() {
        XCTAssertEqual(LeaderboardPeriod.daily.rawValue, "daily")
        XCTAssertEqual(LeaderboardPeriod.weekly.rawValue, "weekly")
        XCTAssertEqual(LeaderboardPeriod.alltime.rawValue, "alltime")
        XCTAssertEqual(LeaderboardScope.global.rawValue, "global")
        XCTAssertEqual(LeaderboardScope.friends.rawValue, "friends")
        XCTAssertEqual(BannerType.todaysTake.rawValue, "todays_take")
        XCTAssertEqual(BannerType.verdict.rawValue, "verdict")
        XCTAssertEqual(BannerType.calledIt.rawValue, "called_it")
        XCTAssertEqual(ShareTarget.igStory.rawValue, "ig_story")
        XCTAssertEqual(ShareTarget.tiktok.rawValue, "tiktok")
        XCTAssertEqual(ShareTarget.snap.rawValue, "snap")
        XCTAssertEqual(ShareTarget.imessage.rawValue, "imessage")
        XCTAssertEqual(ShareTarget.system.rawValue, "system")
    }
}
