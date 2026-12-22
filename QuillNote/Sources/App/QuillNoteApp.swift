import SwiftUI

@main
struct QuillNoteApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var templates = TemplateStore()

    var body: some Scene {
        WindowGroup {
            // P1 PoC 开关：设置环境变量 ZOOM_POC=1 可进入坐标架构验证页，
            // 默认仍走原 LibraryView，正常启动零影响。
            if ProcessInfo.processInfo.environment["ZOOM_POC"] == "1" {
                ZoomPoCView()
            } else {
                LibraryView()
                    .environmentObject(library)
                    .environmentObject(templates)
            }
        }
    }
}
