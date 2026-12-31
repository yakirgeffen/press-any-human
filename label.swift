// A floating label that shows which AI coding sessions are waiting for you.
import AppKit
import CoreText
import SQLite3
import SwiftUI

let environment = ProcessInfo.processInfo.environment
let home = FileManager.default.homeDirectoryForCurrentUser
func path(_ key: String, _ fallback: String) -> URL {
    environment[key].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(fallback)
}
let waitingDir = path("WAITING_DIR", ".claude/waiting")
let sessionsDir = path("SESSIONS_DIR", "Library/Application Support/Claude/claude-code-sessions")
let logFile = path("CLAUDE_LOG", "Library/Logs/Claude/main.log")
let codexDir = path("CODEX_DIR", ".codex")
let t3Database = path("T3_DB", ".t3/userdata/statev2.sqlite")

/// Hebrew when that is the Mac's first language, English otherwise.
let hebrew = Locale.preferredLanguages.first?.hasPrefix("he") == true
func say(_ english: String, _ inHebrew: String) -> String { hebrew ? inHebrew : english }
let direction: LayoutDirection = hebrew ? .rightToLeft : .leftToRight

struct Item: Equatable {
    let kind, title, localID: String
    let since: Double
    let file: URL
    var app = ""  // "" is Claude; otherwise "Codex" or "T3"
    var opened = false  // you opened it, left, and it still waits
    func open() {
        if app == "T3" {  // T3 has no link to a thread, so this only brings the app forward
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.t3tools.t3code") {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
            return
        }
        guard localID.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return }  // it comes from another app's file
        let link = app == "Codex" ? "codex://threads/\(localID)" : "claude://code/continue?session=\(localID)"
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }
    /// A click on something that waits for you only puts it off; Store brings it back if you leave it unanswered.
    func putOff() {
        let now = Date().timeIntervalSince1970
        var marks = (json(openedFile) as? [String: [Double]] ?? [:]).filter { $0.value.last ?? 0 > now - 12 * 3600 }
        marks[localID] = [since, now]
        try? JSONSerialization.data(withJSONObject: marks).write(to: openedFile, options: .atomic)
    }
    /// Claude waits are our own files; other apps' records are not ours, so remember what was dismissed.
    func dismiss() {
        if !app.isEmpty {
            var seen = (json(dismissedFile) ?? [:]).filter { $0.value as? Double ?? 0 > Date().timeIntervalSince1970 - 12 * 3600 }
            seen[localID] = since
            try? JSONSerialization.data(withJSONObject: seen).write(to: dismissedFile, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
let dismissedFile = waitingDir.appendingPathComponent("codex-dismissed")
let openedFile = waitingDir.appendingPathComponent("opened")  // session: [the wait you opened, when]

func json(_ url: URL) -> [String: Any]? {
    (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
}

final class Store {
    private var index: [String: URL] = [:]   // CLI session id -> desktop session record
    private var scanned = Date.distantPast
    private var requests: [String: (session: String, at: Date)] = [:]  // permission request id
    private var offset: UInt64 = 0
    // Known limit: unknown after a restart until you next switch session; then a read one only waits for a click.
    private var openID: String?  // the session on screen in Claude
    private let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    init(fromEndOfLog: Bool) {
        if fromEndOfLog { offset = size() }
    }

    private func size() -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: logFile.path))?[.size] as? UInt64) ?? 0
    }

    /// Session ids whose permission card was answered or withdrawn since the last read.
    // Known limit: reads main.log's internal wording; if an update changes it, a wait clears when the tool ends.
    private func answered() -> Set<String> {
        let end = size()
        if end < offset { offset = 0 }  // rotated
        guard end > offset, let handle = try? FileHandle(forReadingFrom: logFile) else { return [] }
        defer { try? handle.close() }
        try? handle.seek(toOffset: offset)
        let data = handle.readDataToEndOfFile()
        guard let lastBreak = data.lastIndex(of: 10) else { return [] }  // keep a half-written line for later
        offset += UInt64(lastBreak - data.startIndex + 1)

        var done: [(session: String, at: Date)] = []
        for line in String(decoding: data[...lastBreak], as: UTF8.self).split(separator: "\n") {
            let words = line.split(separator: " ").map(String.init)
            if words.contains("LocalSessions.setFocusedSession:") {
                openID = words.last.map { String($0.dropFirst("sessionId=".count)) }
            }
            func after(_ marker: [String]) -> String? {
                words.indices.first { words[$0...].starts(with: marker) }
                    .flatMap { $0 + marker.count < words.count ? words[$0 + marker.count] : nil }
            }
            if let id = after(["Emitted", "tool", "permission", "request"]), let session = words.last {
                requests[id] = (session, stamp.date(from: String(line.prefix(19))) ?? Date())
            } else if let id = after(["Received", "permission", "response", "for"])?.replacingOccurrences(of: ":", with: "") {
                if let card = requests.removeValue(forKey: id) { done.append(card) }
            } else if words.last == "aborted", let id = after(["Permission", "request"]) {
                if let card = requests.removeValue(forKey: id) { done.append(card) }
            }
        }
        // Another card of the same batch still open means still waiting. Much older ones are
        // orphans (the app sometimes writes no answer line) and must not block clearing.
        return Set(done.filter { card in
            !requests.values.contains { $0.session == card.session && $0.at > card.at.addingTimeInterval(-600) }
        }.map(\.session))
    }

    /// Reads only the records written since the last scan, at most every 3 s.
    private func record(_ cli: String) -> [String: Any]? {
        if let url = index[cli], let found = json(url) { return found }
        let now = Date()
        guard now.timeIntervalSince(scanned) > 3 else { return nil }
        let since = scanned.addingTimeInterval(-5)
        scanned = now
        let walker = FileManager.default.enumerator(at: sessionsDir, includingPropertiesForKeys: [.contentModificationDateKey])
        while let url = walker?.nextObject() as? URL {
            guard url.lastPathComponent.hasPrefix("local_"), url.pathExtension == "json",
                  let changed = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  changed > since
            else { continue }
            autoreleasepool {
                if let id = json(url)?["cliSessionId"] as? String { index[id] = url }
            }
        }
        return index[cli].flatMap(json)
    }

    private let codex = Codex()

    /// Newest first, so the oldest wait sits at the bottom of the stack.
    func items() -> [Item] {
        let cleared = answered()
        let files = (try? FileManager.default.contentsOfDirectory(at: waitingDir, includingPropertiesForKeys: nil)) ?? []
        let claude = files.filter { $0.pathExtension == "json" }.compactMap { file -> Item? in
            guard let state = json(file), let kind = state["kind"] as? String, let since = state["t"] as? Double
            else { return nil }
            // Known limit: a fixed 12 h cut-off for waits whose session died without telling us.
            if Date().timeIntervalSince1970 - since > 12 * 3600 {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            // Only sessions the desktop app knows: terminal runs and helper agents would be noise.
            guard let found = record(file.deletingPathExtension().lastPathComponent),
                  let localID = found["sessionId"] as? String, found["isArchived"] as? Bool != true
            else { return nil }
            if kind == "question" || kind == "approve", cleared.contains(localID) {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            // Opened in Claude since it finished, or open in front of you now: not news. A question stays until answered.
            let opened = (found["lastFocusedAt"] as? Double ?? 0) / 1000 > since
            if kind == "done", opened || (localID == openID && atClaude()) {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            return Item(kind: kind, title: found["title"] as? String ?? say("Session", "שיחה"), localID: localID,
                        since: since, file: file)
        }
        return (stillWaiting(claude + codex.items()) + t3Items()).sorted { $0.since > $1.since }
    }

    private var lastThere: [String: Double] = [:]  // session you opened from the label -> when you were last in it

    /// Opening is not answering: what you opened stays away while you are in it, and is back two minutes after you left.
    // Known limit: only Claude tells which session is on screen; for Codex the two minutes run from the click.
    private func stillWaiting(_ items: [Item]) -> [Item] {
        let marks = json(openedFile) as? [String: [Double]] ?? [:], now = Date().timeIntervalSince1970
        return items.compactMap { item in
            guard item.kind != "done", let mark = marks[item.localID], mark.count == 2, abs(mark[0] - item.since) < 0.01 else { return item }
            if (0..<120).contains(now - max(mark[1], lastThere[item.localID] ?? 0)) {
                if item.app.isEmpty, item.localID == openID, atClaude() { lastThere[item.localID] = now }
                return nil
            }
            var back = item
            back.opened = true
            return back
        }
    }
}

/// Claude is in front and someone is at the Mac.
func atClaude() -> Bool {
    if let forced = environment["AT_CLAUDE"] { return forced == "1" }  // for tests
    return NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.anthropic.claudefordesktop"
        && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < 60
}

/// Turns that ended before the label first saw an app are not news.
func firstRun(_ name: String) -> Double {
    let marker = waitingDir.appendingPathComponent(name)
    if let text = try? String(contentsOf: marker, encoding: .utf8), let time = Double(text) { return time }
    let now = Date().timeIntervalSince1970
    try? FileManager.default.createDirectory(at: waitingDir, withIntermediateDirectories: true)
    try? String(now).write(to: marker, atomically: true, encoding: .utf8)
    return now
}

// MARK: - Codex

/// Reads Codex's own session records. Nothing is installed into Codex.
// Known limit: looks at the last 4 MB of a record the first time, then only at what is new; approval requests are not read, only questions and finished turns.
final class Codex {
    /// What one record says: a question still open, the turn that ended last, and how far it was read.
    private struct Look { var question, finished: Item?, end: UInt64 = 0 }
    private var cache: [URL: (changed: Date, look: Look)] = [:]
    private let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    func items() -> [Item] {
        let cutoff = max(firstRun("codex-since"), Date().timeIntervalSince1970 - 12 * 3600)
        let dismissed = json(dismissedFile) ?? [:]
        let names = titles()
        let walker = FileManager.default.enumerator(at: codexDir.appendingPathComponent("sessions"),
                                                    includingPropertiesForKeys: [.contentModificationDateKey])
        var found: [Item] = []
        while let url = walker?.nextObject() as? URL {
            guard url.pathExtension == "jsonl",
                  let changed = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  changed.timeIntervalSince1970 > cutoff
            else { continue }
            if cache[url]?.changed != changed {
                let before = cache[url]
                cache[url] = (changed, autoreleasepool { read(url, previous: before?.look) })
            }
            // A question you hid still leaves the end of that turn as news.
            guard let look = cache[url]?.look, let item = [look.question, look.finished].compactMap({ $0 }).first(where: {
                $0.since > cutoff && (dismissed[$0.localID] as? Double ?? 0) < $0.since - 1
            }) else { continue }
            found.append(Item(kind: item.kind, title: names[item.localID] ?? item.title, localID: item.localID,
                              since: item.since, file: url, app: "Codex"))
        }
        return found
    }

    private func titles() -> [String: String] {
        let text = (try? String(contentsOf: codexDir.appendingPathComponent("session_index.jsonl"), encoding: .utf8)) ?? ""
        var names: [String: String] = [:]
        for line in text.split(separator: "\n") {
            if let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
               let id = row["id"] as? String, let name = row["thread_name"] as? String { names[id] = name }
        }
        return names
    }

    private func read(_ url: URL, previous: Look?) -> Look {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Look() }
        defer { try? handle.close() }
        // The first line says who started the thread; it carries the instructions, so it can be long.
        var head = Data()
        while !head.contains(10), head.count < 2_000_000, let more = try? handle.read(upToCount: 65536), !more.isEmpty {
            head.append(more)
        }
        guard let first = head.split(separator: 10).first,
              let meta = (try? JSONSerialization.jsonObject(with: Data(first)) as? [String: Any])?["payload"] as? [String: Any],
              meta["originator"] as? String == "Codex Desktop", meta["source"] as? String == "vscode",
              let id = meta["id"] as? String
        else { return Look() }  // helpers, scripts and other apps would be noise

        let end = (try? handle.seekToEnd()) ?? 0
        // A wide first look; after that all that is new since the last one (an answer with a picture can be over 1 MB),
        // and silence there changes nothing.
        let window: UInt64 = previous == nil ? 4_194_304 : 262_144
        let start = min(end > window ? end - window : 0, previous?.end ?? .max)
        try? handle.seek(toOffset: start)
        let tail = (try? handle.readToEnd()) ?? Data()
        var look = Look(end: start + UInt64(tail.lastIndex(of: 10).map { $0 - tail.startIndex + 1 } ?? 0))
        for line in tail.split(separator: 10).reversed() {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let body = row["payload"] as? [String: Any], let type = body["type"] as? String else { continue }
            let kind: String
            switch type {
            case "task_complete" where look.finished == nil: kind = "done"
            case "function_call" where body["name"] as? String == "request_user_input_async",
                 "custom_tool_call" where body["name"] as? String == "request_user_input_async": kind = "question"
            case "task_started", "turn_aborted": return look
            case "message" where body["role"] as? String == "user": return look
            default: continue
            }
            guard let at = (row["timestamp"] as? String).flatMap(stamp.date(from:)) else { return look }
            let folder = URL(fileURLWithPath: meta["cwd"] as? String ?? "Codex").lastPathComponent
            let item = Item(kind: kind, title: folder, localID: id, since: at.timeIntervalSince1970, file: url, app: "Codex")
            if kind == "question" {  // Codex asks without stopping: it is still open after its turn ends
                look.question = item
                return look
            }
            look.finished = item
        }
        look.question = previous?.question
        look.finished = look.finished ?? previous?.finished
        return look
    }
}

// MARK: - T3 Code

/// T3 keeps every thread of every provider in one database. Opened read only.
// Known limit: depends on T3's table names (beta app); if an update renames them, T3 cards just stop appearing.
func t3Items() -> [Item] {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard FileManager.default.fileExists(atPath: t3Database.path),
          sqlite3_open_v2(t3Database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
    sqlite3_busy_timeout(db, 100)
    let sql = """
        WITH live AS (
          SELECT thread_id, title, payload_json AS p
          FROM orchestration_v2_projection_threads
          WHERE archived_at IS NULL AND deleted_at IS NULL),
        asked AS (
          SELECT thread_id, kind, created_at FROM orchestration_v2_projection_runtime_requests WHERE status = 'pending')
        -- a helper's request is shown under the thread that spawned it
        SELECT boss.thread_id, boss.title, CASE kind WHEN 'user_input' THEN 'question' ELSE 'approve' END, created_at
          FROM asked JOIN live AS own USING (thread_id)
          JOIN live AS boss ON boss.thread_id = CASE
            WHEN json_extract(own.p, '$.lineage.relationshipToParent') = 'subagent'
            THEN coalesce(json_extract(own.p, '$.lineage.rootThreadId'), json_extract(own.p, '$.lineage.parentThreadId'))
            ELSE own.thread_id END
        UNION ALL
        -- "finished" follows what T3 itself would mark unread
        SELECT thread_id, title, CASE status WHEN 'failed' THEN 'failed' ELSE 'done' END, completed_at
          FROM orchestration_v2_projection_runs r JOIN live USING (thread_id)
          WHERE ordinal = (SELECT max(ordinal) FROM orchestration_v2_projection_runs WHERE thread_id = r.thread_id)
            AND status IN ('completed', 'failed') AND thread_id NOT IN (SELECT thread_id FROM asked)
            AND coalesce(json_extract(p, '$.lineage.relationshipToParent'), '') != 'subagent'
            AND coalesce(json_extract(p, '$.delegatedFrom'), json_extract(p, '$.lineage.delegatedFrom'),
                         json_extract(p, '$.lineage.sideChat'), json_extract(p, '$.lineage.workflowStep')) IS NULL
            AND coalesce(json_extract(p, '$.settledOverride'), '') != 'settled'
            AND coalesce(julianday(json_extract(p, '$.snoozedUntil')) < julianday('now'), 1)
            AND CASE WHEN json_extract(p, '$.lastVisitedAt') IS NULL
                     THEN coalesce(json_extract(p, '$.createdBy'), 'user') = 'user'
                     ELSE json_extract(p, '$.lastVisitedAt') < completed_at END
        """
    var query: OpaquePointer?
    defer { sqlite3_finalize(query) }
    guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else { return [] }
    let stamp = ISO8601DateFormatter()
    stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let cutoff = max(firstRun("t3-since"), Date().timeIntervalSince1970 - 12 * 3600)
    let dismissed = json(dismissedFile) ?? [:]
    var found: [Item] = []
    while sqlite3_step(query) == SQLITE_ROW {
        func text(_ column: Int32) -> String { sqlite3_column_text(query, column).map { String(cString: $0) } ?? "" }
        guard let at = stamp.date(from: text(3))?.timeIntervalSince1970, at > cutoff,
              (dismissed[text(0)] as? Double ?? 0) < at - 1 else { continue }
        found.append(Item(kind: text(2), title: text(1), localID: text(0), since: at, file: t3Database, app: "T3"))
    }
    return found
}

// MARK: - Look

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

func face(_ size: CGFloat, _ weight: Font.Weight) -> Font {
    let name = weight == .bold ? boldFace : mediumFace
    return NSFont(name: name, size: size) == nil ? .system(size: size, weight: weight) : .custom(name, size: size)
}

func waited(_ since: Double) -> String {
    let minutes = Int(min(max(Date().timeIntervalSince1970 - since, 0), 1e9)) / 60
    if minutes < 1 { return say("now", "עכשיו") }
    if hebrew, minutes == 1 { return "דקה" }
    if hebrew, minutes / 60 == 1 { return "שעה" }
    return minutes < 60 ? "\(minutes) " + say("min", "דק׳") : "\(minutes / 60) " + say("h", "שע׳")
}

/// What the label shows: sessions that stopped for you, and sessions that only have something new.
struct Board {
    static let most = 4
    let needs, news: [Item]
    let moreNeeds, moreNews: Int
    /// Takes the newest first. The longest waits must not drop off, but one you never saw goes before those you opened;
    /// among news the latest matter.
    init(_ items: [Item]) {
        let stopped = items.filter { $0.kind != "done" }, finished = items.filter { $0.kind == "done" }
        let ranked = stopped.indices.filter { !stopped[$0].opened }.reversed() + stopped.indices.filter { stopped[$0].opened }.reversed()
        needs = ranked.prefix(Board.most).sorted().map { stopped[$0] }
        news = Array(finished.prefix(Board.most))
        moreNeeds = stopped.count - needs.count
        moreNews = finished.count - news.count
    }
    /// The light parts, by name: what opens and folds.
    var parts: Set<String> { Set(needs.map(\.localID) + (moreNeeds > 0 ? ["more"] : [])) }
}

let plateWidth: CGFloat = 358
let ink = Color(hex: 0x0D0D0D), paper = Color(hex: 0xFAFAF8), quiet = Color(hex: 0xA3A39E)
/// The light rim lifts the frame off a dark desktop.
let frame = Color(hex: 0x2E2E2D), rim = Color(hex: 0x9C9C98), blue = Color(hex: 0x3456C5)
/// Shared edges: discs and dots on one axis, names on one edge, times on the other.
let edge: CGFloat = 16, disc: CGFloat = 44, column: CGFloat = 72, far: CGFloat = 26
let room = plateWidth - column - far
/// In Hebrew, keeps right-to-left order around a Latin word like "Codex", also when a number follows it.
func rtl(_ text: String) -> String { hebrew ? "\u{200F}" + text : text }
/// A name reads in the direction of most of its letters, whatever the label's own language is.
func titled(_ text: String) -> String {
    let hebrewLetters = text.unicodeScalars.filter { ("א"..."ת").contains($0) }.count
    let latinLetters = text.unicodeScalars.filter { ("a"..."z").contains($0) || ("A"..."Z").contains($0) }.count
    return (hebrewLetters > latinLetters ? "\u{200F}" : "\u{200E}") + text
}

let boldFace = "IBMPlexSansHebrew-Bold", mediumFace = "IBMPlexSansHebrew-Medm"  // "Medm" is the font's own spelling
func measured(_ text: String, _ size: CGFloat, bold: Bool, within limit: CGFloat = 9999) -> CGSize {
    let font = NSFont(name: bold ? boldFace : mediumFace, size: size)
        ?? .systemFont(ofSize: size, weight: bold ? .bold : .medium)
    return NSAttributedString(string: text, attributes: [.font: font])
        .boundingRect(with: NSSize(width: limit, height: 9999), options: .usesLineFragmentOrigin).size
}

/// A session name on one line, or a little smaller on two lines of similar length.
struct Name: View {
    let text: String, size: CGFloat, small: CGFloat, bold: Bool, room: CGFloat
    init(_ title: String, _ size: CGFloat, _ small: CGFloat, bold: Bool, room: CGFloat) {
        (text, self.size, self.small, self.bold, self.room) = (titled(title), size, small, bold, room)
    }
    var long: Bool { measured(text, size, bold: bold).width > room }
    /// The narrowest width that still takes two lines, so no short word is left alone on the second.
    var even: CGFloat {
        let line = measured(text, small, bold: bold).height
        let fits = stride(from: room / 2, to: room, by: 4).first { measured(text, small, bold: bold, within: $0).height < line * 2.5 }
        return fits.map { min($0 + 6, room) } ?? room
    }
    var body: some View {
        if long {
            Text(text).font(face(small, bold ? .bold : .medium)).lineLimit(2).lineSpacing(-3).multilineTextAlignment(.leading)
                .frame(width: even, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        } else {
            Text(text).font(face(size, bold ? .bold : .medium)).lineLimit(1).fixedSize()
        }
    }
}

// Sessions that come or go open from their own line. In every drawing below t is how far: 1 open, 0 folded away.

/// A measure that differs before and after a fold.
struct Turn {
    let folded, open: CGFloat
    func at(_ t: CGFloat) -> CGFloat { folded + (open - folded) * t }
}

/// A part of the light plate; only the plate's outer corners are round and screwed down.
struct Piece: ViewModifier {
    let t: CGFloat, folds: Bool, top: Turn, bottom: Turn
    let end: Bool  // nothing dark follows, so the bottom corners are round too
    func body(content: Content) -> some View {
        let top = top.at(t), bottom = bottom.at(t), seen = folds ? max(0, t * 5 - 4) : 1
        let foot: CGFloat = end ? 14 * bottom : 0
        content.frame(width: plateWidth).background(paper)
            .overlay(alignment: .top) { pair.opacity(top * seen) }
            .overlay(alignment: .bottom) { pair.opacity(bottom * seen) }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 14 * top, bottomLeadingRadius: foot,
                                              bottomTrailingRadius: foot, topTrailingRadius: 14 * top, style: .continuous))
            .environment(\.layoutDirection, direction)
    }
    var pair: some View {
        HStack { Circle().fill(ink).frame(width: 5, height: 5); Spacer(); Circle().fill(ink).frame(width: 5, height: 5) }.padding(9)
    }
}

/// The heading and "and N more" come and go with the first and last session that needs you.
struct Folding: ViewModifier {
    let t: CGFloat, height: CGFloat
    func body(content: Content) -> some View {
        content.frame(height: height).frame(height: height * t, alignment: .bottom).clipped().opacity(t)
    }
}

/// The dark part: a little air above the first row and below the last.
struct Dark: ViewModifier {
    let first: Bool, last: Bool, air: CGFloat
    func body(content: Content) -> some View {
        content.padding(.top, first ? air : 0).padding(.bottom, last ? air : 0)
            .frame(width: plateWidth).environment(\.layoutDirection, direction)
    }
}

/// A lit part: this session cannot go on without you. Name above the line, what happened and when below it.
struct Window: View {
    let item: Item
    let t: CGFloat
    var look: (symbol: String, words: String) {
        switch item.kind {
        case "question": return ("questionmark", item.opened ? say("Opened, no answer", "פתחת ולא ענית") : say("Has a question", "שאל אותך"))
        case "failed": return ("exclamationmark", item.opened ? say("Opened, still stuck", "פתחת, עדיין עצור") : say("Stopped by an error", "נעצר בגלל תקלה"))
        default: return ("hand.raised.fill", item.opened ? say("Opened, no answer", "פתחת ולא ענית") : say("Needs your OK", "מחכה לאישור"))
        }
    }

    var body: some View {
        let name = Name(item.title, 20, 17, bold: true, room: room)
        let top: CGFloat = name.long ? 49 : 43  // opens up and down from the line
        VStack(spacing: 0) {
            name.padding(.top, name.long ? 1 : 4)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, column).padding(.trailing, far)
                .frame(height: top).background(paper).frame(height: top * t, alignment: .bottom).clipped()
            Rectangle().fill(ink).frame(height: min(1, 84 * t)).overlay(alignment: .leading) {
                Image(systemName: look.symbol).font(.system(size: 21, weight: .bold)).foregroundColor(paper)
                    .frame(width: disc, height: disc).background(Circle().fill(blue))
                    .scaleEffect(min(1, 84 * t / 48)).padding(.leading, edge)
            }.zIndex(1)
            HStack(spacing: 8) {
                Text(rtl((item.app.isEmpty ? "" : item.app + ": ") + look.words))
                    .font(face(15, item.opened ? .bold : .medium)).foregroundColor(item.opened ? ink : Color(hex: 0x3F3F3C))
                Spacer(minLength: 0)
                Text(rtl(waited(item.since)))
            }
            .font(face(15, .medium)).foregroundColor(Color(hex: 0x3F3F3C)).lineLimit(1)
            .padding(.leading, column).padding(.trailing, far).padding(.bottom, 4)
            .frame(height: 83 - top).background(Color(hex: 0xF1F1EE)).frame(height: (83 - top) * t, alignment: .top).clipped()
        }
        .foregroundColor(ink)
    }
}

/// A dark row: something new to read, nothing is stuck.
struct Row: View {
    let item: Item
    var line: String { (item.app.isEmpty ? "" : rtl(item.app + ", ")) + rtl(waited(item.since)) }
    var body: some View {
        HStack(spacing: 0) {
            Circle().fill(paper).frame(width: 7, height: 7).frame(width: disc).padding(.leading, edge).padding(.trailing, column - edge - disc)
            Name(item.title, 16, 15, bold: false, room: room - measured(line, 15, bold: false).width - 14)
                .foregroundColor(paper).frame(maxWidth: .infinity, alignment: .leading)
            Text(line).font(face(15, .medium)).foregroundColor(quiet).fixedSize().padding(.trailing, far)
        }
        .padding(.vertical, 5).frame(minHeight: 36)
    }
}

struct More: View {
    let count: Int, color: Color
    var body: some View {
        Text(say("and \(count) more", "ועוד \(count)")).font(face(15, .medium)).foregroundColor(color)
            .padding(.leading, column).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Heading: View {
    var body: some View {
        Text(say("Needs you", "צריך אותך")).font(face(22, .bold)).foregroundColor(paper)
            .padding(.leading, edge).frame(width: plateWidth, alignment: .leading)
            .environment(\.layoutDirection, direction)
    }
}

// MARK: - Windows on screen

/// Click opens, right click hides, drag moves every copy at once.
final class Hit: NSView {
    var open: () -> Void = {}, hide: () -> Void = {}, move: (CGSize) -> Void = { _ in }, draw: (CGFloat) -> Void = { _ in }
    private var start = NSPoint.zero, last = NSPoint.zero
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // The drawing lives inside this view; without this it swallows every click.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { start = NSEvent.mouseLocation; last = start }
    override func mouseDragged(with event: NSEvent) {
        let now = NSEvent.mouseLocation
        move(CGSize(width: now.x - last.x, height: now.y - last.y))
        last = now
    }
    override func mouseUp(with event: NSEvent) {
        if hypot(NSEvent.mouseLocation.x - start.x, NSEvent.mouseLocation.y - start.y) < 4 { open() }
    }
    override func rightMouseDown(with event: NSEvent) { hide() }
}

/// The stack of parts. The gap beside a part that folds away closes with it.
final class Housing: NSStackView {
    private var parts: [(view: Hit, gap: CGFloat, folds: Bool)] = []
    func add(_ view: Hit, gap: CGFloat, folds: Bool) {
        addArrangedSubview(view)
        parts.append((view, gap, folds))
    }
    func settle(_ t: CGFloat) {
        for (n, part) in parts.enumerated() {
            part.view.draw(t)
            let closes = part.folds || parts[(n + 1)...].allSatisfy(\.folds)
            setCustomSpacing(closes ? part.gap * t : part.gap, after: part.view)
        }
    }
}

final class Labels: NSObject, NSApplicationDelegate {
    let store = Store(fromEndOfLog: true)
    var panels: [NSPanel] = []
    var shown: [String]?
    var drawn: [Item]?  // nil until the first look, so what already waits at login does not move
    var t: CGFloat = 1, folding: Timer?, bare = false
    var offset = CGSize(width: UserDefaults.standard.object(forKey: "x") as? Double ?? 16,
                        height: UserDefaults.standard.object(forKey: "y") as? Double ?? 16)

    func applicationDidFinishLaunching(_ note: Notification) {
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.shown = nil }
        tick()
    }

    func tick() {
        if folding != nil || NSEvent.pressedMouseButtons != 0 { return }  // a rebuild would swallow the click or drag
        let items = store.items()
        let now = items.map { "\($0.localID) \($0.kind) \($0.opened) \(waited($0.since))" }
        guard now != shown else { return }
        shown = now
        let was = drawn ?? items
        drawn = items
        let before = Board(was).parts, after = Board(items).parts
        let gone = before.subtracting(after), came = after.subtracting(before)
        // Only what needs you moves, once. News and the minutes just change.
        let open = { [weak self] in
            self?.show(items, folding: came, t: 0)
            if !came.isEmpty { self?.turn(0.5) { x in x == 1 ? 1 : 1 - pow(2, -10 * x) } }
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return show(items) }
        if gone.isEmpty { return open() }
        show(was, folding: gone)
        turn(0.18, { x in 1 - x * x }, then: open)
    }

    func turn(_ seconds: Double, _ curve: @escaping (Double) -> Double, then: @escaping () -> Void = {}) {
        let start = Date()
        var still = false, free = false
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let x = min(Date().timeIntervalSince(start) / seconds, 1)
            if !still {
                self.t = curve(x)
                self.place()
            }
            still = x == 1
            // Free twice in a row: a button just let go has its click still on the way to the old drawing.
            let wasFree = free
            free = NSEvent.pressedMouseButtons == 0
            guard still, free, wasFree else { return }
            timer.invalidate()
            self.folding = nil
            then()
        }
        folding = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// New windows go up over the old ones before those leave, so nothing blinks. (Reusing a window leaks a little each time.)
    func show(_ items: [Item], folding ids: Set<String> = [], t: CGFloat = 1) {
        self.t = t
        let board = Board(items)
        bare = !ids.isEmpty && board.news.isEmpty && board.parts.isSubset(of: ids)
        let old = panels
        panels = items.isEmpty ? [] : NSScreen.screens.map { _ in
            let panel = panel()
            panel.contentView = housing(items, folding: ids)
            return panel
        }
        place()
        panels.forEach { $0.orderFrontRegardless() }
        old.forEach { $0.orderOut(nil) }
    }

    func place() {
        for (panel, screen) in zip(panels, NSScreen.screens) {
            guard let stack = panel.contentView as? Housing else { continue }
            stack.settle(t)
            let size = stack.fittingSize
            panel.alphaValue = bare ? t : 1
            panel.setFrame(NSRect(origin: origin(of: size, on: screen), size: size), display: true)
            panel.invalidateShadow()
        }
    }

    /// One plate in a dark frame: the light part needs you, the dark part is only news.
    func housing(_ items: [Item], folding ids: Set<String> = []) -> Housing {
        let board = Board(items)
        let stay = board.needs.filter { !ids.contains($0.localID) }
        let onlyNews = board.needs.isEmpty, emptied = board.parts.isSubset(of: ids)  // before or after the fold there is no light part
        let stack = Housing()
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        stack.wantsLayer = true
        // A black hair outside a light rim: one of the two shows on any background.
        stack.layer?.backgroundColor = .black
        stack.layer?.cornerRadius = 22
        stack.layer?.cornerCurve = .continuous
        // Behind everything: the frame and the gaps drag the label too.
        let back = Hit()
        back.move = { [weak self] delta in self?.drag(delta) }
        back.wantsLayer = true
        back.layer?.backgroundColor = NSColor(frame).cgColor
        back.layer?.borderColor = NSColor(rim).cgColor
        back.layer?.borderWidth = 1
        back.layer?.cornerRadius = 21
        back.layer?.cornerCurve = .continuous
        back.translatesAutoresizingMaskIntoConstraints = false
        stack.addSubview(back)
        NSLayoutConstraint.activate([
            back.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 1), back.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -1),
            back.topAnchor.constraint(equalTo: stack.topAnchor, constant: 1), back.bottomAnchor.constraint(equalTo: stack.bottomAnchor, constant: -1)])

        if !onlyNews {
            stack.add(hit { t in Heading().modifier(Folding(t: emptied ? t : 1, height: 36)) }, gap: 5, folds: emptied)
            let more = board.moreNeeds > 0, moreFolds = ids.contains("more"), end = board.news.isEmpty
            for (n, item) in board.needs.enumerated() {
                let folds = ids.contains(item.localID)
                let first = n == 0, last = !more && n == board.needs.count - 1
                let top = Turn(folded: (folds ? first : item == stay.first) ? 1 : 0, open: first ? 1 : 0)
                let bottom = Turn(folded: (folds ? last : (!more || moreFolds) && item == stay.last) ? 1 : 0, open: last ? 1 : 0)
                stack.add(hit(for: item) { t in Window(item: item, t: folds ? t : 1).modifier(
                    Piece(t: t, folds: folds, top: top, bottom: bottom, end: end)) }, gap: 4, folds: folds)
            }
            if more {
                stack.add(hit { t in More(count: board.moreNeeds, color: Color(hex: 0x3F3F3C)).modifier(Folding(t: moreFolds ? t : 1, height: 32)).modifier(
                    Piece(t: t, folds: moreFolds, top: Turn(folded: stay.isEmpty ? 1 : 0, open: 0), bottom: Turn(folded: 1, open: 1), end: end)) }, gap: 4, folds: moreFolds)
            }
        }
        let more = board.moreNews > 0, air = Turn(folded: emptied ? 1 : 6, open: onlyNews ? 1 : 6)
        for (n, item) in board.news.enumerated() {
            stack.add(hit(for: item) { t in Row(item: item).modifier(
                Dark(first: n == 0, last: !more && n == board.news.count - 1, air: air.at(t))) }, gap: 0, folds: false)
        }
        if more {
            stack.add(hit { t in More(count: board.moreNews, color: quiet).frame(height: 32).modifier(
                Dark(first: false, last: true, air: air.at(t))) }, gap: 0, folds: false)
        }
        stack.settle(t)
        return stack
    }

    /// Wraps a drawing so it can be dragged and, when it stands for a session, opened or hidden.
    func hit<Drawing: View>(for item: Item? = nil, _ drawing: @escaping (CGFloat) -> Drawing) -> Hit {
        let view = NSHostingView(rootView: drawing(t))
        let hit = Hit()
        hit.draw = { t in view.rootView = drawing(t) }  // measured at once; observed state would be a frame late
        hit.move = { [weak self] delta in self?.drag(delta) }
        if let item {
            hit.open = { [weak self] in
                item.open()
                if item.app != "T3" { item.kind == "done" ? item.dismiss() : item.putOff() }  // T3 itself knows when it was handled
                self?.tick()
            }
            hit.hide = { [weak self] in item.dismiss(); self?.tick() }
        }
        view.translatesAutoresizingMaskIntoConstraints = false
        hit.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: hit.leadingAnchor), view.trailingAnchor.constraint(equalTo: hit.trailingAnchor),
            view.topAnchor.constraint(equalTo: hit.topAnchor), view.bottomAnchor.constraint(equalTo: hit.bottomAnchor)])
        return hit
    }

    func panel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.animationBehavior = .none
        return panel
    }

    func origin(of size: NSSize, on screen: NSScreen) -> NSPoint {
        let area = screen.visibleFrame
        return NSPoint(x: area.minX + min(max(offset.width, 0), area.width - size.width),
                       y: area.minY + min(max(offset.height, 0), area.height - size.height))
    }

    func drag(_ delta: CGSize) {
        // Start from where the dragged copy really is, so an off-screen value never builds up.
        let under = panels.indices.first { panels[$0].frame.contains(NSEvent.mouseLocation) }
        if let i = under, i < NSScreen.screens.count {
            let area = NSScreen.screens[i].visibleFrame
            offset = CGSize(width: panels[i].frame.minX - area.minX, height: panels[i].frame.minY - area.minY)
        }
        offset.width = max(offset.width + delta.width, 0)
        offset.height = max(offset.height + delta.height, 0)
        UserDefaults.standard.set(offset.width, forKey: "x")
        UserDefaults.standard.set(offset.height, forKey: "y")
        for (panel, screen) in zip(panels, NSScreen.screens) { panel.setFrameOrigin(origin(of: panel.frame.size, on: screen)) }
    }
}

