import Foundation

@main
struct EngineSmoke {
    static func main() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ArchivePilotTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("Source")
        let destination = root.appendingPathComponent("Destination")
        let nested = source.appendingPathComponent("Work/2020")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let detectedSpace = ArchiveEngine.volumeSpace(for: destination)
        precondition((detectedSpace.total ?? 0) > 0, "Could not detect volume size")
        precondition((detectedSpace.available ?? 0) > 0, "Could not detect available space")

        let original = nested.appendingPathComponent("report.txt")
        try Data("archive-pilot-smoke-test".utf8).write(to: original)
        let oldDate = Calendar.current.date(byAdding: .day, value: -120, to: Date())!
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: original.path)

        var job = ArchiveJob()
        job.name = "Smoke"
        job.sourcePath = source.path
        job.destinationPath = destination.path
        job.ageDays = 90
        job.excludedExtensions = ""
        job.excludedFolderNames = ""
        job.deletionPolicy = .manual
        job.conflictPolicy = .addNumber
        job.safetyDelayDays = 0

        let found = try ArchiveEngine.scan(job)
        precondition(found.count == 1, "Expected one old file")
        let newPreview = try ArchiveEngine.preparePreview(found, job: job)
        precondition(newPreview[0].plannedAction == .copy)
        let first = try ArchiveEngine.archive(found[0], job: job)
        precondition(first.candidate.status == .copied)
        precondition(fm.fileExists(atPath: original.path), "Manual mode must keep original")
        precondition(fm.fileExists(atPath: first.record.destinationPath), "Archive copy missing")

        let second = try ArchiveEngine.archive(found[0], job: job)
        precondition(second.candidate.status == .identical, "Identical content should not create another copy")
        precondition(second.record.destinationPath == first.record.destinationPath)
        let matchingPreview = try ArchiveEngine.preparePreview(found, job: job)
        precondition(matchingPreview[0].plannedAction == .identical)

        try Data("replacement-version".utf8).write(to: original)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: original.path)
        let numberedCandidate = try ArchiveEngine.scan(job)[0]
        let numberedPreview = try ArchiveEngine.preparePreview([numberedCandidate], job: job)
        precondition(numberedPreview[0].plannedAction == .numbered)
        let numbered = try ArchiveEngine.archive(numberedCandidate, job: job)
        precondition(numbered.record.destinationPath.hasSuffix("report 1.txt"), "Numbered conflict policy failed")

        try Data("final-replacement-version".utf8).write(to: original)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: original.path)
        let replacementCandidate = try ArchiveEngine.scan(job)[0]
        job.conflictPolicy = .replace
        let replacePreview = try ArchiveEngine.preparePreview([replacementCandidate], job: job)
        precondition(replacePreview[0].plannedAction == .replace)
        job.deletionPolicy = .permanent
        let replacement = try ArchiveEngine.archive(replacementCandidate, job: job)
        precondition(replacement.candidate.status == .deleted)
        precondition(!fm.fileExists(atPath: original.path), "Permanent mode must delete only after verification")
        let archivedData = try Data(contentsOf: URL(fileURLWithPath: replacement.record.destinationPath))
        precondition(archivedData == Data("final-replacement-version".utf8), "Replacement content mismatch")

        try ArchiveEngine.restore(replacement.record, job: job)
        precondition(fm.fileExists(atPath: original.path), "Restore failed")

        // A stale preview must never archive/delete a file changed after review.
        let stale = try ArchiveEngine.scan(job)[0]
        try Data("edited-after-preview".utf8).write(to: original)
        do {
            _ = try ArchiveEngine.archive(stale, job: job)
            preconditionFailure("Stale preview must be rejected")
        } catch ArchiveError.sourceChanged {}
        precondition(fm.fileExists(atPath: original.path))

        let delayed = nested.appendingPathComponent("delayed.txt")
        try Data("delayed-safe-delete".utf8).write(to: delayed)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: delayed.path)
        job.deletionPolicy = .permanent
        job.safetyDelayDays = 7
        let delayedCandidate = ArchiveCandidate(
            sourceURL: delayed, relativePath: "Work/2020/delayed.txt",
            modifiedAt: oldDate, size: Int64(Data("delayed-safe-delete".utf8).count)
        )
        let delayedOutcome = try ArchiveEngine.archive(delayedCandidate, job: job)
        precondition(delayedOutcome.candidate.status == .pendingDeletion)
        precondition(fm.fileExists(atPath: delayed.path), "Safety delay must keep original")
        let completedDelay = try ArchiveEngine.processPendingDeletion(delayedOutcome.record, job: job)
        precondition(completedDelay.isPendingDeletion == false)
        precondition(!fm.fileExists(atPath: delayed.path), "Pending deletion did not complete")

        let changedURL = nested.appendingPathComponent("changed.txt")
        try Data("before-change".utf8).write(to: changedURL)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: changedURL.path)
        let changeCandidate = ArchiveCandidate(sourceURL: changedURL, relativePath: "Work/2020/changed.txt", modifiedAt: oldDate, size: 13)
        let changeOutcome = try ArchiveEngine.archive(changeCandidate, job: job)
        try Data("after-change".utf8).write(to: changedURL)
        do {
            _ = try ArchiveEngine.processPendingDeletion(changeOutcome.record, job: job)
            preconditionFailure("Changed source must never be deleted")
        } catch ArchiveError.sourceNoLongerMatches {}
        precondition(fm.fileExists(atPath: changedURL.path))

        var wrongDiskJob = job
        wrongDiskJob.destinationVolumeID = "definitely-not-this-volume"
        do {
            try ArchiveEngine.validate(wrongDiskJob)
            preconditionFailure("Wrong disk identity should fail validation")
        } catch ArchiveError.wrongDestinationDisk {}
        print("ArchiveEngine smoke tests passed")
    }
}
