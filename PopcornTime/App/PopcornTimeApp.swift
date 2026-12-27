import SwiftUI

@main
struct PopcornTimeApp: App {
    init() {
        // AsyncImage and CatalogClient both use this cache. The default is too small for
        // artwork, which the image server lets us keep for 60 days.
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 512 * 1024 * 1024)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
