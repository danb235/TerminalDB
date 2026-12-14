import Foundation

// Lists the accounts and roles a signed-in IAM Identity Center user can use,
// through the portal's ListAccounts and ListAccountRoles operations. Each
// request is built by AWSProfileConfiguration, which puts the cached access
// token into its bearer header; this type never reads, logs or returns it.
// Pages, accounts, roles, response sizes and total time are all bounded.
final class SharedAWSDirectoryRequest {
    struct Account: Equatable {
        var id: String
        var name: String
        var email: String
        var roles: [String]
        // True when this account's roles could not be listed, or not all of
        // them: AWS refused or throttled the request, or a bound was reached.
        var rolesIncomplete = false
    }
    struct Listing: Equatable {
        var accounts: [Account]
        // True when a bound was reached or part of the list could not be
        // loaded, so the list may be incomplete.
        var truncated: Bool
    }
    enum Failure: Error { case signInRequired, network, failed }
    struct Limits {
        var accounts = 500
        var accountPages = 10
        var rolesPerAccount = 100
        var rolePages = 3
        var attempts = 4
        var concurrency = 4
        var deadline: Double = 40
        // Waits between attempts double from `retryDelay`, follow a longer
        // Retry-After from AWS, and never exceed `maximumRetryDelay`.
        var retryDelay: Double = 0.5
        var maximumRetryDelay: Double = 8
    }
    struct Response {
        var status: Int
        var body: Data
        var retryAfter: Double?
    }
    static let maximumResponseBytes = 524_288

    typealias Builder = (AWSProfileConfiguration.PortalOperation, String?) -> URLRequest?
    typealias Fetch = (URLRequest, @escaping (Result<Response, Error>) -> Void) -> Void

    private let queue: DispatchQueue
    private let build: Builder
    private let limits: Limits
    private var fetch: Fetch
    private var transport: SharedAWSPortalTransport?
    private var completion: ((Result<Listing, Failure>) -> Void)?
    private var timer: DispatchSourceTimer?
    private var accounts: [Account] = []
    private var truncated = false
    private var pendingAccounts: [Int] = []
    private var activeRoleRequests = 0
    private var listedRoles: Set<Int> = []
    private var unreachableRoles = 0

    init(queue: DispatchQueue, limits: Limits = Limits(), fetch: Fetch? = nil, build: @escaping Builder) {
        self.queue = queue; self.limits = limits; self.build = build
        if let fetch { self.fetch = fetch }
        else {
            let transport = SharedAWSPortalTransport()
            self.transport = transport
            self.fetch = { request, completion in transport.fetch(request, completion: completion) }
        }
    }

