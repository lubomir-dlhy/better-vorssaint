// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Generated production methods run with URLSession, controlled responses and a
/// clock. No installed app is scanned, opened or changed by these contracts.
enum AppUpdatesContract {
    final class Clock {
        var value = Date(timeIntervalSince1970: 1_800_000_000)
        var reads = 0
        var expireAfterReads = Int.max
        func now() -> Date {
            reads += 1
            return reads > expireAfterReads ? value.addingTimeInterval(61) : value
        }
    }

    enum URLSessionConfiguration {
        static var ephemeral: Foundation.URLSessionConfiguration {
            let configuration = Foundation.URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ResponseProtocol.self]
            return configuration
        }
    }

    final class ResponseProtocol: URLProtocol {
        static var active = 0, mostAtOnce = 0
        struct Response {
            var status = 200
            var body = Data()
            var error: URLError?
            var delay: TimeInterval = 0
            var declaredLength: Int?
            var headers: [String: String] = [:]
        }
        static let lock = NSLock()
        static var responses: [String: Response] = [:]
        static var requests: [String] = []
        static var bodyBytes = 0
        private var delivery: DispatchWorkItem?

        static func reset(_ values: [String: Response]) {
            lock.withLock { responses = values; requests = []; bodyBytes = 0 }
        }
        static var requestCount: Int { lock.withLock { requests.count } }
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let response = Self.lock.withLock { () -> Response in
                let url = request.url!.absoluteString
                Self.requests.append(url)
                Self.active += 1
                Self.mostAtOnce = max(Self.mostAtOnce, Self.active)
                return Self.responses[url] ?? Response(error: URLError(.resourceUnavailable))
            }
            let delivery = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if let error = response.error {
                    client?.urlProtocol(self, didFailWithError: error)
                    return
                }
                // An unchanged file is a 304 without a body, as a real server answers.
                let unchanged = [("If-None-Match", "ETag"), ("If-Modified-Since", "Last-Modified")].first {
                    self.request.value(forHTTPHeaderField: $0.0) != nil
                }.map { self.request.value(forHTTPHeaderField: $0.0) == response.headers[$0.1] } == true
                let body = unchanged ? Data() : response.body
                Self.lock.withLock { Self.bodyBytes += body.count }
                var headers = response.headers
                headers["Content-Length"] = "\(response.declaredLength ?? body.count)"
                let http = HTTPURLResponse(url: request.url!, statusCode: unchanged ? 304 : response.status,
                                           httpVersion: "HTTP/1.1", headerFields: headers)!
                client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            }
            self.delivery = delivery
            DispatchQueue.global().asyncAfter(deadline: .now() + response.delay, execute: delivery)
        }
        override func stopLoading() {
            Self.lock.withLock { Self.active -= 1 }
            delivery?.cancel()
        }
    }

    final class Reply {
        let semaphore = DispatchSemaphore(value: 0)
        var value: Service.SourceResult?
    }

    static func publisher(_ apps: [AppUpdatesSupport.InstalledApp], service: Service = Service(),
                          suite: TestSuite) -> Service.SourceResult {
        let reply = Reply()
        service.workQueue.async {
            service.publisherFindings(for: apps, operatingSystemVersion: "15.7") {
                reply.value = $0
                reply.semaphore.signal()
            }
        }
        let finished = reply.semaphore.wait(timeout: .now() + 5) == .success
        suite.expect(finished, "publisher requests finish once without a live network")
        return reply.value ?? .init(items: [], available: false, uncheckedApps: apps)
    }

    static func catalog(_ apps: [AppUpdatesSupport.InstalledApp], service: Service, refresh: Bool,
                        suite: TestSuite) -> Service.SourceResult {
        let reply = Reply()
        let before = service.workQueue.sync { service.hurriedReads }
        service.workQueue.async {
            service.onlineCatalogFindings(for: apps, operatingSystemVersion: "15.7", forceRefresh: refresh) {
                reply.value = $0
                reply.semaphore.signal()
            }
        }
        let finished = reply.semaphore.wait(timeout: .now() + 5) == .success
        suite.expect(finished, "catalog requests finish without a live network")
        // The empty item is queued from the network callback, so it may land just after the reply.
        let deadline = Date().addingTimeInterval(refresh ? 5 : 0.05)
        while service.workQueue.sync(execute: { service.hurriedReads }) == before, Date() < deadline { usleep(1_000) }
        suite.expect(service.workQueue.sync { service.hurriedReads } == before + (refresh ? 1 : 0),
                     "only a check a person asked for reads the catalog ahead of background work")
        return reply.value ?? .init(items: [], available: false, uncheckedApps: apps)
    }

    static func run(_ suite: TestSuite) {
        let app = AppUpdatesSupport.InstalledApp(name: "Editor", bundleID: "com.example.editor",
            path: "/Applications/Editor.app", version: "1.0", isFromAppStore: false)
        func entry(version: String = "2.0", name: String = "Editor.app", ids: [String] = ["com.example.editor"],
                   minimum: [String] = [], unsupported: Bool = false, token: String = "editor") -> AppUpdatesSupport.CatalogEntry {
            .init(token: token, version: version, appNames: [name], bundleIDs: ids,
                  minimumOSVersions: minimum, exactOSVersions: [], hasUnsupportedOSConstraint: unsupported)
        }
        let cases: [(String, [AppUpdatesSupport.CatalogEntry], Bool, Int)] = [
            ("missing", [], false, 0),
            ("unrelated", [entry(name: "Other.app", ids: ["com.example.other"])], false, 0),
            ("uncomparable", [entry(version: "latest")], false, 0),
            ("empty version", [entry(version: "")], false, 0),
            ("ambiguous", [entry(), entry()], false, 0),
            ("wrong identity", [entry(ids: ["com.example.other"])], false, 0),
            ("companion identity", [entry(name: "Other.app", ids: ["com.example.other", app.bundleID])], false, 0),
            ("incompatible", [entry(minimum: ["99"])], false, 0),
            ("unknown compatibility", [entry(unsupported: true)], false, 0),
            ("ignored", [entry(token: "vorssaint")], false, 0),
            ("current", [entry(version: "1.0")], true, 0),
            ("installed newer", [entry(version: "0.9")], true, 0),
            ("available update", [entry()], true, 1),
            ("renamed", [entry(name: "Original.app")], true, 1),
        ]
        let manifest = Data("version: 2.0\npath: app.zip\n".utf8)
        let appcast = Data(#"<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item><enclosure url="https://updates.example.com/app.zip" sparkle:version="2.0" /></item></channel></rss>"#.utf8)
        let url = "https://updates.example.com/feed"
        for format in [AppUpdateFeedSupport.Format.manifest, .appcast] {
            var candidate = app
            candidate.updateFeed = .init(url: URL(string: url)!, format: format)
            for status in [404, 410] {
                ResponseProtocol.reset([url: .init(status: status)])
                let feed = publisher([candidate], suite: suite)
                for (name, entries, covered, rowCount) in cases {
                    let online = Service().onlineResult(candidates: [candidate], catalog: entries, operatingSystemVersion: "15.7")
                    let resolved = feed.resolvingCatalogFallback(checkedPaths: online.checkedPaths, candidates: [candidate])
                    let label = "\(format) \(status) \(name)"
                    suite.expect(resolved.available == covered, "\(label): only usable catalog coverage clears a missing-feed warning")
                    suite.expect(resolved.uncheckedApps.map(\.path) == (covered ? [] : [candidate.path]),
                                 "\(label): missing coverage keeps the app named")
                    suite.expect(online.items.count == rowCount && resolved.checkedPaths.isEmpty,
                                 "\(label): fallback preserves catalog updates and never claims a publisher answer")
                }
            }
            for response in [ResponseProtocol.Response(status: 403), .init(status: 500),
                             .init(error: URLError(.timedOut)), .init(body: Data("broken".utf8)),
                             .init(body: Data(repeating: 32, count: AppUpdateFeedSupport.byteLimit + 1)),
                             .init(body: Data(repeating: 32, count: AppUpdateFeedSupport.byteLimit + 1), declaredLength: 0)] {
                ResponseProtocol.reset([url: response])
                let feed = publisher([candidate], suite: suite)
                let resolved = feed.resolvingCatalogFallback(checkedPaths: [candidate.path], candidates: [candidate])
                suite.expect(!resolved.available && resolved.uncheckedApps == [candidate],
                             "real publisher failures remain incomplete even when the catalog covers the app")
            }
            ResponseProtocol.reset([url: .init(body: format == .manifest ? manifest : appcast)])
            let success = publisher([candidate], suite: suite)
            suite.expect(success.available && success.items.count == 1 && success.checkedPaths == [candidate.path]
                         && success.uncheckedApps.isEmpty && success.catalogFallbackPaths.isEmpty,
                         "readable publisher updates retain precedence and have no fallback requirement")
            let currentBody = String(data: format == .manifest ? manifest : appcast, encoding: .utf8)!
                .replacingOccurrences(of: "2.0", with: "1.0")
            ResponseProtocol.reset([url: .init(body: Data(currentBody.utf8))])
            let current = publisher([candidate], suite: suite)
            let online = Service().onlineResult(candidates: [candidate], catalog: [entry()], operatingSystemVersion: "15.7")
            let visible = online.items.filter { !current.checkedPaths.contains($0.bundlePath ?? "") }
            suite.expect(current.available && current.items.isEmpty && visible.isEmpty,
                         "a successful publisher answer with no update still overrides a newer catalog row")
        }

        let unknownVersion = AppUpdatesSupport.InstalledApp(name: app.name, bundleID: app.bundleID, path: app.path, version: "latest", isFromAppStore: false)
        suite.expect(Service().onlineResult(candidates: [unknownVersion], catalog: [entry()], operatingSystemVersion: "15.7").checkedPaths.isEmpty,
                     "an unknown installed version cannot prove catalog coverage")

        var templateApp = AppUpdatesSupport.InstalledApp(name: app.name, bundleID: app.bundleID, path: app.path,
                                                         version: "1.0", isFromAppStore: false, buildVersion: "1")
        templateApp.updateFeed = .init(url: URL(string: url)!, format: .manifest)
        let template = Service().onlineResult(candidates: [templateApp], catalog: [entry()], operatingSystemVersion: "15.7")
        suite.expect(template.available && template.items.isEmpty && template.checkedPaths.isEmpty
                     && template.uncomparableApps == [templateApp] && template.answeredPaths == [templateApp.path],
                     "a catalog match with an uncomparable version reaches the service named, not as a row")
        ResponseProtocol.reset([url: .init(status: 404)])
        let missingTemplateFeed = publisher([templateApp], suite: suite)
            .resolvingCatalogFallback(answeredBy: template, candidates: [templateApp])
        suite.expect(missingTemplateFeed.available && missingTemplateFeed.uncheckedApps.isEmpty,
                     "a missing feed answered by an uncomparable catalog match is not also reported as unchecked")
        suite.expect(template.uncomparableAppNames(coveredBy: missingTemplateFeed) == [templateApp.name],
                     "an app the catalog could not compare is named when its feed did not answer")
        ResponseProtocol.reset([url: .init(body: manifest)])
        let answeredTemplateFeed = publisher([templateApp], suite: suite)
            .resolvingCatalogFallback(answeredBy: template, candidates: [templateApp])
        suite.expect(answeredTemplateFeed.checkedPaths == [templateApp.path]
                     && template.uncomparableAppNames(coveredBy: answeredTemplateFeed).isEmpty,
                     "an app its own feed compared is not also named as not compared")
        let serviceSource = (try? String(contentsOfFile: "Sources/Vorssaint/Services/AppUpdates/AppUpdatesService.swift",
                                         encoding: .utf8)) ?? ""
        suite.expect(serviceSource.contains("feedResult.resolvingCatalogFallback(\n                    answeredBy: onlineResult, candidates: onlineCandidates)")
                     && serviceSource.contains("uncomparableAppNames: onlineResult.uncomparableAppNames(coveredBy: resolvedFeed),"),
                     "a scan hands both catalog answers to the feeds and names only apps no feed compared")

        var shared = app
        shared.updateFeed = .init(url: URL(string: url)!, format: .manifest)
        let renamed = AppUpdatesSupport.InstalledApp(name: "Other Copy", bundleID: app.bundleID,
            path: "/Users/test/Applications/Other Copy.app", version: "1.0", isFromAppStore: false, updateFeed: shared.updateFeed)
        ResponseProtocol.reset([url: .init(status: 404)])
        let grouped = publisher([shared, renamed], suite: suite)
        suite.expect(ResponseProtocol.requestCount == 1, "apps sharing one feed perform one request")
        let partlyCovered = grouped.resolvingCatalogFallback(checkedPaths: [shared.path], candidates: [shared, renamed])
        suite.expect(!partlyCovered.available && partlyCovered.uncheckedApps == [renamed],
                     "coverage belongs to the exact app path, not every copy sharing a feed or identity")

        let batch = (0..<6).map { index in
            AppUpdatesSupport.InstalledApp(name: "App \(index)", bundleID: "com.example.app\(index)",
                path: "/Applications/App\(index).app", version: "1.0", isFromAppStore: false,
                updateFeed: .init(url: URL(string: "https://updates.example.com/\(index)")!, format: .manifest))
        }
        ResponseProtocol.reset(Dictionary(uniqueKeysWithValues: batch.enumerated().map { index, item in
            (item.updateFeed!.url.absoluteString, .init(status: index.isMultiple(of: 2) ? 404 : 500, delay: Double(6 - index) / 1000))
        }))
        let mixed = publisher(batch, suite: suite)
        let resolvedMixed = mixed.resolvingCatalogFallback(checkedPaths: Set(batch.map(\.path)), candidates: batch)
        suite.expect(!resolvedMixed.available && Set(resolvedMixed.uncheckedApps.map(\.path)) == Set(batch.enumerated().filter { !$0.offset.isMultiple(of: 2) }.map { $0.element.path }),
                     "out-of-order batches keep real failures separate from covered absent feeds")
        suite.expect(ResponseProtocol.requestCount == 6, "every distinct feed is visited once across batches")
        for cutoff in [1, 5] {
            let service = Service()
            service.clock.expireAfterReads = cutoff
            ResponseProtocol.reset(Dictionary(uniqueKeysWithValues: batch.map { ($0.updateFeed!.url.absoluteString, .init(status: 404)) }))
            let stopped = publisher(batch, service: service, suite: suite)
            let resolved = stopped.resolvingCatalogFallback(checkedPaths: Set(batch.map(\.path)), candidates: batch)
            suite.expect(!resolved.available && resolved.uncheckedApps.count == (cutoff == 1 ? 6 : 2),
                         "deadline-cut feeds stay named even with complete catalog coverage")
            suite.expect(ResponseProtocol.requestCount == cutoff - 1, "deadline stops new requests")
        }
        // One more silent server than there are places.
        let many = (0..<20).map { index in
            AppUpdatesSupport.InstalledApp(name: "Many \(index)", bundleID: "com.example.many\(index)",
                path: "/Applications/Many\(index).app", version: "1.0", isFromAppStore: false,
                updateFeed: .init(url: URL(string: "https://updates.example.com/many/\(index)")!, format: .manifest))
        }
        ResponseProtocol.reset(Dictionary(uniqueKeysWithValues: many.enumerated().map { index, item in
            (item.updateFeed!.url.absoluteString,
             index < 5 ? .init(error: URLError(.timedOut), delay: 3) : .init(body: manifest))
        }))
        ResponseProtocol.lock.withLock { ResponseProtocol.mostAtOnce = 0 }
        let pending = Reply()
        let checking = Service()
        checking.workQueue.async {
            checking.publisherFindings(for: many, operatingSystemVersion: "15.7", patience: 0.1) {
                pending.value = $0
                pending.semaphore.signal()
            }
        }
        while ResponseProtocol.requestCount < many.count, pending.semaphore.wait(timeout: .now() + 0.005) == .timedOut {}
        suite.expect(ResponseProtocol.requestCount == many.count && ResponseProtocol.mostAtOnce >= 5 && pending.value == nil,
                     "every feed is asked while all five silent servers are still being waited for")
        _ = pending.semaphore.wait(timeout: .now() + 20)
        suite.expect(pending.value?.items.count == 15 && pending.value?.available == false
                     && pending.value?.uncheckedApps == Array(many.prefix(5)),
                     "silent servers leave only their own apps unchecked")
        // Unlike silent ones, feeds still being answered keep others waiting their turn.
        ResponseProtocol.reset(Dictionary(uniqueKeysWithValues: many.map {
            ($0.updateFeed!.url.absoluteString, .init(body: manifest, delay: 0.05))
        }))
        ResponseProtocol.lock.withLock { ResponseProtocol.mostAtOnce = 0 }
        let healthy = publisher(many, suite: suite)
        suite.expect(healthy.available && healthy.items.count == 20 && ResponseProtocol.mostAtOnce <= 4,
                     "servers that answer are asked four at a time")
        ResponseProtocol.reset([:])
        let empty = publisher([], suite: suite)
        let noFeed = publisher([app], suite: suite)
        suite.expect(empty.available && noFeed.available && ResponseProtocol.requestCount == 0,
                     "empty and catalog-only candidates create no publisher requests")

        let catalogURL = AppUpdatesSupport.onlineCatalogURL.absoluteString
        let body = Data(#"[{"token":"editor","version":"1.0","artifacts":[{"app":["Editor.app"]},{"uninstall":[{"quit":"com.example.editor"}]}]}]"#.utf8)
        let service = Service()
        ResponseProtocol.reset([catalogURL: .init(body: body)])
        let first = catalog([shared], service: service, refresh: true, suite: suite)
        suite.expect(first.available && first.items.isEmpty && first.checkedPaths == [shared.path],
                     "a current app is covered after reading and parsing a real catalog response")
        ResponseProtocol.reset([catalogURL: .init(status: 500)])
        let cached = catalog([renamed], service: service, refresh: false, suite: suite)
        suite.expect(cached.checkedPaths == [renamed.path] && ResponseProtocol.requestCount == 0,
                     "cached catalog entries recompute coverage for the current app paths")
        let failedRefresh = catalog([shared], service: service, refresh: true, suite: suite)
        suite.expect(!failedRefresh.available && failedRefresh.checkedPaths.isEmpty && failedRefresh.uncheckedApps == [shared],
                     "a failed manual refresh cannot reuse stale catalog coverage")
        let uncovered = grouped.resolvingCatalogFallback(checkedPaths: failedRefresh.checkedPaths, candidates: [shared, renamed])
        suite.expect(!uncovered.available && uncovered.uncheckedApps.count == 2,
                     "a missing publisher plus failed catalog retains both unresolved apps")
        service.clock.value = service.clock.value.addingTimeInterval(3601)
        ResponseProtocol.reset([catalogURL: .init(body: Data("[]".utf8))])
        let expired = catalog([shared], service: service, refresh: false, suite: suite)
        suite.expect(expired.available && expired.checkedPaths.isEmpty && ResponseProtocol.requestCount == 1,
                     "an expired cache cannot conceal an app removed from the catalog")
        ResponseProtocol.reset([catalogURL: .init(body: Data("invalid".utf8))])
        let malformed = catalog([shared], service: service, refresh: true, suite: suite)
        suite.expect(!malformed.available && malformed.uncheckedApps == [shared],
                     "an unreadable catalog cannot establish fallback coverage")

        let update = Data(String(decoding: body, as: UTF8.self).replacingOccurrences(of: "1.0", with: "9.0").utf8)
        for headers in [["ETag": "W/\"a\""], ["Last-Modified": "Fri, 25 Dec 2026 10:00:00 GMT"],
                        ["ETag": "W/\"a\"", "Last-Modified": "Fri, 25 Dec 2026 10:00:00 GMT"]] {
            let service = Service()
            ResponseProtocol.reset([catalogURL: .init(body: body, headers: headers)])
            let checks = (0..<5).map { _ in catalog([shared], service: service, refresh: true, suite: suite) }
            suite.expect(checks.allSatisfy { $0.available && $0.items.isEmpty && $0.checkedPaths == [shared.path] },
                         "an unchanged catalog gives every check the same findings")
            suite.expect(ResponseProtocol.requestCount == 5 && ResponseProtocol.bodyBytes == body.count,
                         "every manual check asks the server, but an unchanged catalog is downloaded once")
            service.clock.value = service.clock.value.addingTimeInterval(3601)
            _ = catalog([shared], service: service, refresh: false, suite: suite)
            _ = catalog([shared], service: service, refresh: false, suite: suite)
            suite.expect(ResponseProtocol.requestCount == 6 && ResponseProtocol.bodyBytes == body.count,
                         "an unchanged answer renews an expired cache")
            ResponseProtocol.reset([catalogURL: .init(error: URLError(.notConnectedToInternet))])
            let offline = catalog([shared], service: service, refresh: true, suite: suite)
            suite.expect(!offline.available && offline.uncheckedApps == [shared],
                         "an offline check still reports the catalog as unavailable")
            ResponseProtocol.reset([catalogURL: .init(body: update, headers: headers.mapValues { $0 + "2" })])
            let changed = catalog([shared], service: service, refresh: true, suite: suite)
            suite.expect(changed.items.map(\.latestVersion) == ["9.0"] && ResponseProtocol.bodyBytes == update.count,
                         "a changed catalog is downloaded and replaces the old one")
            _ = catalog([shared], service: service, refresh: true, suite: suite)
            suite.expect(ResponseProtocol.bodyBytes == update.count, "the next check asks about the new catalog")
        }
        let unmatched = Service()
        ResponseProtocol.reset([catalogURL: .init(status: 304)])
        suite.expect(!catalog([shared], service: unmatched, refresh: true, suite: suite).available,
                     "a 304 without a catalog in memory cannot establish coverage")
    }
}
