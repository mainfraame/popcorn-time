import Foundation

/// A movie that has passed the release-year check. `StreamFinder` should accept only this type,
/// so nothing can look for a copy of an unchecked title.
struct PublicDomainMovie: Hashable, Sendable {
    /// Movies released before this year are in the public domain in the United States.
    static let cutoffYear = 1931

    let title: Title
    let year: Int

    /// Returns nil for shows, undated titles and movies released in or after the cutoff year.
    init?(_ title: Title) {
        guard title.id.kind == .movie,
              let year = title.year.flatMap(Int.init),
              (1888..<Self.cutoffYear).contains(year)
        else { return nil }
        self.title = title
        self.year = year
    }
}
