import SwiftUI

@main
struct QuillNoteApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var templates = TemplateStore()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(library)
                .environmentObject(templates)
        }
    }
}
