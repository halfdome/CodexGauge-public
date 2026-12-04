import Foundation

func testTrackerAnnouncements() throws {
    let now = ExtraResetEvent.date("2026-12-04T18:10:00Z")!
    let post = "https://x.com/thsottiaux/status/12345"
    let original = "We will reset Codex usage for all Pro users on December 5, 2026 at 5 PM PST."
    func data(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
    func watch(_ kind: String = "announced", type: String = "global", source: String? = nil) -> [String: Any] {
        ["schema_version": "2.0", "generated_at": "2026-12-04T18:10:00Z",
         "freshness": ["status": "fresh", "last_successful_poll_at": "2026-12-04T18:06:06Z", "stale_after_minutes": 15],
         "answer": ["kind": kind, "reset_type": type, "source_url": source ?? post],
         "announcements": []]
    }
    func event(_ lifecycle: String = "announced", revision: Int = 1) -> [String: Any] {
        ["eventId": "test-event", "revision": revision, "resetType": "automatic_global",
         "lifecycle": lifecycle, "verificationStatus": "primary_verified",
         "announcementAt": "2026-12-04T17:00:00Z", "sourceUrl": post,
         "expectedAt": "2026-12-06T01:00:00Z"]
    }
    func next(_ events: [[String: Any]]) -> [String: Any] {
        ["schemaVersion": "1.0", "generatedAt": "2026-12-04T18:00:59.949Z",
         "dataAsOf": "2026-12-04T18:00:59.949Z", "events": events]
    }
    func parsed(_ root: [String: Any], _ source: AnnouncementSource, text: String = original) throws -> AnnouncementRecord {
        try TrackerAnnouncements.parse(data(root), source: source, plan: "pro", now: now) { url in
            precondition(url.absoluteString == post); return text
        }
    }
    func empty(_ root: [String: Any], _ source: AnnouncementSource) throws {
        let record = try TrackerAnnouncements.parse(data(root), source: source, plan: "pro", now: now) { _ in
            preconditionFailure("Inactive or unsupported records must not request verification")
        }
        precondition(record.events.isEmpty && record.reviewURLs.isEmpty)
    }
    func rejects(_ root: [String: Any], _ source: AnnouncementSource) throws {
        do { _ = try TrackerAnnouncements.candidates(data(root), source: source, now: now); preconditionFailure("Invalid or stale data accepted") }
        catch is AnnouncementError { }
    }
    for source in AnnouncementSource.trackers {
        precondition(AnnouncementSource.allowed(URL(string: source.url)!))
        precondition(!AnnouncementSource.allowed(URL(string: source.url + "?redirect=elsewhere")!))
    }
    precondition(!AnnouncementSource.allowed(URL(string: "https://nextreset.org.evil.test/api/v1/events.json")!))
    precondition(TrackerAnnouncements.postURL("https://x.com/i/web/status/12345")?.absoluteString == post)
    for raw in ["https://x.com/imposter/status/12345", "https://x.com/i/web/status/12345?x=1", "https://x.com.evil.test/i/web/status/12345", "http://x.com/thsottiaux/status/12345"] {
        precondition(TrackerAnnouncements.postURL(raw) == nil)
    }
    // Real APIs reported no active announcement / only completed events on Dec 4.
    try empty(watch("no_indication"), .resetWatch)
    try empty(watch("detected"), .resetWatch)
    try empty(watch(type: "banked"), .resetWatch)
    try empty(next([event("confirmed"), event("expired_unconfirmed", revision: 2)]), .nextReset)
    for lifecycle in ["confirmed", "rolling_out", "expired_unconfirmed", "corrected", "cancelled", "inferred"] {
        try empty(next([event(lifecycle)]), .nextReset)
    }
    var banked = event(); banked["resetType"] = "banked"
    try empty(next([banked]), .nextReset)
    var inference = event(); inference["verificationStatus"] = "inferred"
    try empty(next([inference]), .nextReset)
    var expired = event(); expired["expectedAt"] = "2026-12-04T01:00:00Z"
    try empty(next([expired]), .nextReset)
    // A corrected revision removes a former candidate, independent of array order.
    try empty(next([event("confirmed", revision: 2), event()]), .nextReset)
    try empty(next([event(), event("confirmed", revision: 2)]), .nextReset)
    try rejects(next([event(), event("confirmed")]), .nextReset)
    for (root, source) in [(watch(source: "https://x.com/i/web/status/12345"), AnnouncementSource.resetWatch), (next([event()]), .nextReset)] {
        let record = try parsed(root, source)
        precondition(record.events.count == 1 && record.events[0].sourceURL == post)
        precondition(record.events[0].resetAt == "2026-12-06T01:00:00Z")
        let vague = try parsed(root, source, text: "Global reset tomorrow around 4pm PST")
        precondition(vague.events.isEmpty && vague.reviewURLs == [post])
        let banked = try parsed(root, source, text: original + " Claim a banked reset.")
        precondition(banked.events.isEmpty)
        let failed = try TrackerAnnouncements.parse(data(root), source: source, plan: "pro", now: now) { _ in throw AnnouncementError.network }
        precondition(failed.events.isEmpty && failed.error != nil && failed.reviewURLs == [post])
    }
    var stale = watch(); stale["freshness"] = ["status": "fresh", "last_successful_poll_at": "2026-12-04T17:00:00Z", "stale_after_minutes": 15]
    try rejects(stale, .resetWatch)
    var old = next([]); old["dataAsOf"] = "2026-12-03T18:00:00Z"
    try rejects(old, .nextReset)
    var future = next([]); future["generatedAt"] = "2026-12-05T18:00:00Z"
    try rejects(future, .nextReset)
    var unknown = next([]); unknown["schemaVersion"] = "2.0"
    try rejects(unknown, .nextReset)
    try rejects(["schema_version": "2.0", "error": ["code": "status_unavailable"]], .resetWatch)
    try rejects(["schemaVersion": "1.0"], .nextReset)
    // API-provided dates do not override original evidence.
    var misleading = event(); misleading["expectedAt"] = "2026-12-10T01:00:00Z"
    let independent = try parsed(next([misleading]), .nextReset)
    precondition(independent.events[0].resetAt == "2026-12-06T01:00:00Z")
    let repeated = try TrackerAnnouncements.candidates(data(next([event(), event()])), source: .nextReset, now: now)
    precondition(repeated.count == 1)
    // Upgrade existing preferences without changing disabled choices or truncating sources.
    let suite = "CodexGauge.TrackerTests." + UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    var saved = (0..<10).map { AnnouncementSource(name: "Custom \($0)", url: "https://openai.com/news/\($0)", enabled: false) }
    preferences.set(try JSONEncoder().encode(saved), forKey: "announcementSources")
    preferences.set(true, forKey: "addedXMirrorSource")
    var upgraded = AnnouncementSource.load(from: preferences)
    precondition(upgraded.count == 12 && Array(upgraded.prefix(10)) == saved)
    precondition(AnnouncementSource.trackers.allSatisfy { upgraded.contains($0) })
    upgraded[10].enabled = false
    preferences.set(try JSONEncoder().encode(upgraded), forKey: "announcementSources")
    precondition(AnnouncementSource.load(from: preferences) == upgraded)
    preferences.removePersistentDomain(forName: suite)
    saved = AnnouncementSource.defaults; saved[saved.count - 1].enabled = false
    preferences.set(try JSONEncoder().encode(saved), forKey: "announcementSources")
    precondition(AnnouncementSource.load(from: preferences) == saved)
    print("Passed: tracker schemas, freshness, verified evidence, completion/revision exclusions, and upgrade preferences.")
}

// Opt-in integration check in the actual menu-bar app, using live sources and
// the same Refresh Now action as the user. Does not change source preferences.
@MainActor func verifyLiveTrackerMenu(_ delegate: AppDelegate) async throws {
    func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "CodexGaugeTrackerCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    func settled() async throws {
        let deadline = Date().addingTimeInterval(180)
        while delegate.checkingAnnouncements || delegate.fetching {
            try require(Date() < deadline, "Refresh did not finish")
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }
    try await settled()
    let before = delegate.lastAnnouncementAttempt ?? .distantPast
    delegate.refreshAll()
    try await settled()
    try require((delegate.lastAnnouncementAttempt ?? .distantPast) > before, "Refresh Now did not check announcements")
    delegate.rebuildMenu()
    let settings = delegate.item.menu?.items.first { $0.title == "Settings" }?.submenu
    let menu = settings?.items.first { $0.title == "Reset Announcements" }?.submenu
    for tracker in AnnouncementSource.trackers {
        let sources = delegate.announcementSources
        let index = sources.firstIndex { $0.url == tracker.url }
        try require(index != nil, "Missing tracker source: \(tracker.name)")
        let source = sources[index!]
        let rows = menu?.items.filter { $0.title == tracker.name } ?? []
        try require(rows.count == 1 && rows[0].isEnabled && rows[0].tag == index!, "Missing source control: \(tracker.name)")
        try require(rows[0].state == (source.enabled ? .on : .off), "Incorrect source selection")
        if source.enabled {
            guard let record = delegate.announcementCache.records.first(where: { $0.source == tracker.url }) else {
                throw NSError(domain: "CodexGaugeTrackerCheck", code: 2, userInfo: [NSLocalizedDescriptionKey: "Source was not checked"])
            }
            try require(record.error == nil && record.checkedAt != nil, "\(tracker.name): \(record.error ?? "not checked")")
            print("\(tracker.name): enabled in Settings; live refresh succeeded; \(record.events.count) future resets")
        } else { print("\(tracker.name): existing disabled choice preserved") }
    }
    print("Live tracker menu and shared Refresh Now checks passed")
}
