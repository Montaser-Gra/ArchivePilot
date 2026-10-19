import Foundation

enum ConflictPolicy: String, Codable, CaseIterable, Identifiable {
    case addNumber
    case replace

    var id: String { rawValue }
    var title: String {
        switch self {
        case .addNumber: return "إضافة رقم للاسم"
        case .replace: return "استبدال الملف الموجود"
        }
    }
}

enum DeletionPolicy: String, Codable, CaseIterable, Identifiable {
    case manual
    case trash
    case permanent

    var id: String { rawValue }
    var title: String {
        switch self {
        case .manual: return "نسخ فقط، والحذف يدوي"
        case .trash: return "نقل الأصل إلى سلة المهملات"
        case .permanent: return "حذف الأصل نهائيًا"
        }
    }
}

enum ScheduleMode: String, Codable, CaseIterable, Identifiable {
    case manual
    case weekly
    case monthly
    case whenDestinationAppears

    var id: String { rawValue }
    var title: String {
        switch self {
        case .manual: return "يدوي"
        case .weekly: return "أسبوعيًا أثناء تشغيل التطبيق"
        case .monthly: return "شهريًا أثناء تشغيل التطبيق"
        case .whenDestinationAppears: return "عند توصيل الهارد أثناء تشغيل التطبيق"
        }
    }
}

struct ArchiveJob: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = ArchiveJob.timestampName()
    var usesAutomaticName = true
    var sourcePath = ""
    var destinationPath = ""
    var destinationVolumeID = ""
    var ageDays = 90
    var minimumSizeMB = 0
    var safetyDelayDays = 7
    var conflictPolicy: ConflictPolicy = .addNumber
    var deletionPolicy: DeletionPolicy = .trash
    var schedule: ScheduleMode = .manual
    var excludedExtensions = "app,photoslibrary,icloud"
    var excludedFolderNames = ".git,node_modules,Library"
    var includeHiddenFiles = false
    var lastRun: Date?

    var sourceURL: URL { URL(fileURLWithPath: sourcePath) }
    var destinationURL: URL { URL(fileURLWithPath: destinationPath) }

    enum CodingKeys: String, CodingKey {
        case id, name, usesAutomaticName, sourcePath, destinationPath, destinationVolumeID, ageDays, minimumSizeMB,
             safetyDelayDays, conflictPolicy, deletionPolicy, schedule, excludedExtensions,
             excludedFolderNames, includeHiddenFiles, lastRun
    }

    init() {}

    static func timestampName(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return "أرشفة \(formatter.string(from: date))"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? "مهمة أرشفة جديدة"
        usesAutomaticName = try values.decodeIfPresent(Bool.self, forKey: .usesAutomaticName) ?? (name == "مهمة أرشفة جديدة")
        sourcePath = try values.decodeIfPresent(String.self, forKey: .sourcePath) ?? ""
        destinationPath = try values.decodeIfPresent(String.self, forKey: .destinationPath) ?? ""
        destinationVolumeID = try values.decodeIfPresent(String.self, forKey: .destinationVolumeID) ?? ""
        ageDays = try values.decodeIfPresent(Int.self, forKey: .ageDays) ?? 90
        minimumSizeMB = try values.decodeIfPresent(Int.self, forKey: .minimumSizeMB) ?? 0
        safetyDelayDays = try values.decodeIfPresent(Int.self, forKey: .safetyDelayDays) ?? 7
        conflictPolicy = try values.decodeIfPresent(ConflictPolicy.self, forKey: .conflictPolicy) ?? .addNumber
        deletionPolicy = try values.decodeIfPresent(DeletionPolicy.self, forKey: .deletionPolicy) ?? .trash
        schedule = try values.decodeIfPresent(ScheduleMode.self, forKey: .schedule) ?? .manual
        excludedExtensions = try values.decodeIfPresent(String.self, forKey: .excludedExtensions) ?? "app,photoslibrary,icloud"
        excludedFolderNames = try values.decodeIfPresent(String.self, forKey: .excludedFolderNames) ?? ".git,node_modules,Library"
        includeHiddenFiles = try values.decodeIfPresent(Bool.self, forKey: .includeHiddenFiles) ?? false
        lastRun = try values.decodeIfPresent(Date.self, forKey: .lastRun)
    }
}

