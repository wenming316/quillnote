import SwiftUI

@main
struct QuillNoteApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var templates = TemplateStore()

    var body: some Scene {
        WindowGroup {
            // P1 PoC 分支默认直接进入坐标架构验证页（自签安装无法注入环境变量）。
            // 如需临时回到常规界面，可将启动参数 ZOOM_POC 设为 "0"。
            if ProcessInfo.processInfo.environment["ZOOM_POC"] == "0" {
                LibraryView()
                    .environmentObject(library)
                    .environmentObject(templates)
            } else {
                ZoomPoCView()
            }
        }
    }
}
