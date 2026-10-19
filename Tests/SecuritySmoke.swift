import Foundation

@main struct SecuritySmoke {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ArchivePilotSecurity-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("Source")
        let archive = root.appendingPathComponent("Archive")
        let outside = root.appendingPathComponent("Outside")
        for folder in [source.appendingPathComponent("nested"), archive.appendingPathComponent("Source"), outside] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let input = source.appendingPathComponent("nested/file.txt")
        try Data("fixture".utf8).write(to: input)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-200 * 86400)], ofItemAtPath: input.path)
        var job = ArchiveJob()
        job.sourcePath = source.path; job.destinationPath = archive.path; job.deletionPolicy = .manual
        let candidate = try ArchiveEngine.scan(job)[0]
        let nested = archive.appendingPathComponent("Source/nested")
        try fm.createSymbolicLink(at: nested, withDestinationURL: outside)
        do { _ = try ArchiveEngine.archive(candidate, job: job); preconditionFailure("Symlink escape accepted") }
        catch { }
        precondition(!fm.fileExists(atPath: outside.appendingPathComponent("file.txt").path))
        try fm.removeItem(at: nested) // Only the fixture symlink, never its target.
        let outcome = try ArchiveEngine.archive(candidate, job: job)
        var pending = outcome.record
        pending.isPendingDeletion = true; pending.pendingDeletionPolicy = .permanent
        pending.eligibleDeletionDate = Date().addingTimeInterval(86400)
        let foreign = outside.appendingPathComponent("foreign.txt")
        try Data("fixture".utf8).write(to: foreign)
        try fm.setAttributes([.modificationDate: candidate.modifiedAt], ofItemAtPath: foreign.path)
        var other = job; other.sourcePath = outside.path
        let foreignCandidate = try ArchiveEngine.scan(other)[0]
        var forged = pending; forged.sourcePath = foreign.path
        let item = AuditItem(relativePath: "foreign.txt", sourcePath: foreign.path, archivePath: forged.destinationPath,
            status: .both, candidate: foreignCandidate, sourceSHA256: pending.sourceSHA256)
        do { _ = try ArchiveEngine.deleteAuditOriginal(item, record: forged, job: job); preconditionFailure("Foreign original accepted") }
        catch { }
        do { _ = try ArchiveEngine.processPendingDeletion(forged, job: job); preconditionFailure("Foreign pending path accepted") }
        catch { }
        precondition(fm.fileExists(atPath: foreign.path))
        var badStage = outcome.record; badStage.stagedPath = foreign.path
        do { _ = try ArchiveEngine.verifyCopied(badStage, candidate: candidate, job: job); preconditionFailure("Foreign staged path accepted") }
        catch { }
        precondition(fm.fileExists(atPath: input.path) && fm.fileExists(atPath: foreign.path))
        var invalidPolicy = pending; invalidPolicy.pendingDeletionPolicy = .manual
        do { _ = try ArchiveEngine.processPendingDeletion(invalidPolicy, job: job); preconditionFailure("Invalid deletion policy accepted") }
        catch { }
        let state = root.appendingPathComponent("State")
        let storage = Storage(folder: state)
        try await storage.appendDurably([pending])
        let journal = state.appendingPathComponent("history-events.jsonl")
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: journal.path)
        let model = AppModel(storage: storage, testing: true)
        model.jobs = [job]; model.selectedJobID = job.id; model.history = [pending]
        model.cancelPending([pending], requireConfirmation: false)
        while model.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        precondition(model.issue != nil, "Cancellation write failure was hidden")
        let stillPending = await Storage(folder: state).loadHistory()
        precondition(stillPending.first?.isPendingDeletion == true)
        precondition(fm.fileExists(atPath: input.path))
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: journal.path)
        model.issue = nil
        model.cancelPending([pending], requireConfirmation: false)
        while model.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        let cancelled = await Storage(folder: state).loadHistory()
        precondition(model.issue == nil && cancelled.first?.isPendingDeletion == false)
        print("Security tests passed: symlink escape, foreign deletion/staging, invalid policy blocked; cancellation errors visible and retry durable")
    }
}