enum CandidateStatus: String, Codable {
    case ready
    case copied
    case pendingDeletion
    case identical
    case trashed
    case deleted
    case skipped
    case failed

    var title: String {
        switch self {
        case .ready: return "جاهز"
        case .copied: return "تم النسخ والتحقق"
        case .pendingDeletion: return "منتظر الحذف"
        case .identical: return "نسخة مطابقة"
        case .trashed: return "الأصل في Trash"
        case .deleted: return "اتحذف الأصل"
        case .skipped: return "تم التخطي"
        case .failed: return "فشل — راجع التفاصيل"
        }
    }
}

enum PlannedAction: String, Codable, CaseIterable, Identifiable {
    case copy = "نسخ جديد"
    case identical = "نسخة مطابقة — بدون نسخ إضافي"
    case numbered = "إضافة رقم للاسم"
    case replace = "استبدال نسخة الأرشيف"
    var id: String { rawValue }
}

struct ArchiveCandidate: Identifiable, Hashable, Codable {
    var id = UUID()
    let sourceURL: URL
    let relativePath: String
    let modifiedAt: Date
    let size: Int64
    var selected = true
    var status: CandidateStatus = .ready
    var message = ""
    var plannedAction: PlannedAction = .copy
    var sourceIdentity: String? = nil

    var sizeText: String { ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
}

struct CopyMetrics: Codable {
    var bytes: Int64 = 0
    var seconds: TimeInterval = 0
    var peakBytesPerSecond: Int64 = 0
    var averageBytesPerSecond: Int64 { seconds > 0 ? Int64(Double(bytes) / seconds) : 0 }
    mutating func add(_ other: CopyMetrics) {
        bytes += other.bytes
        seconds += other.seconds
        peakBytesPerSecond = max(peakBytesPerSecond, other.peakBytesPerSecond)
    }
}

struct CopySample: Sendable {
    let bytes: Int64
    let total: Int64
    let seconds: TimeInterval
    let bytesPerSecond: Int64
}

enum SessionState: String, Codable {
    case running, paused, completed, cancelled
    var title: String {
        switch self {
        case .running: return "شغال"
        case .paused: return "محفوظ للاستكمال"
        case .completed: return "اكتمل"
        case .cancelled: return "اتلغى الباقي"
        }
    }
}

enum SessionEntryState: String, Codable { case waiting, copied, verified, completed }

struct SessionEntry: Identifiable, Codable {
    var id: UUID { candidate.id }
    var candidate: ArchiveCandidate
    var destinationPath: String
    var state: SessionEntryState = .waiting
    var record: ArchiveRecord?
    var error: String?
}

struct ArchiveSession: Identifiable, Codable {
    var id = UUID()
    var job: ArchiveJob
    var startedAt = Date()
    var finishedAt: Date?
    var updatedAt = Date()
    var state: SessionState = .running
    var destinationRelativeToVolume: String
    var entries: [SessionEntry]
    var copyMetrics = CopyMetrics()
    var activeSeconds: TimeInterval = 0
    var lastError: String?
    var awaitingOriginalsDecision: Bool? = nil
    var runName: String { ArchiveJob.timestampName(at: startedAt) }
    var completedCount: Int { entries.filter { $0.state == .completed }.count }
    var isResumable: Bool { state == .paused || state == .running }
    var wallSeconds: TimeInterval { max(0, (finishedAt ?? updatedAt).timeIntervalSince(startedAt)) }
    var remainingBytes: Int64 { entries.filter { $0.state == .waiting }.reduce(0) { $0 + $1.candidate.size } }
}

// Small append-only checkpoint: the full file list is saved once, not after each file.
struct SessionCheckpoint: Codable {
    var state: SessionState
    var finishedAt: Date?
    var updatedAt: Date
    var job: ArchiveJob
    var copyMetrics: CopyMetrics
    var activeSeconds: TimeInterval
    var lastError: String?
    var entry: SessionEntry?
    var awaitingOriginalsDecision: Bool?