@main
struct Main {
    @MainActor static func main() {
        // The two typefaces travel with the app; without them it falls back to the system font.
        let fonts = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("fonts")
        for file in (try? FileManager.default.contentsOfDirectory(at: fonts, includingPropertiesForKeys: nil)) ?? [] {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
        let arguments = CommandLine.arguments
        if arguments.contains("--list") {
            Store(fromEndOfLog: false).items().forEach { print("\($0.kind)\t\($0.title)\t\($0.localID)\t\(waited($0.since))") }
            return
        }
        if let flag = arguments.firstIndex(of: "--put-off"), flag + 1 < arguments.count {  // what a click does, without opening the app
            Store(fromEndOfLog: false).items().first { $0.localID == arguments[flag + 1] }?.putOff()
            return
        }
        if arguments.contains("--board") {  // the two groups, as shown
            let board = Board(Store(fromEndOfLog: false).items())
            board.needs.forEach { print("\($0.opened ? "back" : "needs")\t\($0.localID)") }
            board.news.forEach { print("news\t\($0.localID)") }
            print("more\t\(board.moreNeeds)\t\(board.moreNews)")
            return
        }
        // --snapshot out.png question Codex:done question+ ...   draws those cards, newest first; + is one that came back
        if let flag = arguments.firstIndex(of: "--snapshot"), flag + 1 < arguments.count {
            _ = NSApplication.shared
            let titles = ["Login page fix", "Holiday photos page", "Weekly report", "Move the old customer records to the new database", "Search is slow"]
            let sample = arguments[(flag + 2)...].enumerated().map { index, word in
                let parts = word.replacingOccurrences(of: "+", with: "").split(separator: ":").map(String.init)
                return Item(kind: parts.last!, title: titles[index % titles.count], localID: "x",
                            since: Date().timeIntervalSince1970 - Double(index * 170), file: waitingDir,
                            app: parts.count > 1 ? parts[0] : "", opened: word.hasSuffix("+"))
            }
            let labels = Labels(), view = labels.housing(sample)
            view.frame = NSRect(origin: .zero, size: view.fittingSize)
            view.layoutSubtreeIfNeeded()
            let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.frame.width * 2), pixelsHigh: Int(view.frame.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            image.size = view.frame.size
            view.cacheDisplay(in: view.bounds, to: image)
            try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: arguments[flag + 1]))
            return
        }
        if arguments.contains("--watch") {  // one listing per line of input, keeping state between them
            let store = Store(fromEndOfLog: false)
            while readLine() != nil {
                store.items().forEach { print("\($0.kind)\t\($0.title)\t\($0.localID)") }
                print("")
                fflush(stdout)
            }
            return
        }
        if arguments.contains("--hit") {  // does a click on each part of the label reach that part?
            _ = NSApplication.shared
            let sample = ["question", "approve", "done", "done"].map {
                Item(kind: $0, title: "Test", localID: "x", since: 0, file: waitingDir)
            }
            let labels = Labels()
            labels.show(sample)
            let content = labels.panels[0].contentView as! NSStackView
            content.layoutSubtreeIfNeeded()
            for part in content.arrangedSubviews {
                for x in [0.1, 0.5, 0.9] {
                    let point = NSPoint(x: part.frame.minX + part.frame.width * x, y: part.frame.midY)
                    print(content.hitTest(point) === part ? "Hit" : "missed")
                }
            }
            // a wrong name silently measures another font, and names wrap in the wrong place
            for name in [boldFace, mediumFace] { print(NSFont(name: name, size: 20) == nil ? "missed" : "Hit") }
            // what happened and how long ago share one line, also at its longest
            for app in ["", "Codex", "T3"] {
                for kind in ["question", "approve", "failed"] {
                    for opened in [false, true] {
                        let item = Item(kind: kind, title: "", localID: "", since: Date().timeIntervalSince1970 - 59 * 60, file: waitingDir, app: app, opened: opened)
                        let words = (app.isEmpty ? "" : app + ": ") + Window(item: item, t: 1).look.words
                        let wide = measured(words, 15, bold: opened).width + 8 + measured(waited(item.since), 15, bold: false).width
                        print(wide <= room ? "Hit" : "missed \(words)")
                    }
                }
            }
            labels.show([])
            return
        }
        if arguments.contains("--fold") {  // folded away must measure exactly like never there, or the label jumps
            _ = NSApplication.shared
            let all = [("a", "question"), ("b", "approve"), ("c", "failed"), ("d", "done"), ("e", "done"),
                       ("p", "approve"), ("q", "approve"), ("r", "approve")].map {
                Item(kind: $0.1, title: "Test", localID: $0.0, since: 0, file: waitingDir)
            }
            for (ids, going) in [("abcde", "a"), ("abcde", "b"), ("abcde", "c"), ("abcde", "abc"), ("ade", "a"), ("abc", "c"), ("ab", "a"), ("abcpq", "q"), ("abcpqd", "abcpq")] {
                let labels = Labels(), items = all.filter { ids.contains($0.localID) }
                let left = items.filter { !going.contains($0.localID) }
                let before = Board(items).parts, after = Board(left).parts  // one that was hidden opens only afterwards
                let rest = labels.housing(left.filter { !after.subtracting(before).contains($0.localID) }).fittingSize.height
                let stack = labels.housing(items, folding: before.subtracting(after))
                var heights: [CGFloat] = []
                for t in [1, 0.5, 0] {
                    stack.settle(t)
                    heights.append(stack.fittingSize.height)
                }
                let fine = heights[0] > heights[1] && heights[1] > heights[2] && abs(heights[2] - rest) < 0.5
                print(fine ? "Fold" : "jumps \(ids) \(going) \(heights) \(rest)")
            }
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = Labels()
        app.delegate = delegate
        app.run()
    }
}
