import Foundation

@main
struct AuditActionsSmoke {
    @MainActor
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ArchivePilotAuditActions-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("Source"), disk = root.appendingPathComponent("Disk")
        let archive = disk.appendingPathComponent("Source")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: archive, withIntermediateDirectories: true)
        func file(_ folder: URL, _ name: String, _ bytes: String) throws -> URL {
            let path = folder.appendingPathComponent(name)
            try Data(bytes.utf8).write(to: path)
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-200 * 86400)], ofItemAtPath: path.path)
            return path
        }
        let both = try file(source, "both.txt", "matching")
        _ = try file(archive, "both.txt", "matching")
        let sourceOnly = try file(source, "source.txt", "archive me")
        let different = try file(source, "different.txt", "current")
        _ = try file(archive, "different.txt", "old-old")
        let archiveOnly = try file(archive, "archived.txt", "done")
        let fresh = try file(source, "fresh.txt", "recent")
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: fresh.path)
        var job = ArchiveJob()
        job.sourcePath = source.path; job.destinationPath = disk.path
        job.ageDays = 90; job.deletionPolicy = .permanent
        let storage = Storage(folder: root.appendingPathComponent("State"))
        let model = AppModel(storage: storage, testing: true)
        model.jobs = [job]; model.selectedJobID = job.id
        model.auditProject(job.id); try await idle(model)
        let report = model.auditReports[job.id]!
        precondition(report.count(.both) == 1 && report.count(.sourceOnly) == 1 && report.count(.different) == 1)
        let all = Set(report.items.map(\.id))
        model.deleteFromAudit(report.id, itemIDs: all, requireConfirmation: false)
        try await idle(model)
        precondition(!fm.fileExists(atPath: both.path))
        precondition(fm.fileExists(atPath: sourceOnly.path) && fm.fileExists(atPath: different.path) && fm.fileExists(atPath: archiveOnly.path) && fm.fileExists(atPath: fresh.path))
        precondition(model.history.filter(\.isDeleted).count == 1)
        precondition(model.auditReports[job.id]?.invalidatedAt != nil)
        model.archiveFromAudit(report.id, itemIDs: all)
        precondition(!model.isWorking && model.issue != nil, "An old report was actionable")
        model.issue = nil
        model.auditProject(job.id); try await idle(model)
        let next = model.auditReports[job.id]!
        model.archiveFromAudit(next.id, itemIDs: Set(next.items.map(\.id)))
        try await idle(model)
        precondition(model.issue == nil && model.showReview && model.candidates.count == 1)
        precondition(model.candidates[0].sourceURL.lastPathComponent == "source.txt")
        model.archiveSelected(); try await idle(model)
        precondition(model.sessions.count == 1 && model.sessions[0].state == .completed && model.sessions[0].job.id == job.id)
        precondition(fm.fileExists(atPath: archive.appendingPathComponent("source.txt").path))
        precondition(fm.fileExists(atPath: sourceOnly.path), "Archiving deleted an original before the separate choice")
        model.auditProject(job.id); try await idle(model)
        let stale = model.auditReports[job.id]!
        precondition(stale.count(.both) == 1)
        // Touching an original makes it recent and changes its identity, even if bytes match.
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: sourceOnly.path)
        model.deleteFromAudit(stale.id, itemIDs: Set(stale.items.map(\.id)), requireConfirmation: false)
        try await idle(model)
        precondition(fm.fileExists(atPath: sourceOnly.path) && model.issue != nil, "Changed/out-of-criteria original was deleted")
        model.issue = nil
        model.auditProject(job.id); try await idle(model)
        let final = model.auditReports[job.id]!
        precondition(!final.items.contains { $0.relativePath == "source.txt" }, "Recent original's archive was misreported as a gone original")
        let retained = await storage.loadHistory()
        precondition(retained.contains { $0.isDeleted }, "Deleted metadata was discarded")
        print("Audit action tests passed: only eligible selections archived, only matching originals deleted, archive-only/different/recent files untouched, stale reports blocked, history retained")
    }

    @MainActor static func idle(_ model: AppModel) async throws {
        for _ in 0..<6000 {
            if !model.isWorking { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("Operation timed out")
    }
}
