import SwiftUI

struct AuditReportView: View {
    @EnvironmentObject private var model: AppModel
    let report: ArchiveAuditReport
    let currentJob: ArchiveJob
    @StateObject private var editor = AuditReportEditor()
    private var canAct: Bool { report.matches(currentJob) && !model.isWorking && !model.hasSavedSession(currentJob.id) }
    private var archiveIDs: Set<UUID> { Set(report.items.filter { $0.status == .sourceOnly && editor.selected.contains($0.id) }.map(\.id)) }
    private var deleteIDs: Set<UUID> { Set(report.items.filter { $0.status == .both && editor.selected.contains($0.id) }.map(\.id)) }

    private var visibleItems: [AuditItem] {
        report.items.filter {
            (editor.filter == "all" || $0.status.rawValue == editor.filter) && (editor.search.isEmpty || $0.relativePath.localizedCaseInsensitiveContains(editor.search))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("آخر مراجعة يدوية: \(report.finishedAt.formatted(date: .abbreviated, time: .standard))", systemImage: "checklist")
                .font(.headline)
            Text("المراجعة طبقًا لشروط المشروع. الفحص نفسه ما بيغيّرش ملفات؛ تنفيذ الأرشفة أو الحذف باختيارك من الأزرار تحت.")
                .font(.caption).foregroundStyle(.secondary)
            if !report.matches(currentJob) {
                Label("التقرير قديم أو الشروط اتغيّرت أو اتنفّذ إجراء بعده. اعمل «مراجعة الملفات» من جديد قبل اختيار أي إجراء.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption)
            }
            if model.hasSavedSession(currentJob.id) { Text("فيه تشغيل محفوظ للاستكمال؛ استكمله أو الغِ الباقي قبل تنفيذ إجراءات من التقرير.").font(.caption).foregroundStyle(.orange) }
            HStack {
                MetricCard(title: "في المصدر والأرشيف", value: "\(report.pairedCount)", icon: "doc.on.doc")
                MetricCard(title: "في الأرشيف بس", value: "\(report.count(.archiveOnly))", icon: "externaldrive")
                MetricCard(title: "في المصدر بس", value: "\(report.count(.sourceOnly))", icon: "internaldrive")
            }
            Text("متطابق SHA-256: \(report.count(.both)) • محتوى مختلف: \(report.count(.different)) • تعذّر التأكد: \(report.count(.unreadable))")
                .font(.callout).foregroundStyle(report.count(.different) + report.count(.unreadable) > 0 ? .orange : .secondary)
            Text("إجمالي الملفات داخل شروط المشروع: المصدر \(report.sourceCount)، الأرشيف \(report.archiveCount). النسخ القديمة الإضافية بتتحسب كل نسخة لوحدها. المختلف أو غير المؤكد مش قابل للحذف من التقرير.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("تحديد اللي في المصدر بس") { editor.selected = Set(report.items.filter { $0.status == .sourceOnly }.map(\.id)) }
                    .help("يحدد الملفات المطابقة للشروط اللي محتاجة أرشفة. تقدر تختار ملفات فردية من التفاصيل.")
                Button("تحديد المتطابق في الاتنين") { editor.selected = Set(report.items.filter { $0.status == .both }.map(\.id)) }
                    .help("يحدد المتطابق SHA-256 فقط؛ مش المختلف ولا اللي تعذّر فحصه.")
                Button("إلغاء التحديد") { editor.selected.removeAll() }.help("يلغي اختيارات التقرير، من غير تغيير ملفات.")
            }.disabled(!canAct)
            HStack {
                Button("أرشفة المحدد من المصدر بس (\(archiveIDs.count))…") { model.archiveFromAudit(report.id, itemIDs: archiveIDs) }
                    .disabled(!canAct || archiveIDs.isEmpty)
                    .help("يراجع الشروط والملفات من جديد ويفتح مراجعة الأرشفة قبل البدء، داخل نفس المشروع.")
                Button("حذف أصول المحدد المتطابق (\(deleteIDs.count))…") { model.deleteFromAudit(report.id, itemIDs: deleteIDs) }
                    .disabled(!canAct || deleteIDs.isEmpty)
                    .help("بيطلب تأكيدك، وبيتحقق من SHA-256 ومن عدم تغير الأصل قبل الحذف. يستخدم إعداد المشروع؛ Manual يستخدم Trash.")
            }
            Text("اللي في الأرشيف بس: مكتمل ومفيش عليه إجراء. بعد أي إجراء اعمل مراجعة جديدة لتحديث الأعداد.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("تفاصيل المراجعة والملفات") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("المصدر: \(report.sourcePath)\nالأرشيف: \(report.archivePath)").textSelection(.enabled)
                    Text("\(report.criteria.map { "آخر تعديل من \($0.ageDays) يوم أو أكتر، وحجم على الأقل \($0.minimumSizeMB) MB. استثناءات الامتدادات: \($0.excludedExtensions). استثناءات الفولدرات: \($0.excludedFolderNames)." } ?? "تقرير من نسخة قديمة بدون لقطة للشروط؛ لازم مراجعة جديدة.") \(report.includesHidden ? "يشمل الملفات المخفية." : "الملفات المخفية غير مشمولة.") لا يشمل symlinks أو محتويات حزم التطبيقات والمكتبات أو ملفات النقل المؤقتة. العناصر المتخطّاة الظاهرة: \(report.skippedCount).")
                        .foregroundStyle(.secondary)
                    Text("المقارنة حسب المسار النسبي وسجل النسخ المرقمة. ملفات الأرشيف بدون أصل للمقارنة بنراجع وجودها فقط؛ ده مش تأكيد لسلامة محتواها. لو الملفات اتغيرت بعد المراجعة اعمل مراجعة جديدة.")
                        .foregroundStyle(.secondary)
                    Text("لو الأصل الحالي موجود لكنه خارج الشروط، مش هنعدّ نسخة الأرشيف كأن أصلها اختفى. الملفات دي برّه نطاق التقرير الحالي.").foregroundStyle(.secondary)
                    HStack {
                        TextField("دور في نتيجة المراجعة", text: $editor.search).textFieldStyle(.roundedBorder)
                            .help("دور باسم الملف أو مساره النسبي في التقرير ده.")
                        Picker("الحالة", selection: $editor.filter) {
                            Text("كل الحالات").tag("all")
                            ForEach(AuditStatus.allCases) { Text($0.title).tag($0.rawValue) }
                        }.frame(maxWidth: 260).help("اعرض المتطابق أو المختلف أو الملفات الموجودة في مكان واحد.")
                    }
                    Text("\(visibleItems.count) نتيجة").foregroundStyle(.secondary)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(visibleItems) { item in
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        if item.status == .both || item.status == .sourceOnly {
                                            Toggle("اختيار الملف", isOn: Binding(get: { editor.selected.contains(item.id) }, set: { selected in
                                                if selected { editor.selected.insert(item.id) } else { editor.selected.remove(item.id) }
                                            })).toggleStyle(.checkbox).labelsHidden().disabled(!canAct)
                                                .help("اختار الملف لإجراء الأرشفة أو حذف الأصل حسب حالته.")
                                        }
                                        Text(item.relativePath).textSelection(.enabled).environment(\.layoutDirection, .leftToRight)
                                        Spacer()
                                        Text(item.status.title).foregroundStyle(item.status == .different || item.status == .unreadable ? .orange : .secondary)
                                    }
                                    if !item.detail.isEmpty { Text(item.detail).foregroundStyle(.secondary) }
                                    HStack {
                                        if let path = item.sourcePath {
                                            Button("المصدر في Finder") { model.revealInFinder(path) }.help(path)
                                        }
                                        if let path = item.archivePath {
                                            Button("الأرشيف في Finder") { model.revealInFinder(path) }.help(path)
                                        }
                                    }.buttonStyle(.borderless)
                                    Divider()
                                }
                            }
                        }
                    }.frame(height: 260)
                }.font(.caption).padding(.top, 10)
            }.help("افتح قائمة الملفات، فلتر حسب الحالة، واعرف مكان كل نسخة.")
        }.padding(16).background(Color.blue.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }
}

private final class AuditReportEditor: ObservableObject {
    @Published var filter = "all"
    @Published var search = ""
    @Published var selected: Set<UUID> = []
}
