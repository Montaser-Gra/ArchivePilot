import SwiftUI

struct SavedSessionBanner: View {
    @EnvironmentObject private var model: AppModel
    let session: ArchiveSession

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "externaldrive.badge.timemachine").font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 5) {
                Text("مشروع محفوظ للاستكمال — \(session.completedCount) من \(session.entries.count) ملف").fontWeight(.semibold)
                Text(session.lastError ?? "آخر ملف مكتمل محفوظ. تقدر تقفل وتعمل Eject للهارد وترجع تكمل في أي وقت.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button("الإحصائيات") { model.selectedTab = 3 }.help("شوف وقت البداية والمدة ومتوسط وأقصى سرعة.")
            Button(model.sessionIsConnected(session) ? "استكمال المشروع" : "وصّل نفس الهارد") { model.resumeSession(session.id) }
                .buttonStyle(.borderedProminent).disabled(model.isWorking || !model.sessionIsConnected(session))
                .help("يكمل الملفات اللي لسه ماخلصتش بعد التأكد من هوية الهارد والأصول.")
        }
        .padding(14).background(Color.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct SessionsView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("مشاريع الأرشفة وإحصائيات النقل").font(.title2).bold()
                    Text("كل تشغيل محفوظ بملفاته وإحصائياته. مدة العمل بتستبعد وقت Pause وقفل التطبيق.")
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(.bottom, 6)
                if model.sessions.isEmpty {
                    ContentUnavailableView("لسه مفيش مشاريع", systemImage: "tray.full", description: Text("ابدأ أرشفة من صفحة الملفات، وهتتسجل هنا تلقائيًا."))
                }
                ForEach(model.jobs) { job in
                    let runs = model.sessions.filter { $0.job.id == job.id }
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(job.name).font(.title3).bold()
                                Text("\(runs.count) تشغيل • \(job.sourcePath)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Spacer()
                            Button("مراجعة الملفات", systemImage: "checkmark.magnifyingglass") { model.auditProject(job.id) }
                                .disabled(model.isWorking)
                                .help("مراجعة يدويّة للمصدر والأرشيف، ومقارنة المحتوى SHA-256. بتعرض الموجود في الاتنين أو في مكان واحد؛ من غير نقل أو حذف.")
                            Button("Rerun — فحص جديد", systemImage: "arrow.clockwise") { model.rerunProject(job.id) }
                                .disabled(model.isWorking || model.hasSavedSession(job.id))
                                .help("يفحص نفس الفولدر بنفس القواعد. راجع Preview وابدأ تشغيل جديد؛ القديم وسجله هيفضلوا.")
                        }
                        if let report = model.auditReports[job.id] {
                            AuditReportView(report: report, currentJob: job)
                        }
                        ForEach(runs) { session in SessionCard(session: session) }
                    }
                }
                ForEach(model.sessions.filter { session in !model.jobs.contains { $0.id == session.job.id } }) { session in SessionCard(session: session) }
            }.padding(20)
        }
    }
}

