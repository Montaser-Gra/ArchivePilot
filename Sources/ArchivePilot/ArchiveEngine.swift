import Foundation
import CryptoKit
import Darwin

enum ArchiveError: LocalizedError {
    case invalidFolders(String)
    case insufficientSpace(required: Int64, available: Int64)
    case sourceChanged
    case verificationFailed
    case cancelled
    case wrongDestinationDisk
    case sourceNoLongerMatches

    var errorDescription: String? {
        switch self {
        case .invalidFolders(let message): return message
        case .insufficientSpace(let required, let available):
            return "المساحة غير كافية. المطلوب \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file)) والمتاح \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file))."
        case .sourceChanged: return "تغيّر الملف أثناء النسخ؛ تم ترك الأصل كما هو."
        case .verificationFailed: return "فشل التحقق من تطابق النسخة مع الأصل."
        case .cancelled: return "تم إيقاف العملية."
        case .wrongDestinationDisk: return "الهارد المتوصل مش هو الهارد المحفوظ للمهمة دي، حتى لو اسمه شبهه."
        case .sourceNoLongerMatches: return "الملف الأصلي اتغيّر بعد الأرشفة، فمش هنحذفه حفاظًا على النسخة الجديدة."
        }
    }
}

struct ArchiveOutcome {
    let candidate: ArchiveCandidate
    let record: ArchiveRecord
    var copyMetrics = CopyMetrics()
}

enum ArchiveEngine {
    static func validate(_ job: ArchiveJob) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard !job.sourcePath.isEmpty,
              fm.fileExists(atPath: job.sourcePath, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ArchiveError.invalidFolders("اختر فولدر مصدر موجودًا.")
        }
        guard !job.destinationPath.isEmpty,
              fm.fileExists(atPath: job.destinationPath, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ArchiveError.invalidFolders("اختر فولدر أرشيف موجودًا على الهارد الخارجي.")
        }

