import Foundation

/// The app keeps one address as one line of text; QuickBooks splits it into
/// street lines, city, state and ZIP. Reading only the first street line lost
/// the rest, so every import goes through here.
extension QuickBooksAddress {
    var singleLine: String? {
        let street = [Line1, Line2, Line3, Line4, Line5].compactMap(Self.clean)
        let region = [CountrySubDivisionCode, PostalCode].compactMap(Self.clean).joined(separator: " ")
        var parts = street
        // An address the app sent earlier is complete in the first line.
        let written = street.joined(separator: ", ").lowercased()
        let locality = [Self.clean(City), region.isEmpty ? nil : region].compactMap { $0 }
        if !locality.isEmpty, !written.hasSuffix(locality.joined(separator: ", ").lowercased()) {
            parts += locality
        }
        if let country = Self.clean(Country), !["US", "USA", "UNITED STATES"].contains(country.uppercased()) {
            parts.append(country)
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// Whether the app's text describes this address. Text that only adds a
    /// city to a street QuickBooks has alone is more complete, not different.
    func agrees(with text: String?) -> Bool {
        let local = Self.comparable(text)
        guard !local.isEmpty else { return false }
        let first = Self.comparable(Line1)
        if local == Self.comparable(singleLine) || local == first { return true }
        let isStreetOnly = [Line2, Line3, Line4, Line5, City, CountrySubDivisionCode, PostalCode]
            .allSatisfy { Self.clean($0) == nil }
        return isStreetOnly && !first.isEmpty && local.hasPrefix(first + ",")
    }

    nonisolated private static func clean(_ value: String?) -> String? {
        let text = (value ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    private static func comparable(_ value: String?) -> String { (clean(value) ?? "").lowercased() }
}
