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
    }
    struct Listing: Equatable {
        var accounts: [Account]
        // True when a bound was reached and the list may be incomplete.
        var truncated: Bool
    }
    enum Failure: Error { case signInRequired, network, failed }
    struct Limits {
        var accounts = 500
        var accountPages = 10
        var rolesPerAccount = 100
        var rolePages = 3
        var attempts = 3
        var concurrency = 4
        var deadline: Double = 40
        var retryDelay: Double = 1
    }
    static let maximumResponseBytes = 524_288

    typealias Builder = (AWSProfileConfiguration.PortalOperation, String?) -> URLRequest?
    typealias Fetch = (URLRequest, @escaping (Result<(status: Int, body: Data), Error>) -> Void) -> Void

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
            else { self.truncated = true; self.finishListing() }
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
        let sorted = accounts.sorted {
            let left = $0.name.lowercased(), right = $1.name.lowercased()
            return left == right ? $0.id < $1.id : left < right
        }
        finish(.success(Listing(accounts: sorted, truncated: truncated)))
    }

    // One bounded request with retries for throttling and server errors.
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
                        guard attempt < self.limits.attempts else { handler(.failure(.network)); return }
                        self.queue.asyncAfter(deadline: .now() + self.limits.retryDelay * Double(attempt)) {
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
            switch result {
            case .failure(let failure): self.finish(.failure(failure))
            case .success(let response):
                guard response.status == 200 else { self.finish(.failure(response.status == 401 ? .signInRequired : .failed)); return }
                guard let list = response.object["accountList"] as? [[String: Any]] else { self.finish(.failure(.failed)); return }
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
            switch result {
            case .failure(let failure): self.finish(.failure(failure)); return
            case .success(let response):
                if response.status == 401 { self.finish(.failure(.signInRequired)); return }
                // An account whose roles cannot be listed (for example one
                // just unassigned) stays in the list with no roles.
                if response.status == 200 {
                    guard let list = response.object["roleList"] as? [[String: Any]] else { self.finish(.failure(.failed)); return }
                    for item in list {
                        guard let name = item["roleName"] as? String, Self.validRole(name), !self.accounts[index].roles.contains(name) else { continue }
                        guard self.accounts[index].roles.count < self.limits.rolesPerAccount else { self.truncated = true; break }
                        self.accounts[index].roles.append(name)
                    }
                    if let next = response.object["nextToken"] as? String, !next.isEmpty, self.accounts[index].roles.count < self.limits.rolesPerAccount {
                        if page < self.limits.rolePages { self.listRoles(account: index, nextToken: next, page: page + 1); return }
                        self.truncated = true
                    }
                    self.accounts[index].roles.sort { $0.lowercased() < $1.lowercased() }
                }
            }
            self.activeRoleRequests -= 1
            self.listRoles()
        }
    }

    private static func validAccount(_ value: String) -> Bool { value.count == 12 && value.utf8.allSatisfy { (48...57).contains($0) } }
    private static func validRole(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9+=,.@_-]{1,128}$"#, options: .regularExpression) != nil
    }
    // Names come from AWS and are shown to the user. Keep them to plain,
    // bounded text.
    private static func display(_ value: Any?, limit: Int) -> String {
        guard let text = value as? String else { return "" }
        let scalars = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
        return String(String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces).prefix(limit))
    }
}

// A cookie-free, cache-free session for portal requests. It never follows a
// redirect, so the bearer header cannot be forwarded to another host, and it
// stops reading a response that grows past the limit.
final class SharedAWSPortalTransport: NSObject, URLSessionDataDelegate {
    private let lock = NSLock()
    private var bodies: [Int: Data] = [:]
    private var oversized: Set<Int> = []
    private var handlers: [Int: (Result<(status: Int, body: Data), Error>) -> Void] = [:]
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

    func fetch(_ request: URLRequest, completion: @escaping (Result<(status: Int, body: Data), Error>) -> Void) {
        let task = session.dataTask(with: request)
        lock.lock(); handlers[task.taskIdentifier] = completion; bodies[task.taskIdentifier] = Data(); lock.unlock()
        task.resume()
    }
    func invalidate() { session.invalidateAndCancel() }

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
        handler(.success((response.statusCode, body)))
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
        final class Recorder { var requests: [String] = [] }
        func body(_ value: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: value)) ?? Data() }
        func list(limits: SharedAWSDirectoryRequest.Limits = .init(), signedIn: Bool = true,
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
                    recorder.requests.append(line)
                    let count = recorder.requests.filter { $0 == line }.count
                    DispatchQueue.global().async { completion(respond(components.path, query, count)) }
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
        try check(oddListing.accounts[0].email.isEmpty && oddListing.accounts[0].roles.isEmpty && !oddListing.truncated)

        // Every bound reports an incomplete list instead of growing.
        var limits = SharedAWSDirectoryRequest.Limits()
        limits.accounts = 3; limits.accountPages = 5
        let (capped, cappedRequests) = try list(limits: limits) { path, query, _ in
            path == "/assignment/accounts"
                ? .success((200, body(["accountList": (0..<2).map { account((Int(query["next_token"] ?? "0") ?? 0) * 2 + $0 + 1) }, "nextToken": String((Int(query["next_token"] ?? "0") ?? 0) + 1)])))
                : .success((200, roles(["Reader"])))
        }
        guard case .success(let cappedListing) = capped else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(cappedListing.accounts.count == 3 && cappedListing.truncated && cappedRequests.filter { $0.hasPrefix("/assignment/accounts") }.count == 2)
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
        try check(roleCapped.accounts[0].roles == ["A", "C"] && roleCapped.truncated)
        limits = .init(); limits.rolePages = 2
        let (rolePages, rolePageRequests) = try list(limits: limits) { path, query, _ in
            path == "/assignment/accounts" ? .success((200, body(["accountList": [account(1)]])))
                : .success((200, body(["roleList": [["roleName": "Role" + (query["next_token"] ?? "0")]], "nextToken": String((Int(query["next_token"] ?? "0") ?? 0) + 1)])))
        }
        guard case .success(let rolePaged) = rolePages else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(rolePaged.accounts[0].roles == ["Role0", "Role1"] && rolePaged.truncated && rolePageRequests.count == 3)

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
        let (throttled, throttledRequests) = try list(limits: limits) { _, _, _ in .success((429, Data())) }
        try check(failure(throttled) == .network && throttledRequests.count == 3)
        // Throttling and a server error are retried, then the listing completes.
        let (recovered, recoveredRequests) = try list(limits: limits) { path, _, count in
            if path == "/assignment/accounts" { return count == 1 ? .success((429, Data())) : .success((200, body(["accountList": [account(1)]]))) }
            return count == 1 ? .success((503, Data())) : .success((200, roles(["Reader"])))
        }
        guard case .success(let recoveredListing) = recovered else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(recoveredListing.accounts[0].roles == ["Reader"] && recoveredRequests.count == 4)
        // An account whose roles cannot be listed stays, without roles.
        let (partial, _) = try list { path, query, _ in
            path == "/assignment/accounts" ? .success((200, body(["accountList": [account(1), account(2)]])))
                : query["account_id"] == "000000000001" ? .success((404, Data())) : .success((200, roles(["Reader"])))
        }
        guard case .success(let partialListing) = partial else { throw PeerFailure("A synthetic AWS directory listing failed.") }
        try check(partialListing.accounts.map(\.roles) == [[], ["Reader"]])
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
