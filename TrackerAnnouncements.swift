import Foundation

// Tracker APIs discover candidates. Only the original, author-verified post can
// supply countdown timing and eligibility; tracker summaries and scores cannot.
enum TrackerAnnouncements {
    static func date(_ value: Any?) -> Date? { (value as? String).flatMap(ExtraResetEvent.date) }
    static func recent(_ value: Any?, now: Date, age: TimeInterval) -> Bool {
        guard let value = date(value) else { return false }
        return value <= now.addingTimeInterval(300) && now.timeIntervalSince(value) <= age
    }
    static func postURL(_ value: Any?) -> URL? {
        guard let raw = value as? String, let url = URL(string: raw),
              url.scheme == "https", url.host == "x.com", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil else { return nil }
        if AnnouncementSource.trustedPost(url) { return url }
        // Reset Watch uses X's generic post URL. Ownership is checked by oEmbed,
        // never assumed from this normalization.
        let parts = url.path.split(separator: "/")
        guard parts.count == 4, parts[0] == "i", parts[1] == "web", parts[2] == "status",
              !parts[3].isEmpty, parts[3].allSatisfy({ $0.isNumber && $0.isASCII }) else { return nil }
        return URL(string: "https://x.com/thsottiaux/status/\(parts[3])")
    }
    static func candidates(_ data: Data, source: AnnouncementSource, now: Date) throws -> [URL] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AnnouncementError.invalidContent }
        var links: [URL] = []
        if source.url == AnnouncementSource.resetWatch.url {
            guard root["schema_version"] as? String == "2.0", root["error"] == nil,
                  let freshness = root["freshness"] as? [String: Any],
                  let minutes = freshness["stale_after_minutes"] as? Int, minutes > 0,
                  let answer = root["answer"] as? [String: Any], let kind = answer["kind"] as? String,
                  ["announced", "detected", "no_indication", "empty"].contains(kind),
                  let announcements = root["announcements"] as? [[String: Any]] else { throw AnnouncementError.invalidContent }
            guard freshness["status"] as? String == "fresh",
                  recent(root["generated_at"], now: now, age: 2 * 3600),
                  recent(freshness["last_successful_poll_at"], now: now, age: Double(min(minutes, 120)) * 60) else { throw AnnouncementError.staleSource }
            guard kind == "announced" else { return [] }
            func append(_ item: [String: Any]) {
                guard let type = item["reset_type"] as? String, !type.lowercased().contains("banked"),
                      let url = postURL(item["source_url"]) else { return }
                if let end = date(item["active_until"]), end <= now { return }
                if let scheduled = date(item["scheduled_at"]), scheduled <= now { return }
                if let announced = item["announced_at"], !(announced is NSNull), !recent(announced, now: now, age: 31 * 86400) { return }
                links.append(url)
            }
            for item in announcements { append(item) }
            // The current answer is also useful when no detailed record is exposed.
            if announcements.isEmpty { append(answer) }
        } else if source.url == AnnouncementSource.nextReset.url {
            guard root["schemaVersion"] as? String == "1.0",
                  let events = root["events"] as? [[String: Any]] else { throw AnnouncementError.invalidContent }
            // Recompute age: these are build snapshots, not a streaming feed.
            guard recent(root["dataAsOf"], now: now, age: 2 * 3600),
                  recent(root["generatedAt"], now: now, age: 2 * 3600) else { throw AnnouncementError.staleSource }
            // A correction or completion at a higher revision supersedes an old schedule.
            var latest: [String: [String: Any]] = [:]
            for event in events {
                guard let id = event["eventId"] as? String, !id.isEmpty,
                      let revision = event["revision"] as? Int, revision >= 0 else { throw AnnouncementError.invalidContent }
                if let old = latest[id], let oldRevision = old["revision"] as? Int {
                    if oldRevision > revision { continue }
                    if oldRevision == revision && !NSDictionary(dictionary: old).isEqual(to: event) { throw AnnouncementError.invalidContent }
                }
                latest[id] = event
            }
            for id in latest.keys.sorted() {
                let event = latest[id]!
                guard event["resetType"] as? String == "automatic_global",
                      ["announced", "scheduled"].contains(event["lifecycle"] as? String ?? ""),
                      event["verificationStatus"] as? String == "primary_verified",
                      recent(event["announcementAt"], now: now, age: 31 * 86400) else { continue }
                if let expected = date(event["expectedAt"]), expected <= now { continue }
                // Prefer the current source; old evidence may have been revised.
                if let url = postURL(event["sourceUrl"]) { links.append(url) }
            }
        } else { throw AnnouncementError.invalidContent }
        var seen = Set<String>()
        return Array(links.filter { seen.insert($0.absoluteString).inserted }.prefix(20))
    }
    static func parse(_ data: Data, source: AnnouncementSource, plan: String?, now: Date,
                      verify: (URL) throws -> String) throws -> AnnouncementRecord {
        let posts = try candidates(data, source: source, now: now)
        var record = AnnouncementRecord(source: source.url, checkedAt: now)
        for post in posts {
            do {
                let original = try verify(post)
                let (events, _) = AnnouncementParser.extract(original, url: post.absoluteString, plan: plan, now: now)
                record.events += events
                if events.isEmpty { record.reviewURLs.append(post.absoluteString) }
            } catch {
                record.error = "Some source posts couldn’t be verified"
                record.reviewURLs.append(post.absoluteString)
            }
        }
        record.reviewURLs = Array(record.reviewURLs.prefix(5))
        return record
    }
}
