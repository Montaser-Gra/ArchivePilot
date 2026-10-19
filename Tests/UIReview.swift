import SwiftUI

// Isolated UI fixture: no user settings, schedules or real archive operations.
@main
struct UIReviewApp: App {
    @StateObject private var model = makeReviewModel()
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(model)
                .environment(\.layoutDirection, .rightToLeft)
                .frame(minWidth: 1180, minHeight: 780)
                .task {
                    if ProcessInfo.processInfo.arguments.contains("--smoke-launch") {
                        try? await Task.sleep(for: .seconds(2))
                        precondition(NSApp.windows.contains { $0.isVisible }, "SwiftUI window did not open")
                        let args = ProcessInfo.processInfo.arguments
                        if let index = args.firstIndex(of: "--smoke-marker"), args.indices.contains(index + 1) {
                            try? "passed".write(to: URL(fileURLWithPath: args[index + 1]), atomically: true, encoding: .utf8)
                        }
                        print("Isolated UI launch passed")
                        NSApp.terminate(nil)
                    }
                    if ProcessInfo.processInfo.arguments.contains("--error") {
                        model.showError(ArchiveError.insufficientSpace(required: 15_000_000_000, available: 5_000_000_000), context: "الأرشفة إلى الهارد الخارجي")
                    }
                }
        }.defaultSize(width: 1280, height: 850)
    }
}

@MainActor
func makeReviewModel() -> AppModel {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ArchivePilot-UIReview")
    let source = root.appendingPathComponent("Projects")
    let destination = root.appendingPathComponent("External Archive")
    try? FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let model = AppModel(storage: Storage(folder: root.appendingPathComponent("Settings")), testing: true)
    var job = ArchiveJob()
    job.name = "أرشيف الشغل القديم"; job.usesAutomaticName = false; job.sourcePath = source.path; job.destinationPath = destination.path
    model.jobs = [job]; model.selectedJobID = job.id
    model.candidates = [
        ArchiveCandidate(sourceURL: source.appendingPathComponent("Brand Launch.mov"), relativePath: "Video/Brand Launch.mov", modifiedAt: .now.addingTimeInterval(-180 * 86400), size: 4_200_000_000),
        ArchiveCandidate(sourceURL: source.appendingPathComponent("تقرير المشروع.pdf"), relativePath: "Documents/تقرير المشروع.pdf", modifiedAt: .now.addingTimeInterval(-200 * 86400), size: 12_000_000, plannedAction: .identical),
        ArchiveCandidate(sourceURL: source.appendingPathComponent("Campaign.psd"), relativePath: "Design/Campaign.psd", modifiedAt: .now.addingTimeInterval(-280 * 86400), size: 900_000_000, plannedAction: .numbered)
    ]
    model.history = [ArchiveRecord(date: .now, jobName: job.name, sourcePath: source.appendingPathComponent("Old project.zip").path,
        destinationPath: destination.appendingPathComponent("Old project.zip").path, size: 3_200_000_000,
        action: "تم النسخ والتحقق — الأصل منتظر فترة الأمان", success: true, message: "",
        eligibleDeletionDate: .now.addingTimeInterval(7 * 86400), isPendingDeletion: true, jobID: job.id)]
    model.activeJobID = job.id; model.activeJobName = job.name
    model.activeFile = "Brand Launch.mov"; model.activePath = source.appendingPathComponent("Brand Launch.mov").path
    model.activeStage = "بنتأكد من تطابق النسختين — SHA-256"
    model.isWorking = true; model.supportsPause = true; model.progress = 0.4; model.completedFiles = 7; model.totalFiles = 18
    model.transferSpeed = 43_000_000; model.estimatedSecondsRemaining = 240
    model.refreshDashboard()
    let args = ProcessInfo.processInfo.arguments
    if args.contains("--sessions") || args.contains("--paused") {
        var entries = ArchiveEngine.sessionEntries(for: model.candidates, job: job)
        entries[0].state = .completed; entries[0].candidate.status = .copied
        let fixture = ArchiveSession(job: job, startedAt: .now.addingTimeInterval(-1800), updatedAt: .now,
            state: .paused, destinationRelativeToVolume: ArchiveEngine.destinationRelativeToVolume(job), entries: entries,
            copyMetrics: CopyMetrics(bytes: 4_200_000_000, seconds: 95, peakBytesPerSecond: 70_000_000), activeSeconds: 185)
        model.sessions = [fixture]; model.activeSessionID = fixture.id; model.isWorking = false
        if args.contains("--sessions") { model.selectedTab = 3 }
    }
    if args.contains("--idle") { model.isWorking = false }
    if args.contains("--settings") { model.selectedTab = 1 }
    if args.contains("--wizard") { model.isWorking = false; model.wizardStep = 2; model.showWizard = true }
    if args.contains("--review") { model.isWorking = false; model.showReview = true }
    if args.contains("--error") {
        model.isWorking = false
        model.showError(ArchiveError.insufficientSpace(required: 15_000_000_000, available: 5_000_000_000), context: "الأرشفة إلى الهارد الخارجي")
    }
    return model
}
