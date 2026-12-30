import AppKit
import DbZipCore
import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Group {
            Button(appModel.pendingJobs.isEmpty ? "待处理…" : "待处理 (\(appModel.pendingCount))…") {
                openWindow.openAndActivate(id: "pending")
            }

            Button(appModel.extractSessions.isEmpty ? "解压历史…" : "解压历史 (\(appModel.extractSessions.count))…") {
                appModel.refreshExtractSessions()
                openWindow.openAndActivate(id: "extractHistory")
            }

            Button("选择 zip…") {
                appModel.chooseZipManually()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    if appModel.activeCoordinator != nil {
                        openWindow.openAndActivate(id: "wizard")
                    }
                }
            }

            Divider()

            if appModel.watchingStarting {
                Text("正在检查目录访问…")
            }
            if appModel.settings.watchingEnabled {
                Button("暂停监听") { appModel.stopWatching() }
            } else {
                Button("开始监听") { appModel.startWatching() }
            }

            Button("设置…") {
                openSettings()
                WindowFront.activateApp()
            }

            Divider()

            Button("退出") {
                appModel.requestQuit()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openWizardWindow)) { _ in
            openWindow.openAndActivate(id: "wizard")
        }
        .onReceive(NotificationCenter.default.publisher(for: .openPendingListWindow)) { _ in
            openWindow.openAndActivate(id: "pending")
        }
        .onReceive(NotificationCenter.default.publisher(for: .openExtractHistoryWindow)) { _ in
            openWindow.openAndActivate(id: "extractHistory")
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { appModel.pendingUserMessage != nil },
                set: { if !$0 { appModel.pendingUserMessage = nil } }
            )
        ) {
            Button("打开解压历史") {
                appModel.pendingUserMessage = nil
                appModel.refreshExtractSessions()
                openWindow.openAndActivate(id: "extractHistory")
            }
            Button("好", role: .cancel) {
                appModel.pendingUserMessage = nil
            }
        } message: {
            Text(appModel.pendingUserMessage ?? "")
        }
        .alert(
            "不符合匹配规则",
            isPresented: Binding(
                get: { appModel.manualMismatch != nil },
                set: { if !$0 { appModel.manualMismatch = nil } }
            )
        ) {
            Button("仍要处理") {
                appModel.forceProcessMismatchedZip()
                openWindow.openAndActivate(id: "wizard")
            }
            Button("取消", role: .cancel) {
                appModel.manualMismatch = nil
            }
        } message: {
            Text(appModel.manualMismatch?.reason ?? "")
        }
    }
}
