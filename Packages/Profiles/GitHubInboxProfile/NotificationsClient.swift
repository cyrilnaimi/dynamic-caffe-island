import Foundation

/// Reads unread notification counts from GitHub's REST API (contract
/// github-notifications §2–§3). GET only: it never marks anything as read
/// (FR-027). Ephemeral session: nothing is cached on disk (FR-032).
public struct NotificationsClient: Sendable {
    public enum FetchResult: Sendable, Equatable {
        /// New data (at most `maxPages` pages).
        case fetched([NotificationDTO], truncated: Bool, cache: ConditionalCache)
        /// 304: nothing changed since `cache.etag` / `lastModified`.
        case notModified(cache: ConditionalCache)
        /// 401, or 403 for a missing scope: the user must reconnect.
        case unauthorized
        /// Rate limit: don't retry before `until`.
        case rateLimited(until: Date?)
        /// Network error, timeout, 5xx, unexpected status or body.
        case failed
    }

    public static let maxPages = 2
    public static let perPage = 50

    private let session: URLSession
    private let baseURL: URL
    private let userAgent: String
    private let now: @Sendable () -> Date

    public init(
        session: URLSession = NotificationsClient.makeSession(),
        baseURL: URL = URL(string: "https://api.github.com")!,
        userAgent: String = "CaffeIsland",
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.session = session
        self.baseURL = baseURL
        self.userAgent = userAgent
        self.now = now
    }

    /// Ephemeral: no URL cache, no cookies, short timeout, no waiting for
    /// connectivity (the scheduler handles offline).
    public static func makeSession(_ configure: (URLSessionConfiguration) -> Void = { _ in }) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 15
        config.waitsForConnectivity = false
        configure(config)
        return URLSession(configuration: config)
    }

    public func fetch(token: GitHubToken, cache: ConditionalCache, participatingOnly: Bool) async -> FetchResult {
        var cache = cache
        var all: [NotificationDTO] = []
        var url = firstPageURL(participatingOnly: participatingOnly)
        for page in 1...Self.maxPages {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("Bearer \(token.value)", forHTTPHeaderField: "Authorization")
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            if page == 1 {
                if let etag = cache.etag {
                    request.setValue(etag, forHTTPHeaderField: "If-None-Match")
                } else if let lm = cache.lastModified {
                    request.setValue(lm, forHTTPHeaderField: "If-Modified-Since")
                }
            }

            let data: Data
            let http: HTTPURLResponse
            do {
                let (d, response) = try await session.data(for: request)
                guard let h = response as? HTTPURLResponse else { return .failed }
                data = d
                http = h
            } catch {
                return .failed
            }

            if page == 1 { Self.capture(http, into: &cache) }

            switch http.statusCode {
            case 200:
                guard let items = try? JSONDecoder().decode([NotificationDTO].self, from: data) else { return .failed }
                all += items
                guard let next = Self.nextLink(http) else {
                    return .fetched(all, truncated: false, cache: cache)
                }
                if page == Self.maxPages { return .fetched(all, truncated: true, cache: cache) }
                url = next
            case 304:
                return page == 1 ? .notModified(cache: cache) : .fetched(all, truncated: false, cache: cache)
            case 401:
                return .unauthorized
            case 403, 429:
                if let until = rateLimitUntil(http) { return .rateLimited(until: until) }
                return http.statusCode == 403 ? .unauthorized : .rateLimited(until: nil)
            default:
                return .failed
            }
        }
        return .fetched(all, truncated: true, cache: cache)
    }

    func firstPageURL(participatingOnly: Bool) -> URL {
        var c = URLComponents(url: baseURL.appendingPathComponent("notifications"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "per_page", value: "\(Self.perPage)")]
        if participatingOnly { items.append(URLQueryItem(name: "participating", value: "true")) }
        c.queryItems = items
        return c.url!
    }

    static func capture(_ http: HTTPURLResponse, into cache: inout ConditionalCache) {
        if let etag = http.value(forHTTPHeaderField: "ETag") { cache.etag = etag }
        if let lm = http.value(forHTTPHeaderField: "Last-Modified") { cache.lastModified = lm }
        if let poll = http.value(forHTTPHeaderField: "X-Poll-Interval").flatMap(TimeInterval.init) { cache.pollInterval = poll }
        if let rem = http.value(forHTTPHeaderField: "X-RateLimit-Remaining").flatMap(Int.init) { cache.rateLimitRemaining = rem }
        if let reset = http.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(TimeInterval.init) {
            cache.rateLimitReset = Date(timeIntervalSince1970: reset)
        }
    }

    /// `Retry-After` (seconds), or `X-RateLimit-Reset` when the remaining
    /// quota is 0. `nil` when the response isn't a rate limit.
    func rateLimitUntil(_ http: HTTPURLResponse) -> Date? {
        if let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) {
            return now().addingTimeInterval(retry)
        }
        if http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" {
            return http.value(forHTTPHeaderField: "X-RateLimit-Reset")
                .flatMap(TimeInterval.init)
                .map { Date(timeIntervalSince1970: $0) } ?? now().addingTimeInterval(3600)
        }
        return nil
    }

    /// `Link: <…page=2>; rel="next", …`
    static func nextLink(_ http: HTTPURLResponse) -> URL? {
        guard let link = http.value(forHTTPHeaderField: "Link") else { return nil }
        for part in link.split(separator: ",") {
            let pieces = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard pieces.count >= 2, pieces.dropFirst().contains(where: { $0 == #"rel="next""# }) else { continue }
            let raw = pieces[0].trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            return URL(string: raw)
        }
        return nil
    }
}
