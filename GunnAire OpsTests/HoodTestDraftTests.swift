import Foundation
import Testing
@testable import GunnAire_Ops

struct HoodTestDraftTests {
    static func sample() -> HoodTestDraft {
        var draft = HoodTestDraft()
        draft.authority = "Test authority"
        draft.county = "Durham"
        draft.permit = "Test permit"
        draft.technician = "Fixture"
        draft.result = "Inconclusive"
        for n in draft.circuits.indices {
            draft.circuits[n].tag = n == 0 ? "EF-1" : "MAU-1"
            draft.circuits[n].instrument = .shortridge
            draft.circuits[n].design = n == 0 ? "2025" : "1625"
            draft.circuits[n].rows[0].size = HoodSize(width: 16, height: 20)
            draft.circuits[n].rows[0].velocities = ["295", "300", "305"]
        }
        return draft
    }

    private func report(_ draft: HoodTestDraft) throws -> HoodReport {
        try draft.report(customer: "Fixture", address: "Test site", jobID: UUID())
    }

    @Test func deviceDraftRoundTripPreservesIdentityAndSeparateStreams() throws {
        let draft = Self.sample()
        let reopened = try JSONDecoder().decode(HoodTestDraft.self, from: JSONEncoder().encode(draft))
        #expect(reopened == draft)
        let circuits = try report(reopened).circuits
        #expect(circuits.map(\.design) == [2025, 1625])
        #expect(abs(circuits[0].measured - 602.04) < 0.00001)
        #expect(abs(circuits[1].measured - 630) < 0.00001)
    }

    @Test func missingReadingsDoNotBecomeZero() throws {
        var draft = Self.sample()
        draft.circuits[0].rows[0].velocities = ["0", "0", ""]
        #expect(throws: HoodInputError.self) { try report(draft) }
        draft.circuits[0].rows[0].velocities[2] = "0"
        #expect(try report(draft).circuits[0].measured == 0)
        draft.circuits[0].control = HoodControl(mode: .frequency, current: "50", lowHz: "30", highHz: "60", source: "Drive")
        #expect(throws: HoodInputError.self) { try report(draft) }
    }

    @Test func duplicateFansComponentsAndMeasurementPlanesAreRejected() throws {
        var draft = Self.sample()
        var other = Self.sample().circuits[0]
        other.tag = " ef 1 "
        draft.circuits.append(other)
        #expect(throws: HoodInputError.self) { try report(draft) }
        draft = Self.sample()
        let row = draft.circuits[0].rows[0]
        draft.circuits[0].rows.append(row)
        #expect(throws: HoodInputError.self) { try report(draft) }
        draft = Self.sample()
        var psp = HoodMeasurement(method: .psp)
        psp.length = "60"
        psp.velocities = ["55", "63", "59"]
        draft.circuits[1].rows.append(psp)
        #expect(throws: HoodInputError.self) { try report(draft) }
    }

    @Test func noUnverifiedJurisdictionsOrImplicitPass() throws {
        #expect(Set(HoodTestDraft.counties).count == 98)
        var draft = Self.sample()
        for county in ["Forsyth", "Mecklenburg", "", "Unknown"] {
            draft.county = county
            #expect(throws: HoodInputError.self) { try report(draft) }
        }
        draft.county = "Wake"
        draft.result = ""
        #expect(throws: HoodInputError.self) { try report(draft) }
    }

    @Test func reviewedDrawingIsBoundToTheMeasuredFan() throws {
        var draft = Self.sample()
        let source = HoodDesign(page: 3, sheet: "M2", revision: "B", equipmentTag: "EF-1",
                                stream: "exhaust", cfm: 700, evidence: "EF-1: design exhaust 700 CFM")
        let digest = String(repeating: "a", count: 64)
        try draft.circuits[0].apply(source, digest: digest)
        let circuit = try report(draft).circuits[0]
        #expect(circuit.design == 700)
        #expect(abs(circuit.measured - 602.04) < 0.00001)
        #expect(circuit.designSource.contains(digest))
        draft.circuits[0].tag = "EF-2"
        #expect(throws: HoodInputError.self) { try report(draft) }
        #expect(throws: HoodInputError.self) { try draft.circuits[1].apply(source, digest: digest) }
    }

    @Test func controlRangeAppliesToBothActualAndProposedSpeed() throws {
        let control = HoodControl(mode: .voltage, current: "6", lowHz: "20", highHz: "60",
                                  lowV: "2", highV: "10", source: "Test curve")
        let result = try control.estimate(actual: 1000, design: 1250)
        #expect(result.contains("8") && result.contains("50"))
        #expect(throws: HoodInputError.self) { try control.estimate(actual: 1000, design: 1600) }
    }
}
