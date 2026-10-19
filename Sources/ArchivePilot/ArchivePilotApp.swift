import SwiftUI

@main
struct ArchivePilotApp: App {
    @NSApplicationDelegateAdaptor(ArchiveAppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView()
                .environmentObject(model)
                .environment(\.layoutDirection, .rightToLeft)
                .frame(minWidth: 1120, minHeight: 740)
                .onAppear { ArchiveAppDelegate.model = model }
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(after: .newItem) {
                Button("مهمة أرشفة جديدة") { model.addJob() }
                    .keyboardShortcut("n", modifiers: [.command])
                    .disabled(model.isWorking)
            }
        }

        MenuBarExtra("ArchivePilot", systemImage: "archivebox.fill") {
            MenuBarView().environmentObject(model)
        }
    }
}

private struct MenuBarView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.statusText)
        if model.isWorking {
            Text(model.activeStage)
            if !model.activeFile.isEmpty { Text(model.activeFile) }
            ProgressView(value: model.progress)
            if model.supportsPause {
                Button(model.isPaused ? "جارٍ الحفظ…" : "Pause وحفظ") { model.togglePause() }
                    .disabled(model.isPaused)
                    .help("استنى لحد ما المشروع يتحفظ بعد الملف الحالي، وبعدها تقدر تقفل التطبيق.")
            }
        } else if let session = model.pausedSession {
            Text("المشروع محفوظ للاستكمال")
            Button("استكمال \(session.job.name)") { model.resumeSession(session.id) }.disabled(!model.sessionIsConnected(session))
        }
        Button("فتح ArchivePilot") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        .help("افتح النافذة الرئيسية.")
        Divider()
        Button("إنهاء التطبيق") { model.requestQuit() }
            .help("يقفل التطبيق والشغل في الخلفية. لو فيه عملية شغالة، الأفضل توقفها الأول.")
    }
}

@MainActor
final class ArchiveAppDelegate: NSObject, NSApplicationDelegate {
    static weak var model: AppModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = Self.model, model.isWorking else { return .terminateNow }
        model.requestQuit()
        return .terminateCancel
    }
}