private struct SessionCard: View {
    @EnvironmentObject private var model: AppModel
    let session: ArchiveSession
    private var active: Bool { model.isWorking && model.activeSessionID == session.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("تشغيل #\(model.sessions.filter { $0.job.id == session.job.id && $0.startedAt <= session.startedAt }.count) — \(session.runName)").font(.headline)
                    Text("بدأ: \(session.startedAt.formatted(date: .abbreviated, time: .standard))").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("سجل التشغيل") {
                    model.historySessionFilter = session.id; model.historyJobFilter = "كل المهام"
                    model.historyFilter = "الكل"; model.historySearch = ""; model.selectedTab = 2
                }.help("اعرض بيانات كل الملفات ونتائج الحذف الخاصة بالتشغيل ده بس.")
                Text(session.state.title).font(.caption).fontWeight(.medium)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background((session.state == .completed ? Color.green : Color.orange).opacity(0.12), in: Capsule())
            }
            ProgressView(value: active ? model.progress : Double(session.completedCount) / Double(max(1, session.entries.count)))
                .help("الملف مابيتحسبش مكتمل غير بعد انتهاء النسخ والتحقق وحفظ النتيجة.")
            HStack {
                MetricCard(title: "ملفات مكتملة", value: "\(active ? model.completedFiles : session.completedCount) / \(session.entries.count)", icon: "doc.badge.checkmark")
                MetricCard(title: "بيانات اتنسخت", value: formatBytes(session.copyMetrics.bytes), icon: "arrow.down.doc")
                MetricCard(title: "متوسط سرعة النسخ", value: speed(active ? model.averageCopySpeed : session.copyMetrics.averageBytesPerSecond), icon: "speedometer")
                MetricCard(title: "أقصى سرعة مقاسة", value: speed(active ? model.peakTransferSpeed : session.copyMetrics.peakBytesPerSecond), icon: "bolt")
            }
            HStack(spacing: 24) {
                Label("مدة العمل: \(preciseDuration(session.activeSeconds))", systemImage: "timer")
                    .help("النسخ والتحقق والحفظ بس؛ بيستبعد ساعات الإيقاف وقفل التطبيق.")
                Label("مدة النسخ: \(preciseDuration(session.copyMetrics.seconds))", systemImage: "arrow.down")
                    .help("الوقت المستخدم لحساب متوسط سرعة الكتابة؛ من غير وقت التحقق.")
                Spacer()
                if let finished = session.finishedAt {
                    Text(session.state == .completed ? "خلص: \(finished.formatted(date: .abbreviated, time: .standard))" : "اتلغى: \(finished.formatted(date: .abbreviated, time: .standard))")
                } else { Text("لسه ماخلصش") }
            }.font(.caption).foregroundStyle(.secondary)
            if let error = session.lastError { Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            DisclosureGroup("تفاصيل المشروع والملفات") {
                VStack(alignment: .leading, spacing: 9) {
                    Text("المصدر: \(session.job.sourcePath)").textSelection(.enabled)
                    Text("الأرشيف: \(session.job.destinationPath)").textSelection(.enabled)
                    Text("الزمن من أول بداية لآخر حفظ: \(preciseDuration(session.wallSeconds)) — شامل فترات التوقف.")
                    Text("المتوسط = البيانات المنسوخة فعليًا ÷ مدة النسخ. الملفات المطابقة اللي ماتنسختش مش بتنفخ الرقم. أقصى سرعة هي أكبر عينة قياس أثناء النسخ (عادة كل نصف ثانية)، مش اختبار ضمان لسرعة الهارد.")
                        .foregroundStyle(.secondary)
                    ForEach(Array(session.entries.prefix(100))) { entry in
                        HStack {
                            Text(entry.candidate.sourceURL.lastPathComponent).lineLimit(1).environment(\.layoutDirection, .leftToRight)
                            Spacer()
                            Text(entry.record?.isDeleted == true ? "الأصل اتحذف — بياناته محفوظة" : entry.state == .completed ? "تم التحقق — \(entry.record?.isPendingDeletion == true ? "منتظر الحذف" : "الأصل محفوظ")" : entry.state == .copied || entry.state == .verified ? "اتنسخ — مستني التحقق" : "مستني النسخ")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if session.entries.count > 100 { Text("أول 100 ملف ظاهرين هنا. القائمة الكاملة محفوظة مع المشروع.").foregroundStyle(.secondary) }
                }.font(.caption).padding(.top, 10)
            }.help("اعرض المسارات وتفاصيل القياس والملفات المحفوظة مع المشروع.")
            if session.state == .completed {
                if session.awaitingOriginalsDecision == true {
                    Label("كل الملفات اتنسخت واتراجع تطابقها. تحب تعمل إيه في الأصول؟", systemImage: "checkmark.shield")
                        .foregroundStyle(.green)
                    Text("اختيارك محفوظ حتى لو قفلت البرنامج. مش هنحذف الأصول قبل ما تختار.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if session.entries.contains(where: { $0.record?.success == true && $0.record?.isDeleted != true }) {
                    HStack {
                        Button("سيبهم \(session.job.safetyDelayDays) يوم") { model.resolveOriginals(session.id, choice: "delay") }
                            .help("فترة الأمان تبدأ من اختيارك دلوقتي. بعدها بنراجع النسختين قبل الحذف بطريقة المشروع؛ Manual بيستخدم Trash.")
                        Button("سيب الأصول من غير حذف") { model.resolveOriginals(session.id, choice: "keep") }
                            .help("يحافظ على الأصول ويلغي الحذف المؤجل للتشغيل ده.")
                        Spacer()
                        Button("حذف كل الأصول دلوقتي…") { model.resolveOriginals(session.id, choice: "now") }
                            .help("بيطلب تأكيدك، ويراجع النسختين قبل حذف كل أصل. بيانات الملفات والتشغيل بتفضل محفوظة.")
                    }.disabled(model.isWorking)
                }
            }
            if session.isResumable && !active {
                HStack {
                    Button("استكمال") { model.resumeSession(session.id) }
                        .buttonStyle(.borderedProminent).disabled(model.isWorking || !model.sessionIsConnected(session))
                        .help("وصّل نفس الهارد واضغط هنا. الملفات المكتملة مش هتتنسخ تاني.")
                    Text(model.sessionIsConnected(session) ? "الهارد جاهز" : "مستني نفس الهارد وفولدر المصدر")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("إلغاء الباقي…") { model.cancelSession(session.id) }.disabled(model.isWorking)
                        .help("يلغي الملفات اللي لسه ماخلصتش، من غير مسح الملفات أو نسخ الأرشيف.")
                }
            }
        }.padding(18).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
    }

    private func speed(_ value: Int64) -> String { value > 0 ? "\(formatBytes(value))/s" : "—" }
}

func preciseDuration(_ seconds: TimeInterval) -> String {
    let value = max(0, Int(seconds))
    if value < 60 { return "\(value) ثانية" }
    if value < 3600 { return "\(value / 60) دقيقة و\(value % 60) ثانية" }
    return "\(value / 3600) ساعة و\(value % 3600 / 60) دقيقة"
}
