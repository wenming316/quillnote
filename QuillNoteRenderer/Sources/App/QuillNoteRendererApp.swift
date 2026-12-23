import SwiftUI

@main
struct QuillNoteRendererApp: App {
    @StateObject private var library = RendererLibrary()

    var body: some Scene {
        WindowGroup {
            RendererLibraryView()
                .environmentObject(library)
        }
    }
}
