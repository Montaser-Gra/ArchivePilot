import Foundation

@main struct PerformanceSmoke {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ArchivePilotManyFiles-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("Source"), disk = root.appendingPathComponent("Disk")
        let archive = disk.appendingPathComponent("Source")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: archive, withIntermediateDirectories: true)
        let count = 400
        for index in 0..<count {
            let file = source.appendingPathComponent("file-\(index).txt")
            let data = Data([UInt8(index % 255)])
            try data.write(to: file)
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-200 * 86400)], ofItemAtPath: file.path)
            if index.isMultiple(of: 2) { try data.write(to: archive.appendingPathComponent(file.lastPathComponent)) }
        }
        var job = ArchiveJob(); job.sourcePath = source.path; job.destinationPath = disk.path; job.deletionPolicy = .manual
        let model = AppModel(storage: Storage(folder: root.appendingPathComponent("State")), testing: true)
        model.jobs = [job]; model.selectedJobID = job.id
        model.candidates = try ArchiveEngine.preparePreview(ArchiveEngine.scan(job), job: job)
        model.archiveSelected()
        for _ in 0..<12000 {
            if !model.isWorking { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(!model.isWorking && model.issue == nil)
        let session = model.sessions.first!
        precondition(session.state == .completed && session.completedCount == count)
        precondition(model.completedFiles == count && model.progress == 1)
        precondition(session.copyMetrics.bytes == Int64(count / 2), "Identical files inflated byte counters")
        precondition(model.candidates.count == count && model.candidates.allSatisfy { $0.status == .copied })
        let originals = try fm.contentsOfDirectory(atPath: source.path)
        precondition(originals.count == count && session.awaitingOriginalsDecision == true)
        print("Many-file tests passed: 400 mixed existing/new files; exact progress, bytes and candidate states; originals retained")
    }
}
