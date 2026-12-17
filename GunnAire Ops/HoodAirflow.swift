import Foundation

/// CaptiveAire T&B files at https://www.captiveaire.com/catalogcontent/documents/
/// tb-worksheet-shortridge.xlsx and tb-worksheet-evergreen.xlsx. Keep readings
/// with their instrument and worksheet version so a result can be reproduced.
nonisolated enum HoodInstrument: String, CaseIterable, Codable, Hashable, Sendable {
    case shortridge, evergreen

    var label: String {
        switch self {
        case .shortridge: "Shortridge"
        case .evergreen: "Evergreen"
        }
    }

    var workbookSHA256: String {
        switch self {
        case .shortridge: "cfc3e5473512755edee71c015ebf2ce69b9bbae3a13f73f65fc7822c40318af4"
        case .evergreen: "8498c4fcb9ca878d97bf444b889656cfc4f0d4b643ff61ed3d6e7fc57be54256"
        }
    }
}

nonisolated struct HoodSize: Codable, Hashable, Sendable {
    let width: Int
    let height: Int?

    var label: String {
        if let height { return "\(width)″ × \(height)″" }
        return "\(width)″ wide"
    }
}

nonisolated enum HoodFilter: String, CaseIterable, Codable, Hashable, Sendable {
    case baffle, captrate, supply = "supply_filter", slot, condensate, psp

    var label: String {
        switch self {
        case .baffle: "Baffle"
        case .captrate: "Captrate"
        case .supply: "Supply filter"
        case .slot: "HVC / slot"
        case .condensate: "Condensate baffle"
        case .psp: "PSP supply"
        }
    }

    var tab: String {
        switch self {
        case .baffle, .captrate: "Exhaust with Baffle Filters"
        case .supply: "Supply Fan Filters"
        case .slot: "HVC or Slot Filters"
        case .condensate: "Condensate Baffle Filters"
        case .psp: "PSP Supply"
        }
    }

    var allowsAverage: Bool { self == .baffle || self == .captrate || self == .supply }

    // Width and height follow the workbook order. Swapping them changes the
    // free area of condensate filters. A nominal face area is never a fallback.
    private static let exhaust: [(Int, Int?, Double)] = [
        (10, 16, 0.78), (10, 20, 0.99), (12, 12, 0.69), (12, 16, 0.97),
        (12, 20, 1.25), (12, 24, 1.52), (16, 16, 1.35), (16, 20, 1.73),
        (16, 25, 2.22), (20, 20, 2.23), (20, 25, 2.85), (24, 24, 3.36)
    ]
    private static let supplyFilters: [(Int, Int?, Double)] = [
        (12, 12, 0.69), (12, 16, 0.97), (12, 20, 1.25), (12, 24, 1.52),
        (16, 16, 1.36), (16, 20, 1.75), (16, 25, 2.24), (20, 20, 2.25),
        (20, 25, 2.88), (24, 24, 3.36)
    ]
    private static let slotFilters: [(Int, Int?, Double)] = [(16, nil, 0.2402), (20, nil, 0.3027)]
    private static let condensateFilters: [(Int, Int?, Double)] = [
        (10, 16, 0.131), (10, 20, 0.196), (12, 16, 0.131), (12, 20, 0.196),
        (16, 16, 0.131), (16, 20, 0.196), (20, 16, 0.262), (20, 20, 0.349)
    ]

    private var areas: [(Int, Int?, Double)] {
        switch self {
        case .baffle, .captrate: Self.exhaust
        case .supply: Self.supplyFilters
        case .slot: Self.slotFilters
        case .condensate: Self.condensateFilters
        case .psp: []
        }
    }

    var sizes: [HoodSize] { areas.map { HoodSize(width: $0.0, height: $0.1) } }

    fileprivate func area(for size: HoodSize) -> Double? {
        areas.first { $0.0 == size.width && $0.1 == size.height }?.2
    }

    fileprivate func correction(instrument: HoodInstrument, width: Int) -> Double {
        switch self {
        case .baffle: instrument == .shortridge ? 1.16 : 1.28
        case .captrate: instrument == .shortridge ? 1.32 : 1.34
        case .supply: instrument == .shortridge ? 1.20 : 1.35
        case .slot, .condensate: 1
        case .psp:
            instrument == .shortridge ? (width <= 12 ? 0.83 : 0.90) : (width <= 12 ? 0.88 : 0.95)
        }
    }
}

