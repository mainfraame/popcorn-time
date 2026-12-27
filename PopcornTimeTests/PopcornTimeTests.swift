import Testing
@testable import PopcornTime

@MainActor
struct PopcornTimeTests {
    @Test func contentViewCanBeCreated() {
        _ = ContentView().body
    }
}
