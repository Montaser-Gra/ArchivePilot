import Foundation

@main
struct BatchSmoke {
    @MainActor
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ArchivePilotBatch-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("Source")
        let target = root.appendingPathComponent("Disk")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        for i in 0..<3 {
            let file = source.appendingPathComponent("file\(i).bin")
            try Data(repeating: UInt8(i), count: 4 * 1024 * 1024).write(to: file)
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-200 * 86400)], ofItemAtPath: file.path)
        }
        var job = ArchiveJob()
        job.sourcePath = source.path; job.destinationPath = target.path
        job.deletionPolicy = .permanent; job.safetyDelayDays = 0
        let storage = Storage(folder: root.appendingPathComponent("State"))
        let model = AppModel(storage: storage, testing: true)
        model.jobs = [job]; model.selectedJobID = job.id
        model.candidates = try ArchiveEngine.scan(job)
        model.archiveSelected()
        // Observe a pause between copy and batch verification.
        while model.activePath.isEmpty && model.isWorking { try await Task.sleep(for: .milliseconds(1)) }
        model.togglePause()
        try await idle(model)
        let paused = model.sessions.first!
        precondition(paused.entries.contains { $0.state == .copied })
        precondition(!paused.entries.contains { $0.state == .completed }, "Verification began before all copies")
        precondition(paused.entries.compactMap(\.record).allSatisfy { $0.isPendingDeletion != true })
        model.resumeSession(paused.id)
        try await idle(model)
        let first = model.sessions.first!
        precondition(first.state == .completed && first.awaitingOriginalsDecision == true)
        precondition(first.entries.allSatisfy { $0.record?.success == true && $0.record?.sessionID == first.id })
        let originals = try fm.contentsOfDirectory(atPath: source.path)
        precondition(originals.count == 3, "Deleted before explicit decision")
        let reopened = try await Storage(folder: root.appendingPathComponent("State")).loadSessions()
        precondition(reopened.first?.awaitingOriginalsDecision == true, "Decision must survive restart")
        model.resolveOriginals(first.id, choice: "keep")
        try await idle(model)
        precondition(model.sessions.first?.awaitingOriginalsDecision == false)
        // Fresh rerun uses the same project and keeps the previous run intact.
        model.candidates = try ArchiveEngine.preparePreview(ArchiveEngine.scan(job), job: job)
        model.archiveSelected()
        try await idle(model)
        precondition(model.sessions.count == 2 && model.jobs[0].name == job.name)
        let second = model.sessions.first!
        precondition(second.job.id == first.job.id && second.id != first.id)
        precondition(second.copyMetrics.bytes == 0, "Identical files should not be copied twice")
        // Schedule, then bulk delete using isolated permanent-delete fixtures.
        model.resolveOriginals(second.id, choice: "delay")
        try await idle(model)
        let pending = model.history.filter { $0.sessionID == second.id && $0.isPendingDeletion == true }
        precondition(pending.count == 3)
        model.deletePendingNow(pending, requireConfirmation: false)
        try await idle(model)
        let remaining = try fm.contentsOfDirectory(atPath: source.path)
        precondition(remaining.isEmpty)
        let audit = await storage.loadHistory()
        precondition(audit.filter { $0.sessionID == second.id && $0.isDeleted }.count == 3)
        await storage.clearHistory()
        let retained = await storage.loadHistory()
        precondition(retained.count == 6, "Deleting originals must not delete audit metadata")
        let persisted = try await Storage(folder: root.appendingPathComponent("State")).loadSessions()
        precondition(persisted.first { $0.id == second.id }!.entries.allSatisfy { $0.record?.isDeleted == true })
        model.historyFilter = "الملفات المحذوفة"
        precondition(model.visibleHistory.count == 3)
        // Corrupt a copied destination: verification must fail with every original intact.
        let corruptSource = source.appendingPathComponent("safe.bin")
        try Data("safe-data".utf8).write(to: corruptSource)
        let date = try fm.attributesOfItem(atPath: corruptSource.path)[.modificationDate] as! Date
        let item = ArchiveCandidate(sourceURL: corruptSource, relativePath: "safe.bin", modifiedAt: date, size: 9)
        let result = try ArchiveEngine.archive(item, job: job, destinationOverride: nil, temporaryID: item.id,
            deferDeletion: true, deferVerification: true, sample: { _ in }, stage: { _ in })
        try Data("bad-data!".utf8).write(to: URL(fileURLWithPath: result.record.stagedPath!))
        do { _ = try ArchiveEngine.verifyCopied(result.record, candidate: item, job: job); preconditionFailure("Corruption accepted") }
        catch { precondition(fm.fileExists(atPath: corruptSource.path)) }
        print("Batch tests passed: copy-all → verify-all → persisted decision; rerun; bulk deletion; audit retention; corrupt-copy protection")
    }

    @MainActor static func idle(_ model: AppModel) async throws {
        for _ in 0..<6000 {
            if !model.isWorking { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("Timed out")
    }
}