nonisolated struct HoodInputError: LocalizedError, Hashable, Sendable {
    private let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

/// Derived only from original measurements. No intermediate value is rounded.
nonisolated struct HoodAirflow: Hashable, Sendable {
    static let pspWidths = [6, 9, 10, 12, 14, 16, 18, 20, 24]

    let cfm: Double
    let meanFPM: Double
    let area: Double
    let factor: Double

    private init(area: Double, factor: Double, readings: [Double], required: Int) throws {
        guard (1...16).contains(required), readings.count == required else {
            throw HoodInputError("Enter all planned readings, including measured zeros.")
        }
        guard readings.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw HoodInputError("Velocity readings must be finite and at least zero.")
        }
        let mean = readings.reduce(0.0) { $0 + $1 / Double(required) }
        let flow = mean * area * factor
        guard area.isFinite, area > 0, mean.isFinite, flow.isFinite else {
            throw HoodInputError("Check the dimensions and velocity readings.")
        }
        self.area = area
        self.factor = factor
        self.meanFPM = mean
        self.cfm = flow
    }

    static func filter(
        instrument: HoodInstrument, kind: HoodFilter, size: HoodSize,
        readings: [Double], verifiedAverage: Bool = false
    ) throws -> HoodAirflow {
        guard let area = kind.area(for: size) else {
            throw HoodInputError("Choose a listed filter size for this method.")
        }
        return try HoodAirflow(
            area: area, factor: kind.correction(instrument: instrument, width: size.width),
            readings: readings, required: verifiedAverage && kind.allowsAverage ? 1 : 3
        )
    }

    static func psp(
        instrument: HoodInstrument, length: Double, width: Int, dividers: Int,
        readings: [Double], expectedPoints: Int
    ) throws -> HoodAirflow {
        guard pspWidths.contains(width), (0...10_000).contains(dividers) else {
            throw HoodInputError("Choose a listed plenum width and a nonnegative number of blanks.")
        }
        let freeLength = length - 2 - 2 * Double(dividers)
        guard freeLength.isFinite, freeLength > 0 else {
            throw HoodInputError("Check the plenum length and number of blanks.")
        }
        guard (1...16).contains(expectedPoints) else {
            throw HoodInputError("Choose 1 to 16 planned readings.")
        }
        return try HoodAirflow(
            area: freeLength * (Double(width) / 144),
            factor: HoodFilter.psp.correction(instrument: instrument, width: width),
            readings: readings, required: expectedPoints
        )
    }

    /// Pass the components of a single circuit. An incomplete set has no total.
    static func total(_ rows: [(String, HoodAirflow?)]) throws -> Double? {
        let keys = rows.map { $0.0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !keys.contains(""), Set(keys).count == rows.count else {
            throw HoodInputError("Identify each measured component uniquely.")
        }
        guard !rows.isEmpty else { return nil }
        var sum = 0.0
        for (_, flow) in rows {
            guard let flow else { return nil }
            sum += flow.cfm
        }
        guard sum.isFinite else { throw HoodInputError("Check the total airflow.") }
        return sum
    }

    static func cfmPerFoot(cfm: Double, hoodInches: Double) throws -> Double {
        let result = cfm / hoodInches * 12
        guard cfm.isFinite, cfm >= 0, hoodInches.isFinite, hoodInches > 0, result.isFinite else {
            throw HoodInputError("Check the airflow and enter a positive hood length.")
        }
        return result
    }

    /// A manual estimate for comparable steady conditions. Always remeasure.
    static func estimateHz(
        current: Double, actual: Double, design: Double, minimum: Double, maximum: Double
    ) throws -> Double {
        guard minimum.isFinite, maximum.isFinite, minimum >= 0, minimum < maximum,
              current.isFinite, current > 0, current >= minimum, current <= maximum else {
            throw HoodInputError("The current Hz must be within the verified operating limits.")
        }
        guard actual.isFinite, actual > 0, design.isFinite, design > 0 else {
            throw HoodInputError("Both measured and design airflow must exceed zero to estimate Hz.")
        }
        let result = current * (design / actual)
        guard result.isFinite, result > 0, result >= minimum, result <= maximum else {
            throw HoodInputError("Estimated frequency falls outside the verified operating limits.")
        }
        return result
    }

    // Zero volts does not imply zero Hz. Never extrapolate through deadband or saturation.
    private static func verifySegment(
        _ lowVolts: Double, _ lowHz: Double, _ highVolts: Double, _ highHz: Double
    ) throws {
        guard lowVolts >= 0, lowVolts < highVolts, highVolts <= 10,
              lowHz >= 0, lowHz < highHz, highHz.isFinite else {
            throw HoodInputError("Enter two increasing calibration points within the linear 0–10 V range.")
        }
    }

    static func estimateHz(
        volts: Double, lowVolts: Double, lowHz: Double, highVolts: Double, highHz: Double
    ) throws -> Double {
        try verifySegment(lowVolts, lowHz, highVolts, highHz)
        guard volts >= lowVolts, volts <= highVolts else {
            throw HoodInputError("The present voltage is outside the verified calibration range.")
        }
        return lowHz + (highHz - lowHz) * ((volts - lowVolts) / (highVolts - lowVolts))
    }

    static func estimateVolts(
        targetHz: Double, lowVolts: Double, lowHz: Double, highVolts: Double, highHz: Double
    ) throws -> Double {
        try verifySegment(lowVolts, lowHz, highVolts, highHz)
        guard targetHz > 0, targetHz >= lowHz, targetHz <= highHz else {
            throw HoodInputError("Estimated Hz falls outside the verified calibration range.")
        }
        return lowVolts + (highVolts - lowVolts) * ((targetHz - lowHz) / (highHz - lowHz))
    }
}

/// Explicit design labels from a drawing, offered for review only. A conflict
/// produces separate candidates and can never overwrite a field measurement.
nonisolated struct HoodDesign: Codable, Hashable, Sendable {
    let page: Int
    let sheet: String
    let revision: String
    let equipmentTag: String
    let stream: String
    let cfm: Double
    let evidence: String

    static func candidates(text: String, page: Int, sheet: String, revision: String) throws -> [HoodDesign] {
        guard page > 0, !sheet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HoodInputError("Identify the page, sheet and drawing revision.")
        }
        let pattern = #"^\s*((?:H|EH|EF|MAU|MUA|SF)[- ][0-9]+[A-Z]?)\s*[:|—–-]\s*"#
            + #"(?:design\s+(exhaust|make[ -]?up air)|(exhaust|make[ -]?up air)\s+design)\s*[:=]?\s*"#
            + #"((?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?)\s*CFM\s*$"#
        let matcher = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        var results: [HoodDesign] = []
        for raw in text.split(whereSeparator: \.isNewline) where raw.utf16.count <= 200 {
            let line = String(raw)
            guard let match = matcher.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else {
                continue
            }
            func capture(_ index: Int) -> String? {
                guard let range = Range(match.range(at: index), in: line) else { return nil }
                return String(line[range])
            }
            guard let equipment = capture(1), let air = capture(2) ?? capture(3),
                  let number = capture(4)?.replacingOccurrences(of: ",", with: ""),
                  let cfm = Double(number), cfm.isFinite, cfm > 0 else {
                throw HoodInputError("Check the design CFM on the source drawing.")
            }
            results.append(HoodDesign(
                page: page, sheet: sheet, revision: revision,
                equipmentTag: equipment.uppercased().replacingOccurrences(of: " ", with: "-"),
                stream: air.lowercased() == "exhaust" ? "exhaust" : "makeup",
                cfm: cfm, evidence: line.trimmingCharacters(in: .whitespacesAndNewlines)
            ))
        }
        return results
    }

    func reviewedCFM(equipmentTag: String, stream: String, activeRevision: String, accepted: Bool) throws -> Double {
        guard accepted, self.equipmentTag == equipmentTag, self.stream == stream,
              revision == activeRevision, cfm.isFinite, cfm > 0 else {
            throw HoodInputError("Review the current drawing, equipment tag and airflow type.")
        }
        return cfm
    }
}
