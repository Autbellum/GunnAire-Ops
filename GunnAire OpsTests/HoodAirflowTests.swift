import Foundation
import Testing
@testable import GunnAire_Ops

struct HoodAirflowTests {
    private let standard = HoodSize(width: 16, height: 20)

    @Test func sameFaceSizeUsesInstrumentAndFilterSpecificAreaAndFactor() throws {
        let examples: [(HoodInstrument, HoodFilter, Double, Double, Double)] = [
            (.shortridge, .baffle, 1.73, 1.16, 602.04),
            (.evergreen, .baffle, 1.73, 1.28, 664.32),
            (.shortridge, .captrate, 1.73, 1.32, 685.08),
            (.evergreen, .captrate, 1.73, 1.34, 695.46),
            (.shortridge, .supply, 1.75, 1.20, 630),
            (.evergreen, .supply, 1.75, 1.35, 708.75)
        ]
        for (instrument, kind, area, factor, expected) in examples {
            let measurement = try HoodAirflow.filter(
                instrument: instrument, kind: kind, size: standard, readings: [290, 300, 310]
            )
            #expect(measurement.meanFPM == 300)
            #expect(measurement.area == area)
            #expect(measurement.factor == factor)
            #expect(abs(measurement.cfm - expected) < 1e-9)
            let fieldAverage = try HoodAirflow.filter(
                instrument: instrument, kind: kind, size: standard, readings: [300], verifiedAverage: true
            )
            #expect(fieldAverage == measurement)
        }
    }