    // Must be called on `queue`. The completion also runs on `queue`, once.
    func start(completion: @escaping (Result<Listing, Failure>) -> Void) {
        self.completion = completion
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + limits.deadline)
        // Running out of time with nothing listed is a connection problem.
        // With accounts in hand, what was listed is returned as incomplete.
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if self.accounts.isEmpty { self.finish(.failure(.network)) }
            else { self.finishListing() }
        }
        self.timer = timer; timer.resume()
        listAccounts(nextToken: nil, page: 1)
    }
    func cancel() { finish(.failure(.failed)) }

    private func finish(_ result: Result<Listing, Failure>) {
        guard let completion else { return }
        self.completion = nil
        timer?.cancel(); timer = nil
        transport?.invalidate(); transport = nil
        fetch = { _, _ in }
        completion(result)
    }
    private func finishListing() {
        // Losing the connection partway is still a connection problem. One
        // account AWS would not answer for is not: the rest is worth showing.
        if !accounts.isEmpty, listedRoles.isEmpty, unreachableRoles == accounts.count { finish(.failure(.network)); return }
        for index in accounts.indices where !listedRoles.contains(index) { accounts[index].rolesIncomplete = true }
        if accounts.contains(where: \.rolesIncomplete) { truncated = true }
        let sorted = accounts.sorted {
            let left = $0.name.lowercased(), right = $1.name.lowercased()
            return left == right ? $0.id < $1.id : left < right
        }
        finish(.success(Listing(accounts: sorted, truncated: truncated)))
    }

    // One bounded request. Throttling and server errors are retried with a
    // bounded, growing wait that honors Retry-After.
    private func send(_ operation: AWSProfileConfiguration.PortalOperation, nextToken: String?, attempt: Int = 1,
                      handler: @escaping (Result<(status: Int, object: [String: Any]), Failure>) -> Void) {
        guard completion != nil else { return }
        guard let request = build(operation, nextToken) else { handler(.failure(.signInRequired)); return }
        fetch(request) { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard self.completion != nil else { return }
                switch result {
                case .failure: handler(.failure(.network))
                case .success(let response):
                    if response.status == 429 || response.status >= 500 {
                        // AWS answered, so this is not a connection problem.
                        guard attempt < self.limits.attempts else { handler(.failure(.failed)); return }
                        let growing = self.limits.retryDelay * pow(2, Double(attempt - 1))
                        let requested = response.retryAfter.map { $0.isFinite ? max(0, $0) : 0 } ?? 0
                        self.queue.asyncAfter(deadline: .now() + min(self.limits.maximumRetryDelay, max(growing, requested))) {
                            self.send(operation, nextToken: nextToken, attempt: attempt + 1, handler: handler)
                        }
                        return
                    }
                    guard response.status == 200 else { handler(.success((response.status, [:]))); return }
                    guard response.body.count <= Self.maximumResponseBytes,
                          let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] else {
                        handler(.failure(.failed)); return
                    }
                    handler(.success((200, object)))
                }
            }
        }
    }

    private func listAccounts(nextToken: String?, page: Int) {
        send(.accounts, nextToken: nextToken) { [weak self] result in
            guard let self else { return }
            // A later page that fails leaves the accounts already listed.
            func stop(_ failure: Failure) {
                guard failure != .signInRequired, !self.accounts.isEmpty else { self.finish(.failure(failure)); return }
                self.truncated = true
                self.pendingAccounts = Array(self.accounts.indices)
                self.listRoles()
            }
            switch result {
            case .failure(let failure): stop(failure)
            case .success(let response):
                guard response.status == 200 else { stop(response.status == 401 ? .signInRequired : .failed); return }
                guard let list = response.object["accountList"] as? [[String: Any]] else { stop(.failed); return }
                for item in list {
                    guard let id = item["accountId"] as? String, Self.validAccount(id), !self.accounts.contains(where: { $0.id == id }) else { continue }
                    guard self.accounts.count < self.limits.accounts else { self.truncated = true; break }
                    self.accounts.append(Account(id: id, name: Self.display(item["accountName"], limit: 256), email: Self.display(item["emailAddress"], limit: 320), roles: []))
                }
                if let next = response.object["nextToken"] as? String, !next.isEmpty, !self.truncated {
                    if page < self.limits.accountPages { self.listAccounts(nextToken: next, page: page + 1); return }
                    self.truncated = true
                }
                self.pendingAccounts = Array(self.accounts.indices)
                self.listRoles()
            }
        }
    }

    private func listRoles() {
        guard completion != nil else { return }
        if pendingAccounts.isEmpty && activeRoleRequests == 0 { finishListing(); return }
        while activeRoleRequests < limits.concurrency, !pendingAccounts.isEmpty {
            let index = pendingAccounts.removeFirst()
            activeRoleRequests += 1
            listRoles(account: index, nextToken: nil, page: 1)
        }
    }
    private func listRoles(account index: Int, nextToken: String?, page: Int) {
        send(.roles(accountID: accounts[index].id), nextToken: nextToken) { [weak self] result in
            guard let self else { return }
            var listed = false
            switch result {
            case .failure(.signInRequired): self.finish(.failure(.signInRequired)); return
            // Roles that could not be listed for one account (throttled,
            // unreachable, or an unusable answer) leave that account in the
            // list, marked, with whatever roles did load.
            case .failure(let failure): if failure == .network { self.unreachableRoles += 1 }
            case .success(let response):
                if response.status == 401 { self.finish(.failure(.signInRequired)); return }
                if response.status == 200, let list = response.object["roleList"] as? [[String: Any]] {
                    listed = true
                    for item in list {
                        guard let name = item["roleName"] as? String, Self.validRole(name), !self.accounts[index].roles.contains(name) else { continue }
                        guard self.accounts[index].roles.count < self.limits.rolesPerAccount else { listed = false; break }
                        self.accounts[index].roles.append(name)
                    }
                    if listed, let next = response.object["nextToken"] as? String, !next.isEmpty {
                        if page < self.limits.rolePages { self.listRoles(account: index, nextToken: next, page: page + 1); return }
                        listed = false
                    }
                }
            }
            self.accounts[index].roles.sort { $0.lowercased() < $1.lowercased() }
            // Something was learned about this account, so the connection works.
            if listed || !self.accounts[index].roles.isEmpty { self.listedRoles.insert(index) }
            if !listed { self.accounts[index].rolesIncomplete = true }
            self.activeRoleRequests -= 1
            self.listRoles()
        }
    }

    private static func validAccount(_ value: String) -> Bool { value.count == 12 && value.utf8.allSatisfy { (48...57).contains($0) } }
    private static func validRole(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9+=,.@_-]{1,128}\z"#, options: .regularExpression) != nil
    }
    // Names come from AWS and are shown to the user. Keep them to plain,
    // bounded text.
    private static func display(_ value: Any?, limit: Int) -> String {
        guard let text = value as? String else { return "" }
        let scalars = text.unicodeScalars.filter { !AWSProfileDescriptor.breaksLine($0) }
        return String(String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces).prefix(limit))
    }
}

