import SwiftUI

struct ArchiveFilesView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if let session = model.savedSessionForJob, !model.isWorking {
                SavedSessionBanner(session: session).padding([.horizontal, .top], 18)
            }
            HStack(spacing: 12) {
                MetricCard(title: "ملفات جاهزة ومختارة", value: "\(model.selectedCandidates.count)", icon: "checklist")
                MetricCard(title: "حجم النسخ المتوقع", value: formatBytes(model.copyBytes), icon: "arrow.down.doc")
                MetricCard(title: "المتاح على الهارد", value: model.diskConnected && model.dashboard.archiveAvailable > 0 ? formatBytes(model.dashboard.archiveAvailable) : "غير متاح", icon: "externaldrive")
            }.padding(18)

            if !model.pendingForJob.isEmpty { PendingSummary(records: model.pendingForJob).padding(.horizontal, 18).padding(.bottom, 12) }

            if model.previewNeedsRefresh {
                Label("الإعدادات اتغيرت — اعمل Preview جديد عشان النتيجة تكون مظبوطة.", systemImage: "arrow.clockwise")
                    .font(.callout).foregroundStyle(.orange).padding(.bottom, 12)
            }

            if model.candidates.isEmpty {
                ContentUnavailableView {
                    Label(model.selectedJob?.sourcePath.isEmpty == true ? "ابدأ بإعداد المهمة" : hasScanned ? "الفحص خلص — مفيش ملفات مطابقة" : "اعمل Preview للملفات", systemImage: "doc.text.magnifyingglass")
                } description: {
                    Text(hasScanned ? "جرّب تغيّر المدة أو الاستثناءات. الملفات المنتظرة للحذف بتظهر في مركز الحذف المؤجل." : "الفحص هيعرض الملفات القديمة وإيه اللي هيحصل لكل ملف قبل التنفيذ.")
                } actions: {
                    if model.selectedJob?.sourcePath.isEmpty == true {
                        Button("إعداد المهمة") { model.wizardStep = 0; model.showWizard = true }
                    } else {
                        Button("اعمل Preview") { model.scan() }.disabled(!model.canScan)
                            .help("بيفحص الملفات والأسماء المكررة بس، من غير نقل أو حذف.")
                    }
                }
            } else {
                filters
                fileTable
            }
            Divider()
            HStack {
                Button("اعمل Preview جديد") { model.scan() }.disabled(!model.canScan)
                    .keyboardShortcut("r", modifiers: .command)
                    .help("يحسب الملفات المطابقة ويقارن المكرر، من غير تنفيذ نقل أو حذف.")
                if model.sessions.contains(where: { $0.job.id == model.selectedJobID && $0.state == .completed }) {
                    Button("اختيارات الأصول والتشغيلات") { model.selectedTab = 3 }
                        .help("بعد اكتمال المجموعة: احتفظ بالأصول، استنى فترة الأمان، أو احذفهم كلهم دلوقتي.")
                }
                Spacer()
                Text("\(model.selectedCandidates.count) ملف • \(formatBytes(model.selectedTotalSize))")
                    .font(.caption).foregroundStyle(.secondary)
                Button("مراجعة وبدء الأرشفة…") { model.refreshDashboard(); model.showReview = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isWorking || model.savedSessionForJob != nil || model.selectedCandidates.isEmpty || !model.diskConnected || !model.diskMatches)
                    .help("يعرض ملخص واضح للمساحة والمكرر والحذف، وبعده تقرر تبدأ.")
            }.padding(16)
        }
    }

    private var hasScanned: Bool { model.selectedJobID.map { model.scannedJobs.contains($0) } ?? false }

    private var filters: some View {
        HStack(spacing: 10) {
            TextField("دور باسم الملف أو مساره", text: $model.searchText)
                .textFieldStyle(.roundedBorder).frame(minWidth: 140, maxWidth: 280)
                .help("البحث بيعرض الملفات المطابقة في القائمة. التحديدات المخفية بالبحث بتفضل محفوظة.")
            Picker("عرض", selection: $model.fileFilter) {
                ForEach(["الكل", "جاهز", "مطابق", "فشل", "منتظر الحذف", "فيديو", "صور"], id: \.self) { Text($0) }
            }.frame(maxWidth: 180).help("فلتر حسب حالة الملف أو نوعه.")
            Picker("ترتيب", selection: $model.fileSort) {
                ForEach(["الأقدم أولًا", "الأحدث أولًا", "الأكبر أولًا", "الاسم"], id: \.self) { Text($0) }
            }.frame(maxWidth: 190).help("غيّر ترتيب الملفات حسب الحجم أو التاريخ أو الاسم.")
            Spacer()
            Menu {
                Button("تحديد الملفات الظاهرة") { model.selectVisible(true) }
                Button("إلغاء تحديد الظاهر") { model.selectVisible(false) }
            } label: { Label("تحديد", systemImage: "checklist") }
                .fixedSize().disabled(model.jobIsLocked).help("الاختيار هيطبق على الملفات الظاهرة بعد البحث والفلاتر بس.")
        }.padding(.horizontal, 18).padding(.bottom, 12)
    }

    private var fileTable: some View {
        Table(model.visibleCandidates) {
            TableColumn("اختيار") { item in
                Toggle("اختيار \(item.sourceURL.lastPathComponent)", isOn: Binding(get: { item.selected }, set: { _ in model.toggleSelection(item.id) }))
                    .labelsHidden().disabled(model.jobIsLocked || ![.ready, .copied, .identical].contains(item.status))
                    .help("علّم الملف ده عشان يدخل في الأرشفة.")
            }.width(48)
            TableColumn("الملف") { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.sourceURL.lastPathComponent).fontWeight(.medium).lineLimit(1)
                    Text(item.relativePath).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.environment(\.layoutDirection, .leftToRight)
                    .help(item.sourceURL.path)
                    .contextMenu {
                        Button("Quick Look") { model.quickLook(item.sourceURL) }
                        Button("فتح في Finder") { model.revealInFinder(item.sourceURL.path) }
                        if item.status == .failed {
                            Button("فهم المشكلة") {
                                model.issue = AppIssue(title: "الملف ده ماكملش", context: item.sourceURL.path,
                                    explanation: item.message, suggestion: "راجع السبب، وبعدها اعمل Preview جديد.", details: item.message)
                            }
                        }
                    }
            }.width(min: 170, ideal: 240)
            TableColumn("الحالة") { item in
                if model.isWorking && model.activeJobID == model.selectedJobID && model.activePath == item.sourceURL.path {
                    Label("جارٍ المعالجة", systemImage: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.blue)
                        .help(model.activeStage)
                } else { StatusBadge(status: item.status) }
            }.width(min: 95, ideal: 135)
            TableColumn("آخر تعديل") { item in
                Text(item.modifiedAt, format: .dateTime.year().month().day()).font(.caption)
                    .help("الملف اتعدل آخر مرة في \(item.modifiedAt.formatted()).")
            }.width(95)
            TableColumn("الحجم") { item in Text(item.sizeText).monospacedDigit().font(.caption) }.width(80)
            TableColumn("الخطة") { item in
                Text(item.plannedAction.rawValue).font(.caption)
                    .foregroundStyle(item.plannedAction == .replace ? Color.orange : .secondary)
                    .help("دي الخطة وقت الفحص. بنراجع الملف تاني قبل التنفيذ.")
            }.width(min: 120, ideal: 150)
            TableColumn("معاينة") { item in
                Button { model.quickLook(item.sourceURL) } label: { Image(systemName: "eye") }
                    .buttonStyle(.borderless).help("افتح Quick Look للملف قبل الأرشفة.")
            }.width(50)
        }
        .overlay {
            if model.visibleCandidates.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            }
        }
    }
}

struct PendingSummary: View {
    @EnvironmentObject private var model: AppModel
    let records: [ArchiveRecord]

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.badge.checkmark").font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(records.count) ملف منتظر الحذف • \(formatBytes(records.reduce(0) { $0 + $1.size }))").fontWeight(.semibold)
                if let next = records.compactMap(\.eligibleDeletionDate).min() {
                    Text("أقرب موعد: \(next.formatted(date: .abbreviated, time: .shortened)) — الأصول لسه مكانها.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("مراجعة") { model.selectedTab = 2; model.historySessionFilter = nil; model.historyFilter = "منتظر الحذف"; model.historyJobFilter = model.selectedJob?.name ?? "كل المهام" }
                .help("افتح قائمة الملفات المنتظرة للحذف ومواعيدها.")
            Button("إلغاء الحذف") { model.cancelPending(records) }.disabled(model.isWorking)
                .help("يلغي الحذف المؤجل للملفات دي ويحافظ على الأصول والأرشيف.")
            Button("حذفهم كلهم دلوقتي…") { model.deletePendingNow(records) }.disabled(model.isWorking)
                .help("يراجع كل أصل ونسخته قبل الحذف، ويسيب بياناته في السجل.")
        }
        .padding(14).background(Color.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
}
