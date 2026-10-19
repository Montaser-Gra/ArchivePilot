import Foundation

@main
struct AuditSmoke {
    @MainActor
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ArchivePilotAudit-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("Source")
        let disk = root.appendingPathComponent("Disk")
        let archive = disk.appendingPathComponent("Source")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: archive, withIntermediateDirectories: true)
        func fixture(_ base: URL, _ name: String, _ content: String) throws -> URL {
            let url = base.appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-200 * 86400)], ofItemAtPath: url.path)
            return url
        }
        let both = try fixture(source, "nested/both.txt", "same bytes")
        _ = try fixture(archive, "nested/both.txt", "same bytes")
        _ = try fixture(source, "new.txt", "brand-new")
        _ = try fixture(archive, "only.txt", "archived")
        _ = try fixture(source, "changed.txt", "new bytes")
        _ = try fixture(archive, "changed.txt", "old bytes")
        let numberedSource = try fixture(source, "version.txt", "current version")
        _ = try fixture(archive, "version.txt", "old version")
        let numberedArchive = try fixture(archive, "version 1.txt", "current version")
        let fresh = try fixture(source, "fresh.txt", "recent file")
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: fresh.path)
        _ = try fixture(source, "skip.tmp", "excluded extension")
        _ = try fixture(archive, "skip.tmp", "excluded extension")
        _ = try fixture(source, "excluded/skip.txt", "excluded folder")
        _ = try fixture(archive, "excluded/skip.txt", "excluded folder")
        _ = try fixture(archive, ".ArchivePilot-test.partial", "unfinished")
        let outside = try fixture(root, "outside.txt", "outside")
        try fm.createSymbolicLink(at: source.appendingPathComponent("link.txt"), withDestinationURL: outside)
        var job = ArchiveJob()
        job.sourcePath = source.path; job.destinationPath = disk.path
        job.ageDays = 90; job.minimumSizeMB = 0
        job.excludedExtensions = "tmp"; job.excludedFolderNames = "excluded"
        let record = ArchiveRecord(date: Date(), jobName: job.name, sourcePath: numberedSource.path,
            destinationPath: numberedArchive.path, size: 15, action: "تم النسخ والتحقق", success: true, message: "", jobID: job.id)
        let beforeDate = try fm.attributesOfItem(atPath: both.path)[.modificationDate] as! Date
        let report = try ArchiveEngine.audit(job, records: [record])
        precondition(report.sourceCount == 4 && report.archiveCount == 5)
        precondition(report.pairedCount == 3 && report.count(.both) == 2, "\(report.items.map { "\($0.relativePath): \($0.status) \($0.detail)" })")
        precondition(report.count(.archiveOnly) == 2 && report.count(.sourceOnly) == 1)
        precondition(report.count(.different) == 1 && report.count(.unreadable) == 0)
        precondition(report.criteria?.ageDays == 90 && report.matches(job))
        precondition(!report.items.contains { $0.relativePath == "fresh.txt" || $0.relativePath == "skip.tmp" || $0.relativePath.hasPrefix("excluded/") })
        var oldOnly = job; oldOnly.ageDays = 9999
        let oldReport = try ArchiveEngine.audit(oldOnly, records: [record])
        precondition(oldReport.sourceCount == 0 && oldReport.archiveCount == 0)
        var largeOnly = job; largeOnly.minimumSizeMB = 1
        let largeReport = try ArchiveEngine.audit(largeOnly, records: [record])
        precondition(largeReport.sourceCount == 0 && largeReport.archiveCount == 0)
        precondition(report.items.contains { $0.archivePath == numberedArchive.resolvingSymlinksInPath().standardizedFileURL.path && $0.status == .both })
        let afterDate = try fm.attributesOfItem(atPath: both.path)[.modificationDate] as! Date
        precondition(beforeDate == afterDate)
        let afterBytes = try String(contentsOf: both, encoding: .utf8)
        precondition(afterBytes == "same bytes")
        let storage = Storage(folder: root.appendingPathComponent("State"))
        try await storage.saveAuditReport(report)
        let restored = await Storage(folder: root.appendingPathComponent("State")).loadAuditReports()
        precondition(restored[job.id]?.id == report.id && restored[job.id]?.finishedAt == report.finishedAt)
        // Manual audit is isolated from archive sessions, settings and deletion history.
        let model = AppModel(storage: storage, testing: true)
        model.jobs = [job]; model.selectedJobID = job.id
        model.auditProject(job.id)
        try await idle(model)
        precondition(model.auditReports[job.id]?.count(.both) == 1) // no numbered mapping without saved history
        precondition(model.sessions.isEmpty && model.jobs[0].lastRun == nil && model.history.isEmpty)
        // A missing archive subfolder is a valid empty archive, not a missing disk.
        let empty = disk.appendingPathComponent("Empty")
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        var emptyJob = job; emptyJob.destinationPath = empty.path
        let emptyReport = try ArchiveEngine.audit(emptyJob, records: [])
        precondition(emptyReport.archiveCount == 0 && emptyReport.count(.sourceOnly) == 4)
        // Offline destinations must fail; never report an empty disk.
        var offline = job; offline.destinationPath = root.appendingPathComponent("missing-disk").path
        do { _ = try ArchiveEngine.audit(offline, records: []); preconditionFailure("Offline disk accepted") }
        catch { }
        var wrongDisk = job; wrongDisk.destinationVolumeID = "not-the-selected-disk"
        do { _ = try ArchiveEngine.audit(wrongDisk, records: []); preconditionFailure("Wrong disk accepted") }
        catch { }
        // A directory read failure must not be reported as an empty archive.
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: archive.path)
        do {
            defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: archive.path) }
            do { _ = try ArchiveEngine.audit(job, records: []); preconditionFailure("Unreadable folder accepted") }
            catch { }
        }
        let worker = Task.detached { () -> Bool in
            while !Task.isCancelled { await Task.yield() }
            do { _ = try ArchiveEngine.audit(job, records: []); return false }
            catch { return true }
        }
        worker.cancel()
        let cancelled = await worker.value
        precondition(cancelled)
        print("Audit tests passed: three presence counts, SHA-256 mismatch, numbered versions, fresh files, non-mutating review, persistent report, offline disk and cancellation")
    }

    @MainActor static func idle(_ model: AppModel) async throws {
        for _ in 0..<6000 {
            if !model.isWorking { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("Audit timed out")
    }
}