// Renews an expired SSO access token before a listing, as AWS CLI would.
// AWSProfileConfiguration builds the request and saves the answer; the
// response body is handed straight back to it and cleared. The caller
// learns only how it went.
enum SharedAWSTokenRefresh {
    enum Outcome { case refreshed, signInRequired, network, failed }

    // Must be called on `queue`. The completion runs on `queue`, once.
    static func run(configuration: AWSProfileConfiguration, session: AWSSSOSessionReference, queue: DispatchQueue,
                    fetch: SharedAWSDirectoryRequest.Fetch? = nil, completion: @escaping (Outcome) -> Void) {
        guard let refresh = configuration.ssoTokenRefresh(for: session, timeout: 10) else { completion(.signInRequired); return }
        let transport = fetch == nil ? SharedAWSPortalTransport() : nil
        let send: SharedAWSDirectoryRequest.Fetch = fetch ?? { request, completion in transport?.fetch(request, completion: completion) }
        send(refresh.request) { result in
            queue.async {
                transport?.invalidate()
                switch result {
                case .failure: completion(.network)
                case .success(var response):
                    defer { response.body.resetBytes(in: 0..<response.body.count) }
                    if response.status == 429 || response.status >= 500 { completion(.network); return }
                    switch configuration.completeSSOTokenRefresh(refresh, for: session, status: response.status, body: response.body) {
                    case .refreshed: completion(.refreshed)
                    case .signInRequired: completion(.signInRequired)
                    case .failed: completion(.failed)
                    }
                }
            }
        }
    }
}

// A cookie-free, cache-free session for portal requests. It never follows a
// redirect, so the bearer header cannot be forwarded to another host, and it
// stops reading a response that grows past the limit.
final class SharedAWSPortalTransport: NSObject, URLSessionDataDelegate {
    private let lock = NSLock()
    private var bodies: [Int: Data] = [:]
    private var oversized: Set<Int> = []
    private var handlers: [Int: (Result<SharedAWSDirectoryRequest.Response, Error>) -> Void] = [:]
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        configuration.waitsForConnectivity = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    func fetch(_ request: URLRequest, completion: @escaping (Result<SharedAWSDirectoryRequest.Response, Error>) -> Void) {
        let task = session.dataTask(with: request)
        lock.lock(); handlers[task.taskIdentifier] = completion; bodies[task.taskIdentifier] = Data(); lock.unlock()
        task.resume()
    }
    func invalidate() { session.invalidateAndCancel() }

