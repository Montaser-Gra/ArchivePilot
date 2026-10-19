import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if let id = model.historySessionFilter, let run = model.sessions.first(where: { $0.id == id }) {
                HStack {
                    Label("سجل تشغيل: \(run.runName)", systemImage: "clock.arrow.circlepath")
                    Spacer()
                    Button("عرض كل التشغيلات") { model.historySessionFilter = nil }
                        .help("يلغي فلتر التشغيل الحالي، من غير حذف أي بيانات.")
                }.padding(12)
            }
            if !model.pendingForJob.isEmpty { PendingSummary(records: model.pendingForJob).padding(18) }
            HStack {
                TextField("دور في السجل", text: $model.historySearch).textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260).help("دور باسم الملف أو وصف العملية.")
                Picker("المهمة", selection: $model.historyJobFilter) {
                    Text("كل المهام").tag("كل المهام")
                    ForEach(Array(Set(model.history.map(\.jobName))).sorted(), id: \.self) { Text($0) }
                }.frame(maxWidth: 220).help("شوف سجل مهمة واحدة أو كل المهام.")
                Picker("الحالة", selection: $model.historyFilter) {
                    ForEach(["الكل", "نجاح", "فشل", "منتظر الحذف", "الملفات المحذوفة"], id: \.self) { Text($0) }
                }.frame(maxWidth: 180).help("فلتر النتائج الناجحة أو الأخطاء أو الحذف المؤجل.")
                Spacer()
                Button("الملفات المحذوفة", systemImage: "trash") { model.historyFilter = "الملفات المحذوفة" }
                    .help("يعرض بيانات الأصول المحذوفة؛ السجل مابيتمسحش مع الملفات.")
            }.padding(.horizontal, 18).padding(.vertical, 12)
            if model.visibleHistory.isEmpty {
                ContentUnavailableView("مفيش عمليات مطابقة", systemImage: "clock.arrow.circlepath", description: Text("كل عملية ونتيجتها هتظهر هنا. جرّب تغيّر البحث أو الفلاتر."))
            } else {
                List(model.visibleHistory) { record in
                    HistoryRecordRow(record: record)
                }
            }
        }
    }
}

private struct HistoryRecordRow: View {
    @EnvironmentObject private var model: AppModel
    let record: ArchiveRecord

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: record.awaitingVerification ? "hourglass" : record.isPendingDeletion == true ? "clock" : record.success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(record.awaitingVerification ? .blue : record.isPendingDeletion == true ? .orange : record.success ? .green : .red).padding(.top, 3)
            VStack(alignment: .leading, spacing: 6) {
                Text(URL(fileURLWithPath: record.sourcePath).lastPathComponent).fontWeight(.medium)
                    .environment(\.layoutDirection, .leftToRight).lineLimit(1)
                Text(record.action).font(.callout)
                if let date = record.originalDeletedAt { Text("الأصل اتحذف: \(date.formatted(date: .abbreviated, time: .standard))").font(.caption).foregroundStyle(.secondary) }
                Text(record.sourcePath).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .environment(\.layoutDirection, .leftToRight).help(record.sourcePath)
                HStack {
                    Text(record.jobName)
                    Text("• \(formatBytes(record.size)) • \(record.date.formatted(date: .abbreviated, time: .shortened))")
                }.font(.caption).foregroundStyle(.secondary)
                if record.isPendingDeletion == true, let date = record.eligibleDeletionDate {
                    Text("موعد المراجعة والحذف: \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                if record.isPendingDeletion == true {
                    HStack {
                        Button("إلغاء الحذف") { model.cancelPending([record]) }
                            .help("سيب الأصل ونسخة الأرشيف مكانهم وألغي الحذف المؤجل.")
                        Button("حذف دلوقتي…") { model.deletePendingNow([record]) }
                            .help("هنطلب تأكيدك ونقارن النسختين قبل تنفيذ طريقة الحذف المحفوظة.")
                    }.disabled(model.isWorking)
                } else if record.awaitingVerification {
                    Text("الأصل آمن — مستني استكمال التحقق").font(.caption).foregroundStyle(.secondary)
                } else if !record.success {
                    Button("فهم المشكلة") { model.showRecordError(record) }
                        .help("يفتح شرح واضح للمشكلة وتقدر تنسخ تفاصيلها.")
                } else if record.action != "تم الاسترجاع إلى المسار الأصلي" && !record.destinationPath.isEmpty {
                    Button("استرجاع") { model.restore(record) }.disabled(model.isWorking)
                        .help("يرجع الملف لمساره الأصلي لو مفيش ملف مكانه، ويسيبه في الأرشيف كمان.")
                }
                HStack {
                    Button { model.revealInFinder(record.sourcePath) } label: { Label("الأصل", systemImage: "folder") }
                        .help("ورّيني مكان الأصل في Finder.")
                    Button { model.revealInFinder(record.destinationPath) } label: { Label("الأرشيف", systemImage: "externaldrive") }
                        .disabled(record.destinationPath.isEmpty).help("ورّيني نسخة الأرشيف في Finder.")
                }.buttonStyle(.borderless).font(.caption)
            }
        }.padding(.vertical, 10)
    }
}
