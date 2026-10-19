import SwiftUI

struct JobSettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            if model.previewNeedsRefresh {
                Section { Label("الإعدادات اتغيرت — اعمل Preview جديد عشان تشوف النتيجة الجديدة.", systemImage: "arrow.clockwise").foregroundStyle(.orange) }
            }
            if model.jobIsLocked {
                Section { Label("المهمة دي مرتبطة بمشروع شغال أو محفوظ. استكمله أو ألغي الباقي من «مشاريع الأرشفة» قبل تغيير القواعد.", systemImage: "lock") }
            }
            Section("المصدر والوجهة") {
                TextField("اسم المهمة", text: jobBinding(model, \.name, fallback: ""))
                    .textFieldStyle(.roundedBorder).help("اسم تعرف بيه المهمة، زي: فيديوهات الشغل القديمة.")
                FolderRow(source: true)
                FolderRow(source: false)
                LabeledContent("الهارد الموثوق") {
                    Label(model.diskConnected && model.diskMatches ? model.diskName : "راجع اتصال الهارد", systemImage: model.diskMatches ? "checkmark.shield" : "exclamationmark.triangle")
                        .foregroundStyle(model.diskConnected && model.diskMatches ? .green : .orange)
                }.help("بنطابق بصمة الهارد عشان ماننقلش لواحد مختلف حتى لو له نفس الاسم.")
            }.disabled(model.jobIsLocked)
            Section("اختيار الملفات") { SelectionRules().disabled(model.jobIsLocked) }
            Section("الأصل بعد الأرشفة") { DeletionRules().disabled(model.jobIsLocked) }
            Section("مواعيد التشغيل") {
                Picker("ابدأ المهمة", selection: jobBinding(model, \.schedule, fallback: .manual)) {
                    ForEach(ScheduleMode.allCases) { Text($0.title).tag($0) }
                }.help("التشغيل المجدول بيشتغل طول ما أيقونة ArchivePilot موجودة في شريط القوائم.")
                Toggle("افتح ArchivePilot مع تسجيل الدخول", isOn: Binding(get: { model.launchAtLogin }, set: model.setLaunchAtLogin))
                    .help("يشغل التطبيق مع دخولك للماك عشان يقدر ينفذ المواعيد في الخلفية.")
                Text("قفل النافذة بيسيب التطبيق شغال في شريط القوائم. إنهاء التطبيق بيوقف المواعيد.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("تفعيل إشعارات اكتمال المهام والأخطاء") { model.requestNotifications() }
                    .help("هيطلب إذنك من macOS عشان يعرفك لما الشغل يخلص أو يحتاج منك تدخل.")
            }.disabled(model.jobIsLocked)
            Section { AdvancedRules().disabled(model.jobIsLocked) }
        }
        .formStyle(.grouped)
    }
}

@MainActor
func jobBinding<T>(_ model: AppModel, _ path: WritableKeyPath<ArchiveJob, T>, fallback: T) -> Binding<T> {
    Binding(get: { model.selectedJob?[keyPath: path] ?? fallback }, set: { value in model.updateSelected { $0[keyPath: path] = value } })
}

struct NumericEntry: View {
    let title: String
    @Binding var value: Int
    let suffix: String
    let range: ClosedRange<Int>
    let explanation: String
    @StateObject private var editor: NumericEditor

    init(title: String, value: Binding<Int>, suffix: String, range: ClosedRange<Int>, explanation: String) {
        self.title = title; self._value = value; self.suffix = suffix
        self.range = range; self.explanation = explanation
        self._editor = StateObject(wrappedValue: NumericEditor(value: value.wrappedValue))
    }