    // Retry-After as seconds, or as an HTTP date.
    static func retryAfter(_ value: String?, now: Date = Date()) -> Double? {
        guard let text = value?.trimmingCharacters(in: .whitespaces), !text.isEmpty, text.utf8.count <= 64 else { return nil }
        if let seconds = Double(text), seconds.isFinite, seconds >= 0 { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.date(from: text).map { max(0, $0.timeIntervalSince(now)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); defer { lock.unlock() }
        let id = dataTask.taskIdentifier
        guard !oversized.contains(id) else { return }
        if (bodies[id]?.count ?? 0) + data.count > SharedAWSDirectoryRequest.maximumResponseBytes {
            oversized.insert(id); bodies[id] = Data(); dataTask.cancel()
        } else { bodies[id, default: Data()].append(data) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let id = task.taskIdentifier
        let handler = handlers.removeValue(forKey: id), body = bodies.removeValue(forKey: id) ?? Data()
        let tooLarge = oversized.remove(id) != nil
        lock.unlock()
        guard let handler else { return }
        if tooLarge { handler(.failure(PeerFailure("The AWS response was too large."))); return }
        if let error { handler(.failure(error)); return }
        guard let response = task.response as? HTTPURLResponse else { handler(.failure(PeerFailure("AWS did not respond."))); return }
        handler(.success(SharedAWSDirectoryRequest.Response(status: response.statusCode, body: body,
                                                            retryAfter: Self.retryAfter(response.value(forHTTPHeaderField: "Retry-After")))))
    }
}

// Pagination, bounds and failure mapping, with responses supplied by the
// test. No network, token or AWS account is involved.
enum SharedAWSDirectoryTests {
    static func run() throws -> Int {
        var checks = 0
        func check(_ value: @autoclosure () throws -> Bool, line: UInt = #line) throws {
            guard try value() else { throw PeerFailure("An AWS directory listing regression failed after \(checks) checks at source line \(line).") }
            checks += 1
        }
        typealias Reply = Result<(status: Int, body: Data), Error>
        final class Recorder { var requests: [String] = []; var times: [Double] = [] }
        func body(_ value: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: value)) ?? Data() }
        var requestTimes: [Double] = []
        func list(limits: SharedAWSDirectoryRequest.Limits = .init(), signedIn: Bool = true, retryAfter: Double? = nil,
                  respond: @escaping (_ path: String, _ query: [String: String], _ count: Int) -> Reply) throws -> (Result<SharedAWSDirectoryRequest.Listing, SharedAWSDirectoryRequest.Failure>, [String]) {
            let queue = DispatchQueue(label: "com.terminaldb.aws.directory-test")
            let recorder = Recorder()
            let done = DispatchSemaphore(value: 0)
            var result: Result<SharedAWSDirectoryRequest.Listing, SharedAWSDirectoryRequest.Failure>?
            let request = SharedAWSDirectoryRequest(queue: queue, limits: limits, fetch: { request, completion in
                let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                var query: [String: String] = [:]
                for item in components.queryItems ?? [] { query[item.name] = item.value ?? "" }
                let line = components.path + "?" + (components.queryItems ?? []).map { $0.name + "=" + ($0.value ?? "") }.joined(separator: "&")
                queue.async {
                    recorder.requests.append(line); recorder.times.append(Date().timeIntervalSince1970)
                    let count = recorder.requests.filter { $0 == line }.count
                    DispatchQueue.global().async {
                        completion(respond(components.path, query, count).map {
                            SharedAWSDirectoryRequest.Response(status: $0.status, body: $0.body, retryAfter: $0.status == 429 ? retryAfter : nil)
                        })
                    }
                }
            }) { operation, nextToken in
                guard signedIn else { return nil }
                var components = URLComponents(string: "https://portal.invalid")!
                var items: [URLQueryItem] = []
                switch operation {
                case .accounts: components.path = "/assignment/accounts"
                case .roles(let accountID): components.path = "/assignment/roles"; items.append(URLQueryItem(name: "account_id", value: accountID))
                }
                if let nextToken { items.append(URLQueryItem(name: "next_token", value: nextToken)) }
                components.queryItems = items
                return URLRequest(url: components.url!)
            }
            queue.async { request.start { result = $0; done.signal() } }
            guard done.wait(timeout: .now() + 10) == .success, let result else { throw PeerFailure("A synthetic AWS directory listing did not finish.") }
            requestTimes = queue.sync { recorder.times }
            return (result, queue.sync { recorder.requests })
        }
        func account(_ number: Int) -> [String: Any] {
            ["accountId": String(format: "%012d", number), "accountName": "Account \(number)", "emailAddress": "account\(number)@example.invalid"]
        }
        func roles(_ names: [String]) -> Data { body(["roleList": names.map { ["roleName": $0, "accountId": "ignored"] }]) }

        // Two account pages, two role pages, sorted for display.
        let (paged, requests) = try list { path, query, _ in
            if path == "/assignment/accounts" {
                if query["next_token"] == nil { return .success((200, body(["accountList": [account(2), ["accountId": "not-an-account", "accountName": "skipped"]], "nextToken": "second"]))) }
                return .success((200, body(["accountList": [account(1), account(2)], "nextToken": ""])))
            }
            if query["account_id"] == "000000000001" {
                if query["next_token"] == nil { return .success((200, body(["roleList": [["roleName": "ReadOnly"], ["roleName": "bad role"], ["roleName": 7]], "nextToken": "more"]))) }
                return .success((200, roles(["Admin", "ReadOnly"])))
            }
            return .success((200, roles(["Developer"])))
        }
        guard case .success(let listing) = paged else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(listing.accounts.map(\.id) == ["000000000001", "000000000002"] && !listing.truncated)
        try check(listing.accounts[0].roles == ["Admin", "ReadOnly"] && listing.accounts[1].roles == ["Developer"])
        try check(listing.accounts[0].name == "Account 1" && listing.accounts[0].email == "account1@example.invalid")
        try check(listing.accounts.allSatisfy { !$0.rolesIncomplete })
        try check(requests.filter { $0.hasPrefix("/assignment/accounts") } == ["/assignment/accounts?", "/assignment/accounts?next_token=second"])
        try check(requests.contains("/assignment/roles?account_id=000000000001&next_token=more") && requests.count == 5)

        // Display text from AWS is reduced to plain, bounded text.
        let (odd, _) = try list { path, _, _ in
            path == "/assignment/accounts"
                ? .success((200, body(["accountList": [["accountId": "000000000009", "accountName": " Line\nbreak\u{7} " + String(repeating: "x", count: 400), "emailAddress": 5]]])))
                : .success((404, Data()))
        }
        guard case .success(let oddListing) = odd else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(oddListing.accounts.count == 1 && oddListing.accounts[0].name.hasPrefix("Linebreak") && oddListing.accounts[0].name.count == 256)
        try check(oddListing.accounts[0].email.isEmpty && oddListing.accounts[0].roles.isEmpty && oddListing.accounts[0].rolesIncomplete && oddListing.truncated)

        // Every bound reports an incomplete list instead of growing.
        var limits = SharedAWSDirectoryRequest.Limits()
        limits.accounts = 3; limits.accountPages = 5
        let (capped, cappedRequests) = try list(limits: limits) { path, query, _ in
            path == "/assignment/accounts"
                ? .success((200, body(["accountList": (0..<2).map { account((Int(query["next_token"] ?? "0") ?? 0) * 2 + $0 + 1) }, "nextToken": String((Int(query["next_token"] ?? "0") ?? 0) + 1)])))
                : .success((200, roles(["Reader"])))
        }
        guard case .success(let cappedListing) = capped else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(cappedListing.accounts.count == 3 && cappedListing.truncated && cappedListing.accounts.allSatisfy { !$0.rolesIncomplete } && cappedRequests.filter { $0.hasPrefix("/assignment/accounts") }.count == 2)
        limits = .init(); limits.accountPages = 2
        let (pages, pageRequests) = try list(limits: limits) { path, query, _ in
            path == "/assignment/accounts"
                ? .success((200, body(["accountList": [account((Int(query["next_token"] ?? "0") ?? 0) + 1)], "nextToken": String((Int(query["next_token"] ?? "0") ?? 0) + 1)])))
                : .success((200, roles(["Reader"])))
        }
        guard case .success(let pagedOut) = pages else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(pagedOut.accounts.count == 2 && pagedOut.truncated && pageRequests.filter { $0.hasPrefix("/assignment/accounts") }.count == 2)
        limits = .init(); limits.rolesPerAccount = 2; limits.rolePages = 2
        let (roleCap, _) = try list(limits: limits) { path, _, _ in
            path == "/assignment/accounts" ? .success((200, body(["accountList": [account(1)]]))) : .success((200, body(["roleList": [["roleName": "C"], ["roleName": "A"], ["roleName": "B"]], "nextToken": "more"])))
        }
        guard case .success(let roleCapped) = roleCap else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(roleCapped.accounts[0].roles == ["A", "C"] && roleCapped.truncated && roleCapped.accounts[0].rolesIncomplete)
        limits = .init(); limits.rolePages = 2
        let (rolePages, rolePageRequests) = try list(limits: limits) { path, query, _ in
            path == "/assignment/accounts" ? .success((200, body(["accountList": [account(1)]])))
                : .success((200, body(["roleList": [["roleName": "Role" + (query["next_token"] ?? "0")]], "nextToken": String((Int(query["next_token"] ?? "0") ?? 0) + 1)])))
        }
        guard case .success(let rolePaged) = rolePages else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(rolePaged.accounts[0].roles == ["Role0", "Role1"] && rolePaged.truncated && rolePaged.accounts[0].rolesIncomplete && rolePageRequests.count == 3)

        // Failures map to the three outcomes a window can act on.
        func failure(_ value: Result<SharedAWSDirectoryRequest.Listing, SharedAWSDirectoryRequest.Failure>) -> SharedAWSDirectoryRequest.Failure? {
            if case .failure(let failure) = value { return failure }; return nil
        }
        limits = .init(); limits.retryDelay = 0.01
        try check(failure(try list(signedIn: false) { _, _, _ in .success((200, Data())) }.0) == .signInRequired)
        try check(failure(try list { _, _, _ in .success((401, Data())) }.0) == .signInRequired)
        try check(failure(try list { path, _, _ in path == "/assignment/accounts" ? .success((200, body(["accountList": [account(1)]]))) : .success((401, Data())) }.0) == .signInRequired)
        try check(failure(try list { _, _, _ in .success((403, Data())) }.0) == .failed)
        try check(failure(try list { _, _, _ in .success((302, Data())) }.0) == .failed)
        try check(failure(try list { _, _, _ in .success((200, Data("not json".utf8))) }.0) == .failed)
        try check(failure(try list { _, _, _ in .success((200, body(["accounts": []]))) }.0) == .failed)
        try check(failure(try list { _, _, _ in .success((200, Data(repeating: 32, count: SharedAWSDirectoryRequest.maximumResponseBytes + 1))) }.0) == .failed)
        try check(failure(try list { _, _, _ in .failure(PeerFailure("offline")) }.0) == .network)
        // AWS answering with throttling or a server error was reached. Only
        // no answer at all is a connection problem.
        let (throttled, throttledRequests) = try list(limits: limits) { _, _, _ in .success((429, Data())) }
        try check(failure(throttled) == .failed && throttledRequests.count == limits.attempts && limits.attempts == 4)
        try check(failure(try list(limits: limits) { _, _, _ in .success((503, Data())) }.0) == .failed)
        // Throttling and a server error are retried, then the listing completes.
        let (recovered, recoveredRequests) = try list(limits: limits) { path, _, count in
            if path == "/assignment/accounts" { return count == 1 ? .success((429, Data())) : .success((200, body(["accountList": [account(1)]]))) }
            return count == 1 ? .success((503, Data())) : .success((200, roles(["Reader"])))
        }
        guard case .success(let recoveredListing) = recovered else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(recoveredListing.accounts[0].roles == ["Reader"] && recoveredRequests.count == 4)
        // An account whose roles cannot be listed stays, marked, and the
        // accounts and roles that did load are returned.
        let (partial, _) = try list { path, query, _ in
            path == "/assignment/accounts" ? .success((200, body(["accountList": [account(1), account(2)]])))
                : query["account_id"] == "000000000001" ? .success((404, Data())) : .success((200, roles(["Reader"])))
        }
        guard case .success(let partialListing) = partial else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(partialListing.accounts.map(\.roles) == [[], ["Reader"]] && partialListing.accounts.map(\.rolesIncomplete) == [true, false] && partialListing.truncated)
        // One account throttled on every attempt does not fail the listing.
        let (oneThrottled, oneThrottledRequests) = try list(limits: limits) { path, query, _ in
            path == "/assignment/accounts" ? .success((200, body(["accountList": [account(1), account(2), account(3)]])))
                : query["account_id"] == "000000000002" ? .success((429, Data())) : .success((200, roles(["Reader"])))
        }
        guard case .success(let throttledListing) = oneThrottled else { throw PeerFailure("A throttled role request failed the whole AWS directory listing.") }
        try check(throttledListing.accounts.map(\.roles) == [["Reader"], [], ["Reader"]] && throttledListing.accounts.map(\.rolesIncomplete) == [false, true, false])
        try check(throttledListing.truncated && oneThrottledRequests.filter { $0.contains("000000000002") }.count == 4)
        // The same for an account that times out or returns nonsense, and for
        // a later page of roles: what loaded is kept.
        let (mixed, _) = try list(limits: limits) { path, query, _ in
            if path == "/assignment/accounts" { return .success((200, body(["accountList": [account(1), account(2), account(3)]]))) }
            if query["account_id"] == "000000000001" { return .failure(PeerFailure("timed out")) }
            if query["account_id"] == "000000000002" { return query["next_token"] == nil ? .success((200, body(["roleList": [["roleName": "First"]], "nextToken": "more"]))) : .success((500, Data())) }
            return .success((200, Data("not json".utf8)))
        }
        guard case .success(let mixedListing) = mixed else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(mixedListing.accounts.map(\.roles) == [[], ["First"], []] && mixedListing.accounts.allSatisfy(\.rolesIncomplete) && mixedListing.truncated)
        // No account's roles reachable at all is still a connection problem.
        try check(failure(try list { path, _, _ in path == "/assignment/accounts" ? .success((200, body(["accountList": [account(1), account(2)]]))) : .failure(PeerFailure("offline")) }.0) == .network)
        // A later page of accounts that fails leaves the accounts already listed.
        let (firstPage, _) = try list(limits: limits) { path, query, _ in
            if path == "/assignment/accounts" { return query["next_token"] == nil ? .success((200, body(["accountList": [account(1)], "nextToken": "next"]))) : .success((429, Data())) }
            return .success((200, roles(["Reader"])))
        }
        guard case .success(let firstPageListing) = firstPage else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(firstPageListing.accounts.map(\.id) == ["000000000001"] && firstPageListing.accounts[0].roles == ["Reader"] && !firstPageListing.accounts[0].rolesIncomplete && firstPageListing.truncated)
        // The wait between attempts follows Retry-After, within a bound.
        var waits = SharedAWSDirectoryRequest.Limits(); waits.retryDelay = 0.01
        let (waited, _) = try list(limits: waits, retryAfter: 0.4) { path, _, count in
            path == "/assignment/accounts" ? (count == 1 ? .success((429, Data())) : .success((200, body(["accountList": [account(1)]])))) : .success((200, roles(["Reader"])))
        }
        guard case .success = waited else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(requestTimes.count == 3 && requestTimes[1] - requestTimes[0] >= 0.39)
        waits.maximumRetryDelay = 0.05
        let boundedStart = Date()
        let (bounded, boundedRequests) = try list(limits: waits, retryAfter: 86_400) { _, _, _ in .success((429, Data())) }
        try check(failure(bounded) == .failed && boundedRequests.count == 4 && Date().timeIntervalSince(boundedStart) < 3)
        let (growing, _) = try list(limits: limits) { _, _, _ in .success((429, Data())) }
        try check(failure(growing) == .failed && requestTimes.count == 4 && requestTimes[3] - requestTimes[2] > requestTimes[1] - requestTimes[0])
        let reference = Date(timeIntervalSince1970: 1_800_000_000)
        try check(SharedAWSPortalTransport.retryAfter("5") == 5 && SharedAWSPortalTransport.retryAfter(" 1.5 ") == 1.5 && SharedAWSPortalTransport.retryAfter(nil) == nil)
        try check(SharedAWSPortalTransport.retryAfter("soon") == nil && SharedAWSPortalTransport.retryAfter("-3") == nil && SharedAWSPortalTransport.retryAfter("") == nil)
        try check(SharedAWSPortalTransport.retryAfter("Fri, 15 Jan 2027 08:00:10 GMT", now: reference) == 10 && SharedAWSPortalTransport.retryAfter("Fri, 15 Jan 2027 07:00:00 GMT", now: reference) == 0)
        // Out of time: nothing listed is a connection problem, something
        // listed is returned as incomplete. Either way it ends.
        limits = .init(); limits.deadline = 0.2
        let silent = DispatchSemaphore(value: 0)
        try check(failure(try list(limits: limits) { _, _, _ in _ = silent.wait(timeout: .now() + 1); return .failure(PeerFailure("late")) }.0) == .network)
        let (late, _) = try list(limits: limits) { path, _, _ in
            if path == "/assignment/accounts" { return .success((200, body(["accountList": [account(1)]]))) }
            _ = silent.wait(timeout: .now() + 1); return .success((200, roles(["Reader"])))
        }
        guard case .success(let lateListing) = late else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(lateListing.accounts.map(\.id) == ["000000000001"] && lateListing.accounts[0].roles.isEmpty && lateListing.truncated)
        return checks
    }
}
