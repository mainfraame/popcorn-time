import Foundation
import Testing
@testable import PopcornTime

struct StreamHealthTests {
    @Test(arguments: [(1, 0, "Weak"), (3, 0, "Weak"), (8, 2, "Fair"), (20, 5, "Healthy"), (900, 100, "Healthy")])
    func moreSeedersAreHealthier(seeders: Int, leechers: Int, name: String) {
        #expect(StreamHealth(seeders: seeders, leechers: leechers).name == name)
    }

    @Test func leechersOnlyCountOnceTheyOutnumberSeeders() {
        let alone = StreamHealth(seeders: 20, leechers: 0)
        #expect(StreamHealth(seeders: 20, leechers: 20) == alone)
        #expect(StreamHealth(seeders: 20, leechers: 80).level < alone.level)
    }

    @Test(arguments: [(0, 0), (1, 5000), (100_000, 0)])
    func staysOnTheScale(seeders: Int, leechers: Int) {
        #expect((0...1).contains(StreamHealth(seeders: seeders, leechers: leechers).level))
    }

    @Test func isUnknownWithoutASeederCount() {
        #expect(Stream(url: URL(string: "popcorn://aaa")!, infohash: "aaa", fileName: nil).health == nil)
    }
}
