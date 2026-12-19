import Foundation

// Single network layer, ported 1:1 from docs/superpowers/plans/rn-extraction/core-libs.md §1
// (src/lib/api.ts) with the spec's 2.1(a) hardening: 10 s request / 15 s resource timeouts
// so the app can never hang on a request.

/// - `http(Int)`: non-2xx status (404 stays distinguishable for the yesterday-vs-archive split).
/// - `server(String)`: submitAnswer's server-provided `error` string (or its `submit: <status>` fallback).
/// - `invalidResponse`: non-HTTP response or unbuildable URL.
enum APIError: Error, Equatable {
    case http(Int)
    case server(String)
    case invalidResponse
}

final class APIClient {

    /// Compiled-in production default — NEVER localhost (the build-25 killer).
    static let productionBaseURL = "https://relatably.vercel.app"

    /// Only a debug build accepts a local development endpoint.
    static func resolveBaseURL(defaults: UserDefaults = .standard) -> String {
        #if DEBUG
        return defaults.string(forKey: "apiBaseURL") ?? productionBaseURL
        #else
        return productionBaseURL
        #endif
    }

    /// Production session configuration: hard 10 s per-request / 15 s per-resource timeouts (2.1a).
    static func makeDefaultConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        return configuration
    }

    let session: URLSession
    let baseURLString: String
    private let socialOwner: VoteOwner?
    private let identityProvider: (() -> String?)?
    private let voteTokenProvider: ((String, Bool) async -> String?)?
    private let tokenProvider: () async -> String?

    init(
        baseURL: String = APIClient.resolveBaseURL(),
        configuration: URLSessionConfiguration = APIClient.makeDefaultConfiguration(),
        socialOwner: VoteOwner? = nil,
        identityProvider: (() -> String?)? = nil,
        voteTokenProvider: ((String, Bool) async -> String?)? = nil,
        tokenProvider: @escaping () async -> String? = { nil }
    ) {
        self.baseURLString = baseURL
        self.session = URLSession(configuration: configuration)
        self.socialOwner = socialOwner
        self.identityProvider = identityProvider
        self.voteTokenProvider = voteTokenProvider
        self.tokenProvider = tokenProvider
    }

    static func forVoting() -> APIClient {
        forAccount(socialOwner: nil)
    }

    /// Pin the initiating account, including an explicit guest, for the life of a tab's requests.
    static func forSocialAccount(_ userID: String?) -> APIClient {
        forAccount(socialOwner: VoteOwner(userID: userID))
    }

    private static func forAccount(socialOwner: VoteOwner?) -> APIClient {
        let config = makeDefaultConfiguration()
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return APIClient(
            configuration: config,
            socialOwner: socialOwner,
            identityProvider: { AuthService.shared.currentUserID },
            voteTokenProvider: { id, refresh in
                await AuthService.shared.idToken(for: id, forceRefresh: refresh)
            }
        )
    }

    // MARK: - Endpoints (core-libs.md §1.2 table, numbered #1–#17)

    /// #1 GET /api/questions/today (no auth)
    func fetchTodayQuestion() async throws -> TodayQuestion {
        let (data, http) = try await send(method: "GET", path: "/api/questions/today", authenticated: false)
        try ensureOK(http)
        return try decode(data)
    }

    /// #2 POST /api/submit (auth). On !ok prefers the server's `error` string verbatim,
    /// falling back to `submit: <status>` (§1.3).
    func submitAnswer(_ request: SubmitRequest, owner: VoteOwner) async throws -> SubmitResponse {
        let body = try JSONEncoder().encode(request)
        let (data, http) = try await send(
            method: "POST", path: "/api/submit", body: body, authenticated: true, owner: owner
        )
        if http.statusCode == 401 { throw APIError.http(401) }
        guard (200...299).contains(http.statusCode) else {
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let message = object["error"] as? String {
                throw APIError.server(message)
            }
            throw APIError.server("submit: \(http.statusCode)")
        }
        return try decode(data)
    }

    /// #3 POST /api/devices/register (NO auth — even when a token exists)
    func registerDevice(_ payload: DeviceRegisterPayload) async throws {
        let body = try JSONEncoder().encode(payload)
        let (_, http) = try await send(method: "POST", path: "/api/devices/register", body: body, authenticated: false)
        try ensureOK(http)
    }

    /// #4 GET /api/yesterday. Keep device and account identifiers out of URLs.
    /// Returns `nil` on HTTP 404 (not an error); other non-2xx throw.
    func fetchYesterday(deviceToken: String? = nil, owner: VoteOwner) async throws -> Yesterday? {
        guard owner.userID != nil || deviceToken?.isEmpty == false else { throw VoteTokenError.unavailable }
        let (data, http) = try await send(
            method: "GET", path: "/api/yesterday", deviceToken: deviceToken, authenticated: true, owner: owner
        )
        if http.statusCode == 404 { return nil }
        try ensureOK(http)
        return try decode(data) as Yesterday
    }

    /// Only an explicit pair of nulls for this question confirms a missing vote.
    /// A 404 can mean this server does not yet support the endpoint.
    func fetchCurrentVote(questionId: String, deviceToken: String?, owner: VoteOwner) async throws -> CurrentVote? {
        guard owner.userID != nil || deviceToken?.isEmpty == false else { throw VoteTokenError.unavailable }
        let (data, http) = try await send(
            method: "GET", path: "/api/questions/today/vote", query: [("question_id", questionId)],
            deviceToken: deviceToken, authenticated: true, owner: owner
        )
        try ensureOK(http)
        guard http.statusCode == 200,
              let fields = try? JSONDecoder().decode([String: String?].self, from: data),
              let returnedId = fields["question_id"], returnedId == questionId,
              let submission = fields["submission_id"], let cluster = fields["cluster_id"]
        else { throw APIError.invalidResponse }
        if submission == nil && cluster == nil { return nil }
        guard let submission, !submission.isEmpty, !submission.contains("/"),
              let cluster, !cluster.isEmpty, !cluster.hasPrefix("demo-") else { throw APIError.invalidResponse }
        return CurrentVote(submissionId: submission, clusterId: cluster)
    }

    /// #5 Reading a profile never creates one or opts the player into public scores.
    func fetchAuthMe() async throws -> AuthMeResponse {
        let (data, http) = try await send(method: "GET", path: "/api/auth/me", authenticated: true)
        try ensureOK(http)
        return try decode(data)
    }

    func setProfileVisibility(isPublic: Bool) async throws -> AuthMeResponse {
        guard let uid = socialOwner?.userID else { throw APIError.http(401) }
        let body = try JSONEncoder().encode(["is_public": isPublic])
        let (data, http) = try await send(method: "POST", path: "/api/auth/me", body: body, authenticated: true)
        try ensureOK(http)
        let profile: AuthMeResponse = try decode(data)
        guard profile.uid == uid, profile.isPublic == isPublic else { throw APIError.invalidResponse }
        return profile
    }

    /// #6 POST /api/friends/request (auth), body `{"target_user_id": …}`
    func requestFriend(targetUserId: String) async throws -> FriendMutationResponse {
        let body = try JSONEncoder().encode(["target_user_id": targetUserId])
        let (data, http) = try await send(method: "POST", path: "/api/friends/request", body: body, authenticated: true)
        try ensureOK(http)
        return try decode(data)
    }

    /// #7 POST /api/friends/accept (auth), body `{"friendship_id": …}`
    func acceptFriend(friendshipId: String) async throws -> FriendMutationResponse {
        let body = try JSONEncoder().encode(["friendship_id": friendshipId])
        let (data, http) = try await send(method: "POST", path: "/api/friends/accept", body: body, authenticated: true)
        try ensureOK(http)
        return try decode(data)
    }

    /// #8 DELETE /api/friends/{friendshipId} (auth, URL-encoded path param)
    func removeFriend(friendshipId: String) async throws {
        let path = "/api/friends/\(Self.percentEncode(friendshipId))"
        let response = try await send(method: "DELETE", path: path, authenticated: true)
        try ensureConfirmed(response)
    }

    /// #9 GET /api/friends (auth)
    func fetchFriends(after cursor: String? = nil) async throws -> FriendsResponse {
        if let cursor { try Self.validateFriendCursor(cursor) }
        let (data, http) = try await send(
            method: "GET", path: "/api/friends", friendsAfter: cursor, authenticated: true
        )
        try ensureOK(http)
        let page: FriendsResponse = try decode(data)
        if let next = page.nextCursor { try Self.validateFriendCursor(next) }
        return page
    }

    /// #10 GET /api/leaderboard. Signed-in viewers need both directions of
    /// blocking applied on the server, including on the global board.
    func fetchLeaderboard(
        period: LeaderboardPeriod,
        scope: LeaderboardScope,
        limit: Int? = nil
    ) async throws -> LeaderboardResponse {
        var query: [(name: String, value: String)] = [
            (name: "period", value: period.rawValue),
            (name: "scope", value: scope.rawValue),
        ]
        if let limit {
            query.append((name: "limit", value: String(limit)))
        }
        let (data, http) = try await send(
            method: "GET",
            path: "/api/leaderboard",
            query: query,
            authenticated: true,
            allowSocialGuest: scope == .global
        )
        try ensureOK(http)
        return try decode(data)
    }

    /// #11 POST /api/share/track (auth)
    func trackShare(_ request: ShareTrackRequest) async throws -> ShareTrackResponse {
        let body = try JSONEncoder().encode(request)
        let (data, http) = try await send(method: "POST", path: "/api/share/track", body: body, authenticated: true)
        try ensureOK(http)
        return try decode(data)
    }

    /// #12 GET /api/archive (no auth), `cursor` percent-encoded and only when provided
    func fetchArchive(cursor: String? = nil) async throws -> ArchivePage {
        var query: [(name: String, value: String)] = []
        if let cursor {
            query.append((name: "cursor", value: cursor))
        }
        let (data, http) = try await send(method: "GET", path: "/api/archive", query: query, authenticated: false)
        try ensureOK(http)
        return try decode(data)
    }

    /// #13 GET /api/archive/{questionId} (no auth) — 404 THROWS, unlike fetchYesterday
    func fetchArchiveDetail(questionId: String) async throws -> ArchiveDetail {
        let path = "/api/archive/\(Self.percentEncode(questionId))"
        let (data, http) = try await send(method: "GET", path: path, authenticated: false)
        try ensureOK(http)
        return try decode(data)
    }

    /// #14 POST /api/report (auth)
    func reportContent(_ payload: ReportPayload) async throws {
        let body = try JSONEncoder().encode(payload)
        let response = try await send(
            method: "POST", path: "/api/report", body: body, authenticated: true, allowSocialGuest: true
        )
        try ensureConfirmed(response)
    }

    /// #15 DELETE /api/submissions/{submissionId} (auth) — DELETE with JSON body
    func deleteOwnSubmission(submissionId: String, deviceToken: String?, owner: VoteOwner) async throws {
        guard owner.userID != nil || deviceToken?.isEmpty == false else { throw VoteTokenError.unavailable }
        guard !submissionId.isEmpty, !submissionId.contains("/"), submissionId != ".", submissionId != ".." else {
            throw APIError.invalidResponse
        }
        let body = try JSONEncoder().encode(deviceToken.map { ["device_token": $0] } ?? [:])
        let path = "/api/submissions/\(Self.percentEncode(submissionId))"
        let response = try await send(method: "DELETE", path: path, body: body, authenticated: true, owner: owner)
        // A previous attempt may have completed before its reply arrived.
        if response.1.statusCode == 404, response.1.mimeType == "application/json",
           let fields = try? JSONDecoder().decode([String: String].self, from: response.0),
           fields == ["error": "not found"] { return }
        try ensureConfirmed(response)
    }

    /// #16 POST /api/users/{targetUserId}/block (auth, no body)
    func blockUser(targetUserId: String) async throws {
        let path = "/api/users/\(Self.percentEncode(targetUserId))/block"
        let response = try await send(method: "POST", path: path, authenticated: true)
        try ensureConfirmed(response)
    }

    func unblockUser(targetUserId: String) async throws {
        guard socialOwner?.userID != nil else { throw APIError.http(401) }
        let path = "/api/users/\(Self.percentEncode(targetUserId))/block"
        let response = try await send(method: "DELETE", path: path, authenticated: true)
        try ensureConfirmed(response)
    }

    func fetchBlockedUsers() async throws -> [BlockedUser] {
        struct Page: Decodable {
            let blocked: [BlockedUser]
            let next_cursor: String?
        }
        guard let uid = socialOwner?.userID else { throw APIError.http(401) }
        var users: [BlockedUser] = []
        var seen = Set<String>()
        var cursors = Set<String>()
        var cursor: String?
        repeat {
            let (data, http) = try await send(
                method: "GET", path: "/api/users/blocked", blockedAfter: cursor, authenticated: true
            )
            try ensureOK(http)
            let page: Page = try decode(data)
            for user in page.blocked where user.user_id != uid && seen.insert(user.user_id).inserted {
                guard SocialAccount.isRealID(user.user_id) else { throw APIError.invalidResponse }
                users.append(user)
            }
            cursor = page.next_cursor
            if let cursor {
                // A page may be empty after server-side filtering of legacy entries.
                guard !cursor.isEmpty, cursor.utf8.count <= 1024,
                      cursor.utf8.allSatisfy({ Self.cursorCharacters.contains($0) }),
                      cursors.insert(cursor).inserted else { throw APIError.invalidResponse }
            }
        } while cursor != nil
        return users.sorted { $0.blocked_at > $1.blocked_at }
    }

    /// #17 POST /api/account/delete (auth, no body)
    func deleteAccount() async throws {
        let response = try await send(method: "POST", path: "/api/account/delete", authenticated: true)
        try ensureConfirmed(response)
    }

    // MARK: - Core request machinery

    private static let cursorCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    private static func validateFriendCursor(_ cursor: String) throws {
        guard !cursor.isEmpty, cursor.utf8.count <= 2048,
              cursor.utf8.allSatisfy({ cursorCharacters.contains($0) }) else {
            throw APIError.invalidResponse
        }
    }

    private func ensureConfirmed(_ response: (Data, HTTPURLResponse)) throws {
        struct Confirmation: Decodable { let ok: Bool }
        try ensureOK(response.1)
        guard let result = try? JSONDecoder().decode(Confirmation.self, from: response.0), result.ok else {
            throw APIError.invalidResponse
        }
    }

    private func send(
        method: String,
        path: String,
        query: [(name: String, value: String)] = [],
        body: Data? = nil,
        deviceToken: String? = nil,
        blockedAfter: String? = nil,
        friendsAfter: String? = nil,
        authenticated: Bool,
        allowSocialGuest: Bool = false,
        owner: VoteOwner? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        if authenticated, let socialOwner, socialOwner.userID == nil, !allowSocialGuest {
            throw APIError.http(401)
        }
        let owner = owner ?? (authenticated ? socialOwner : nil)
        guard var components = URLComponents(string: baseURLString) else {
            throw APIError.invalidResponse
        }
        let basePath = components.percentEncodedPath
        let trimmedBasePath = basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath
        components.percentEncodedPath = trimmedBasePath + path
        if !query.isEmpty {
            // encodeURIComponent-equivalent encoding (":" → %3A etc.), applied up front
            // and installed via percentEncodedQueryItems so URLComponents keeps it verbatim.
            components.percentEncodedQueryItems = query.map {
                URLQueryItem(name: Self.percentEncode($0.name), value: Self.percentEncode($0.value))
            }
        }
        guard let url = components.url else {
            throw APIError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        if owner != nil || path == "/api/questions/today" {
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        }
        if let deviceToken {
            request.setValue(deviceToken, forHTTPHeaderField: "X-Device-Token")
        }
        if let blockedAfter {
            request.setValue(blockedAfter, forHTTPHeaderField: "X-Blocked-After")
        }
        if let friendsAfter {
            request.setValue(friendsAfter, forHTTPHeaderField: "X-Friends-After")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.httpBody = body
        }
        if owner == nil, authenticated, let token = await tokenProvider(), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        }

        var refreshed = false
        while true {
            try Task.checkCancellation()
            if let owner {
                // Compare to the initiating user even before token lookup. Do
                // this again on retries, never switching accounts or to guest.
                guard identityProvider?() == owner.userID else { throw APIError.http(401) }
                if let uid = owner.userID {
                    guard let token = await voteTokenProvider?(uid, refreshed), !token.isEmpty,
                          identityProvider?() == uid else { throw APIError.http(401) }
                    request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
                    try Task.checkCancellation()
                }
            }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            guard let owner else { return (data, http) }
            let current = identityProvider?()
            if current != owner.userID {
                // Firebase may sign out the deleted account before its confirmation arrives.
                // Only return a deletion acknowledgment to a signed-out device.
                guard current == nil, method == "POST", path == "/api/account/delete",
                      http.statusCode == 200 else { throw APIError.http(401) }
                try ensureConfirmed((data, http))
                return (data, http)
            }
            guard http.statusCode == 401, !refreshed, owner.userID != nil else { return (data, http) }
            refreshed = true
        }
    }

    private func ensureOK(_ http: HTTPURLResponse) throws {
        guard (200...299).contains(http.statusCode) else {
            throw APIError.http(http.statusCode)
        }
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Percent encoding (encodeURIComponent semantics)

    /// RFC 3986 unreserved characters — everything else (incl. ":" and "/") is escaped,
    /// matching the JS client's encodeURIComponent behavior for path params and cursors.
    private static let unreservedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func percentEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreservedCharacters) ?? value
    }
}