        let source = job.sourceURL.resolvingSymlinksInPath().standardizedFileURL.path
        let destination = job.destinationURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard source != destination else {
            throw ArchiveError.invalidFolders("فولدر المصدر والأرشيف لا يمكن أن يكونا نفس الفولدر.")
        }
        guard !destination.hasPrefix(source + "/") else {
            throw ArchiveError.invalidFolders("فولدر الأرشيف لا يمكن أن يكون داخل فولدر المصدر.")
        }
        guard !source.hasPrefix(destination + "/") else {
            throw ArchiveError.invalidFolders("فولدر المصدر لا يمكن أن يكون داخل فولدر الأرشيف.")
        }
        if !job.destinationVolumeID.isEmpty,
           volumeIdentifier(for: job.destinationURL) != job.destinationVolumeID {
            throw ArchiveError.wrongDestinationDisk
        }
    }

    // The user-selected root may itself be an alias. Descendants may not redirect
    // an operation through symlinks, even when the lexical path looks in scope.
    static func canonicalURL(_ url: URL) throws -> URL {
        var ancestor = url.standardizedFileURL
        var missing: [String] = []
        while true {
            if let resolved = ancestor.path.withCString({ Darwin.realpath($0, nil) }) {
                defer { free(resolved) }
                var result = URL(fileURLWithPath: String(cString: resolved))
                for component in missing.reversed() { result.appendPathComponent(component) }
                return result
            }
            let code = errno
            guard code == ENOENT, ancestor.path != "/" else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
            missing.append(ancestor.lastPathComponent)
            ancestor.deleteLastPathComponent()
        }
    }

    static func validateScopedPath(_ url: URL, under root: URL) throws {
        let resolvedRoot = try canonicalURL(root)
        let path = url.standardizedFileURL
        let possibleRoots = [root.standardizedFileURL, resolvedRoot]
        guard let base = possibleRoots.first(where: { path.path.hasPrefix($0.path + "/") }),
              try canonicalURL(url).path.hasPrefix(resolvedRoot.path + "/") else {
            throw ArchiveError.invalidFolders("مسار الملف خارج فولدر المشروع المسموح: \(path.path). مفيش نقل أو حذف اتنفّذ.")
        }
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        var current = base
        for component in path.path.dropFirst(prefix.count).split(separator: "/") {
            current.appendPathComponent(String(component))
            do {
                let type = try FileManager.default.attributesOfItem(atPath: current.path)[.type] as? FileAttributeType
                guard type != .typeSymbolicLink else {
                    throw ArchiveError.invalidFolders("فيه symlink جوه مسار المشروع: \(current.path). راجع المسار الحقيقي قبل التنفيذ.")
                }
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                // Missing directories will be created only after this validation.
                continue
            }
        }
    }

    static func validateRecordScope(_ record: ArchiveRecord, job: ArchiveJob) throws {
        try validate(job)
        guard record.jobID == nil || record.jobID == job.id else { throw ArchiveError.invalidFolders("سجل الملف مرتبط بمشروع مختلف.") }
        try validateScopedPath(URL(fileURLWithPath: record.sourcePath), under: job.sourceURL)
        try validateArchivePath(URL(fileURLWithPath: record.destinationPath), job: job)
    }

    private static func validateArchivePath(_ url: URL, job: ArchiveJob) throws {
        let root = try canonicalURL(job.destinationURL.appendingPathComponent(job.sourceURL.lastPathComponent)).path + "/"
        guard try canonicalURL(url).path.hasPrefix(root) else { throw ArchiveError.invalidFolders("مسار النسخة خارج أرشيف المشروع.") }
        try validateScopedPath(url, under: job.destinationURL)
    }

    static func scan(_ job: ArchiveJob, strict: Bool = false, referenceDate: Date = Date()) throws -> [ArchiveCandidate] {
        try validate(job)
        let fm = FileManager.default
        let limits = selectionLimits(job, at: referenceDate)
        let excludedExtensions = commaSeparated(job.excludedExtensions).map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        let excludedFolders = Set(commaSeparated(job.excludedFolderNames))
        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey,
            .contentModificationDateKey, .fileSizeKey, .isHiddenKey,
            .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey
        ]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !job.includeHiddenFiles { options.insert(.skipsHiddenFiles) }

        var enumerationError: Error?
        guard let enumerator = fm.enumerator(
            at: job.sourceURL,
            includingPropertiesForKeys: keys,
            options: options,
            errorHandler: { _, error in enumerationError = error; return !strict }
        ) else {
            if strict { throw ArchiveError.invalidFolders("مش قادر أقرأ محتويات فولدر المصدر: \(job.sourcePath)") }
            return []
        }

        var result: [ArchiveCandidate] = []
        for case let url as URL in enumerator {
            if Task.isCancelled { throw ArchiveError.cancelled }
            let values: URLResourceValues?
            if strict { values = try url.resourceValues(forKeys: Set(keys)) }
            else { values = try? url.resourceValues(forKeys: Set(keys)) }

            if values?.isDirectory == true {
                if excludedFolders.contains(url.lastPathComponent) || values?.isSymbolicLink == true || values?.isPackage == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            if !job.includeHiddenFiles, values?.isHidden == true { continue }
            if excludedExtensions.contains(url.pathExtension.lowercased()) { continue }
            if values?.isUbiquitousItem == true,
               values?.ubiquitousItemDownloadingStatus != .current { continue }
            let actual = try snapshot(of: url)
            let modified = actual.modified
            let size = actual.size
            guard matchesAgeAndSize(size: size, modified: modified, limits: limits) else { continue }
            let relative = relativePath(of: url, under: job.sourceURL)
            result.append(ArchiveCandidate(sourceURL: url, relativePath: relative, modifiedAt: modified, size: size, sourceIdentity: actual.identity))
        }
        if strict, let enumerationError { throw enumerationError }
        return result.sorted { $0.modifiedAt < $1.modifiedAt }
    }

    static func checkFreeSpace(for candidates: [ArchiveCandidate], job: ArchiveJob) throws {
        let required = candidates.filter(\.selected).reduce(Int64(0)) { $0 + $1.size }
        // Some external volumes (especially exFAT) report 0 for the URL resource
        // capacity key even when the disk has plenty of room. Use both URL and
        // file-system attributes, ignore invalid zero readings, and keep the most
        // useful positive value macOS gives us.
        if let available = volumeSpace(for: job.destinationURL).available, available < required {
            throw ArchiveError.insufficientSpace(required: required, available: available)
        }
    }

    static func volumeIdentifier(for url: URL) -> String? {
        let values = try? url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey])
        return values?.volumeUUIDString ?? values?.volumeName
    }

    static func dashboard(for job: ArchiveJob, candidates: [ArchiveCandidate]) -> DashboardStats {
        let space = volumeSpace(for: job.destinationURL)
        return DashboardStats(
            archiveTotal: space.total ?? 0,
            archiveAvailable: space.available ?? 0,
            candidateBytes: candidates.filter(\.selected).reduce(0) { $0 + $1.size },
            candidateCount: candidates.filter(\.selected).count
        )
    }

    static func volumeSpace(for url: URL) -> (total: Int64?, available: Int64?) {
        let urlValues = try? url.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ])
        let fileSystemValues = try? FileManager.default.attributesOfFileSystem(forPath: url.path)

        let totals: [Int64?] = [
            urlValues?.volumeTotalCapacity.map(Int64.init),
            (fileSystemValues?[.systemSize] as? NSNumber)?.int64Value
        ]
        let availableValues: [Int64?] = [
            urlValues?.volumeAvailableCapacity.map(Int64.init),
            urlValues?.volumeAvailableCapacityForImportantUsage,
            (fileSystemValues?[.systemFreeSize] as? NSNumber)?.int64Value
        ]
        return (
            totals.compactMap { $0 }.filter { $0 > 0 }.max(),
            availableValues.compactMap { $0 }.filter { $0 > 0 }.max()
        )
    }

    static func archive(_ item: ArchiveCandidate, job: ArchiveJob) throws -> ArchiveOutcome {
        try archive(item, job: job, stage: { _ in })
    }

    static func archive(_ item: ArchiveCandidate, job: ArchiveJob, stage: @Sendable (String) -> Void) throws -> ArchiveOutcome {
        try archive(item, job: job, destinationOverride: nil, temporaryID: UUID(), deferDeletion: false, sample: { _ in }, stage: stage)
    }

    static func archive(_ item: ArchiveCandidate, job: ArchiveJob, destinationOverride: URL?, temporaryID: UUID,
                        deferDeletion: Bool, deferVerification: Bool = false, sample: @Sendable (CopySample) -> Void,
                        stage: @Sendable (String) -> Void) throws -> ArchiveOutcome {
        if Task.isCancelled { throw ArchiveError.cancelled }
        try validate(job)
        let fm = FileManager.default
        try validateScopedPath(item.sourceURL, under: job.sourceURL)
        let before = try snapshot(of: item.sourceURL)
        guard before.size == item.size, before.modified == item.modifiedAt,
              item.sourceIdentity == nil || item.sourceIdentity == before.identity else {
            throw ArchiveError.sourceChanged
        }
        let root = job.destinationURL.appendingPathComponent(job.sourceURL.lastPathComponent, isDirectory: true)
        let requestedDestination = destinationOverride ?? root.appendingPathComponent(item.relativePath)
        try validateArchivePath(requestedDestination, job: job)
        let folder = requestedDestination.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try validateArchivePath(requestedDestination, job: job)

        var finalDestination = requestedDestination
        var alreadyVerified = false
        var verifiedSourceHash: String?
        var metrics = CopyMetrics()
        if fm.fileExists(atPath: requestedDestination.path) {
            stage("بنفحص الملف المكرر")
            let targetAttributes = try fm.attributesOfItem(atPath: requestedDestination.path)
            guard targetAttributes[.type] as? FileAttributeType == .typeRegular else {
                throw ArchiveError.invalidFolders("فيه مجلد أو رابط مكان ملف الأرشيف. راجع المسار؛ الأصل اتساب مكانه.")
            }
            let targetSize = (targetAttributes[.size] as? NSNumber)?.int64Value
            // Different-sized files cannot be duplicates. Replacing a file already
            // classified as different doesn't need to re-read that old archive.
            if targetSize == item.size && item.plannedAction != .replace {
                let sourceHash = try sha256String(of: item.sourceURL)
                let destinationHash = try sha256String(of: requestedDestination)
                verifiedSourceHash = sourceHash
                alreadyVerified = sourceHash == destinationHash
            }
            if !alreadyVerified && job.conflictPolicy == .addNumber && destinationOverride == nil {
                finalDestination = availableURL(for: requestedDestination)
            } else if !alreadyVerified && job.conflictPolicy == .addNumber && destinationOverride != nil {
                throw ArchiveError.invalidFolders("مكان استكمال الملف فيه محتوى مختلف. الأصل اتساب مكانه؛ اعمل Preview جديد بعد مراجعة نسخة الأرشيف.")
            }
        }

        let temp = folder.appendingPathComponent(".ArchivePilot-\(temporaryID.uuidString).partial")
        try validateArchivePath(temp, job: job)
        do {
            if !alreadyVerified {
                // Only clean this entry's own temporary file after a crash/reconnect.
                if fm.fileExists(atPath: temp.path) {
                    guard try fm.attributesOfItem(atPath: temp.path)[.type] as? FileAttributeType == .typeRegular else {
                        throw ArchiveError.invalidFolders("فيه عنصر غير متوقع مكان الملف المؤقت. الأصل اتساب مكانه.")
                    }
                    try fm.removeItem(at: temp)
                }
                stage("جارٍ نسخ الملف")
                let transfer = try OptimizedTransfer.copyAndHash(from: item.sourceURL, to: temp, size: item.size, sample: sample)
                metrics = transfer.metrics
                if Task.isCancelled { throw ArchiveError.cancelled }

                let after = try snapshot(of: item.sourceURL)
                guard before == after else {
                    throw ArchiveError.sourceChanged
                }
                if !deferVerification { stage("بنتأكد من تطابق النسختين — SHA-256") }
                let sourceHash = transfer.digest
                if !deferVerification {
                    guard sourceHash == (try sha256String(of: temp)) else { throw ArchiveError.verificationFailed }
                }
                verifiedSourceHash = sourceHash
                let afterHash = try snapshot(of: item.sourceURL)
                guard before == afterHash else {
                    throw ArchiveError.sourceChanged
                }

                if deferVerification {
                    // Keep replacements private until the batch verification pass.
                } else if fm.fileExists(atPath: finalDestination.path) {
                    try validateArchivePath(finalDestination, job: job)
                    _ = try fm.replaceItemAt(finalDestination, withItemAt: temp, backupItemName: nil, options: [])
                } else {
                    try validateArchivePath(finalDestination, job: job)
                    try fm.moveItem(at: temp, to: finalDestination)
                }
            }

            let latest = try snapshot(of: item.sourceURL)
            try validateScopedPath(item.sourceURL, under: job.sourceURL)
            guard latest == before else {
                throw ArchiveError.sourceChanged
            }
            stage(deferVerification ? "بنحفظ النسخة المؤقتة لمرحلة التحقق" : "بنحفظ النتيجة وننفذ اختيار الأصل")
            var action = alreadyVerified ? "نسخة مطابقة موجودة بالفعل في الأرشيف" : "تم النسخ والتحقق"
            var message = ""
            var deletionError: Error?
            let safeDelayDays = max(0, job.safetyDelayDays)
            let shouldDelayDeletion = !deferVerification && job.deletionPolicy != .manual && (safeDelayDays > 0 || deferDeletion)
            switch (shouldDelayDeletion || deferVerification) ? .manual : job.deletionPolicy {
            case .manual:
                break
            case .trash:
                do {
                    var trashURL: NSURL?
                    try fm.trashItem(at: item.sourceURL, resultingItemURL: &trashURL)
                    action = "تم النقل إلى الأرشيف وسلة المهملات"
                    message = trashURL?.path ?? ""
                } catch {
                    deletionError = error
                    action = "تم النسخ والتحقق، لكن تعذر نقل الأصل إلى سلة المهملات"
                    message = error.localizedDescription
                }
            case .permanent:
                do {
                    try fm.removeItem(at: item.sourceURL)
                    action = "تم النقل والحذف النهائي"
                } catch {
                    deletionError = error
                    action = "تم النسخ والتحقق، لكن تعذر حذف الأصل"
                    message = error.localizedDescription
                }
            }

            var updated = item
            if shouldDelayDeletion {
                updated.status = .pendingDeletion
                action += " — الأصل هيتحذف بعد فترة الأمان"
            } else if alreadyVerified && job.deletionPolicy == .manual {
                updated.status = .identical
            } else {
                updated.status = deletionError != nil || job.deletionPolicy == .manual ? .copied : (job.deletionPolicy == .trash ? .trashed : .deleted)
            }
            updated.message = finalDestination.path
            return ArchiveOutcome(
                candidate: updated,
                record: ArchiveRecord(
                    date: Date(), jobName: job.name, sourcePath: item.sourceURL.path,
                    destinationPath: finalDestination.path, size: item.size,
                    action: deferVerification ? "اتنسخ — مستني تحقق المجموعة كلها" : action, success: !deferVerification && deletionError == nil, message: message,
                    eligibleDeletionDate: shouldDelayDeletion ? Calendar.current.date(byAdding: .day, value: safeDelayDays, to: Date()) : nil,
                    sourceSHA256: verifiedSourceHash,
                    pendingDeletionPolicy: shouldDelayDeletion ? job.deletionPolicy : nil,
                    isPendingDeletion: shouldDelayDeletion ? true : nil,
                    jobID: job.id, sourceIdentity: before.identity,
                    destinationIdentity: try snapshot(of: deferVerification && !alreadyVerified ? temp : finalDestination).identity,
                    destinationModifiedAt: try snapshot(of: deferVerification && !alreadyVerified ? temp : finalDestination).modified,
                    stagedPath: deferVerification && !alreadyVerified ? temp.path : nil,
                    allowsReplacement: job.conflictPolicy == .replace
                ), copyMetrics: metrics
            )
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    static func verifyCopied(_ record: ArchiveRecord, candidate: ArchiveCandidate, job: ArchiveJob) throws -> ArchiveRecord {
        try validateRecordScope(record, job: job)
        guard try canonicalURL(candidate.sourceURL) == canonicalURL(URL(fileURLWithPath: record.sourcePath)) else { throw ArchiveError.sourceChanged }
        let source = try snapshot(of: candidate.sourceURL)
        guard source.size == candidate.size, source.modified == candidate.modifiedAt,
              source.identity == record.sourceIdentity else { throw ArchiveError.sourceChanged }
        let target = URL(fileURLWithPath: record.destinationPath)
        let fm = FileManager.default
        // If the app crashed after the atomic commit, validate the final file.
        let staged = record.stagedPath.map { URL(fileURLWithPath: $0) }
        if let staged {
            try validateArchivePath(staged, job: job)
            guard staged.lastPathComponent == ".ArchivePilot-\(candidate.id.uuidString).partial",
                  try canonicalURL(staged.deletingLastPathComponent()) == canonicalURL(target.deletingLastPathComponent()) else { throw ArchiveError.verificationFailed }
        }
        let input = staged.flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil } ?? target
        guard let digest = record.sourceSHA256, try sha256String(of: input) == digest else { throw ArchiveError.verificationFailed }
        guard try snapshot(of: candidate.sourceURL) == source else { throw ArchiveError.sourceChanged }
        try validateRecordScope(record, job: job)
        if input != target {
            if fm.fileExists(atPath: target.path) {
                guard record.allowsReplacement == true else {
                    throw ArchiveError.invalidFolders("مكان نسخة الأرشيف اتشغل أثناء النقل. مش هنستبدله لأن اختيارك إضافة رقم؛ الأصل والنسخة المؤقتة محفوظين.")
                }
                _ = try fm.replaceItemAt(target, withItemAt: input, backupItemName: nil, options: [])
            } else { try fm.moveItem(at: input, to: target) }
        }
        var result = record
        result.stagedPath = nil
        result.success = true; result.action = "تم النسخ والتحقق — الأصل محفوظ لحين اختيارك"
        result.destinationIdentity = try snapshot(of: target).identity
        result.destinationModifiedAt = try snapshot(of: target).modified
        return result
    }

    static func processPendingDeletion(_ record: ArchiveRecord, job: ArchiveJob, requiredSourceIdentity: String? = nil) throws -> ArchiveRecord {
        guard record.isPendingDeletion == true,
              let expectedHash = record.sourceSHA256,
              record.pendingDeletionPolicy != nil else { return record }
        try validateRecordScope(record, job: job)
        guard record.pendingDeletionPolicy == .trash || record.pendingDeletionPolicy == .permanent else { throw ArchiveError.invalidFolders("طريقة الحذف في السجل غير صالحة؛ الأصل اتساب مكانه.") }
        let fm = FileManager.default
        let source = URL(fileURLWithPath: record.sourcePath)
        let archived = URL(fileURLWithPath: record.destinationPath)
        guard fm.fileExists(atPath: archived.path) else {
            throw ArchiveError.invalidFolders("نسخة الأرشيف مش موجودة، فالأصل هيفضل مكانه.")
        }
        guard fm.fileExists(atPath: source.path) else {
            var result = record
            result.isPendingDeletion = false
            result.action = "الأصل مش موجود؛ اتلغى الحذف المؤجل"
            result.date = Date()
            return result
        }
        let sourceBefore = try snapshot(of: source)
        if let requiredSourceIdentity, sourceBefore.identity != requiredSourceIdentity { throw ArchiveError.sourceChanged }
        let archiveBefore = try snapshot(of: archived)
        guard try sha256String(of: source) == expectedHash,
              try sha256String(of: archived) == expectedHash else {
            throw ArchiveError.sourceNoLongerMatches
        }
        guard try snapshot(of: source) == sourceBefore, try snapshot(of: archived) == archiveBefore else {
            throw ArchiveError.sourceNoLongerMatches
        }
        try validateRecordScope(record, job: job)
        return try applyDeletion(record)
    }

    private static func applyDeletion(_ record: ArchiveRecord) throws -> ArchiveRecord {
        let fm = FileManager.default
        let source = URL(fileURLWithPath: record.sourcePath)
        let policy = record.pendingDeletionPolicy
        var result = record
        if policy == .trash {
            var trashURL: NSURL?
            try fm.trashItem(at: source, resultingItemURL: &trashURL)
            result.message = trashURL?.path ?? ""
            result.action = "خلصت فترة الأمان واتنقل الأصل لسلة المهملات"
        } else if policy == .permanent {
            try fm.removeItem(at: source)
            result.action = "خلصت فترة الأمان واتحذف الأصل نهائيًا"
        }
        result.date = Date()
        result.originalDeletedAt = result.date
        result.isPendingDeletion = false
        result.eligibleDeletionDate = nil
        return result
    }

    static func restore(_ record: ArchiveRecord, job: ArchiveJob) throws {
        try validateRecordScope(record, job: job)
        let fm = FileManager.default
        let archived = URL(fileURLWithPath: record.destinationPath)
        let original = URL(fileURLWithPath: record.sourcePath)
        guard fm.fileExists(atPath: archived.path) else {
            throw ArchiveError.invalidFolders("نسخة الأرشيف لم تعد موجودة.")
        }
        guard !fm.fileExists(atPath: original.path) else {
            throw ArchiveError.invalidFolders("يوجد ملف بالفعل في المسار الأصلي؛ لم يتم الاستبدال.")
        }
        try fm.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try validateRecordScope(record, job: job)
        try fm.copyItem(at: archived, to: original)
        guard try sha256String(of: archived) == sha256String(of: original) else {
            try? fm.removeItem(at: original)
            throw ArchiveError.verificationFailed
        }
    }

    private static func commaSeparated(_ string: String) -> [String] {
        string.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func selectionLimits(_ job: ArchiveJob, at date: Date) -> (cutoff: Date, minimumBytes: Int64) {
        (Calendar.current.date(byAdding: .day, value: -max(0, job.ageDays), to: date) ?? date,
         Int64(max(0, job.minimumSizeMB)) * 1_000_000)
    }

    private static func matchesAgeAndSize(size: Int64, modified: Date, limits: (cutoff: Date, minimumBytes: Int64)) -> Bool {
        modified <= limits.cutoff && size >= limits.minimumBytes
    }

    private static func relativePath(of url: URL, under root: URL) -> String {
        let rootPath = root.standardizedFileURL.path.hasSuffix("/") ? root.standardizedFileURL.path : root.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        return path.hasPrefix(rootPath) ? String(path.dropFirst(rootPath.count)) : url.lastPathComponent
    }

    private static func availableURL(for requested: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: requested.path) else { return requested }
        let folder = requested.deletingLastPathComponent()
        let ext = requested.pathExtension
        let stem = requested.deletingPathExtension().lastPathComponent
        var number = 1
        while true {
            let name = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            let candidate = folder.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }

    static func sha256String(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while try autoreleasepool(invoking: {
            if Task.isCancelled { throw ArchiveError.cancelled }
            guard let data = try handle.read(upToCount: 8 * 1024 * 1024), !data.isEmpty else { return false }
            hasher.update(data: data)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func sessionEntries(for items: [ArchiveCandidate], job: ArchiveJob) -> [SessionEntry] {
        let root = job.destinationURL.appendingPathComponent(job.sourceURL.lastPathComponent)
        return items.map { item in
            let target = root.appendingPathComponent(item.relativePath)
            let chosen = item.plannedAction == .numbered ? availableURL(for: target) : target
            return SessionEntry(candidate: item, destinationPath: chosen.path)
        }
    }

    static func destinationRelativeToVolume(_ job: ArchiveJob) -> String {
        guard let root = try? job.destinationURL.resourceValues(forKeys: [.volumeURLKey]).volume else { return job.destinationPath }
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return job.destinationPath.hasPrefix(base) ? String(job.destinationPath.dropFirst(base.count)) : ""
    }

    static func reconnectedSession(_ original: ArchiveSession) throws -> ArchiveSession {
        var session = original
        let job = session.job
        if FileManager.default.fileExists(atPath: job.destinationPath),
           job.destinationVolumeID.isEmpty || volumeIdentifier(for: job.destinationURL) == job.destinationVolumeID {
            try validate(job)
            return session
        }
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey], options: []) ?? []
        guard !job.destinationVolumeID.isEmpty,
              let volume = volumes.first(where: { volumeIdentifier(for: $0) == job.destinationVolumeID }) else {
            throw ArchiveError.invalidFolders("وصّل نفس الهارد اللي بدأت عليه الأرشفة، وبعدها اضغط استكمال. المشروع محفوظ.")
        }
        let newDestination = volume.appendingPathComponent(session.destinationRelativeToVolume)
        let oldRoot = job.destinationPath.hasSuffix("/") ? job.destinationPath : job.destinationPath + "/"
        session.job.destinationPath = newDestination.path
        for index in session.entries.indices {
            let path = session.entries[index].destinationPath
            guard path.hasPrefix(oldRoot) else { throw ArchiveError.wrongDestinationDisk }
            session.entries[index].destinationPath = newDestination.appendingPathComponent(String(path.dropFirst(oldRoot.count))).path
            if var record = session.entries[index].record {
                record.destinationPath = session.entries[index].destinationPath
                if let staged = record.stagedPath, staged.hasPrefix(oldRoot) {
                    record.stagedPath = newDestination.appendingPathComponent(String(staged.dropFirst(oldRoot.count))).path
                }
                session.entries[index].record = record
            }
        }
        try validate(session.job)
        return session
    }

    static func validateCompletedFiles(_ session: ArchiveSession) throws {
        for entry in session.entries where entry.state == .completed {
            let url = URL(fileURLWithPath: entry.destinationPath)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw ArchiveError.invalidFolders("نسخة مكتملة مش موجودة: \(entry.destinationPath). المشروع وقف للمراجعة؛ مش هنعيد حذف أي أصل.")
            }
            let current = try snapshot(of: url)
            guard current.size == entry.candidate.size else {
                throw ArchiveError.invalidFolders("حجم نسخة مكتملة اتغير: \(entry.destinationPath). راجع الملف قبل الاستكمال.")
            }
            let savedDate = entry.record?.destinationModifiedAt ?? entry.candidate.modifiedAt
            if current.modified != savedDate, let expectedHash = entry.record?.sourceSHA256 {
                guard try sha256String(of: url) == expectedHash else { throw ArchiveError.verificationFailed }
            }
        }
    }

    static func preparePreview(_ items: [ArchiveCandidate], job: ArchiveJob) throws -> [ArchiveCandidate] {
        try items.map { candidate in
            if Task.isCancelled { throw ArchiveError.cancelled }
            var item = candidate
            let target = job.destinationURL.appendingPathComponent(job.sourceURL.lastPathComponent)
                .appendingPathComponent(item.relativePath)
            if FileManager.default.fileExists(atPath: target.path) {
                let targetSize = (try FileManager.default.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value
                if targetSize == item.size, try sha256String(of: item.sourceURL) == sha256String(of: target) {
                    item.plannedAction = .identical
                } else {
                    item.plannedAction = job.conflictPolicy == .replace ? .replace : .numbered
                }
            }
            return item
        }
    }

    static func deleteAuditOriginal(_ item: AuditItem, record: ArchiveRecord, job: ArchiveJob) throws -> ArchiveRecord {
        try validate(job)
        guard item.status == .both, let candidate = item.candidate, let digest = item.sourceSHA256,
              record.sourceSHA256 == digest, record.sourcePath == item.sourcePath, record.destinationPath == item.archivePath,
              record.isPendingDeletion == true else { throw ArchiveError.verificationFailed }
        try validateRecordScope(record, job: job)
        guard try canonicalURL(candidate.sourceURL) == canonicalURL(URL(fileURLWithPath: record.sourcePath)) else { throw ArchiveError.sourceChanged }
        let info = try snapshot(of: candidate.sourceURL)
        let limits = selectionLimits(job, at: Date())
        guard info.size == candidate.size, info.modified == candidate.modifiedAt, info.identity == candidate.sourceIdentity,
              matchesAgeAndSize(size: info.size, modified: info.modified, limits: limits) else { throw ArchiveError.sourceChanged }
        var result = try processPendingDeletion(record, job: job, requiredSourceIdentity: candidate.sourceIdentity)
        if result.isDeleted { result.action = record.pendingDeletionPolicy == .permanent ? "اتحذف الأصل نهائيًا باختيارك من تقرير المراجعة بعد التحقق" : "اتنقل الأصل لسلة المهملات باختيارك من تقرير المراجعة بعد التحقق" }
        return result
    }

    // Read-only reconciliation. Actions are separate, explicit operations.
    static func audit(_ job: ArchiveJob, records: [ArchiveRecord],
                      update: @Sendable (String, Int, Int) -> Void = { _, _, _ in }) throws -> ArchiveAuditReport {
        if Task.isCancelled { throw ArchiveError.cancelled }
        try validate(job)
        let started = Date()
        let root = job.destinationURL.appendingPathComponent(job.sourceURL.lastPathComponent)
        if (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            throw ArchiveError.invalidFolders("فولدر المشروع جوه الأرشيف عبارة عن symlink. راجع مكانه الحقيقي؛ المراجعة مش هتتبع رابط لفولدر مختلف.")
        }
        var skipped = 0
        let excludedFolders = Set(commaSeparated(job.excludedFolderNames))
        let excludedExtensions = Set(commaSeparated(job.excludedExtensions).map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
        func inventory(_ requestedFolder: URL, allowMissing: Bool) throws -> [String: URL] {
            let folder = requestedFolder.resolvingSymlinksInPath().standardizedFileURL
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw ArchiveError.invalidFolders("المسار ده مش فولدر: \(folder.path)") }
            } catch {
                let code = error as NSError
                if allowMissing && code.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(code.code) { return [:] }
                throw error
            }
            var enumerationError: Error?
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .isPackageKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
            var options: FileManager.DirectoryEnumerationOptions = []
            if !job.includeHiddenFiles { options.insert(.skipsHiddenFiles) }
            guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: options,
                errorHandler: { url, error in
                    enumerationError = ArchiveError.invalidFolders("مش قادر أقرأ \(url.path): \(error.localizedDescription). مش هنعرض أعداد ناقصة كأنها نهائية.")
                    return false
                }) else { throw ArchiveError.invalidFolders("مش قادر أقرأ محتويات \(folder.path)") }
            var files: [String: URL] = [:]
            for case let url as URL in walker {
                if Task.isCancelled { throw ArchiveError.cancelled }
                let values = try url.resourceValues(forKeys: keys)
                if values.isDirectory == true && excludedFolders.contains(url.lastPathComponent) {
                    walker.skipDescendants(); skipped += 1; continue
                }
                if values.isSymbolicLink == true || values.isPackage == true || (url.lastPathComponent.hasPrefix(".ArchivePilot-") && url.lastPathComponent.hasSuffix(".partial")) {
                    if values.isDirectory == true { walker.skipDescendants() }
                    skipped += 1; continue
                }
                guard values.isRegularFile == true else { continue }
                if excludedExtensions.contains(url.pathExtension.lowercased()) { skipped += 1; continue }
                if values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus != .current { skipped += 1; continue }
                let normalized = url.resolvingSymlinksInPath().standardizedFileURL
                guard normalized.path.hasPrefix(folder.path + "/") else {
                    throw ArchiveError.invalidFolders("مسار ملف خارج فولدر المراجعة: \(url.path)")
                }
                let relative = String(normalized.path.dropFirst(folder.path.count + 1))
                files[relative] = normalized
                if files.count % 100 == 0 { update("بنجمع الملفات: \(folder.lastPathComponent)", 0, 0) }
            }
            if let enumerationError { throw enumerationError }
            return files
        }
        update("بنجمع ملفات المصدر والأرشيف", 0, 0)
        let eligible = try scan(job, strict: true, referenceDate: started)
        let sourceCandidates = Dictionary(uniqueKeysWithValues: eligible.map { ($0.relativePath, $0) })
        let sources = Dictionary(uniqueKeysWithValues: eligible.map { ($0.relativePath, $0.sourceURL.resolvingSymlinksInPath().standardizedFileURL) })
        let archiveInventory = try inventory(root, allowMissing: true)
        let sourcePrefix = job.sourceURL.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let archivePrefix = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        var owners: [String: String] = [:]
        // The log links numbered copies to their original, not just their names.
        for record in records.sorted(by: { $0.date > $1.date }) where !record.awaitingVerification {
            let source = URL(fileURLWithPath: record.sourcePath).resolvingSymlinksInPath().standardizedFileURL.path
            let target = URL(fileURLWithPath: record.destinationPath).resolvingSymlinksInPath().standardizedFileURL.path
            guard source.hasPrefix(sourcePrefix), target.hasPrefix(archivePrefix) else { continue }
            let relative = String(target.dropFirst(archivePrefix.count))
            if owners[relative] == nil { owners[relative] = String(source.dropFirst(sourcePrefix.count)) }
        }
        var mapped: [String: [String]] = [:]
        for (target, source) in owners { mapped[source, default: []].append(target) }
        let limits = selectionLimits(job, at: started)
        var archives: [String: URL] = [:]
        for (relative, url) in archiveInventory {
            let logical = owners[relative] ?? relative
            let components = logical.split(separator: "/").map(String.init)
            if components.dropLast().contains(where: excludedFolders.contains) || excludedExtensions.contains(URL(fileURLWithPath: logical).pathExtension.lowercased()) { skipped += 1; continue }
            if sources[logical] != nil { archives[relative] = url; continue }
            // An original outside the current rules is not a "gone" original.
            if FileManager.default.fileExists(atPath: job.sourceURL.appendingPathComponent(logical).path) { skipped += 1; continue }
            let info = try snapshot(of: url)
            if matchesAgeAndSize(size: info.size, modified: info.modified, limits: limits) { archives[relative] = url }
            else { skipped += 1 }
        }
        var used: Set<String> = []
        var items: [AuditItem] = []
        var completed = 0
        var lastUpdate: TimeInterval = 0
        for relative in sources.keys.sorted() {
            if Task.isCancelled { throw ArchiveError.cancelled }
            let source = sources[relative]!
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastUpdate >= 0.2 { update(source.path, completed, sources.count); lastUpdate = now }
            let candidates = Array(Set([relative] + (mapped[relative] ?? []))).sorted {
                if $0 == relative { return $1 != relative }; if $1 == relative { return false }; return $0 < $1
            }.filter { archives[$0] != nil && !used.contains($0) && (owners[$0] == nil || owners[$0] == relative) }
            if candidates.isEmpty {
                items.append(AuditItem(relativePath: relative, sourcePath: source.path, status: .sourceOnly, candidate: sourceCandidates[relative]))
            } else {
                do {
                    let before = try snapshot(of: source)
                    guard let candidate = sourceCandidates[relative], before.size == candidate.size,
                          before.modified == candidate.modifiedAt, before.identity == candidate.sourceIdentity else { throw ArchiveError.sourceChanged }
                    let sourceHash = try sha256String(of: source)
                    var matching: String?
                    for targetName in candidates {
                        if Task.isCancelled { throw ArchiveError.cancelled }
                        let target = archives[targetName]!
                        let targetBefore = try snapshot(of: target)
                        var equal = false
                        if targetBefore.size == before.size { equal = try sha256String(of: target) == sourceHash }
                        guard try snapshot(of: target) == targetBefore else { throw ArchiveError.sourceChanged }
                        if equal { matching = targetName; break }
                    }
                    guard try snapshot(of: source) == before else { throw ArchiveError.sourceChanged }
                    let chosen = matching ?? candidates[0]
                    used.insert(chosen)
                    items.append(AuditItem(relativePath: relative, sourcePath: source.path, archivePath: archives[chosen]!.path,
                        status: matching == nil ? .different : .both,
                        detail: matching == nil ? "المسار مرتبط بنسخة أرشيف، لكن المحتوى مش مطابق للأصل الحالي." : "تمت مقارنة المحتوى SHA-256.",
                        candidate: sourceCandidates[relative], sourceSHA256: matching == nil ? nil : sourceHash))
                } catch {
                    if Task.isCancelled { throw ArchiveError.cancelled }
                    for (index, target) in candidates.enumerated() {
                        used.insert(target)
                        items.append(AuditItem(relativePath: relative, sourcePath: index == 0 ? source.path : nil,
                            archivePath: archives[target]!.path, status: .unreadable, detail: error.localizedDescription))
                    }
                }
            }
            completed += 1
        }
        for relative in archives.keys.sorted() where !used.contains(relative) {
            if Task.isCancelled { throw ArchiveError.cancelled }
            items.append(AuditItem(relativePath: relative, archivePath: archives[relative]!.path, status: .archiveOnly,
                detail: "نسخة موجودة في الأرشيف بدون أصل مطابق مرتبط بيها في المراجعة. النسخ القديمة الإضافية بتتحسب كل واحدة لوحدها."))
        }
        // An unplugged disk is an error, never a misleading zero-file result.
        if Task.isCancelled { throw ArchiveError.cancelled }
        try validate(job)
        update("المراجعة خلصت", sources.count, sources.count)
        return ArchiveAuditReport(jobID: job.id, startedAt: started, finishedAt: Date(), sourcePath: job.sourcePath,
            archivePath: root.path, includesHidden: job.includeHiddenFiles, sourceCount: sources.count,
            archiveCount: archives.count, skippedCount: skipped, items: items, criteria: job)
    }

    private struct FileSnapshot: Equatable {
        let size: Int64
        let modified: Date
        let identity: String
    }

    private static func snapshot(of url: URL) throws -> FileSnapshot {
        // URLResourceValues can be cached on an enumerated URL. Always stat again
        // when validating a preview or checking whether a source changed.
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else { throw ArchiveError.sourceChanged }
        var details = stat()
        let status = url.path.withCString { Darwin.lstat($0, &details) }
        guard status == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let identity = "\(details.st_dev):\(details.st_ino):\(details.st_ctimespec.tv_sec):\(details.st_ctimespec.tv_nsec)"
        return FileSnapshot(size: size.int64Value, modified: modified, identity: identity)
    }
}
