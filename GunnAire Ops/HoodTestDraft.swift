import Foundation

nonisolated enum HoodStream: String, CaseIterable, Codable, Sendable {
    case exhaust, makeup
    var label: String { self == .exhaust ? "Exhaust" : "Make-up air" }
    var methods: [HoodFilter] { self == .exhaust ? [.baffle, .captrate, .slot, .condensate] : [.supply, .psp] }
}

private extension String {
    nonisolated var clean: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    nonisolated func measurement(_ label: String) throws -> Double {
        guard !clean.isEmpty, clean.allSatisfy({ $0.isNumber || $0 == "." }),
              let value = Double(clean), value.isFinite else {
            throw HoodInputError("Enter \(label) as a nonnegative number.")
        }
        return value
    }
}

nonisolated struct HoodMeasurement: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var method: HoodFilter
    var size: HoodSize?
    var average = false
    var width = 12
    var length = ""
    var blanks = 0
    var points = 3
    var velocities = ["", "", ""]

    init(method: HoodFilter) {
        id = UUID()
        self.method = method
    }

    var count: Int { method == .psp ? points : (method.allowsAverage && average ? 1 : 3) }

    func flow(instrument: HoodInstrument) throws -> HoodAirflow {
        guard velocities.count == count else { throw HoodInputError("Check the number of readings.") }
        let fpm = try velocities.map { try $0.measurement("every FPM reading") }
        if method == .psp {
            return try .psp(instrument: instrument, length: length.measurement("plenum length"),
                            width: width, dividers: blanks, readings: fpm, expectedPoints: points)
        }
        guard let size else { throw HoodInputError("Choose the measured filter size.") }
        return try .filter(instrument: instrument, kind: method, size: size, readings: fpm, verifiedAverage: average)
    }

    func detail(_ flow: HoodAirflow, index: Int, instrument: HoodInstrument) -> String {
        let dimensions = method == .psp ? "\(length)″ × \(width)″, \(blanks) blanks" : size?.label ?? ""
        let samples = velocities.joined(separator: ", ")
        let source = average && method.allowsAverage ? "Field average" : "Samples"
        return "\(index). \(method.label) • \(dimensions) • \(instrument.label)\n" +
            "\(source) \(samples) FPM\n" +
            "\(flow.meanFPM.formatted()) FPM × \(flow.area.formatted(.number.precision(.fractionLength(0...4)))) ft² × \(flow.factor.formatted()) = \(flow.cfm.formatted()) CFM"
    }
}

nonisolated struct HoodControl: Codable, Equatable, Sendable {
    nonisolated enum Mode: String, CaseIterable, Codable, Sendable {
        case none = "No estimate", frequency = "Hz", voltage = "0–10 V"
    }
    var mode = Mode.none
    var current = ""
    var lowHz = ""
    var highHz = ""
    var lowV = ""
    var highV = ""
    var source = ""

    func estimate(actual: Double, design: Double) throws -> String {
        guard mode != .none else { return "No adjustment estimated." }
        let low = try lowHz.measurement("minimum Hz")
        let high = try highHz.measurement("maximum Hz")
        let reading = try current.measurement("current setting")
        let calibrated = mode == .voltage
        let start = try calibrated ? lowV.measurement("low volts") : 0
        let end = try calibrated ? highV.measurement("high volts") : 0
        let hz = try calibrated ? HoodAirflow.estimateHz(volts: reading, lowVolts: start, lowHz: low,
                                                        highVolts: end, highHz: high) : reading
        let target = try HoodAirflow.estimateHz(current: hz, actual: actual, design: design, minimum: low, maximum: high)
        let result = target.formatted(.number.precision(.fractionLength(2))) + " Hz"
        let range: String
        let settings: String
        if calibrated {
            let volts = try HoodAirflow.estimateVolts(targetHz: target, lowVolts: start, lowHz: low,
                                                      highVolts: end, highHz: high)
            range = "\(lowV) V at \(lowHz) Hz to \(highV) V at \(highHz) Hz"
            settings = "\(current) V → \(volts.formatted(.number.precision(.fractionLength(2)))) V (\(result))"
        } else {
            range = "\(lowHz)–\(highHz) Hz"
            settings = "\(current) Hz → \(result)"
        }
        guard !source.clean.isEmpty else { throw HoodInputError("Identify the verified range or calibration source.") }
        return "Estimate only • \(settings).\n\(range) • \(source.clean)"
    }
}

