import Foundation

@main struct RecoverySmoke {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ArchivePilotRecovery-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let state = root.appendingPathComponent("State")
        let storage = Storage(folder: state)
        let firstLaunch = try await storage.loadSettings()
        precondition(firstLaunch.jobs.count == 1 && firstLaunch.jobs[0].sourcePath.isEmpty)
        let source = root.appendingPathComponent("Source"), disk = root.appendingPathComponent("Disk")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: disk, withIntermediateDirectories: true)
        let input = source.appendingPathComponent("file.txt")
        try Data("keep-safe".utf8).write(to: input)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-200 * 86400)], ofItemAtPath: input.path)
        var job = ArchiveJob(); job.sourcePath = source.path; job.destinationPath = disk.path
        job.deletionPolicy = .permanent; job.safetyDelayDays = 7
        let settings = AppSettings(jobs: [job], selectedJobID: job.id)
        try await storage.saveSettings(settings)
        let roundTrip = try await storage.loadSettings()
        precondition(roundTrip.jobs[0] == job)
        let settingsURL = state.appendingPathComponent("settings.json")
        let savedBytes = try Data(contentsOf: settingsURL)
        let corrupt = Data("not-json-settings".utf8)
        try corrupt.write(to: settingsURL)
        do { _ = try await storage.loadSettings(); preconditionFailure("Corrupt settings became defaults") }
        catch { }
        do { try await storage.saveSettings(AppSettings()); preconditionFailure("Corrupt settings overwritten") }
        catch { }
        let preserved = try Data(contentsOf: settingsURL)
        precondition(preserved == corrupt)
        let failedModel = AppModel(storage: storage, testing: true)
        await failedModel.load()
        precondition(failedModel.issue != nil && !failedModel.showWizard && failedModel.jobs.isEmpty)
        try savedBytes.write(to: settingsURL)
        _ = try await storage.loadSettings()
        try await storage.saveSettings(settings)
        // Saving to a read-only directory must report failure without losing good bytes.
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: state.path)
        do { try await storage.saveSettings(AppSettings()); preconditionFailure("Settings write failure hidden") }
        catch { }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: state.path)
        let afterFailure = try await storage.loadSettings()
        precondition(afterFailure.jobs[0] == job)
        let candidate = try ArchiveEngine.scan(job)[0]
        let outcome = try ArchiveEngine.archive(candidate, job: job)
        var pending = outcome.record
        pending.eligibleDeletionDate = Date().addingTimeInterval(-86400)
        try await storage.appendDurably([pending])
        let healthy = ArchiveSession(job: job, state: .completed,
            destinationRelativeToVolume: ArchiveEngine.destinationRelativeToVolume(job), entries: [])
        try await storage.createSession(healthy)
        let badBase = state.appendingPathComponent("sessions/\(UUID().uuidString).json")
        let badBytes = Data("bad-session-json".utf8)
        try badBytes.write(to: badBase)
        let badJournalSession = ArchiveSession(job: job, destinationRelativeToVolume: ArchiveEngine.destinationRelativeToVolume(job), entries: [])
        try await storage.createSession(badJournalSession)
        let badJournal = state.appendingPathComponent("sessions/\(badJournalSession.id.uuidString).journal")
        try Data("{invalid-checkpoint}\n".utf8).write(to: badJournal)
        let entry = ArchiveEngine.sessionEntries(for: [candidate], job: job)[0]
        let duplicate = ArchiveSession(job: job, destinationRelativeToVolume: ArchiveEngine.destinationRelativeToVolume(job), entries: [entry, entry])
        try await storage.createSession(duplicate)
        let loaded = try await storage.loadSessions()
        let warnings = await storage.sessionRecoveryWarnings()
        precondition(loaded.count == 1 && loaded[0].id == healthy.id && warnings.count == 3)
        let unchangedBad = try Data(contentsOf: badBase)
        precondition(unchangedBad == badBytes)
        let reopened = AppModel(storage: storage, testing: true)
        await reopened.load()
        precondition(reopened.sessions.count == 1 && reopened.issue != nil)
        precondition(fm.fileExists(atPath: input.path), "Recovery warning allowed automatic deletion")
        // Repair only this test's damaged files, then verify normal scheduling resumes.
        try fm.removeItem(at: badBase)
        try fm.removeItem(at: state.appendingPathComponent("sessions/\(badJournalSession.id.uuidString).json"))
        try fm.removeItem(at: badJournal)
        try fm.removeItem(at: state.appendingPathComponent("sessions/\(duplicate.id.uuidString).json"))
        reopened.issue = nil
        await reopened.load()
        precondition(reopened.issue == nil && !fm.fileExists(atPath: input.path))
        print("Recovery tests passed: settings errors surfaced/preserved, good sessions survive corrupt files/duplicate IDs, automatic deletion blocked until repair")
    }
}