    init(session: ArchiveSession, entry: SessionEntry?) {
        state = session.state; finishedAt = session.finishedAt; updatedAt = session.updatedAt
        job = session.job; copyMetrics = session.copyMetrics; activeSeconds = session.activeSeconds
        lastError = session.lastError; self.entry = entry
        awaitingOriginalsDecision = session.awaitingOriginalsDecision
    }
}

struct ArchiveRecord: Identifiable, Codable {
    var id = UUID()
    var date: Date
    var jobName: String
    var sourcePath: String
    var destinationPath: String
    var size: Int64
    var action: String
    var success: Bool
    var message: String
    var eligibleDeletionDate: Date? = nil
    var sourceSHA256: String? = nil
    var pendingDeletionPolicy: DeletionPolicy? = nil
    var isPendingDeletion: Bool? = nil
    var jobID: UUID? = nil
    var sourceIdentity: String? = nil
    var destinationIdentity: String? = nil
    var destinationModifiedAt: Date? = nil
    var sessionID: UUID? = nil
    var originalDeletedAt: Date? = nil
    var stagedPath: String? = nil
    var allowsReplacement: Bool? = nil
    var awaitingVerification: Bool { stagedPath != nil || action == "اتنسخ — مستني تحقق المجموعة كلها" }
    var isDeleted: Bool { originalDeletedAt != nil || (success && (action.contains("اتحذف") || action.contains("الحذف النهائي") || action.contains("لسلة المهملات") || action.contains("وسلة المهملات"))) }
}

enum AuditStatus: String, Codable, CaseIterable, Identifiable {
    case both, archiveOnly, sourceOnly, different, unreadable
    var id: String { rawValue }
    var title: String {
        switch self {
        case .both: return "في الاتنين — متطابق"
        case .archiveOnly: return "في الأرشيف بس"
        case .sourceOnly: return "في المصدر بس"
        case .different: return "محتوى مختلف"
        case .unreadable: return "محتاج مراجعة"
        }
    }
}

struct AuditItem: Identifiable, Codable {
    var id = UUID()
    var relativePath: String
    var sourcePath: String?
    var archivePath: String?
    var status: AuditStatus
    var detail: String = ""
    var candidate: ArchiveCandidate? = nil
    var sourceSHA256: String? = nil
}

struct ArchiveAuditReport: Identifiable, Codable {
    var id = UUID()
    var jobID: UUID
    var startedAt: Date
    var finishedAt: Date
    var sourcePath: String
    var archivePath: String
    var includesHidden: Bool
    var sourceCount: Int
    var archiveCount: Int
    var skippedCount: Int
    var items: [AuditItem]
    var criteria: ArchiveJob? = nil
    var invalidatedAt: Date? = nil
    func matches(_ job: ArchiveJob) -> Bool {
        guard let rules = criteria, invalidatedAt == nil else { return false }
        return rules.id == job.id && rules.sourcePath == job.sourcePath && rules.destinationPath == job.destinationPath &&
            rules.destinationVolumeID == job.destinationVolumeID && rules.ageDays == job.ageDays && rules.minimumSizeMB == job.minimumSizeMB &&
            rules.excludedExtensions == job.excludedExtensions && rules.excludedFolderNames == job.excludedFolderNames && rules.includeHiddenFiles == job.includeHiddenFiles
    }
    var pairedCount: Int { items.filter { $0.sourcePath != nil && $0.archivePath != nil }.count }
    func count(_ status: AuditStatus) -> Int { items.filter { $0.status == status }.count }
}

struct AppIssue: Identifiable {
    let id = UUID()
    var title: String
    var context: String
    var explanation: String
    var suggestion: String
    var details: String
    var permissionRelated = false
}

struct DashboardStats {
    var archiveTotal: Int64 = 0
    var archiveAvailable: Int64 = 0
    var candidateBytes: Int64 = 0
    var candidateCount = 0
}

struct AppSettings: Codable {
    var jobs: [ArchiveJob] = [ArchiveJob()]
    var selectedJobID: UUID?
}