nonisolated struct HoodCircuit: Identifiable, Codable, Equatable, Sendable {
    private(set) var id = UUID()
    var stream: HoodStream
    var tag = ""
    var instrument: HoodInstrument?
    var rows: [HoodMeasurement]
    var design = ""
    var drawing: HoodDesign?
    var drawingDigest: String?
    var control = HoodControl()

    init(_ stream: HoodStream) {
        self.stream = stream
        rows = [HoodMeasurement(method: stream == .exhaust ? .baffle : .supply)]
    }

    var canonicalTag: String { tag.clean.uppercased().replacingOccurrences(of: " ", with: "-") }

    mutating func apply(_ value: HoodDesign, digest: String) throws {
        guard value.stream == stream.rawValue, value.equipmentTag == canonicalTag,
              digest.count == 64, digest.allSatisfy(\.isHexDigit) else {
            throw HoodInputError("Select a matching fan tag and air stream on the current drawing.")
        }
        drawing = value
        drawingDigest = digest
        design = String(value.cfm)
    }

    func measured() throws -> (total: Double, details: [String]) {
        guard let instrument else { throw HoodInputError("Choose the instrument used in the field.") }
        if stream == .makeup && Set(rows.map(\.method)).count > 1 {
            throw HoodInputError("Use one measurement plane per supply fan to avoid counting the same airflow twice.")
        }
        var flows: [(String, HoodAirflow?)] = []
        var details: [String] = []
        for (index, row) in rows.enumerated() {
            guard stream.methods.contains(row.method) else { throw HoodInputError("Check the measurement method.") }
            let flow = try row.flow(instrument: instrument)
            flows.append((row.id.uuidString, flow))
            details.append(row.detail(flow, index: index + 1, instrument: instrument))
        }
        guard let total = try HoodAirflow.total(flows) else { throw HoodInputError("Enter at least one measurement.") }
        let tabs = Set(rows.map { $0.method.tab }).sorted().joined(separator: ", ")
        details.append("CaptiveAire • \(instrument.label) • \(tabs)\nWorkbook SHA-256 \(instrument.workbookSHA256)")
        return (total, details)
    }

    func report() throws -> HoodReport.Circuit {
        guard !canonicalTag.isEmpty else { throw HoodInputError("Enter the \(stream.label) fan tag.") }
        let target = try design.measurement("design CFM")
        guard target > 0 else { throw HoodInputError("Design CFM must be positive.") }
        let source: String
        if let drawing {
            guard let digest = drawingDigest, digest.count == 64, digest.allSatisfy(\.isHexDigit),
                  drawing.equipmentTag == canonicalTag, drawing.stream == stream.rawValue,
                  drawing.cfm == target else { throw HoodInputError("Review the drawing again or enter a manual design value.") }
            source = "\(drawing.sheet) · Rev \(drawing.revision) · p. \(drawing.page) · \(drawing.evidence)\nSHA-256 \(digest)"
        } else {
            source = "Manual design entry"
        }
        let value = try measured()
        return HoodReport.Circuit(tag: canonicalTag, stream: stream.label, design: target, measured: value.total,
            designSource: source, adjustment: try control.estimate(actual: value.total, design: target), rows: value.details)
    }
}

nonisolated struct HoodTestDraft: Codable, Equatable, Sendable {
    // NC county directory https://www.nc.gov/your-government/county-government-websites
    // Forsyth and Mecklenburg continue through their separate local procedures.
    static let counties = [
        "Alamance", "Alexander", "Alleghany", "Anson", "Ashe", "Avery", "Beaufort",
        "Bertie", "Bladen", "Brunswick", "Buncombe", "Burke", "Cabarrus", "Caldwell",
        "Camden", "Carteret", "Caswell", "Catawba", "Chatham", "Cherokee", "Chowan",
        "Clay", "Cleveland", "Columbus", "Craven", "Cumberland", "Currituck", "Dare",
        "Davidson", "Davie", "Duplin", "Durham", "Edgecombe", "Franklin", "Gaston",
        "Gates", "Graham", "Granville", "Greene", "Guilford", "Halifax", "Harnett",
        "Haywood", "Henderson", "Hertford", "Hoke", "Hyde", "Iredell", "Jackson",
        "Johnston", "Jones", "Lee", "Lenoir", "Lincoln", "Macon", "Madison",
        "Martin", "McDowell", "Mitchell", "Montgomery", "Moore", "Nash", "New Hanover",
        "Northampton", "Onslow", "Orange", "Pamlico", "Pasquotank", "Pender", "Perquimans",
        "Person", "Pitt", "Polk", "Randolph", "Richmond", "Robeson", "Rockingham",
        "Rowan", "Rutherford", "Sampson", "Scotland", "Stanly", "Stokes", "Surry",
        "Swain", "Transylvania", "Tyrrell", "Union", "Vance", "Wake", "Warren",
        "Washington", "Watauga", "Wayne", "Wilkes", "Wilson", "Yadkin", "Yancey"
    ]
    static let results = ["Pass", "Fail", "Inconclusive", "Not performed"]
    var date = Date()
    var county = ""
    var authority = ""
    var permit = ""
    var technician = ""
    var witness = ""
    var result = ""
    var notes = ""
    var circuits = [HoodCircuit(.exhaust), HoodCircuit(.makeup)]

    func report(customer: String, address: String, jobID: UUID) throws -> HoodReport {
        guard !customer.clean.isEmpty, !address.clean.isEmpty else { throw HoodInputError("Confirm a customer and site address on this job.") }
        guard Self.counties.contains(county) else { throw HoodInputError("Select an eligible North Carolina county.") }
        guard !authority.clean.isEmpty, !permit.clean.isEmpty else { throw HoodInputError("Enter the permitting authority and permit number.") }
        guard !technician.clean.isEmpty, Self.results.contains(result) else {
            throw HoodInputError("Enter the technician and select the observed capture and containment result.")
        }
        guard !circuits.isEmpty, circuits.contains(where: { $0.stream == .exhaust }) else {
            throw HoodInputError("Include the exhaust readings.")
        }
        var seen = Set<String>()
        let reports = try circuits.map { item in
            let report = try item.report()
            guard seen.insert(item.stream.rawValue + "/" + item.canonicalTag).inserted else {
                throw HoodInputError("Each fan must appear once per air stream. Combine its readings.")
            }
            return report
        }
        return HoodReport(customer: customer, address: address, jobID: jobID, testDate: date, county: county,
            authority: authority.clean, permit: permit.clean, technician: technician.clean,
            witness: witness.clean.isEmpty ? "No witness recorded" : witness.clean,
            result: result, notes: notes.clean, circuits: reports)
    }
}
