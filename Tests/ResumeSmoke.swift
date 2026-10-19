import Foundation

@main
struct ResumeSmoke {
    @MainActor
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ArchivePilotResume-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("Source")
        let destination = root.appendingPathComponent("Disk")
        let offline = root.appendingPathComponent("Disk-offline")
        let settings = root.appendingPathComponent("Settings")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let large = source.appendingPathComponent("large.bin")
        let small = source.appendingPathComponent("small.bin")
        try Data(repeating: 0x5a, count: 64 * 1024 * 1024).write(to: large)
        try Data(repeating: 0x39, count: 1024 * 1024).write(to: small)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-200 * 86400)], ofItemAtPath: large.path)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-150 * 86400)], ofItemAtPath: small.path)
        var job = ArchiveJob()
        precondition(job.name.hasPrefix("أرشفة ") && job.name.count > 20)
        job.sourcePath = source.path; job.destinationPath = destination.path; job.deletionPolicy = .manual
        let storage = Storage(folder: settings)
        let model = AppModel(storage: storage, testing: true)
        model.jobs = [job]; model.selectedJobID = job.id
        model.candidates = try ArchiveEngine.scan(job)
        model.archiveSelected()
        for _ in 0..<3000 where model.activePath.isEmpty && model.isWorking { try await Task.sleep(for: .milliseconds(1)) }
        precondition(model.isWorking && !model.activePath.isEmpty)
        model.togglePause()
        try await waitForIdle(model)
        let paused = model.sessions.first!
        precondition(paused.state == .paused && paused.completedCount == 0 && paused.entries[0].state == .copied, "Pause must persist copied but not yet batch-verified file")
        precondition(paused.copyMetrics.bytes == 64 * 1024 * 1024)
        precondition(paused.copyMetrics.averageBytesPerSecond > 0 && paused.copyMetrics.peakBytesPerSecond >= paused.copyMetrics.averageBytesPerSecond)
        precondition(paused.finishedAt == nil && paused.activeSeconds > 0)
        let firstTarget = URL(fileURLWithPath: paused.entries[0].destinationPath)
        let firstDate = try fm.attributesOfItem(atPath: paused.entries[0].record?.stagedPath ?? firstTarget.path)[.modificationDate] as! Date
        try await storage.saveSettings(AppSettings(jobs: [job], selectedJobID: job.id))
        // Simulate eject/reconnect by making the selected disk path unavailable.
        try fm.moveItem(at: destination, to: offline)
        let freshStorage = Storage(folder: settings)
        let reopened = AppModel(storage: freshStorage, testing: true)
        await reopened.load()
        precondition(reopened.pausedSession?.id == paused.id)
        precondition(reopened.sessions.first?.copyMetrics.bytes == paused.copyMetrics.bytes)
        reopened.resumeSession(paused.id)
        precondition(!reopened.isWorking && reopened.issue != nil, "Resume must refuse an absent disk")
        reopened.issue = nil
        try fm.moveItem(at: offline, to: destination)
        reopened.resumeSession(paused.id)
        try await waitForIdle(reopened)
        let complete = reopened.sessions.first!
        precondition(complete.state == .completed && complete.completedCount == 2, complete.lastError ?? "Resume failed")
        precondition(complete.startedAt == paused.startedAt && complete.finishedAt != nil)
        precondition(complete.copyMetrics.bytes == 65 * 1024 * 1024, "Completed bytes were counted twice")
        precondition(complete.copyMetrics.peakBytesPerSecond >= complete.copyMetrics.averageBytesPerSecond)
        let unchangedDate = try fm.attributesOfItem(atPath: firstTarget.path)[.modificationDate] as! Date
        precondition(firstDate == unchangedDate, "Resume rewrote an already completed file")
        let afterRestart = try await Storage(folder: settings).loadSessions()
        precondition(afterRestart.first?.state == .completed && afterRestart.first?.finishedAt == complete.finishedAt)

        // Crash window: data is committed, but the engine result wasn't checkpointed.
        let crashSource = source.appendingPathComponent("crash.txt")
        try Data("crash-window".utf8).write(to: crashSource)
        let crashDate = (try fm.attributesOfItem(atPath: crashSource.path)[.modificationDate]) as! Date
        let candidate = ArchiveCandidate(sourceURL: crashSource, relativePath: "crash.txt", modifiedAt: crashDate, size: 12)
        var deletionJob = job; deletionJob.id = UUID(); deletionJob.deletionPolicy = .permanent; deletionJob.safetyDelayDays = 0
        let crashSession = ArchiveSession(job: deletionJob, destinationRelativeToVolume: ArchiveEngine.destinationRelativeToVolume(deletionJob),
                                          entries: ArchiveEngine.sessionEntries(for: [candidate], job: deletionJob))
        try await freshStorage.createSession(crashSession)
        let target = URL(fileURLWithPath: crashSession.entries[0].destinationPath)
        _ = try ArchiveEngine.archive(candidate, job: deletionJob, destinationOverride: target, temporaryID: candidate.id,
            deferDeletion: true, sample: { _ in }, stage: { _ in })
        precondition(fm.fileExists(atPath: crashSource.path), "Original deleted before durable checkpoint")
        let tornJournal = settings.appendingPathComponent("sessions/\(crashSession.id.uuidString).journal")
        try Data("{unfinished-checkpoint".utf8).write(to: tornJournal)
        let recovered = AppModel(storage: Storage(folder: settings), testing: true)
        await recovered.load()
        recovered.resumeSession(crashSession.id)
        try await waitForIdle(recovered)
        let crashResult = recovered.sessions.first { $0.id == crashSession.id }!
        precondition(crashResult.state == .completed, crashResult.lastError ?? "Crash recovery failed")
        precondition(fm.fileExists(atPath: crashSource.path) && fm.fileExists(atPath: target.path))
        precondition(crashResult.awaitingOriginalsDecision == true, "Recovery must wait for end-of-batch choice")
        precondition(!fm.fileExists(atPath: target.deletingLastPathComponent().appendingPathComponent("crash 1.txt").path))
        print("Resume tests passed: pause → disconnect → new app/storage → reconnect → resume; persistent statistics; crash recovery before deletion")
    }

    @MainActor
    static func waitForIdle(_ model: AppModel) async throws {
        for _ in 0..<6000 {
            if !model.isWorking { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("Operation did not finish within 60 seconds")
    }
}
