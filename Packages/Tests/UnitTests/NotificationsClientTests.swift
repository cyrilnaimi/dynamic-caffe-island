import XCTest
@testable import BuiltInProfiles

/// T047: NotificationsClient against recorded responses (contract
/// github-notifications §2–§3), through a URLProtocol stub.
final class NotificationsClientTests: XCTestCase {
    /// Serves canned responses in order and records every request.
    final class Stub: URLProtocol {
        struct Canned { let status: Int; let headers: [String: String]; let body: Data }
        nonisolated(unsafe) static var queue: [Canned] = []
        nonisolated(unsafe) static var requests: [URLRequest] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.requests.append(request)
            guard !Self.queue.isEmpty else {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            let c = Self.queue.removeFirst()
            let response = HTTPURLResponse(url: request.url!, statusCode: c.status, httpVersion: "HTTP/2.0", headerFields: c.headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: c.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    /// `.http` fixture: status line, headers, blank line, body.
    static func canned(_ name: String) throws -> Stub.Canned {
        let url = try XCTUnwrap(Bundle.module.resourceURL?.appendingPathComponent("Fixtures/github/\(name)"))
        let text = try String(contentsOf: url, encoding: .utf8)
        let parts = text.components(separatedBy: "\n\n")
        let head = parts[0].split(separator: "\n").map(String.init)
        let status = Int(head[0].split(separator: " ")[1])!
        var headers: [String: String] = [:]
        for line in head.dropFirst() {
            let kv = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            headers[kv[0]] = kv[1]
        }
        let body = parts.dropFirst().joined(separator: "\n\n")
        return Stub.Canned(status: status, headers: headers, body: Data(body.utf8))
    }

    static func json(_ name: String) throws -> Stub.Canned {
        let url = try XCTUnwrap(Bundle.module.resourceURL?.appendingPathComponent("Fixtures/github/\(name)"))
        return Stub.Canned(status: 200, headers: ["Content-Type": "application/json"], body: try Data(contentsOf: url))
    }

    private let now = Date(timeIntervalSince1970: 1_796_550_000)

    private func client() -> NotificationsClient {
        let session = NotificationsClient.makeSession { $0.protocolClasses = [Stub.self] }
        return NotificationsClient(session: session, userAgent: "CaffeIsland", now: { [now] in now })
    }

    override func setUp() {
        Stub.queue = []
        Stub.requests = []
    }

    private let token = GitHubToken("gho_test_token")

    func testRequestHeadersAndEphemeralSession() async throws {
        Stub.queue = [try Self.canned("empty-200.http")]
        _ = await client().fetch(token: token, cache: ConditionalCache(), participatingOnly: true)
        let r = try XCTUnwrap(Stub.requests.first)
        XCTAssertEqual(r.httpMethod, "GET")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer gho_test_token")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
        XCTAssertEqual(r.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2022-11-28")
        XCTAssertEqual(r.value(forHTTPHeaderField: "User-Agent"), "CaffeIsland")
        XCTAssertNil(r.value(forHTTPHeaderField: "If-None-Match"), "no ETag yet")
        let q = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
        XCTAssertEqual(Set(q.map(\.name)), ["per_page", "participating"])
        XCTAssertNil(NotificationsClient.makeSession().configuration.urlCache)
        XCTAssertNil(NotificationsClient.makeSession().configuration.httpCookieStorage)
    }

    func testEmpty200CapturesETagAndPollInterval() async throws {
        Stub.queue = [try Self.canned("empty-200.http")]
        let out = await client().fetch(token: token, cache: ConditionalCache(), participatingOnly: false)
        guard case let .fetched(items, truncated, cache) = out else { return XCTFail("\(out)") }
        XCTAssertTrue(items.isEmpty)
        XCTAssertFalse(truncated)
        XCTAssertNotNil(cache.etag)
        XCTAssertNil(cache.lastModified, "captured: an empty inbox has no Last-Modified")
        XCTAssertEqual(cache.pollInterval, 60)
    }

    func testConditionalRequestGets304() async throws {
        var cache = ConditionalCache()
        cache.etag = #""abc""#
        Stub.queue = [try Self.canned("empty-304.http")]
        let out = await client().fetch(token: token, cache: cache, participatingOnly: false)
        guard case let .notModified(c) = out else { return XCTFail("\(out)") }
        XCTAssertEqual(c.pollInterval, 60)
        XCTAssertEqual(Stub.requests.first?.value(forHTTPHeaderField: "If-None-Match"), #""abc""#)
    }

    func testLastModifiedFallback() async throws {
        var cache = ConditionalCache()
        cache.lastModified = "Sun, 06 Dec 2026 10:00:00 GMT"
        Stub.queue = [try Self.canned("empty-304.http")]
        _ = await client().fetch(token: token, cache: cache, participatingOnly: false)
        XCTAssertEqual(Stub.requests.first?.value(forHTTPHeaderField: "If-Modified-Since"), "Sun, 06 Dec 2026 10:00:00 GMT")
    }

    func testTwoPagesThenTruncated() async throws {
        Stub.queue = [try Self.canned("page1-with-next.http"), try Self.json("page2.json")]
        // page2.json has no Link, but the cap is 2 pages anyway.
        let out = await client().fetch(token: token, cache: ConditionalCache(), participatingOnly: false)
        guard case let .fetched(items, truncated, _) = out else { return XCTFail("\(out)") }
        XCTAssertEqual(items.count, 100)
        XCTAssertFalse(truncated, "page 2 had no next link")
        XCTAssertEqual(Stub.requests.count, 2)
        XCTAssertNil(Stub.requests[1].value(forHTTPHeaderField: "If-None-Match"), "conditional header on page 1 only")
        XCTAssertTrue(Stub.requests[1].url!.absoluteString.contains("page=2"))
    }

    func testStopsAtTwoPagesWhenMoreExist() async throws {
        let page1 = try Self.canned("page1-with-next.http")
        Stub.queue = [page1, page1] // page 2 also says there is a next page
        let out = await client().fetch(token: token, cache: ConditionalCache(), participatingOnly: false)
        guard case let .fetched(_, truncated, _) = out else { return XCTFail("\(out)") }
        XCTAssertTrue(truncated)
        XCTAssertEqual(Stub.requests.count, 2, "never a third request")
    }

    func testStatusMapping() async throws {
        Stub.queue = [try Self.canned("401.http")]
        let unauthorized = await client().fetch(token: token, cache: ConditionalCache(), participatingOnly: false)
        XCTAssertEqual(unauthorized, .unauthorized)

        Stub.queue = [try Self.canned("403-ratelimit.http")]
        let limited = await client().fetch(token: token, cache: ConditionalCache(), participatingOnly: false)
        XCTAssertEqual(limited, .rateLimited(until: Date(timeIntervalSince1970: 1_796_557_675)))

        Stub.queue = [try Self.canned("403-scope.http")]
        let scope = await client().fetch(token: token, cache: ConditionalCache(), participatingOnly: false)
        XCTAssertEqual(scope, .unauthorized)

        Stub.queue = [Stub.Canned(status: 503, headers: [:], body: Data())]
        let down = await client().fetch(token: token, cache: ConditionalCache(), participatingOnly: false)
        XCTAssertEqual(down, .failed)

        Stub.queue = []
        let offline = await client().fetch(token: token, cache: ConditionalCache(), participatingOnly: false)
        XCTAssertEqual(offline, .failed)
    }

    func testOnlyGETIsEverSent() async throws {
        Stub.queue = [try Self.canned("page1-with-next.http"), try Self.json("page2.json")]
        _ = await client().fetch(token: token, cache: ConditionalCache(), participatingOnly: false)
        XCTAssertEqual(Set(Stub.requests.compactMap(\.httpMethod)), ["GET"])
    }

    func testTokenNeverPrinted() {
        XCTAssertFalse(String(describing: token).contains("gho_"))
        XCTAssertFalse(String(reflecting: token).contains("gho_"))
    }
}
