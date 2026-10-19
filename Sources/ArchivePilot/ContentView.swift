import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            NavigationSplitView {
                List(selection: $model.selectedJobID) {
                    Section("مهامك") {
                        ForEach(model.jobs) { job in
                            VStack(alignment: .leading, spacing: 5) {
                                Label(job.name, systemImage: model.activeJobID == job.id && model.isWorking ? "arrow.triangle.2.circlepath" : "archivebox")
                                    .fontWeight(.medium)
                                Text(job.sourcePath.isEmpty ? "لسه محتاجة إعداد" : job.sourceURL.lastPathComponent)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 5).tag(job.id)
                            .help("افتح مهمة \(job.name) وتابع إعداداتها وملفاتها.")
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    HStack {
                        Button { model.addJob() } label: { Label("مهمة جديدة", systemImage: "plus") }
                            .disabled(model.isWorking)
                            .help("ابدأ إعداد مهمة جديدة خطوة بخطوة.")
                        Spacer()
                        Button { model.deleteSelectedJob() } label: { Image(systemName: "trash") }
                            .disabled(model.isWorking || model.jobIsLocked)
                            .help("مسح إعدادات المهمة وإلغاء الحذف المؤجل بتاعها. هنسألك قبل التنفيذ.")
                    }.buttonStyle(.borderless).padding(12)
                }
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
            } detail: {
                VStack(spacing: 0) {
                    jobHeader
                    Picker("القسم", selection: $model.selectedTab) {
                        Label("الملفات والأرشفة", systemImage: "doc.on.doc").tag(0)
                        Label("الإعدادات", systemImage: "slider.horizontal.3").tag(1)
                        Label("السجل والحذف المؤجل", systemImage: "clock").tag(2)
                        Label("مشاريع الأرشفة", systemImage: "tray.full").tag(3)
                    }
                    .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 20).padding(.bottom, 14)
                    .help("غيّر القسم براحتك؛ متابعة العملية هتفضل ظاهرة تحت.")
                    Divider()
                    Group {
                        switch model.selectedTab {
                        case 1: JobSettingsView()
                        case 2: HistoryView()
                        case 3: SessionsView()
                        default: ArchiveFilesView()
                        }
                    }
                }
                .navigationTitle("ArchivePilot")
            }
            Divider()
            ArchiveActivityBar()
        }
        .sheet(item: presentedSheet) { sheet in
            Group {
                switch sheet {
                case .setup: SetupWizard()
                case .review: ReviewSheet()
                case .error(let issue): ErrorSheet(issue: issue)
                }
            }.environmentObject(model)
        }
        .onChange(of: model.selectedJobID) { _, _ in model.refreshDashboard(); model.save() }
    }

    private var presentedSheet: Binding<PresentedSheet?> {
        Binding(get: {
            if let issue = model.issue { return .error(issue) }
            if model.showWizard { return .setup }
            if model.showReview { return .review }
            return nil
        }, set: { value in
            guard value == nil else { return }
            if model.issue != nil { model.issue = nil }
            else if model.showWizard { model.showWizard = false }
            else { model.showReview = false }
        })
    }

    private var jobHeader: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.selectedJob?.name ?? "مهام الأرشفة").font(.title2).fontWeight(.bold)
                if let job = model.selectedJob {
                    HStack(spacing: 14) {
                        Label(diskStatus, systemImage: model.diskConnected && model.diskMatches ? "externaldrive.badge.checkmark" : "externaldrive.badge.exclamationmark")
                            .foregroundStyle(model.diskConnected && model.diskMatches ? Color.green : Color.orange)
                            .help("بنتأكد إن الهارد متوصل وهو نفس الهارد المحفوظ للمهمة.")
                        Text(job.lastRun.map { "آخر تشغيل: \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "لسه مفيش تشغيل سابق")
                            .foregroundStyle(.secondary)
                    }.font(.caption)
                    Text(model.nextRunText(job)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let job = model.selectedJob, !job.sourcePath.isEmpty, !job.destinationPath.isEmpty {
                Button("مراجعة الملفات", systemImage: "checkmark.magnifyingglass") { model.auditProject(job.id) }
                    .disabled(model.isWorking)
                    .help("يعرض عدد الملفات في الاتنين، في الأرشيف بس، وفي المصدر بس. مقارنة قراءة فقط، من غير نسخ أو حذف.")
            }
            if model.selectedJob?.sourcePath.isEmpty == true || model.selectedJob?.destinationPath.isEmpty == true {
                Button("كمّل إعداد المهمة") { model.wizardStep = 0; model.showWizard = true }
                    .buttonStyle(.borderedProminent).help("اختار المصدر والهارد وباقي الإعدادات خطوة بخطوة.")
            }
        }.padding(20)
    }

    private var diskStatus: String {
        guard model.selectedJob?.destinationPath.isEmpty == false else { return "اختار الهارد الأول" }
        if !model.diskConnected { return "الهارد أو فولدر الأرشيف مش متاح" }
        if !model.diskMatches { return "الهارد مختلف — راجع الإعدادات" }
        return "\(model.diskName) متصل"
    }
}

private enum PresentedSheet: Identifiable {
    case setup, review, error(AppIssue)
    var id: String {
        switch self {
        case .setup: return "setup"
        case .review: return "review"
        case .error(let issue): return issue.id.uuidString
        }
    }
}

struct ArchiveActivityBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.isWorking {
                HStack(spacing: 12) {
                    if model.isWaitingAtPause { Image(systemName: "pause.circle.fill").foregroundStyle(.orange) }
                    else { ProgressView().controlSize(.small) }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(model.activeJobName).fontWeight(.semibold)
                            Text("•").foregroundStyle(.tertiary)
                            Text(stage).foregroundStyle(model.isPaused ? .orange : .secondary)
                        }
                        if !model.activeFile.isEmpty {
                            Text(model.activeFile).lineLimit(1).truncationMode(.middle)
                                .environment(\.layoutDirection, .leftToRight)
                                .help(model.activePath)
                        }
                    }
                    Spacer(minLength: 10)
                    if model.totalFiles > 0 {
                        Text("\(model.completedFiles) من \(model.totalFiles) ملف").monospacedDigit().font(.callout)
                    }
                    if model.supportsPause {
                        Button(model.isPaused ? "جارٍ حفظ المشروع…" : "Pause وحفظ") { model.togglePause() }
                            .disabled(model.stopRequested || model.isPaused)
                            .help("بيكمل الملف الحالي ويتحقق منه ويحفظ المشروع. استنى تأكيد الحفظ، وبعدها اعمل Eject للهارد واقفل براحتك.")
                    }
                    Button("إنهاء بعد الملف الحالي") { model.stop() }
                        .disabled(model.stopRequested)
                        .help("يكمل الملف اللي شغال عليه ويحفظ نتيجته، وبعدها يوقف باقي المهمة.")
                }
                if model.totalFiles > 0 {
                    ProgressView(value: model.progress).tint(model.isPaused ? .orange : .accentColor)
                        .help("التقدم محسوب بعدد الملفات اللي خلصت بكل مراحلها، بما فيها التحقق.")
                }
                HStack {
                    Text(model.currentFileSize > 0 ? "نسخ الملف: \(formatBytes(model.currentFileBytes)) من \(formatBytes(model.currentFileSize))" : "تقدر تتنقل بين القوائم وتفضل متابع الشغل هنا.")
                    Spacer()
                    if model.transferSpeed > 0 {
                        Text("نسخ حالي: \(formatBytes(model.transferSpeed))/s")
                            .help("سرعة النسخ المقاسة أثناء نقل البيانات. التحقق مرحلة منفصلة.")
                    } else if model.totalFiles > 0 {
                        Text(model.activeStage.contains("SHA") ? "جارٍ التحقق — الكتابة خلصت" : "في انتظار قياس النسخ")
                    }
                    if model.averageCopySpeed > 0 { Text("• متوسط النسخ: \(formatBytes(model.averageCopySpeed))/s") }
                    if let seconds = model.estimatedSecondsRemaining {
                        Text("• نسخ متبقّي ≈ \(durationText(seconds)) + وقت التحقق")
                    }
                }.font(.caption).foregroundStyle(.secondary)
            } else if let session = model.pausedSession {
                HStack {
                    Label("المشروع محفوظ — تقدر تعمل Eject وتقفل التطبيق", systemImage: "pause.circle.fill").foregroundStyle(.orange)
                    Spacer()
                    Text("\(session.completedCount) من \(session.entries.count) ملف").font(.caption)
                    Button("عرض المشروع") { model.selectedTab = 3 }
                        .help("افتح إحصائيات المشروع واختيارات استكماله.")
                    Button(model.sessionIsConnected(session) ? "استكمال" : "وصّل نفس الهارد للاستكمال") { model.resumeSession(session.id) }
                        .disabled(!model.sessionIsConnected(session)).buttonStyle(.borderedProminent)
                        .help("يراجع الهوية ويكمل الملفات اللي لسه ماخلصتش، من غير إعادة الملفات المكتملة.")
                }
            } else {
                HStack {
                    Label(model.statusText, systemImage: "checkmark.shield")
                    Spacer()
                    Text("نسخ ← تحقق ← تطبيق اختيار الأصل").foregroundStyle(.secondary)
                }.font(.callout)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("متابعة الأرشفة")
    }

    private var stage: String {
        if model.stopRequested { return "هنقف بعد الملف الحالي" }
        if model.isWaitingAtPause { return "متوقف مؤقتًا — اضغط استكمال لما تكون جاهز" }
        if model.isPaused { return "هنحفظ المشروع بعد الملف الحالي — ماتشيلش الهارد لسه" }
        return model.activeStage
    }
}

func formatBytes(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

func durationText(_ seconds: TimeInterval) -> String {
    if seconds < 60 { return "أقل من دقيقة" }
    if seconds < 3600 { return "\(Int(seconds / 60)) دقيقة" }
    return "\(Int(seconds / 3600)) ساعة و\(Int(seconds.truncatingRemainder(dividingBy: 3600) / 60)) دقيقة"
}

struct StatusBadge: View {
    let status: CandidateStatus
    var color: Color {
        switch status {
        case .failed: return .red
        case .pendingDeletion: return .orange
        case .ready: return .blue
        default: return .green
        }
    }
    var body: some View {
        Text(status.title).font(.caption).fontWeight(.medium)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .foregroundStyle(color).background(color.opacity(0.1), in: Capsule())
            .help(status.title)
    }
}

struct MetricCard: View {
    let title: String
    let value: String
    let icon: String
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        .help("\(title): \(value)")
    }
}