    private var constrainedValue: Binding<Int> {
        Binding(get: { value }, set: { value = min(range.upperBound, max(range.lowerBound, $0)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            LabeledContent(title) {
                HStack(spacing: 9) {
                    Image(systemName: "pencil").foregroundStyle(.secondary)
                    TextField("اكتب رقم", text: Binding(get: { editor.text }, set: { text in
                        editor.text = text
                        let normalized = text.trimmingCharacters(in: .whitespaces).map { character in
                            character.wholeNumberValue.map(String.init) ?? String(character)
                        }.joined()
                        if let number = Int(normalized), range.contains(number) {
                            editor.error = ""
                            value = number
                        } else {
                            editor.error = "اكتب رقم من \(range.lowerBound) لـ \(range.upperBound). الاختيار المحفوظ لسه \(value)."
                        }
                    }))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder).font(.body.monospacedDigit())
                        .multilineTextAlignment(.center).frame(width: 100)
                        .accessibilityLabel(title).help(explanation)
                    Stepper("زيادة أو تقليل \(title)", value: constrainedValue, in: range).labelsHidden()
                        .help("زوّد أو قلل الرقم، أو اكتبه بنفسك في الخانة.")
                    Text(suffix).foregroundStyle(.secondary)
                }
                .padding(7).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
            }
            Text(explanation).font(.caption).foregroundStyle(.secondary)
            if !editor.error.isEmpty { Label(editor.error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red) }
        }.padding(.vertical, 4).help(explanation)
            .onChange(of: value) { _, newValue in editor.text = String(newValue); editor.error = "" }
    }
}

private final class NumericEditor: ObservableObject {
    @Published var text: String
    @Published var error = ""
    init(value: Int) { text = String(value) }
}

struct FolderRow: View {
    @EnvironmentObject private var model: AppModel
    let source: Bool
    private var path: String { source ? model.selectedJob?.sourcePath ?? "" : model.selectedJob?.destinationPath ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(source ? "ناخد منين؟" : "نحفظ فين؟", systemImage: source ? "folder" : "externaldrive")
                Spacer()
                Button(path.isEmpty ? "اختيار فولدر…" : "تغيير…") { model.chooseFolder(source: source) }
                    .help(source ? "اختار الفولدر اللي فيه الملفات القديمة." : "اختار فولدر على الهارد الخارجي لحفظ الأرشيف.")
                if !path.isEmpty {
                    Button { model.revealInFinder(path) } label: { Image(systemName: "arrow.up.forward.square") }
                        .help("افتح الفولدر ده في Finder.")
                }
            }
            Text(path.isEmpty ? "لسه ماخترتش فولدر" : path)
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                .environment(\.layoutDirection, .leftToRight)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(path)
        }.padding(.vertical, 4)
    }
}

struct SelectionRules: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        NumericEntry(title: "آخر تعديل من أكتر من", value: jobBinding(model, \.ageDays, fallback: 90), suffix: "يوم", range: 0...10_000,
            explanation: "مثال: 90 يعني الملفات اللي آخر تعديل عليها من 90 يوم أو أكتر.")
        NumericEntry(title: "حجم الملف على الأقل", value: jobBinding(model, \.minimumSizeMB, fallback: 0), suffix: "MB", range: 0...10_000_000,
            explanation: "صفر يعني كل الأحجام. 1000 MB تقريبًا تساوي 1 GB.")
    }
}

