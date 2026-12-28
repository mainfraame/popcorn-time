import Foundation

enum TitleSort: String, CaseIterable, Sendable {
    /// The order the list comes in: trending first, or the last favorite added first.
    case original
    case name
    case rating
    case newest

    func label(original: String) -> String {
        switch self {
        case .original: original
        case .name: "A to Z"
        case .rating: "Highest Rated"
        case .newest: "Newest"
        }
    }

    /// Titles that tie, or lack a year or score, keep their order and missing values come last.
    func sorted(_ titles: [Title]) -> [Title] {
        switch self {
        case .original: titles
        case .name: titles.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .rating: titles.sorted { ($0.score ?? 0) > ($1.score ?? 0) }
        case .newest: titles.sorted { ($0.year ?? "") > ($1.year ?? "") }
        }
    }
}
