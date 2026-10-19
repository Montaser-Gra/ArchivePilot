import AppKit
import Foundation
import ServiceManagement
import UserNotifications
import Quartz

@MainActor
final class AppModel: ObservableObject {
    @Published var jobs: [ArchiveJob] = []
    @Published var selectedJobID: UUID? {
        didSet {
            guard oldValue != selectedJobID else { return }
            if let oldValue { previews[oldValue] = candidates }
            candidates = selectedJobID.flatMap { previews[$0] } ?? []
            previewNeedsRefresh = false
            refreshDashboard()
        }
    }
    @Published var candidates: [ArchiveCandidate] = []
    @Published var history: [ArchiveRecord] = []
    @Published var selectedTab = 0
    @Published var showWizard = false
    @Published var wizardStep = 0
    @Published var showReview = false
    @Published var issue: AppIssue?
    @Published var previewNeedsRefresh = false
    @Published var isWorking = false
    @Published var isPaused = false
    @Published var isWaitingAtPause = false
    @Published var supportsPause = false
    @Published var stopRequested = false
    @Published var activeJobID: UUID?
    @Published var activeJobName = ""
    @Published var activeFile = ""
    @Published var activePath = ""
    @Published var activeStage = "جاهز"
    @Published var progress = 0.0
    @Published var completedFiles = 0
    @Published var totalFiles = 0
    @Published var statusText = "جاهز"
    @Published var launchAtLogin = false
    @Published var dashboard = DashboardStats()
    @Published var diskConnected = false
    @Published var diskMatches = true
    @Published var diskName = "اختار فولدر الأرشيف"
    @Published var transferSpeed: Int64 = 0
    @Published var estimatedSecondsRemaining: TimeInterval?
    @Published var searchText = ""
    @Published var fileFilter = "الكل"
    @Published var fileSort = "الأقدم أولًا"
    @Published var historyFilter = "الكل"
    @Published var historySessionFilter: UUID?
    @Published var historyJobFilter = "كل المهام"
    @Published var historySearch = ""
    @Published var scannedJobs: Set<UUID> = []
    @Published var sessions: [ArchiveSession] = []
    @Published var activeSessionID: UUID?
    @Published var currentFileBytes: Int64 = 0
    @Published var currentFileSize: Int64 = 0
    @Published var peakTransferSpeed: Int64 = 0
    @Published var averageCopySpeed: Int64 = 0
    @Published var auditReports: [UUID: ArchiveAuditReport] = [:]

    private var previews: [UUID: [ArchiveCandidate]] = [:]
    private var candidatePositions: [UUID: [UUID: Int]] = [:]
    private var workTask: Task<Void, Never>?
    private var scanWorker: Task<[ArchiveCandidate], Error>?
    private var auditWorker: Task<ArchiveAuditReport, Error>?
    private var volumeObservers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var quickLookController: PreviewController?
    private var quitAfterWork = false
    private var recoveryNeedsReview = false
    private let storage: Storage
    private let testing: Bool

