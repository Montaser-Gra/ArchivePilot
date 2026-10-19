import AppKit
import SwiftUI

struct ReviewSheet: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Label("راجع الأرشفة قبل ما تبدأ", systemImage: "checklist").font(.title2).bold()
                Text(model.selectedJob?.name ?? "").foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        MetricCard(title: "ملفات مختارة", value: "\(model.selectedCandidates.count)", icon: "doc.on.doc")
                        MetricCard(title: "نسخ إضافي متوقع", value: formatBytes(model.copyBytes), icon: "arrow.down.doc")
                    }
                    if let job = model.selectedJob {
                        GroupBox("المصدر والوجهة") {
                            VStack(alignment: .leading, spacing: 10) {
                                pathRow("من", path: job.sourcePath)
                                pathRow("إلى", path: job.destinationURL.appendingPathComponent(job.sourceURL.lastPathComponent).path)
                                Text("الهارد: \(model.diskName)").font(.callout)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                        }
                        GroupBox("نتيجة فحص الأسماء والمحتوى") {
                            VStack(spacing: 10) {
                                ForEach(PlannedAction.allCases) { action in
                                    LabeledContent(action.rawValue, value: "\(model.selectedCandidates.filter { $0.plannedAction == action }.count) ملف")
                                }
                            }.padding(8)
                        }
                        if model.dashboard.archiveAvailable > 0 {
                            VStack(spacing: 8) {
                                LabeledContent("المتاح حاليًا", value: formatBytes(model.dashboard.archiveAvailable))
                                LabeledContent("المتاح بعد النسخ تقريبًا", value: formatBytes(max(0, model.dashboard.archiveAvailable - model.copyBytes)))
                            }.font(.callout)
                        } else {
                            Label("المساحة مش مقروءة حاليًا؛ هنراجعها مرة تانية عند البدء.", systemImage: "info.circle")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        GroupBox("إيه اللي هيحصل للأصل؟") {
                            VStack(alignment: .leading, spacing: 9) {
                                Text(job.deletionPolicy.title).fontWeight(.semibold)
                                Text("هننسخ كل الملفات الأول، وبعدها نراجع SHA-256 للمجموعة. مش هنحذف أي أصل أثناء النسخ أو التحقق.")
                                Text("بعد نجاح المجموعة تختار: سيب الأصول \(job.safetyDelayDays) يوم، أو احذف دلوقتي، أو احتفظ بيهم من غير حذف. فترة الأمان تبدأ من اختيارك.")
                                if job.deletionPolicy == .trash {
                                    Text("المساحة على الماك هتتحرر لما تفضّي Trash.").foregroundStyle(.secondary)
                                }
                                if job.deletionPolicy == .permanent {
                                    Label("الحذف النهائي غير قابل للاسترجاع من Trash.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                                }
                                if model.selectedCandidates.contains(where: { $0.plannedAction == .replace }) {
                                    Label("فيه نسخ قديمة في الأرشيف هتتبدل. فترة الأمان بتحمي الأصل، مش نسخة الأرشيف المستبدلة.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                                }
                            }.font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                        }
                        Text("الفحص لقطة من الوقت الحالي. التطبيق بيراجع الهوية والملفات تاني عند التنفيذ، ولو الأصل اتغيّر هيسيبه مكانه.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(24)
            }
            Divider()
            HStack {
                Button("ارجع للملفات") { model.showReview = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("ابدأ الأرشفة بأمان") { model.archiveSelected() }
                    .buttonStyle(.borderedProminent).disabled(model.isWorking || model.selectedCandidates.isEmpty)
                    .help("نسخ المجموعة كلها، ثم التحقق منها، وبعدها تختار مصير الأصول.")
            }.padding(20)
        }
        .frame(width: 700, height: 710)
        .environment(\.layoutDirection, .rightToLeft)
    }

    private func pathRow(_ title: String, path: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(path).font(.callout).textSelection(.enabled).environment(\.layoutDirection, .leftToRight)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ErrorSheet: View {
    @EnvironmentObject private var model: AppModel
    let issue: AppIssue

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 5) {
                    Text(issue.title).font(.title2).bold()
                    Text("راجع السبب والخطوة المناسبة تحت.").foregroundStyle(.secondary)
                }
            }.padding(24)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    block("المشكلة فين؟", text: issue.context)
                    block("إيه اللي حصل؟", text: issue.explanation)
                    block("تعمل إيه؟", text: issue.suggestion)
                    Label("لو النسخ أو التحقق فشل، الأصل بيفضل مكانه. لو الحذف وحده فشل، النسختين بيفضلوا موجودين.", systemImage: "checkmark.shield.fill")
                        .font(.callout).padding(14)
                        .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    DisclosureGroup("التفاصيل التقنية") {
                        Text(issue.details).font(.caption.monospaced()).textSelection(.enabled)
                            .environment(\.layoutDirection, .leftToRight)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    }.help("افتحها لو محتاج تبعت تفاصيل المشكلة للمساعدة.")
                }.padding(24)
            }
            Divider()
            HStack {
                Button("نسخ التفاصيل") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("\(issue.title)\n\(issue.context)\n\(issue.explanation)\n\(issue.details)", forType: .string)
                }.help("انسخ تفاصيل المشكلة عشان تقدر تبعتها للمساعدة.")
                if issue.permissionRelated {
                    Button("فتح System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
                    }.help("يفتح إعدادات الخصوصية عشان تراجع صلاحية الملفات.")
                }
                Spacer()
                Button("رجوع") { model.issue = nil }.keyboardShortcut(.cancelAction)
                if model.canScan {
                    Button("اعمل Preview تاني") { model.retryIssue() }.buttonStyle(.borderedProminent)
                        .help("يفحص الحالة من جديد بعد ما تعالج المشكلة؛ مش هيبدأ الأرشفة لوحده.")
                }
            }.padding(20)
        }
        .frame(width: 700, height: 600)
        .environment(\.layoutDirection, .rightToLeft)
    }

    private func block(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