struct DeletionRules: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Picker("بعد التأكد من النسخة", selection: jobBinding(model, \.deletionPolicy, fallback: .trash)) {
            ForEach(DeletionPolicy.allCases) { Text($0.title).tag($0) }
        }.help("طريقة الحذف لو اخترته بعد اكتمال نسخ المجموعة والتحقق منها. مش بنحذف أثناء النقل.")
        NumericEntry(title: "استنى قبل حذف الأصل", value: jobBinding(model, \.safetyDelayDays, fallback: 7), suffix: "يوم", range: 0...365,
                explanation: "لو اخترت الانتظار بعد اكتمال المجموعة، المدة تبدأ من اختيارك. صفر يعني من غير تأجيل، لكن لازم تختار الأول.")
        if model.selectedJob?.deletionPolicy == .permanent {
            Label("الحذف النهائي مش بيروح Trash. قبل تنفيذه لازم نسخة الأرشيف والأصل يكونوا متطابقين.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.red)
        } else if model.selectedJob?.deletionPolicy == .trash {
            Text("النقل لـ Trash قابل للاسترجاع. المساحة على الماك مش هتتحرر بالكامل غير لما تفضّي Trash.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("الأصل هيفضل مكانه، وتقدر تختار حذفه يدويًا بعد ما تراجع النسخ.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Picker("لو اسم الملف موجود", selection: jobBinding(model, \.conflictPolicy, fallback: .addNumber)) {
            ForEach(ConflictPolicy.allCases) { Text($0.title).tag($0) }
        }.help("لو المحتوى مطابق مش هنعمل نسخة زيادة. الاختيار ده بيطبّق لما الاسم مطابق والمحتوى مختلف.")
        if model.selectedJob?.conflictPolicy == .replace {
            Label("نسخة الأرشيف القديمة هتتبدل لو المحتوى مختلف؛ ده منفصل عن فترة أمان الأصل.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        }
    }
}

struct AdvancedRules: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        DisclosureGroup("Advanced — الاستثناءات والتفاصيل") {
            TextField("امتدادات مستثناة", text: jobBinding(model, \.excludedExtensions, fallback: ""))
                .textFieldStyle(.roundedBorder).environment(\.layoutDirection, .leftToRight)
                .help("افصل بينهم بفاصلة، زي: app,zip,psd — من غير نقطة قبل الامتداد.")
            TextField("أسماء فولدرات مستثناة", text: jobBinding(model, \.excludedFolderNames, fallback: ""))
                .textFieldStyle(.roundedBorder).environment(\.layoutDirection, .leftToRight)
                .help("أي فولدر له اسم من الأسماء دي هيتساب هو وكل اللي جواه. افصل بفاصلة.")
            Toggle("افحص الملفات المخفية", isOn: jobBinding(model, \.includeHiddenFiles, fallback: false))
                .help("غالبًا ملفات نظام أو برامج؛ فعّلها لو عارف محتاجها ليه.")
            if let id = model.selectedJob?.destinationVolumeID, !id.isEmpty {
                LabeledContent("بصمة الهارد") { Text(id).font(.caption).textSelection(.enabled).environment(\.layoutDirection, .leftToRight) }
            }
        }.help("افتح الإعدادات الإضافية لو عايز تستثني ملفات أو تشوف بصمة الهارد.")
    }
}

struct SetupWizard: View {
    @EnvironmentObject private var model: AppModel
    private let steps = ["المصدر", "الأرشيف", "القواعد", "المراجعة"]

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 9) {
                Text("نجهز مهمة الأرشفة").font(.title2).bold()
                Text("خطوات بسيطة، وبعدها هتشوف Preview قبل أي نقل.").foregroundStyle(.secondary)
                HStack {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, title in
                        Label(title, systemImage: index < model.wizardStep ? "checkmark.circle.fill" : "\(index + 1).circle.fill")
                            .font(.callout).foregroundStyle(index == model.wizardStep ? Color.accentColor : .secondary)
                        if index < steps.count - 1 { Spacer() }
                    }
                }.padding(.top, 12)
            }.padding(24)
            Divider()
            Form {
                switch model.wizardStep {
                case 0:
                    Section("اسم المهمة والفولدر الأصلي") {
                        TextField("اسم المهمة", text: jobBinding(model, \.name, fallback: ""))
                            .textFieldStyle(.roundedBorder).help("اسم يساعدك تفرق بين المهام.")
                        FolderRow(source: true)
                    }
                case 1:
                    Section("مكان الأرشيف على الهارد") {
                        FolderRow(source: false)
                        Text("هنحافظ على ترتيب الفولدرات، ونضيف الملفات في نفس الأرشيف كل مرة.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let warning = validationWarning { Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    }
                case 2:
                    Section("اختيار الملفات") { SelectionRules() }
                    Section("نتعامل مع الأصل إزاي؟") { DeletionRules() }
                default:
                    if let job = model.selectedJob {
                        Section("راجع الاختيارات") {
                            LabeledContent("المهمة", value: job.name)
                            FolderRow(source: true)
                            FolderRow(source: false)
                            LabeledContent("آخر تعديل", value: "\(job.ageDays) يوم أو أكتر")
                            LabeledContent("الأصل", value: job.deletionPolicy.title)
                            LabeledContent("فترة الأمان", value: job.deletionPolicy == .manual ? "مش مطبّقة في النسخ فقط" : "\(job.safetyDelayDays) يوم")
                            Text("الخطوة الجاية فحص بس؛ مفيش نقل ولا حذف لحد ما تراجع الملفات وتبدأ بنفسك.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Section("خليك متابع") {
                            Button("السماح بإشعارات اكتمال المهمة والأخطاء") { model.requestNotifications() }
                                .help("اختياري: macOS هيسألك تسمح بإشعارات ArchivePilot ولا لأ.")
                        }
                    }
                }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Button("أكمّل بعدين") { model.showWizard = false; model.selectedTab = 1 }
                    .help("يحفظ اختياراتك وتكمل الإعداد من صفحة الإعدادات.")
                Spacer()
                if model.wizardStep > 0 { Button("السابق") { model.wizardStep -= 1 } }
                Button(model.wizardStep == 3 ? "اعمل أول Preview" : "التالي") {
                    if model.wizardStep < 3 { model.wizardStep += 1 }
                    else { model.finishWizard() }
                }.buttonStyle(.borderedProminent).disabled(!canContinue)
                    .help("هنكمل للخطوة الجاية بعد ما تختار فولدر صحيح.")
            }.padding(20)
        }
        .frame(width: 700, height: 640)
        .environment(\.layoutDirection, .rightToLeft)
        .interactiveDismissDisabled()
    }

    private var validationWarning: String? {
        guard let job = model.selectedJob, !job.destinationPath.isEmpty else { return nil }
        do { try ArchiveEngine.validate(job); return nil }
        catch { return error.localizedDescription }
    }
    private var canContinue: Bool {
        guard let job = model.selectedJob else { return false }
        switch model.wizardStep {
        case 0: return !job.sourcePath.isEmpty && FileManager.default.fileExists(atPath: job.sourcePath)
        case 1, 3: return !job.destinationPath.isEmpty && validationWarning == nil
        default: return true
        }
    }
}
