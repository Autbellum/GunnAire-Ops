import Foundation
import PDFKit
import Testing
@testable import GunnAire_Ops

@MainActor struct HoodReportPDFTests {
    private func sample(design: Double = 1600, measured: Double = 1492.25,
                        rows: [String] = ["Baffle, 16 × 20 in, 3 readings"], notes: String = "") -> HoodReport {
        HoodReport(customer: "Sample Kitchen", address: "Test site", jobID: UUID(),
                   testDate: Date(timeIntervalSince1970: 1_735_693_200),
                   county: "Wake", authority: "Sample authority", permit: "PermitX24",
                   technician: "Sample technician", witness: "", result: "Further testing required",
                   notes: notes, circuits: [
                       HoodReport.Circuit(tag: "EF-2", stream: "Exhaust", design: design, measured: measured,
                                          designSource: "M2 revised", adjustment: "Review Hz", rows: rows)
                   ])
    }

    @Test func shortReportShowsSeparateReadingsAndLeavesReviewBlank() async throws {
        let report = sample()
        let bytes = try await Task.detached { try HoodReportPDF.render(report) }.value
        let document = try #require(PDFDocument(data: bytes))
        #expect(document.pageCount == 1)
        let text = try #require(document.string)
        for entry in ["UNSIGNED", "Sample Kitchen", "PermitX24", "EF-2", "DESIGN CFM", "MEASURED CFM",
                      "1600.00", "1492.25", "M2 revised", "Control estimate", "Remeasure",
                      "Further testing required", "Seal if required", "Dec 31, 2024"] {
            #expect(text.contains(entry), "Missing \(entry) from the report")
        }
    }

    @Test func longFilterAndObservationEvidenceStaysVisibleOnceAcrossPageBreaks() throws {
        let markers = (1...95).map { String(format: "TEST%03d", $0) }
        let readings = markers.map { $0 + "    Instrument and correction factor" }.joined(separator: "\n")
        let report = sample(rows: [readings, "ROWEND"], notes: String(repeating: "Check controls. ", count: 250) + "\nNOTEEND")
        let document = try #require(PDFDocument(data: HoodReportPDF.render(report)))
        #expect(document.pageCount > 2)
        var counts: [String: Int] = [:]
        for index in 0..<document.pageCount {
            let page = try #require(document.page(at: index))
            let text = try #require(page.string)
            #expect(text.contains("UNSIGNED"))
            #expect(text.contains("Page \(index + 1)"))
            let body = CGRect(x: 38, y: 60, width: 536, height: 636)
            for marker in markers + ["ROWEND", "NOTEEND", "Seal if required"] {
                let count = text.components(separatedBy: marker).count - 1
                if count > 0 {
                    counts[marker, default: 0] += count
                    let selection = try #require(page.selection(for: (text as NSString).range(of: marker)))
                    let frame = selection.bounds(for: page)
                    #expect(!frame.isEmpty && body.contains(frame), "Check \(marker) on page \(index + 1)")
                }
            }
        }
        for marker in markers + ["ROWEND", "NOTEEND", "Seal if required"] {
            #expect(counts[marker] == 1, "Lost or duplicated \(marker)")
        }
    }

    @Test func measuredZeroRemainsEvidenceWhileInvalidAirflowFailsClosed() throws {
        let zero = try #require(PDFDocument(data: HoodReportPDF.render(sample(measured: 0))))
        #expect(zero.string?.contains("-100.00%") == true)
        for value in [-1.0, .nan, .infinity] {
            #expect(throws: CustomerDocumentExportError.self) { try HoodReportPDF.render(sample(measured: value)) }
        }
        #expect(throws: CustomerDocumentExportError.self) { try HoodReportPDF.render(sample(design: 0)) }
        #expect(throws: CustomerDocumentExportError.self) { try HoodReportPDF.render(sample(rows: [])) }
        #expect(throws: CustomerDocumentExportError.self) { try HoodReportPDF.render(sample(rows: ["   "])) }
    }
}