    @Test func orientationMattersAndSlotsRequireThreeReadings() throws {
        let mirrored = HoodSize(width: 20, height: 16)
        let slot = HoodSize(width: 16, height: nil)
        let cases: [(HoodFilter, HoodSize, Double)] = [
            (.condensate, standard, 39.2), (.condensate, mirrored, 52.4), (.slot, slot, 48.04)
        ]
        for (kind, size, expected) in cases {
            let measured = try HoodAirflow.filter(
                instrument: .evergreen, kind: kind, size: size, readings: [100, 200, 300]
            )
            #expect(abs(measured.cfm - expected) < 1e-9)
            #expect(throws: HoodInputError.self) {
                try HoodAirflow.filter(instrument: .evergreen, kind: kind, size: size,
                                       readings: [200], verifiedAverage: true)
            }
        }
        #expect(throws: HoodInputError.self) {
            try HoodAirflow.filter(instrument: .evergreen, kind: .baffle, size: mirrored, readings: [1, 2, 3])
        }
    }

    @Test func plannedPSPMeasurementsRespectBlankDeductionsAndWidthBoundary() throws {
        let cases: [(HoodInstrument, Int, Double)] = [
            (.shortridge, 12, 0.83), (.evergreen, 12, 0.88),
            (.shortridge, 14, 0.90), (.evergreen, 14, 0.95)
        ]
        for (instrument, width, factor) in cases {
            let flow = try HoodAirflow.psp(
                instrument: instrument, length: 96, width: width, dividers: 2,
                readings: [190, 210], expectedPoints: 2
            )
            #expect(flow.factor == factor)
            let expected = 200.0 * 90.0 * Double(width) * factor / 144.0
            #expect(abs(flow.cfm - expected) < 1e-9)
        }
        let invalid: [(Double, Int, Int, Int)] = [
            (96, 13, 2, 2), (96, 12, -1, 2), (96, 12, Int.max, 2),
            (96, 12, 2, 3), (96, 12, 2, 17), (6, 12, 2, 2), (.infinity, 12, 2, 2)
        ]
        for (length, width, blanks, count) in invalid {
            #expect(throws: HoodInputError.self) {
                try HoodAirflow.psp(instrument: .shortridge, length: length, width: width,
                                    dividers: blanks, readings: [190, 210], expectedPoints: count)
            }
        }
    }

    @Test func partialReadingsAndNonfiniteResultsNeverBecomeZeroOrATotal() throws {
        let bad: [[Double]] = [
            [], [1], [0, 0], [0, 0, 0, 0], [1, -1, 3], [.infinity, 0, 0], [0, .nan, 2],
            Array(repeating: .greatestFiniteMagnitude, count: 3)
        ]
        for readings in bad {
            #expect(throws: HoodInputError.self) {
                try HoodAirflow.filter(instrument: .evergreen, kind: .baffle, size: standard, readings: readings)
            }
        }
        let zero = try HoodAirflow.filter(
            instrument: .shortridge, kind: .baffle, size: standard, readings: [0, 0, 0]
        )
        let flow = try HoodAirflow.filter(
            instrument: .shortridge, kind: .baffle, size: standard, readings: [300, 300, 300]
        )
        #expect(try HoodAirflow.total([]) == nil)
        #expect(try HoodAirflow.total([("A", zero)]) == 0)
        #expect(try HoodAirflow.total([("A", flow), ("B", nil)]) == nil)
        #expect(throws: HoodInputError.self) { try HoodAirflow.total([("A", flow), (" A ", flow)]) }
        #expect(throws: HoodInputError.self) { try HoodAirflow.total([(" ", flow)]) }
        let sum = try #require(try HoodAirflow.total([("A", flow), ("B", flow)]))
        let rate = try HoodAirflow.cfmPerFoot(cfm: sum, hoodInches: 126)
        #expect(abs(rate - 1204.08 / 10.5) < 1e-9)
        #expect(throws: HoodInputError.self) { try HoodAirflow.cfmPerFoot(cfm: sum, hoodInches: 0) }
    }

    @Test func estimatesInterpolateOnlyInTheCalibratedSegment() throws {
        let current = try HoodAirflow.estimateHz(volts: 5.5, lowVolts: 2, lowHz: 20, highVolts: 9, highHz: 60)
        #expect(current == 40)
        let target = try HoodAirflow.estimateHz(current: current, actual: 2000, design: 2500, minimum: 20, maximum: 60)
        #expect(target == 50)
        #expect(try HoodAirflow.estimateVolts(targetHz: target, lowVolts: 2, lowHz: 20, highVolts: 9, highHz: 60) == 7.25)
        let invalid: [(Double, Double, Double, Double, Double)] = [
            (40, 0, 2300, 20, 60), (40, 2000, 4000, 20, 60), (65, 2000, 1900, 20, 60),
            (40, 2000, 1800, 60, 20), (40, 2000, 0, 0, 60), (40, .nan, 1800, 20, 60),
            (40, 2000, 1800, 20, .infinity)
        ]
        for (hz, actual, design, minimum, maximum) in invalid {
            #expect(throws: HoodInputError.self) {
                try HoodAirflow.estimateHz(current: hz, actual: actual, design: design, minimum: minimum, maximum: maximum)
            }
        }
        #expect(throws: HoodInputError.self) {
            try HoodAirflow.estimateHz(volts: 1, lowVolts: 2, lowHz: 20, highVolts: 9, highHz: 60)
        }
        let invalidVoltage: [(Double, Double, Double, Double, Double)] = [
            (65, 2, 20, 9, 60), (40, 2, 20, 12, 60), (40, 2, 30, 9, 30), (40, 9, 20, 2, 60)
        ]
        for (hz, v1, hz1, v2, hz2) in invalidVoltage {
            #expect(throws: HoodInputError.self) {
                try HoodAirflow.estimateVolts(targetHz: hz, lowVolts: v1, lowHz: hz1, highVolts: v2, highHz: hz2)
            }
        }
    }

    @Test func drawingRequiresTagDesignUnitsAndCurrentReviewAndPreservesConflicts() throws {
        let text = """
            H-1: Design exhaust: 2,615 CFM
            mau 1 | Make-up air design = 2,100 CFM
            EF-1: Actual exhaust 2,400 CFM
            EF-2: Design exhaust 2,600 FPM
            Design exhaust: 2,700 CFM
            H-2: Design exhaust: 3,100 CFM and 120 V
            H-1: Design exhaust: 2,610.5 CFM
            """
        let candidates = try HoodDesign.candidates(text: text, page: 2, sheet: "M-101", revision: "C")
        #expect(candidates.map(\.equipmentTag) == ["H-1", "MAU-1", "H-1"])
        #expect(candidates.map(\.stream) == ["exhaust", "makeup", "exhaust"])
        #expect(candidates.map(\.cfm) == [2615, 2100, 2610.5])
        let candidate = try #require(candidates.first)
        #expect(candidate.page == 2)
        #expect(candidate.sheet == "M-101")
        #expect(candidate.evidence == "H-1: Design exhaust: 2,615 CFM")
        #expect(try candidate.reviewedCFM(equipmentTag: "H-1", stream: "exhaust", activeRevision: "C", accepted: true) == 2615)
        for (tag, stream, revision, accepted) in [
            ("H-9", "exhaust", "C", true), ("H-1", "makeup", "C", true),
            ("H-1", "exhaust", "B", true), ("H-1", "exhaust", "C", false)
        ] {
            #expect(throws: HoodInputError.self) {
                try candidate.reviewedCFM(equipmentTag: tag, stream: stream, activeRevision: revision, accepted: accepted)
            }
        }
        #expect(throws: HoodInputError.self) {
            try HoodDesign.candidates(text: text, page: 1, sheet: "M-101", revision: "  ")
        }
    }
}
