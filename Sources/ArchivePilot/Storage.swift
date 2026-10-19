import Foundation

actor Storage {
    static let shared = Storage()
    private let folder: URL
    private let settingsFile: URL
    private let logFile: URL
    private let historyJournal: URL
    private let sessionsFolder: URL
    private var historyCache: [UUID: ArchiveRecord]?
    private var validatedJournals: Set<URL> = []
    private var settingsReadFailure: Error?
    private var sessionWarnings: [String] = []

    init(folder overrideFolder: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = overrideFolder ?? support.appendingPathComponent("ArchivePilot", isDirectory: true)
        settingsFile = folder.appendingPathComponent("settings.json")
        logFile = folder.appendingPathComponent("history.json")
        historyJournal = folder.appendingPathComponent("history-events.jsonl")
        sessionsFolder = folder.appendingPathComponent("sessions", isDirectory: true)
    }

    func loadSettings() throws -> AppSettings {
        do {
            let settings = try Self.legacyDecoder.decode(AppSettings.self, from: Data(contentsOf: settingsFile))
            settingsReadFailure = nil
            return settings
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            settingsReadFailure = nil
            return AppSettings() // A missing file is normal on first launch.
        } catch {
            settingsReadFailure = error
            throw error
        }
    }

    func saveSettings(_ settings: AppSettings) throws {
        guard settingsReadFailure == nil else { throw ArchiveError.invalidFolders("الإعدادات الأصلية ما اتقرتش. الحفظ متوقف علشان ما نكتبش عليها بإعدادات فاضية؛ راجع الملف وأعد فتح التطبيق.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.legacyEncoder.encode(settings).write(to: settingsFile, options: .atomic)
        let handle = try FileHandle(forWritingTo: settingsFile)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    func loadHistory() -> [ArchiveRecord] {
        if historyCache == nil {
            var records: [UUID: ArchiveRecord] = [:]
            if let data = try? Data(contentsOf: logFile),
               let legacy = try? Self.legacyDecoder.decode([ArchiveRecord].self, from: data) {
                for record in legacy { records[record.id] = record }
            }
            if let data = try? Data(contentsOf: historyJournal) {
                for line in completeLines(data) {
                    guard let event = try? Self.decoder.decode(HistoryEvent.self, from: line) else { continue }
                    // Old clear-view events must not discard the audit trail now.
                    for record in event.records { records[record.id] = record }
                }
            }
            historyCache = records
        }
        return (historyCache ?? [:]).values.sorted { $0.date > $1.date }
    }

    func append(_ records: [ArchiveRecord]) throws { try appendDurably(records) }

    func appendDurably(_ records: [ArchiveRecord]) throws {
        _ = loadHistory()
        try appendJournal(Self.encoder.encode(HistoryEvent(records: records)), to: historyJournal)
        for record in records { historyCache?[record.id] = record }
    }

    func update(_ record: ArchiveRecord) throws { try appendDurably([record]) }

    func clearHistory() {
        // Audit records, including deleted originals, are intentionally retained.
    }

    func saveAuditReport(_ report: ArchiveAuditReport) throws {
        let directory = folder.appendingPathComponent("audits", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(report.jobID.uuidString).json")
        try Self.encoder.encode(report).write(to: url, options: .atomic)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    func loadAuditReports() -> [UUID: ArchiveAuditReport] {
        let directory = folder.appendingPathComponent("audits", isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var reports: [UUID: ArchiveAuditReport] = [:]
        for url in urls where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url), let report = try? Self.decoder.decode(ArchiveAuditReport.self, from: data) {
                reports[report.jobID] = report
            }
        }
        return reports
    }

    func createSession(_ session: ArchiveSession) throws {
        try FileManager.default.createDirectory(at: sessionsFolder, withIntermediateDirectories: true)
        let url = sessionURL(session.id)
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw ArchiveError.invalidFolders("مشروع الأرشفة محفوظ بالفعل؛ استخدم استكمال.")
        }
        try Self.encoder.encode(session).write(to: url, options: .atomic)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    func checkpoint(_ session: ArchiveSession, entry: SessionEntry? = nil) throws {
        let event = SessionCheckpoint(session: session, entry: entry)
        try appendJournal(Self.encoder.encode(event), to: checkpointURL(session.id))
    }

    func loadSessions() throws -> [ArchiveSession] {
        sessionWarnings = []
        guard FileManager.default.fileExists(atPath: sessionsFolder.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: sessionsFolder, includingPropertiesForKeys: nil)
        var sessions: [ArchiveSession] = []
        for file in files where file.pathExtension == "json" {
            do {
                var session = try Self.decoder.decode(ArchiveSession.self, from: Data(contentsOf: file))
                guard Set(session.entries.map(\.id)).count == session.entries.count,
                      file.deletingPathExtension().lastPathComponent == session.id.uuidString else {
                    throw ArchiveError.invalidFolders("هوية المشروع أو معرفات الملفات في الحفظ مش سليمة.")
                }
                let positions = Dictionary(uniqueKeysWithValues: session.entries.enumerated().map { ($0.element.id, $0.offset) })
                let journal: Data?
                do { journal = try Data(contentsOf: checkpointURL(session.id)) }
                catch let error as NSError where error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) { journal = nil }
                if let journal {
                    for line in completeLines(journal) {
                        let event = try Self.decoder.decode(SessionCheckpoint.self, from: line)
                        session.state = event.state; session.finishedAt = event.finishedAt; session.updatedAt = event.updatedAt
                        if session.job.destinationPath != event.job.destinationPath {
                            let oldRoot = session.job.destinationPath + "/"
                            for index in session.entries.indices {
                                let path = session.entries[index].destinationPath
                                if path.hasPrefix(oldRoot) {
                                    let rebased = event.job.destinationURL.appendingPathComponent(String(path.dropFirst(oldRoot.count))).path
                                    session.entries[index].destinationPath = rebased
                                    session.entries[index].record?.destinationPath = rebased
                                    if let staged = session.entries[index].record?.stagedPath, staged.hasPrefix(oldRoot) {
                                        session.entries[index].record?.stagedPath = event.job.destinationURL.appendingPathComponent(String(staged.dropFirst(oldRoot.count))).path
                                    }
                                }
                            }
                        }
                        session.job = event.job; session.copyMetrics = event.copyMetrics
                        session.activeSeconds = event.activeSeconds; session.lastError = event.lastError
                        session.awaitingOriginalsDecision = event.awaitingOriginalsDecision
                        if let entry = event.entry, let index = positions[entry.id] { session.entries[index] = entry }
                    }
                }
                sessions.append(session)
            } catch {
                sessionWarnings.append("\(file.path): \(error.localizedDescription)")
            }
        }
        return sessions.sorted { $0.startedAt > $1.startedAt }
    }

    func sessionRecoveryWarnings() -> [String] { sessionWarnings }

    private func sessionURL(_ id: UUID) -> URL { sessionsFolder.appendingPathComponent("\(id.uuidString).json") }
    private func checkpointURL(_ id: UUID) -> URL { sessionsFolder.appendingPathComponent("\(id.uuidString).journal") }

    private func completeLines(_ data: Data) -> [Data] {
        // A crash may leave one unfinished event. Only newline-terminated records are durable.
        guard let lastNewline = data.lastIndex(of: 10) else { return [] }
        return data.prefix(through: lastNewline).split(separator: 10).map(Data.init)
    }

    private func appendJournal(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) { try Data().write(to: url, options: .withoutOverwriting) }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        if !validatedJournals.contains(url) {
            let old = try handle.readToEnd() ?? Data()
            if old.last != 10 && !old.isEmpty {
                let validLength = old.lastIndex(of: 10).map { $0 + 1 } ?? 0
                try handle.truncate(atOffset: UInt64(validLength))
            }
            validatedJournals.insert(url)
        }
        try handle.seekToEnd()
        var line = data; line.append(10)
        try handle.write(contentsOf: line)
        try handle.synchronize()
    }

    private struct HistoryEvent: Codable {
        var records: [ArchiveRecord]
        var clearCompleted = false
    }

    // Reference-date Doubles preserve Date's precision without a Unix-epoch conversion.
    private static var encoder: JSONEncoder {
        let value = JSONEncoder(); value.dateEncodingStrategy = .deferredToDate; return value
    }
    private static var decoder: JSONDecoder {
        let value = JSONDecoder(); value.dateDecodingStrategy = .deferredToDate; return value
    }
    private static var legacyEncoder: JSONEncoder {
        let value = JSONEncoder(); value.dateEncodingStrategy = .iso8601; return value
    }
    private static var legacyDecoder: JSONDecoder {
        let value = JSONDecoder(); value.dateDecodingStrategy = .iso8601; return value
    }
}
