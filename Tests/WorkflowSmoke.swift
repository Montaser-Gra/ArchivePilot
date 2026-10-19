import Foundation

@main
struct WorkflowSmoke {
    @MainActor
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ArchivePilotWorkflow-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("Source")
        let destination = root.appendingPathComponent("Archive")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let date = Date().addingTimeInterval(-120 * 86_400)
        let input = source.appendingPathComponent("file.txt")
        try Data("workflow-test".utf8).write(to: input)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: input.path)
        let storage = Storage(folder: root.appendingPathComponent("Settings"))
        var job = ArchiveJob()
        job.name = "First"; job.usesAutomaticName = false; job.sourcePath = source.path; job.destinationPath = destination.path
        job.deletionPolicy = .trash; job.safetyDelayDays = 7
        var other = ArchiveJob(); other.name = "Second"
        let model = AppModel(storage: storage, testing: true)
        model.jobs = [job, other]; model.selectedJobID = job.id
        model.candidates = try ArchiveEngine.scan(job)
        model.archiveSelected()
        precondition(model.isWorking && model.activeJobID == job.id)
        model.togglePause()
        model.selectedTab = 1
        model.selectedJobID = other.id
        model.updateSelected { $0.ageDays = 150 }
        precondition(model.activeJobID == job.id, "Navigation changed active job")
        precondition(model.activeJobName == "First", "Footer changed to viewed job")
        model.selectedTab = 2
        while model.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        let saved = model.sessions.first!
        precondition(saved.state == .paused && model.completedFiles == 0, "Pause did not save the archive queue")
        model.resumeSession(saved.id)
        model.selectedJobID = other.id
        while model.isWorking { try await Task.sleep(for: .milliseconds(20)) }
        precondition(model.jobs.first { $0.id == job.id }?.lastRun != nil)
        precondition(model.jobs.first { $0.id == other.id }?.lastRun == nil, "Completion stamped wrong job")
        model.selectedJobID = job.id
        precondition(model.candidates.count == 1 && model.candidates[0].status == .copied,
            "Navigating lost the completed preview")
        precondition(model.sessions.first?.awaitingOriginalsDecision == true)
        model.resolveOriginals(saved.id, choice: "delay")
        while model.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        let persisted = await storage.loadHistory()
        precondition(persisted.count == 1 && persisted[0].isPendingDeletion == true)
        precondition(persisted[0].jobID == job.id)
        await storage.clearHistory()
        let retained = await storage.loadHistory()
        precondition(retained.count == 1 && retained[0].isPendingDeletion == true,
            "Clearing history removed a pending operation")
        model.searchText = "missing-name"
        precondition(model.visibleCandidates.isEmpty)
        model.searchText = "file"
        precondition(model.visibleCandidates.count == 1)
        model.updateSelected { $0.ageDays = 180 }
        precondition(model.previewNeedsRefresh && model.candidates.isEmpty)
        // Old settings (before new fields) remain decodable.
        let oldJSON = Data("{\"name\":\"Legacy\",\"ageDays\":90}".utf8)
        let legacy = try JSONDecoder().decode(ArchiveJob.self, from: oldJSON)
        precondition(legacy.safetyDelayDays == 7 && legacy.name == "Legacy")
        print("Workflow tests passed: cross-tab activity, job identity, preview cache, pending journal, filters, migration")
    }
}