    init(storage: Storage = .shared, testing: Bool = false) {
        self.storage = storage
        self.testing = testing
        if testing { return }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        Task { await load() }
        for event in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            let observer = NSWorkspace.shared.notificationCenter.addObserver(forName: event, object: nil, queue: .main) { [weak self] notification in
                let mounted = notification.name == NSWorkspace.didMountNotification
                Task { @MainActor in
                    self?.refreshDashboard()
                    if mounted {
                        await self?.processDueDeletions()
                        await self?.runScheduledJobs(mounted: true)
                    }
                }
            }
            volumeObservers.append(observer)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshDashboard()
                await self?.processDueDeletions()
                await self?.runScheduledJobs()
            }
        }
    }

    var selectedIndex: Int? { jobs.firstIndex { $0.id == selectedJobID } }
    var selectedJob: ArchiveJob? { selectedIndex.map { jobs[$0] } }
    var selectedTotalSize: Int64 { selectedCandidates.reduce(0) { $0 + $1.size } }
    var selectedCandidates: [ArchiveCandidate] { candidates.filter { $0.selected && $0.status == .ready } }
    var copyBytes: Int64 { selectedCandidates.filter { $0.plannedAction != .identical }.reduce(0) { $0 + $1.size } }
    var pendingRecords: [ArchiveRecord] { history.filter { $0.isPendingDeletion == true } }
    var pendingForJob: [ArchiveRecord] { pendingRecords.filter { recordBelongsToSelectedJob($0) } }
    var canScan: Bool {
        guard let job = selectedJob else { return false }
        return !isWorking && !hasSavedSession(job.id) && !job.sourcePath.isEmpty && diskConnected && diskMatches
    }
    var jobIsLocked: Bool { (isWorking && selectedJobID == activeJobID) || selectedJobID.map(hasSavedSession) == true }
    var savedSessionForJob: ArchiveSession? { sessions.first { $0.job.id == selectedJobID && $0.isResumable } }
    var pausedSession: ArchiveSession? { sessions.first { $0.state == .paused } }
    var currentSession: ArchiveSession? { sessions.first { $0.id == activeSessionID } }
    func hasSavedSession(_ jobID: UUID) -> Bool { sessions.contains { $0.job.id == jobID && $0.isResumable } }

    var visibleCandidates: [ArchiveCandidate] {
        let filtered = candidates.filter { item in
            let searchMatches = searchText.isEmpty || item.relativePath.localizedCaseInsensitiveContains(searchText)
            let matches: Bool
            switch fileFilter {
            case "جاهز": matches = item.status == .ready
            case "مطابق": matches = item.plannedAction == .identical
            case "فشل": matches = item.status == .failed
            case "فيديو": matches = ["mov", "mp4", "mkv", "avi", "m4v"].contains(item.sourceURL.pathExtension.lowercased())
            case "صور": matches = ["jpg", "jpeg", "png", "heic", "tiff", "psd", "raw"].contains(item.sourceURL.pathExtension.lowercased())
            case "منتظر الحذف": matches = item.status == .pendingDeletion
            default: matches = true
            }
            return searchMatches && matches
        }
        return filtered.sorted { lhs, rhs in
            switch fileSort {
            case "الأكبر أولًا": return lhs.size > rhs.size
            case "الأحدث أولًا": return lhs.modifiedAt > rhs.modifiedAt
            case "الاسم": return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
            default: return lhs.modifiedAt < rhs.modifiedAt
            }
        }
    }

    var visibleHistory: [ArchiveRecord] {
        history.filter { record in
            let jobMatches = (historyJobFilter == "كل المهام" || record.jobName == historyJobFilter) && (historySessionFilter == nil || record.sessionID == historySessionFilter || sessions.first(where: { $0.id == historySessionFilter })?.entries.contains(where: { $0.record?.id == record.id }) == true)
            let searchMatches = historySearch.isEmpty || record.sourcePath.localizedCaseInsensitiveContains(historySearch) || record.action.localizedCaseInsensitiveContains(historySearch)
            let stateMatches: Bool
            switch historyFilter {
            case "منتظر الحذف": stateMatches = record.isPendingDeletion == true
            case "الملفات المحذوفة": stateMatches = record.isDeleted
            case "فشل": stateMatches = !record.success && !record.awaitingVerification
            case "نجاح": stateMatches = record.success && record.isPendingDeletion != true
            default: stateMatches = true
            }
            return jobMatches && searchMatches && stateMatches
        }.sorted { $0.date > $1.date }
    }

    func load() async {
        recoveryNeedsReview = false
        let settings: AppSettings
        do { settings = try await storage.loadSettings() }
        catch {
            recoveryNeedsReview = true
            showError(error, context: "قراءة إعدادات ArchivePilot — الملف الأصلي ما اتغيّرش")
            issue?.suggestion = "راجع صلاحيات ومساحة قرص الماك وملف الإعدادات قبل فتح التطبيق تاني. ما تستبدلش الملف الأصلي بإعدادات جديدة."
            return
        }
        jobs = settings.jobs.isEmpty ? [ArchiveJob()] : settings.jobs
        selectedJobID = jobs.first(where: { $0.id == settings.selectedJobID })?.id ?? jobs.first?.id
        history = await storage.loadHistory()
        auditReports = await storage.loadAuditReports()
        do {
            sessions = try await storage.loadSessions()
            for index in sessions.indices where sessions[index].state == .running {
                sessions[index].state = .paused
                sessions[index].lastError = "التطبيق اتقفل قبل اكتمال المشروع. هنتحقق من الملف اللي ماكملش عند الاستكمال."
                try await storage.checkpoint(sessions[index])
            }
            for session in sessions.reversed() where session.isResumable {
                if !jobs.contains(where: { $0.id == session.job.id }) { jobs.append(session.job) }
                setCandidates(session.entries.map(\.candidate), for: session.job.id)
            }
            activeSessionID = sessions.first(where: \.isResumable)?.id
            if activeSessionID != nil { statusText = "فيه مشروع أرشفة محفوظ — وصّل الهارد واضغط استكمال" }
            else if sessions.contains(where: { $0.awaitingOriginalsDecision == true }) {
                selectedTab = 3; statusText = "فيه تشغيل خلص ومستني اختيارك بخصوص الأصول"
            }
            let warnings = await storage.sessionRecoveryWarnings()
            if !warnings.isEmpty {
                recoveryNeedsReview = true
                issue = AppIssue(title: "فيه ملفات حفظ محتاجة مراجعة", context: "استرجاع مشاريع الأرشفة",
                    explanation: "المشروعات السليمة اتحملت. ملفات الحفظ اللي فيها مشكلة اتسابت زي ما هي، والتشغيل والحذف التلقائي متوقفين لحد حل المشكلة.",
                    suggestion: "تقدر تراجع المشروعات السليمة يدويًا. راجع الملفات الموجودة في التفاصيل وأعد فتح التطبيق بعد إصلاحها؛ ما تمسحش ملفات الحفظ علشان تختفي الرسالة.", details: warnings.joined(separator: "\n"))
            }
        } catch { recoveryNeedsReview = true; showError(error, context: "قراءة مشاريع الأرشفة المحفوظة") }
        refreshDashboard()
        if selectedJob?.sourcePath.isEmpty == true || selectedJob?.destinationPath.isEmpty == true {
            showWizard = true
        }
        // Do not begin an automatic deletion behind a first-time setup screen.
        if !showWizard { await processDueDeletions() }
    }

    func save() {
        let settings = AppSettings(jobs: jobs, selectedJobID: selectedJobID)
        Task {
            do { try await storage.saveSettings(settings) }
            catch {
                showError(error, context: "حفظ إعدادات ArchivePilot — التغييرات ما اتحفظتش")
                issue?.suggestion = "راجع مساحة وصلاحيات قرص الماك. الإعدادات اللي ظاهرة ممكن تكون لسه في الذاكرة بس؛ حل المشكلة واحفظ التعديل تاني."
            }
        }
    }

    func addJob() {
        guard !isWorking else { return }
        let job = ArchiveJob()
        jobs.append(job)
        selectedJobID = job.id
        wizardStep = 0
        showWizard = true
        save()
    }

    func deleteSelectedJob() {
        guard !isWorking, let job = selectedJob, !hasSavedSession(job.id), let index = selectedIndex else { return }
        let pending = pendingForJob
        let alert = NSAlert()
        alert.messageText = "تمسح مهمة «\(job.name)»؟"
        alert.informativeText = pending.isEmpty
            ? "إعدادات المهمة بس هتتمسح. الملفات والأرشيف هيفضلوا مكانهم."
            : "فيه \(pending.count) ملف منتظر الحذف في المهمة دي. مسح المهمة هيلغي الحذف المؤجل بتاعهم ويسيب الأصول مكانها."
        alert.addButton(withTitle: "مسح المهمة وإلغاء حذفها المؤجل")
        alert.addButton(withTitle: "رجوع")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        beginWork("إلغاء الحذف المؤجل للمهمة المحذوفة", job: nil)
        Task {
            do {
                for record in pending { try await cancelPendingRecord(record) }
                var remainingJobs = jobs
                remainingJobs.remove(at: index)
                if remainingJobs.isEmpty { remainingJobs.append(ArchiveJob()) }
                try await storage.saveSettings(AppSettings(jobs: remainingJobs, selectedJobID: remainingJobs.first?.id))
                jobs = remainingJobs
                previews[job.id] = nil
                candidatePositions[job.id] = nil
                selectedJobID = jobs.first?.id
                statusText = "اتمسحت إعدادات المهمة واتلغى حذفها المؤجل"
            } catch {
                showError(error, context: "حفظ إلغاء الحذف — المهمة ما اتمسحتش")
                statusText = "إلغاء الحذف ما اتحفظش بالكامل — راجع المشكلة قبل قفل التطبيق"
            }
            history = await storage.loadHistory()
            finishWork()
        }
    }

    func updateSelected(_ change: (inout ArchiveJob) -> Void) {
        guard !jobIsLocked, let index = selectedIndex else { return }
        let hadPreview = !candidates.isEmpty
        let oldName = jobs[index].name
        change(&jobs[index])
        if jobs[index].name != oldName { jobs[index].usesAutomaticName = false }
        candidates = []
        previews[jobs[index].id] = nil
        candidatePositions[jobs[index].id] = nil
        scannedJobs.remove(jobs[index].id)
        previewNeedsRefresh = previewNeedsRefresh || hadPreview
        save()
        refreshDashboard()
    }

    func chooseFolder(source: Bool) {
        guard !jobIsLocked else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = !source
        panel.prompt = source ? "اختيار المصدر" : "اختيار الأرشيف"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        updateSelected { job in
            if source { job.sourcePath = url.path }
            else {
                job.destinationPath = url.path
                job.destinationVolumeID = ArchiveEngine.volumeIdentifier(for: url) ?? ""
            }
        }
    }

    func finishWizard() {
        guard let job = selectedJob else { return }
        do { try ArchiveEngine.validate(job) }
        catch { showError(error, context: "إعداد المهمة"); return }
        showWizard = false
        wizardStep = 0
        selectedTab = 0
        save()
        scan()
    }

    func requestNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func scan(automatic: Bool = false) {
        guard !isWorking, let job = selectedJob, !hasSavedSession(job.id) else { return }
        beginWork("جارٍ فحص الملفات", job: job)
        selectedTab = 0
        let pendingPaths = Set(pendingRecords.map(\.sourcePath))
        let worker = Task.detached { [self] in
            let found = try ArchiveEngine.scan(job)
            Task { @MainActor [self] in activeStage = "بنفحص الأسماء المتكررة ومحتواها" }
            return try ArchiveEngine.preparePreview(found.filter { !pendingPaths.contains($0.sourceURL.path) }, job: job)
        }
        scanWorker = worker
        workTask = Task {
            do {
                let prepared = try await worker.value
                if !stopRequested {
                    setCandidates(prepared, for: job.id)
                    scannedJobs.insert(job.id)
                    previewNeedsRefresh = false
                    statusText = prepared.isEmpty ? "الفحص خلص — مفيش ملفات مطابقة" : "الفحص خلص — \(prepared.count) ملف جاهزين للمراجعة"
                    if let index = jobs.firstIndex(where: { $0.id == job.id }) {
                        jobs[index].lastRun = Date()
                        save()
                    }
                } else { statusText = "تم إيقاف الفحص" }
                let shouldRun = automatic && !stopRequested && !prepared.isEmpty && job.deletionPolicy != .manual
                finishWork()
                if shouldRun { archive(items: prepared, job: job) }
            } catch {
                if !stopRequested { showError(error, context: "فحص \(job.sourcePath)") }
                statusText = "الفحص ماكملش"
                finishWork()
            }
        }
    }

    func archiveSelected() {
        guard !isWorking, let job = selectedJob, !selectedCandidates.isEmpty else { return }
        showReview = false
        archive(items: selectedCandidates, job: job)
    }

    private func archive(items: [ArchiveCandidate], job: ArchiveJob) {
        guard !isWorking, !hasSavedSession(job.id) else { return }
        var identifiedJob = job
        let startedAt = Date()
        if identifiedJob.destinationVolumeID.isEmpty { identifiedJob.destinationVolumeID = ArchiveEngine.volumeIdentifier(for: job.destinationURL) ?? "" }
        let session = ArchiveSession(job: identifiedJob, startedAt: startedAt, destinationRelativeToVolume: ArchiveEngine.destinationRelativeToVolume(identifiedJob),
                                     entries: ArchiveEngine.sessionEntries(for: items, job: identifiedJob))
        runSession(session, isNew: true)
    }

    func resumeSession(_ id: UUID) {
        guard !isWorking, let session = sessions.first(where: { $0.id == id && $0.isResumable }) else { return }
        do {
            let reconnected = try ArchiveEngine.reconnectedSession(session)
            selectedJobID = session.job.id
            if let index = jobs.firstIndex(where: { $0.id == session.job.id }) {
                jobs[index].destinationPath = reconnected.job.destinationPath
                jobs[index].destinationVolumeID = reconnected.job.destinationVolumeID
                save()
            }
            runSession(reconnected, isNew: false)
        }
        catch { showError(error, context: "استكمال مشروع \(session.job.name)") }
    }

    func sessionIsConnected(_ session: ArchiveSession) -> Bool { (try? ArchiveEngine.reconnectedSession(session)) != nil }

    func cancelSession(_ id: UUID) {
        guard !isWorking, var session = sessions.first(where: { $0.id == id && $0.isResumable }),
              confirm(title: "تلغي باقي المشروع؟", message: "الملفات اللي خلصت ونسخ الأرشيف هيفضلوا. الملفات الباقية مش هنتعامل معاها. الحذف المؤجل السابق مستقل وبيظهر في السجل.", action: "إلغاء الباقي") else { return }
        beginWork("بنحفظ إلغاء باقي المشروع", job: session.job)
        Task {
            do {
                for index in session.entries.indices where session.entries[index].state != .completed {
                    if var record = session.entries[index].record, record.isPendingDeletion == true {
                        record.isPendingDeletion = false; record.eligibleDeletionDate = nil
                        record.action = "اتلغى باقي المشروع — الأصل هيفضل مكانه"
                        try await storage.appendDurably([record])
                        session.entries[index].record = record
                        session.entries[index].candidate.status = .copied
                        try await storage.checkpoint(session, entry: session.entries[index])
                    }
                }
                session.state = .cancelled; session.finishedAt = Date(); session.updatedAt = Date()
                try await storage.checkpoint(session); publishSession(session)
                history = await storage.loadHistory()
                statusText = "اتلغى باقي المشروع من غير مسح الملفات"
            }
            catch { showError(error, context: "حفظ إلغاء المشروع") }
            finishWork()
        }
    }

    private func publishSession(_ session: ArchiveSession) {
        if let index = sessions.firstIndex(where: { $0.id == session.id }) { sessions[index] = session }
        else { sessions.insert(session, at: 0) }
    }

    private func runSession(_ saved: ArchiveSession, isNew: Bool) {
        guard !isWorking else { return }
        beginWork("بنراجع المشروع المحفوظ والهارد", job: saved.job)
        supportsPause = true; activeSessionID = saved.id
        totalFiles = saved.entries.count; completedFiles = saved.completedCount
        progress = Double(completedFiles) / Double(max(1, totalFiles))
        peakTransferSpeed = saved.copyMetrics.peakBytesPerSecond
        averageCopySpeed = saved.copyMetrics.averageBytesPerSecond
        workTask = Task {
            var session = saved
            // Initialized once, then advanced at exactly the durable entry boundaries.
            var copiedCount = saved.entries.filter { $0.state != .waiting }.count
            var verifiedCount = saved.completedCount
            var remainingCopyBytes = saved.remainingBytes
            var baseSaved = !isNew
            let segmentStart = ProcessInfo.processInfo.systemUptime
            let previousActive = session.activeSeconds
            do {
                if isNew { try await storage.createSession(session); baseSaved = true }
                try ArchiveEngine.validate(session.job)
                if !isNew {
                    let snapshot = session
                    activeStage = "بنراجع وجود الملفات اللي خلصت قبل كده"
                    try await Task.detached { try ArchiveEngine.validateCompletedFiles(snapshot) }.value
                }
                session.state = .running; session.lastError = nil; session.updatedAt = Date()
                try await storage.checkpoint(session)
                publishSession(session)
                setCandidates(session.entries.map(\.candidate), for: session.job.id)
                // Rebase restored records if the same disk has a different mount path.
                if !isNew {
                    let records = session.entries.compactMap(\.record)
                    if !records.isEmpty { try await storage.appendDurably(records) }
                }
                let remaining = session.entries.filter { $0.state == .waiting }.map(\.candidate)
                try ArchiveEngine.checkFreeSpace(for: remaining.filter { $0.plannedAction != .identical }, job: session.job)
                // Pass 1: copy the entire batch. No originals are eligible for deletion.
                for index in session.entries.indices where session.entries[index].state == .waiting {
                    if isPaused || stopRequested { break }
                    var entry = session.entries[index]
                    let item = entry.candidate
                    activeFile = item.sourceURL.lastPathComponent; activePath = item.sourceURL.path
                    activeStage = "جارٍ تجهيز الملف"; currentFileBytes = 0; currentFileSize = item.size
                    transferSpeed = 0
                    if entry.state == .waiting {
                        let job = session.job
                        let target = URL(fileURLWithPath: entry.destinationPath)
                        let previousMetrics = session.copyMetrics
                        let bytesRemaining = remainingCopyBytes
                        let copiedPrefix = copiedCount
                        let outcome = try await Task.detached { [self] in
                            try ArchiveEngine.archive(item, job: job, destinationOverride: target, temporaryID: item.id, deferDeletion: true, deferVerification: true,
                                sample: { sample in
                                    Task { @MainActor [self] in
                                        guard activeSessionID == saved.id && activePath == item.sourceURL.path && isWorking else { return }
                                        currentFileBytes = sample.bytes; transferSpeed = sample.bytesPerSecond
                                        let seconds = previousMetrics.seconds + sample.seconds
                                        averageCopySpeed = seconds > 0 ? Int64(Double(previousMetrics.bytes + sample.bytes) / seconds) : 0
                                        peakTransferSpeed = max(peakTransferSpeed, sample.bytesPerSecond)
                                        estimatedSecondsRemaining = averageCopySpeed > 0 ? Double(max(0, bytesRemaining - sample.bytes)) / Double(averageCopySpeed) : nil
                                        // Byte progress covers the copy; the file is only complete after verification.
                                        let fraction = sample.total > 0 ? min(1, Double(sample.bytes) / Double(sample.total)) : 0
                                        progress = (Double(copiedPrefix) + fraction) / Double(max(1, totalFiles)) * 0.75
                                    }
                                }, stage: { stage in Task { @MainActor [self] in
                                    activeStage = stage
                                    if stage != "جارٍ نسخ الملف" { transferSpeed = 0 }
                                } })
                        }.value
                        entry.candidate = outcome.candidate; entry.record = outcome.record
                        entry.record?.sessionID = session.id
                        entry.candidate.status = .copied
                        entry.state = .copied; entry.error = nil
                        session.copyMetrics.add(outcome.copyMetrics)
                        session.entries[index] = entry
                        session.updatedAt = Date()
                        session.activeSeconds = previousActive + ProcessInfo.processInfo.systemUptime - segmentStart
                        // This durable checkpoint happens BEFORE any original can be deleted.
                        try await storage.checkpoint(session, entry: entry)
                        try await storage.appendDurably([entry.record!])
                        copiedCount += 1
                        remainingCopyBytes -= item.size
                    }
                    session.entries[index] = entry
                    session.activeSeconds = previousActive + ProcessInfo.processInfo.systemUptime - segmentStart
                    session.updatedAt = Date()
                    try await storage.checkpoint(session, entry: entry)
                    publishSession(session)
                    updateCandidate(entry.candidate, for: session.job.id)
                    completedFiles = verifiedCount
                    progress = Double(copiedCount) / Double(max(1, totalFiles)) * 0.75
                    transferSpeed = 0
                    averageCopySpeed = session.copyMetrics.averageBytesPerSecond
                    peakTransferSpeed = session.copyMetrics.peakBytesPerSecond
                    estimatedSecondsRemaining = averageCopySpeed > 0 ? Double(remainingCopyBytes) / Double(averageCopySpeed) : nil
                }
                // Pass 2 only starts once every file has been copied successfully.
                if copiedCount == session.entries.count {
                    estimatedSecondsRemaining = nil; transferSpeed = 0
                    for index in session.entries.indices where session.entries[index].state != .completed {
                        if isPaused || stopRequested { break }
                        var entry = session.entries[index]
                        activeFile = entry.candidate.sourceURL.lastPathComponent
                        activePath = entry.candidate.sourceURL.path
                        activeStage = "النسخ خلص — بنتحقق من ملفات المجموعة SHA-256"
                        guard let record = entry.record else { throw ArchiveError.verificationFailed }
                        let candidate = entry.candidate
                        let job = session.job
                        var verified = try await Task.detached { try ArchiveEngine.verifyCopied(record, candidate: candidate, job: job) }.value
                        // Legacy checkpoints may contain scheduled deletion. A resumed
                        // batch must also wait for the explicit end-of-batch decision.
                        verified.isPendingDeletion = false; verified.eligibleDeletionDate = nil
                        verified.sessionID = session.id
                        entry.record = verified; entry.state = .completed; entry.candidate.status = .copied
                        session.entries[index] = entry; session.updatedAt = Date()
                        try await storage.checkpoint(session, entry: entry)
                        try await storage.appendDurably([verified])
                        verifiedCount += 1
                        publishSession(session); updateCandidate(entry.candidate, for: session.job.id)
                        completedFiles = verifiedCount
                        progress = 0.75 + 0.25 * Double(completedFiles) / Double(max(1, totalFiles))
                    }
                }
                session.activeSeconds = previousActive + ProcessInfo.processInfo.systemUptime - segmentStart
                session.updatedAt = Date()
                if verifiedCount == session.entries.count {
                    session.state = .completed; session.finishedAt = Date()
                    session.awaitingOriginalsDecision = true
                    selectedTab = 3
                    statusText = "النسخ والتحقق خلصوا — اختار من المشروع تسيب الأصول ولا تحذفها دلوقتي"
                } else {
                    session.state = .paused
                    statusText = "المشروع اتحفظ — تقدر تعمل Eject للهارد وتقفل التطبيق"
                }
                try await storage.checkpoint(session)
                publishSession(session)
                if let index = jobs.firstIndex(where: { $0.id == session.job.id }) {
                    jobs[index].lastRun = Date(); jobs[index].destinationPath = session.job.destinationPath
                    jobs[index].destinationVolumeID = session.job.destinationVolumeID; save()
                }
                notify(title: "ArchivePilot — \(session.job.name)", body: statusText)
            } catch {
                if !baseSaved {
                    showError(error, context: "حفظ المشروع على الماك قبل بدء النسخ")
                    statusText = "النسخ مابدأش لأن حفظ المشروع فشل"
                    finishWork()
                    return
                }
                session.state = .paused; session.updatedAt = Date()
                session.activeSeconds = previousActive + ProcessInfo.processInfo.systemUptime - segmentStart
                session.lastError = error.localizedDescription
                session.copyMetrics.peakBytesPerSecond = max(session.copyMetrics.peakBytesPerSecond, peakTransferSpeed)
                do {
                    try await storage.checkpoint(session)
                    publishSession(session)
                } catch {
                    // Keep the last durable checkpoint. Never claim that a failed save succeeded.
                    issue = AppIssue(title: "حفظ المشروع محتاج مراجعة", context: session.job.name,
                        explanation: error.localizedDescription, suggestion: "ما تبدأش حذف يدوي. راجع مساحة وصلاحيات قرص الماك وأعد فتح المشروع.", details: "آخر Checkpoint ناجح لسه محفوظ على الماك.")
                }
                if issue == nil { showError(error, context: "المشروع محفوظ عند آخر ملف مكتمل: \(activePath)") }
                statusText = "المشروع وقف للمراجعة — تقدر تستكمله بعد حل المشكلة"
            }
            history = await storage.loadHistory()
            finishWork()
        }
    }

    func toggleSelection(_ id: UUID) {
        guard !jobIsLocked, let index = candidates.firstIndex(where: { $0.id == id }),
              [.ready, .copied, .identical].contains(candidates[index].status) else { return }
        candidates[index].selected.toggle()
    }

    func selectVisible(_ selected: Bool) {
        guard !jobIsLocked else { return }
        let ids = Set(visibleCandidates.map(\.id))
        for index in candidates.indices where ids.contains(candidates[index].id) && [.ready, .copied, .identical].contains(candidates[index].status) {
            candidates[index].selected = selected
        }
    }

    func stop() { stopRequested = true; isPaused = false; scanWorker?.cancel(); auditWorker?.cancel() }
    func togglePause() { guard supportsPause && !stopRequested else { return }; isPaused.toggle() }

    func restore(_ record: ArchiveRecord) {
        guard !isWorking else { return }
        beginWork("جارٍ استرجاع الملف", job: selectedJob)
        activeFile = URL(fileURLWithPath: record.sourcePath).lastPathComponent
        activePath = record.destinationPath
        workTask = Task {
            do {
                let job = try jobForRecord(record)
                try await Task.detached { try ArchiveEngine.restore(record, job: job) }.value
                let restored = ArchiveRecord(date: Date(), jobName: record.jobName, sourcePath: record.sourcePath,
                    destinationPath: record.destinationPath, size: record.size, action: "تم الاسترجاع إلى المسار الأصلي",
                    success: true, message: "", jobID: record.jobID)
                try await storage.append([restored])
                statusText = "تم الاسترجاع — نسخة الأرشيف لسه موجودة"
            } catch { showError(error, context: "استرجاع \(record.sourcePath)"); statusText = "الاسترجاع ماكملش" }
            history = await storage.loadHistory()
            finishWork()
        }
    }

    func auditProject(_ jobID: UUID) {
        guard !isWorking, let job = jobs.first(where: { $0.id == jobID }) else { return }
        selectedTab = 3
        beginWork("مراجعة يدوية — قراءة بس، من غير نقل أو حذف", job: job)
        activeSessionID = nil
        workTask = Task {
            let records = await storage.loadHistory() + sessions.flatMap { $0.entries.compactMap(\.record) }
            let worker = Task.detached { [self] in
                try ArchiveEngine.audit(job, records: records) { path, done, total in
                    Task { @MainActor [self] in
                        guard isWorking && activeJobID == jobID else { return }
                        activeStage = "مراجعة يدوية — مقارنة الملفات"
                        activePath = path; activeFile = URL(fileURLWithPath: path).lastPathComponent
                        completedFiles = done; totalFiles = total
                        progress = total > 0 ? Double(done) / Double(total) : 0
                    }
                }
            }
            auditWorker = worker
            if stopRequested { worker.cancel() }
            do {
                let report = try await worker.value
                if stopRequested { statusText = "المراجعة اتلغت — التقرير القديم زي ما هو" }
                else {
                    try await storage.saveAuditReport(report)
                    auditReports[jobID] = report
                    statusText = "المراجعة خلصت: \(report.pairedCount) في الاتنين، \(report.count(.archiveOnly)) في الأرشيف بس، \(report.count(.sourceOnly)) في المصدر بس"
                    if report.count(.different) + report.count(.unreadable) > 0 { statusText += " — فيه حالات محتاجة مراجعة" }
                }
            } catch {
                if stopRequested { statusText = "المراجعة اتلغت — من غير تغيير أي ملفات" }
                else { showError(error, context: "المراجعة اليدوية: \(job.sourcePath) ↔ \(job.destinationPath)"); statusText = "المراجعة ماكملتش — التقرير السابق مش نتيجة جديدة" }
            }
            auditWorker = nil
            finishWork()
        }
    }

    private func actionReport(_ reportID: UUID) -> (ArchiveAuditReport, ArchiveJob)? {
        guard !isWorking, let report = auditReports.values.first(where: { $0.id == reportID }),
              let job = jobs.first(where: { $0.id == report.jobID }), !hasSavedSession(job.id) else { return nil }
        guard report.matches(job) else {
            showError(ArchiveError.invalidFolders("اعمل مراجعة جديدة بنفس شروط المشروع قبل تنفيذ أي إجراء من التقرير."), context: "تقرير المراجعة قديم أو شروطه اتغيّرت")
            return nil
        }
        return (report, job)
    }

    private func invalidateAudit(_ jobID: UUID) async throws {
        guard var report = auditReports[jobID] else { return }
        report.invalidatedAt = Date()
        try await storage.saveAuditReport(report)
        auditReports[jobID] = report
    }

    func archiveFromAudit(_ reportID: UUID, itemIDs: Set<UUID>) {
        guard let (report, job) = actionReport(reportID) else { return }
        let selected = report.items.filter { itemIDs.contains($0.id) && $0.status == .sourceOnly && $0.candidate != nil }
        guard !selected.isEmpty else { return }
        selectedJobID = job.id
        beginWork("بنراجع ملفات المصدر المختارة قبل الأرشفة", job: job)
        activeSessionID = nil
        workTask = Task {
            do {
                let worker = Task.detached {
                    let current = try ArchiveEngine.scan(job, strict: true)
                    let byPath = Dictionary(uniqueKeysWithValues: current.map { ($0.relativePath, $0) })
                    let matched = try selected.map { item -> ArchiveCandidate in
                        guard let previous = item.candidate, let candidate = byPath[item.relativePath],
                              candidate.size == previous.size, candidate.modifiedAt == previous.modifiedAt,
                              candidate.sourceIdentity == previous.sourceIdentity else { throw ArchiveError.sourceChanged }
                        return candidate
                    }
                    return try ArchiveEngine.preparePreview(matched, job: job)
                }
                scanWorker = worker
                let items = try await worker.value
                if stopRequested { statusText = "اتلغى تجهيز الأرشفة — الملفات زي ما هي"; finishWork(); return }
                let pendingPaths = Set(pendingRecords.map { URL(fileURLWithPath: $0.sourcePath).resolvingSymlinksInPath().standardizedFileURL.path })
                guard !items.contains(where: { pendingPaths.contains($0.sourceURL.resolvingSymlinksInPath().standardizedFileURL.path) }) else {
                    throw ArchiveError.invalidFolders("فيه ملف من اختيارك له حذف مؤجل بالفعل. راجع السجل أو الغِ حذفه المؤجل قبل أرشفته تاني.")
                }
                try await invalidateAudit(job.id)
                setCandidates(items, for: job.id); scannedJobs.insert(job.id)
                previewNeedsRefresh = false; selectedTab = 0
                statusText = "\(items.count) ملف من التقرير جاهزين لمراجعة الأرشفة"
                finishWork(); showReview = true
            } catch {
                if stopRequested { statusText = "اتلغى تجهيز الأرشفة — من غير تغيير الملفات" }
                else { showError(error, context: "تجهيز الأرشفة من التقرير — اعمل مراجعة جديدة لو الملفات اتغيّرت") }
                finishWork()
            }
        }
    }

    func deleteFromAudit(_ reportID: UUID, itemIDs: Set<UUID>, requireConfirmation: Bool = true) {
        guard let (report, job) = actionReport(reportID) else { return }
        let selected = report.items.filter { itemIDs.contains($0.id) && $0.status == .both && $0.candidate != nil && $0.sourceSHA256 != nil && $0.sourcePath != nil && $0.archivePath != nil }
        guard !selected.isEmpty else { return }
        let permanent = job.deletionPolicy == .permanent
        guard !requireConfirmation || confirm(title: "حذف \(selected.count) أصل متطابق من التقرير؟", message: permanent ? "إعداد المشروع حذف نهائي، مش Trash. هنراجع الشروط وSHA-256 تاني قبل كل حذف؛ المختلف أو المتغير مش هيتحذف. بيانات الملفات هتفضل في السجل." : "هنراجع الشروط وSHA-256 تاني، وبعدها ننقل الأصول المتطابقة فقط إلى Trash. نسخ الأرشيف وبيانات السجل هيفضلوا.", action: permanent ? "حذف نهائي للأصول" : "نقل الأصول إلى Trash") else { return }
        selectedJobID = job.id
        beginWork("بنتحقق قبل حذف الأصول المتطابقة من التقرير", job: job)
        activeSessionID = nil; totalFiles = selected.count
        workTask = Task {
            do {
                try await invalidateAudit(job.id)
                history = await storage.loadHistory()
                for item in selected {
                    if stopRequested { break }
                    activeFile = item.relativePath; activePath = item.sourcePath ?? ""
                    let source = item.sourcePath!, target = item.archivePath!
                    var record = history.first(where: {
                        ($0.jobID == nil || $0.jobID == job.id) &&
                        URL(fileURLWithPath: $0.sourcePath).resolvingSymlinksInPath().standardizedFileURL.path == source &&
                        URL(fileURLWithPath: $0.destinationPath).resolvingSymlinksInPath().standardizedFileURL.path == target &&
                        $0.sourceSHA256 == item.sourceSHA256 && !$0.isDeleted
                    }) ?? ArchiveRecord(date: Date(), jobName: job.name, sourcePath: source, destinationPath: target,
                        size: item.candidate!.size, action: "طلب حذف أصل متطابق من تقرير المراجعة", success: true, message: "", jobID: job.id)
                    record.sourcePath = source; record.destinationPath = target
                    record.sourceSHA256 = item.sourceSHA256; record.sourceIdentity = item.candidate?.sourceIdentity
                    record.isPendingDeletion = true; record.eligibleDeletionDate = nil
                    record.pendingDeletionPolicy = permanent ? .permanent : .trash
                    try await storage.appendDurably([record])
                    let result: ArchiveRecord
                    do {
                        let pending = record
                        result = try await Task.detached { try ArchiveEngine.deleteAuditOriginal(item, record: pending, job: job) }.value
                    } catch {
                        var failed = record; failed.isPendingDeletion = false; failed.success = false
                        failed.action = "حذف التقرير ما اتنفّذش — الأصل محتاج مراجعة"; failed.message = error.localizedDescription
                        try await storage.appendDurably([failed]); try await updateSessionRecord(failed)
                        showError(error, context: "حذف الأصل من التقرير: \(source)")
                        completedFiles += 1; progress = Double(completedFiles) / Double(max(1, totalFiles)); continue
                    }
                    // Keep a successful deletion result even if saving it fails.
                    try await storage.appendDurably([result]); try await updateSessionRecord(result)
                    reconcileCandidate(result, status: permanent ? .deleted : .trashed)
                    completedFiles += 1; progress = Double(completedFiles) / Double(max(1, totalFiles))
                }
                history = await storage.loadHistory()
                statusText = "خلصت معالجة أصول التقرير — راجع السجل واعمل مراجعة جديدة للأعداد"
            } catch { showError(error, context: "حفظ أو تنفيذ إجراءات تقرير المراجعة — راجع السجل قبل تكرار الحذف") }
            finishWork()
        }
    }

    func rerunProject(_ jobID: UUID) {
        guard !isWorking, !hasSavedSession(jobID), jobs.contains(where: { $0.id == jobID }) else { return }
        selectedJobID = jobID; selectedTab = 0
        scan()
    }

    func resolveOriginals(_ id: UUID, choice: String) {
        guard !isWorking, var session = sessions.first(where: { $0.id == id && $0.state == .completed }) else { return }
        let permanent = session.job.deletionPolicy == .permanent
        if choice == "now" && !confirm(title: "حذف أصول التشغيل كله دلوقتي؟", message: permanent ? "ده حذف نهائي مش Trash. هنراجع النسختين تاني قبل حذف كل أصل، وبياناته هتفضل في السجل." : "هنراجع النسختين تاني وننقل الأصول إلى Trash. بيانات الملفات هتفضل في السجل.", action: permanent ? "حذف نهائي" : "نقل إلى Trash") { return }
        beginWork("بنحفظ اختيار الأصول", job: session.job)
        Task {
            var pending: [ArchiveRecord] = []
            do {
                for index in session.entries.indices {
                    guard var record = history.first(where: { $0.id == session.entries[index].record?.id }) ?? session.entries[index].record,
                          record.success, !record.isDeleted else { continue }
                    record.sessionID = session.id
                    record.isPendingDeletion = choice != "keep"
                    record.pendingDeletionPolicy = session.job.deletionPolicy == .permanent ? .permanent : .trash
                    record.eligibleDeletionDate = choice == "delay" ? Calendar.current.date(byAdding: .day, value: max(0, session.job.safetyDelayDays), to: Date()) : nil
                    record.action = choice == "keep" ? "الأصل محفوظ باختيارك — النسخ والتحقق مكتملين" : choice == "now" ? "مستني تنفيذ الحذف الفوري بعد التحقق" : "تم التحقق — الأصل منتظر فترة الأمان"
                    session.entries[index].record = record
                    session.entries[index].candidate.status = choice == "keep" ? .copied : .pendingDeletion
                    try await storage.checkpoint(session, entry: session.entries[index])
                    try await storage.appendDurably([record])
                    if record.isPendingDeletion == true { pending.append(record) }
                }
                session.awaitingOriginalsDecision = false; session.updatedAt = Date()
                try await storage.checkpoint(session); publishSession(session)
                setCandidates(session.entries.map(\.candidate), for: session.job.id)
                history = await storage.loadHistory()
                statusText = "اختيار الأصول اتحفظ — السجل وبيانات التشغيل محفوظين"
                finishWork()
                if choice == "now" { deletePendingNow(pending, requireConfirmation: false) }
            } catch { showError(error, context: "حفظ اختيار الأصول"); finishWork() }
        }
    }

    func cancelPending(_ records: [ArchiveRecord], requireConfirmation: Bool = true) {
        guard !isWorking, !records.isEmpty,
              (!requireConfirmation || confirm(title: "تلغي الحذف المؤجل لـ \(records.count) ملف؟", message: "الأصول ونسخ الأرشيف هيفضلوا مكانهم.", action: "إلغاء الحذف المؤجل")) else { return }
        beginWork("بنلغي الحذف المؤجل", job: selectedJob)
        Task {
            do {
                for record in records { try await cancelPendingRecord(record) }
                statusText = "اتلغى الحذف المؤجل — الأصول هتفضل مكانها"
            } catch {
                showError(error, context: "إلغاء الحذف المؤجل ما اتحفظش")
                statusText = "إلغاء الحذف ما اكتملش — راجع المشكلة؛ الملفات الباقية لسه منتظرة الحذف"
            }
            history = await storage.loadHistory()
            finishWork()
        }
    }

    private func cancelPendingRecord(_ record: ArchiveRecord) async throws {
        var updated = record
        updated.isPendingDeletion = false
        updated.eligibleDeletionDate = nil
        updated.action = "اتلغى الحذف المؤجل — الأصل هيفضل مكانه"
        try await storage.update(updated)
        try await updateSessionRecord(updated)
        reconcileCandidate(record, status: .copied)
    }

    func deletePendingNow(_ records: [ArchiveRecord], requireConfirmation: Bool = true) {
        guard !isWorking, !records.isEmpty else { return }
        let permanent = records.contains { $0.pendingDeletionPolicy == .permanent }
        guard !requireConfirmation || confirm(title: "تنفذ الحذف لـ \(records.count) ملف دلوقتي؟",
            message: permanent ? "فيه ملفات إعدادها حذف نهائي. هنقارن النسختين الأول؛ الحذف النهائي مش بيروح Trash." : "هنقارن النسختين الأول، وبعدها ننقل الأصول إلى Trash.", action: permanent ? "تنفيذ الحذف النهائي" : "نقل إلى Trash") else { return }
        beginWork("بنتأكد من الملفات قبل الحذف", job: selectedJob)
        totalFiles = records.count
        workTask = Task {
            for record in records {
                if stopRequested { break }
                activeFile = URL(fileURLWithPath: record.sourcePath).lastPathComponent
                activePath = record.sourcePath
                await processPending(record)
                completedFiles += 1
                progress = Double(completedFiles) / Double(max(1, totalFiles))
            }
            history = await storage.loadHistory()
            statusText = "خلصت مراجعة الحذف المؤجل"
            finishWork()
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            launchAtLogin = enabled
        } catch { showError(error, context: "التشغيل مع تسجيل الدخول") }
    }

    func revealInFinder(_ path: String) {
        guard !path.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func quickLook(_ url: URL) {
        quickLookController = PreviewController(url: url)
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = quickLookController
        panel.makeKeyAndOrderFront(nil)
    }

    func refreshDashboard() {
        guard let job = selectedJob else { return }
        dashboard = ArchiveEngine.dashboard(for: job, candidates: candidates)
        diskConnected = !job.destinationPath.isEmpty && FileManager.default.fileExists(atPath: job.destinationPath)
        let actual = ArchiveEngine.volumeIdentifier(for: job.destinationURL)
        diskMatches = job.destinationVolumeID.isEmpty || actual == job.destinationVolumeID
        diskName = (try? job.destinationURL.resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? job.destinationURL.lastPathComponent
    }

    func nextRunText(_ job: ArchiveJob) -> String {
        switch job.schedule {
        case .manual: return "التشغيل الجاي: بإيدك"
        case .whenDestinationAppears: return "التشغيل الجاي: لما الهارد يتوصل"
        case .weekly, .monthly:
            let days = job.schedule == .weekly ? 7 : 30
            guard let last = job.lastRun else { return "التشغيل الجاي: عند أول فرصة والهارد متوصل" }
            let next = last.addingTimeInterval(Double(days) * 86_400)
            return next <= Date() ? "التشغيل الجاي: مستحق، أول ما الهارد يكون متاح" : "التشغيل الجاي: \(next.formatted(date: .abbreviated, time: .shortened))"
        }
    }

    func recordBelongsToSelectedJob(_ record: ArchiveRecord) -> Bool {
        guard let job = selectedJob else { return false }
        if let id = record.jobID { return id == job.id }
        return record.jobName == job.name && record.sourcePath.hasPrefix(job.sourcePath + "/")
    }

    func showRecordError(_ record: ArchiveRecord) {
        issue = AppIssue(title: "العملية دي ماكملتش", context: record.sourcePath,
            explanation: record.message, suggestion: "راجع اتصال الهارد والصلاحيات، وبعدها اعمل Preview جديد.", details: record.action)
    }

    func showError(_ error: Error, context: String) {
        let ns = error as NSError
        var title = "العملية ماكملتش"
        var suggestion = "راجع اتصال الهارد والمسار، وبعدها حاول تاني."
        var permission = false
        if let archiveError = error as? ArchiveError {
            switch archiveError {
            case .insufficientSpace: title = "المساحة مش كفاية"; suggestion = "اختار ملفات أقل، أو فولدر أرشيف على هارد فيه مساحة أكبر."
            case .wrongDestinationDisk: title = "ده هارد مختلف"; suggestion = "وصّل الهارد الأصلي، أو اختار فولدر الأرشيف من جديد لو عايز تغيّر الهارد."
            case .sourceChanged, .sourceNoLongerMatches: title = "الملف اتغيّر"; suggestion = "الأصل اتساب مكانه. اقفل البرنامج اللي بيعدل الملف واعمل Preview جديد."
            case .verificationFailed: title = "النسخة محتاجة مراجعة"; suggestion = "الأصل اتساب مكانه. راجع اتصال الهارد وجرّب النسخ مرة تانية."
            default: break
            }
        } else if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileWriteOutOfSpaceError: title = "الهارد امتلأ"; suggestion = "فضّي مساحة أو اختار هارد أكبر، وبعدها اعمل Preview جديد."
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
                title = "محتاج صلاحية للملفات"; permission = true
                suggestion = "افتح Privacy & Security وراجع Files and Folders للتطبيق، وبعدها حاول تاني."
            case NSFileNoSuchFileError: title = "المسار مش موجود"; suggestion = "وصّل الهارد أو اختار مكان الملف من جديد."
            default: break
            }
        }
        issue = AppIssue(title: title, context: context, explanation: error.localizedDescription,
            suggestion: suggestion, details: "Domain: \(ns.domain)\nCode: \(ns.code)\n\(ns.userInfo)", permissionRelated: permission)
    }

    func retryIssue() {
        issue = nil
        if canScan { scan() }
    }

    func requestQuit() {
        if isWorking {
            let alert = NSAlert()
            alert.messageText = "فيه عملية شغالة دلوقتي"
            alert.informativeText = "اختار «إنهاء بعد الملف الحالي»، واستنى العملية تقف بأمان. بعد كده تقدر تقفل التطبيق."
            alert.addButton(withTitle: "كمّل الشغل")
            alert.addButton(withTitle: "إنهاء بعد الملف الحالي")
            if alert.runModal() == .alertSecondButtonReturn { quitAfterWork = true; stop() }
        } else { NSApp.terminate(nil) }
    }

    private func beginWork(_ stage: String, job: ArchiveJob?) {
        isWorking = true; isPaused = false; isWaitingAtPause = false; supportsPause = false; stopRequested = false
        activeJobID = job?.id; activeJobName = job?.name ?? "ArchivePilot"
        activeFile = ""; activePath = ""; activeStage = stage; statusText = stage
        progress = 0; totalFiles = 0; completedFiles = 0; transferSpeed = 0; estimatedSecondsRemaining = nil
        currentFileBytes = 0; currentFileSize = 0; peakTransferSpeed = 0; averageCopySpeed = 0
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Archiving and verifying files")
    }

    private func finishWork() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil; isWorking = false; isPaused = false; isWaitingAtPause = false; supportsPause = false; workTask = nil; scanWorker = nil
        activeStage = statusText
        refreshDashboard()
        if quitAfterWork { NSApp.terminate(nil) }
    }

    private func setCandidates(_ items: [ArchiveCandidate], for jobID: UUID) {
        previews[jobID] = items
        candidatePositions[jobID] = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset) })
        if selectedJobID == jobID { candidates = items }
    }

    private func updateCandidate(_ item: ArchiveCandidate, for jobID: UUID) {
        guard let index = candidatePositions[jobID]?[item.id] else { return }
        if selectedJobID == jobID {
            guard candidates.indices.contains(index), candidates[index].id == item.id else { return }
            candidates[index] = item
            // Switching jobs saves the current visible array into previews.
        } else if let count = previews[jobID]?.count, index < count, previews[jobID]?[index].id == item.id {
            previews[jobID]?[index] = item
        }
    }

    private func processDueDeletions() async {
        guard !recoveryNeedsReview, !isWorking, !showWizard, !showReview, issue == nil, NSApp?.modalWindow == nil else { return }
        history = await storage.loadHistory()
        let heldRecordIDs = Set(sessions.filter(\.isResumable).flatMap { $0.entries.compactMap { $0.record?.id } })
        let due = pendingRecords.filter { !heldRecordIDs.contains($0.id) && ($0.eligibleDeletionDate ?? .distantFuture) <= Date() && FileManager.default.fileExists(atPath: $0.destinationPath) }
        guard !due.isEmpty else { return }
        beginWork("جارٍ مراجعة الحذف المؤجل", job: nil)
        totalFiles = due.count
        for record in due {
            if stopRequested { break }
            activeFile = URL(fileURLWithPath: record.sourcePath).lastPathComponent
            activePath = record.sourcePath
            await processPending(record)
            completedFiles += 1
            progress = Double(completedFiles) / Double(totalFiles)
        }
        history = await storage.loadHistory()
        statusText = "خلصت مراجعة الحذف المؤجل"
        finishWork()
    }

    private func jobForRecord(_ record: ArchiveRecord) throws -> ArchiveJob {
        let currentJobs = jobs.filter { record.jobID == $0.id || (record.jobID == nil && record.jobName == $0.name) }
        let namedSessionJobs = sessions.filter { $0.id == record.sessionID }.map(\.job)
        for job in currentJobs + namedSessionJobs {
            if (try? ArchiveEngine.validateRecordScope(record, job: job)) != nil { return job }
        }
        // Only legacy records without a usable project/session link need a file-list search.
        for session in sessions where session.entries.contains(where: { $0.record?.id == record.id }) {
            if (try? ArchiveEngine.validateRecordScope(record, job: session.job)) != nil { return session.job }
        }
        throw ArchiveError.invalidFolders("مسارات السجل أو هوية الهارد مش مطابقة لمشروع معروف. مفيش حذف أو استرجاع اتنفّذ؛ راجع المشروع والهارد.")
    }

    private func processPending(_ record: ArchiveRecord) async {
        let updated: ArchiveRecord
        do {
            let job = try jobForRecord(record)
            updated = try await Task.detached { try ArchiveEngine.processPendingDeletion(record, job: job) }.value
        } catch {
            var failed = record
            failed.isPendingDeletion = false; failed.success = false
            failed.action = "اتلغى الحذف المؤجل لحماية الأصل"
            failed.message = error.localizedDescription
            do {
                try await storage.update(failed)
                try await updateSessionRecord(failed)
            } catch {
                showError(error, context: "حفظ نتيجة وقف الحذف — ما تعتبرش الطلب اتلغى قبل نجاح الحفظ")
                return
            }
            reconcileCandidate(record, status: .failed, message: error.localizedDescription)
            showError(error, context: "الحذف المؤجل: \(record.sourcePath)")
            return
        }
        do {
            try await storage.appendDurably([updated])
            try await updateSessionRecord(updated)
        } catch {
            // Never replace a successful deletion audit with a claim that the
            // original was protected just because persisting its result failed.
            showError(error, context: "حفظ نتيجة الحذف: \(record.sourcePath). راجع السجل؛ عملية التعامل مع الأصل اتنفذت بالفعل.")
        }
        let status: CandidateStatus = updated.action.contains("مش موجود") ? .skipped : (record.pendingDeletionPolicy == .trash ? .trashed : .deleted)
        reconcileCandidate(record, status: status)
    }

    private func updateSessionRecord(_ record: ArchiveRecord) async throws {
        for position in sessions.indices {
            guard let index = sessions[position].entries.firstIndex(where: { $0.record?.id == record.id }) else { continue }
            var session = sessions[position]
            session.entries[index].record = record
            if record.isDeleted { session.entries[index].candidate.status = record.pendingDeletionPolicy == .permanent ? .deleted : .trashed }
            if session.awaitingOriginalsDecision == true && session.entries.allSatisfy({ $0.record?.isDeleted == true }) { session.awaitingOriginalsDecision = false }
            try await storage.checkpoint(session, entry: session.entries[index])
            publishSession(session)
        }
    }

    private func reconcileCandidate(_ record: ArchiveRecord, status: CandidateStatus, message: String? = nil) {
        func updated(_ items: [ArchiveCandidate]) -> [ArchiveCandidate] {
            items.map { item in
                guard item.sourceURL.resolvingSymlinksInPath().standardizedFileURL.path == URL(fileURLWithPath: record.sourcePath).resolvingSymlinksInPath().standardizedFileURL.path else { return item }
                var result = item
                result.status = status
                if let message { result.message = message }
                return result
            }
        }
        for key in Array(previews.keys) { previews[key] = updated(previews[key] ?? []) }
        candidates = updated(candidates)
    }

    private func runScheduledJobs(mounted: Bool = false) async {
        guard !recoveryNeedsReview, !isWorking, !showWizard, !showReview, issue == nil, NSApp?.modalWindow == nil else { return }
        let job = jobs.first { job in
            guard !hasSavedSession(job.id) else { return false }
            guard FileManager.default.fileExists(atPath: job.destinationPath) else { return false }
            if !job.destinationVolumeID.isEmpty && ArchiveEngine.volumeIdentifier(for: job.destinationURL) != job.destinationVolumeID { return false }
            if job.schedule == .whenDestinationAppears { return mounted }
            let days = job.schedule == .weekly ? 7.0 : job.schedule == .monthly ? 30.0 : Double.infinity
            return Date().timeIntervalSince(job.lastRun ?? .distantPast) >= days * 86_400
        }
        guard let job else { return }
        selectedJobID = job.id
        scan(automatic: true)
    }

    private func notify(title: String, body: String) {
        guard !testing else { return }
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body; content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private func confirm(title: String, message: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title; alert.informativeText = message; alert.alertStyle = .warning
        alert.addButton(withTitle: action); alert.addButton(withTitle: "رجوع")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

final class PreviewController: NSObject, QLPreviewPanelDataSource {
    let url: URL
    init(url: URL) { self.url = url }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { url as NSURL }
}
