import Foundation
import UIKit

/// A point-in-time copy. Rendering never reads live SwiftData models or changes job state.
nonisolated struct HoodReport: Equatable, Sendable {
    let customer: String
    let address: String
    let jobID: UUID
    let testDate: Date
    let county: String
    let authority: String
    let permit: String
    let technician: String
    let witness: String
    let result: String
    let notes: String
    let circuits: [Circuit]

    nonisolated struct Circuit: Equatable, Sendable {
        let tag: String
        let stream: String
        let design: Double
        let measured: Double
        let designSource: String
        let adjustment: String
        let rows: [String]
    }
}

nonisolated enum HoodReportPDF {
    static func render(_ report: HoodReport) throws -> Data {
        guard report.testDate.timeIntervalSinceReferenceDate.isFinite,
              !report.circuits.isEmpty, report.circuits.allSatisfy({ circuit in
                  circuit.design.isFinite && circuit.design > 0 &&
                  circuit.measured.isFinite && circuit.measured >= 0 &&
                  !circuit.rows.isEmpty && circuit.rows.allSatisfy {
                      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  }
              }) else {
            throw CustomerDocumentExportError.fieldFormNeedsReview(
                "Review the test date, design airflow and recorded readings before creating the hood report.")
        }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        var failure: Error?
        let data = renderer.pdfData { context in
            do { try Writer(context: context, report: report).draw() }
            catch { failure = error }
        }
        if let failure { throw failure }
        guard !data.isEmpty else { throw CustomerDocumentExportError.textLayoutUnavailable }
        return data
    }

    /// Each invocation owns the drawing state. Only fixed labels and bounded numeric
    /// values use single-line drawing. Every field entry flows through Core Text.
    private nonisolated final class Writer {
        let context: UIGraphicsPDFRendererContext
        let report: HoodReport
        let gold = UIColor(red: 158 / 255, green: 126 / 255, blue: 56 / 255, alpha: 1)
        let ink = UIColor(white: 0.09, alpha: 1)
        let muted = UIColor(white: 0.32, alpha: 1)
        let rule = UIColor(white: 0.82, alpha: 1)
        let top: CGFloat = 100
        let bottom: CGFloat = 730
        let left: CGFloat = 40
        let width: CGFloat = 532
        let headingHeight: CGFloat = 26
        let testDate: String
        var page = 0
        var y: CGFloat = 0
        var section = ""

        init(context: UIGraphicsPDFRendererContext, report: HoodReport) {
            self.context = context
            self.report = report
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "America/New_York")
            formatter.dateFormat = "MMM d, yyyy"
            testDate = formatter.string(from: report.testDate)
        }

        func draw() throws {
            startPage()
            try field("Customer", report.customer, newSection: "Site and permit")
            try field("Service address", report.address)
            try field("County", report.county)
            try field("Authority", report.authority)
            try field("Permit", report.permit)
            try field("Tested by", report.technician)
            try field("Witness", report.witness.isEmpty ? "Not recorded" : report.witness)

            for (index, circuit) in report.circuits.enumerated() {
                try Task.checkCancellation()
                try field("Equipment", "\(circuit.tag)   /   \(circuit.stream)",
                          newSection: "Airflow circuit \(index + 1)", reserve: 54)
                drawAirflow(circuit)
                try field("Design source", circuit.designSource)
                for (number, measurement) in circuit.rows.enumerated() {
                    try field(measurement.hasPrefix("CaptiveAire • ") ? "Workbook" : "Reading \(number + 1)", measurement)
                }
                if !circuit.adjustment.isEmpty {
                    try field("Control estimate", circuit.adjustment + "\nRemeasure after any adjustment.")
                }
            }
            try field("Reported result", report.result, newSection: "Field observations")
            if !report.notes.isEmpty { try field("Notes", report.notes) }
            reviewBlock()
        }

        func text(_ value: String, x: CGFloat, y: CGFloat, size: CGFloat,
                  weight: UIFont.Weight = .regular, color: UIColor) {
            value.draw(at: CGPoint(x: x, y: y), withAttributes: [
                .font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color
            ])
        }

        func fill(_ rect: CGRect, _ color: UIColor) {
            context.cgContext.setFillColor(color.cgColor)
            context.cgContext.fill(rect)
        }

        func startPage() {
            context.beginPage()
            page += 1
            text("GunnAire", x: left, y: 27, size: 23, weight: .bold, color: ink)
            text("HEATING AND AIR CONDITIONING", x: left, y: 57, size: 8, weight: .semibold, color: muted)
            text("Hood Performance Test", x: 311, y: 29, size: 19, weight: .bold, color: ink)
            text("North Carolina    /    \(testDate)", x: 311, y: 56, size: 10, weight: .medium, color: muted)
            fill(CGRect(x: left, y: 80, width: width, height: 2), gold)
            fill(CGRect(x: left, y: 744, width: width, height: 0.7), rule)
            text("UNSIGNED", x: left, y: 754, size: 9, weight: .bold, color: ink)
            text("Job  \(report.jobID.uuidString)", x: 141, y: 754, size: 9, color: muted)
            text("Page \(page)", x: 517, y: 754, size: 9, weight: .medium, color: muted)
            y = top
        }

        func heading(continued: Bool) {
            fill(CGRect(x: left, y: y + 2, width: 3, height: 14), gold)
            text(section + (continued ? " (continued)" : ""), x: left + 10, y: y,
                 size: 13, weight: .bold, color: ink)
            y += headingHeight
        }

        func field(_ label: String, _ value: String, newSection: String? = nil, reserve: CGFloat = 0) throws {
            let inset: CGFloat = 113
            let column = width - inset
            let safeValue = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Not recorded" : value
            var layout = BusinessDocumentTextLayout(safeValue, font: .systemFont(ofSize: 11), color: ink)
            let required = max(32, layout.height(width: column) + 10) + reserve
            // Start a normal row intact. Very long entries may consume multiple
            // pages, but each frame must advance its original UTF-16 range.
            let needed = required <= bottom - top - headingHeight ? required : 32 + reserve
            if let newSection {
                section = newSection
                if y > top { y += 12 }
                if y + headingHeight + needed > bottom { startPage() }
                heading(continued: false)
            } else if y + needed > bottom {
                startPage()
                heading(continued: true)
            }
            while !layout.isComplete {
                try Task.checkCancellation()
                text(label, x: left, y: y + 1, size: 10, weight: .semibold, color: muted)
                let rect = CGRect(x: left + inset, y: y, width: column, height: bottom - y - 7)
                let used = try layout.draw(in: rect, context: context.cgContext)
                y += max(21, used + 7)
                if !layout.isComplete {
                    startPage()
                    heading(continued: true)
                }
            }
        }

        func drawAirflow(_ circuit: HoodReport.Circuit) {
            if y + 54 > bottom {
                startPage()
                heading(continued: true)
            }
            fill(CGRect(x: left, y: y, width: width, height: 46), UIColor(white: 0.95, alpha: 1))
            let percent = (circuit.measured / circuit.design - 1) * 100
            let delta = percent.isFinite ? number(percent) + "%" : "Out of range"
            let metrics = [("DESIGN CFM", number(circuit.design)),
                           ("MEASURED CFM", number(circuit.measured)),
                           ("FROM DESIGN", delta)]
            for (index, metric) in metrics.enumerated() {
                let x = left + 12 + CGFloat(index) * width / 3
                text(metric.0, x: x, y: y + 6, size: 8.5, weight: .semibold, color: muted)
                text(metric.1, x: x, y: y + 18, size: 16, weight: .semibold, color: ink)
            }
            y += 54
        }

        func number(_ value: Double) -> String {
            if abs(value) >= 1_000_000 || (value != 0 && abs(value) < 0.01) {
                return String(format: "%.3e", value)
            }
            return String(format: "%.2f", value)
        }

        func reviewBlock() {
            if y + 141 > bottom { startPage() }
            y += 12
            section = "Review and signature"
            heading(continued: false)
            let line = CGRect(x: left, y: y + 27, width: 350, height: 0.7)
            fill(line, muted)
            text("Reviewer name and credentials", x: left, y: y + 32, size: 9, color: muted)
            fill(line.offsetBy(dx: 0, dy: 46), muted)
            text("Signature", x: left, y: y + 78, size: 9, color: muted)
            text("Date", x: left + 265, y: y + 78, size: 9, color: muted)
            let seal = CGRect(x: left + 378, y: y, width: 154, height: 98)
            context.cgContext.setStrokeColor(rule.cgColor)
            context.cgContext.stroke(seal, width: 0.8)
            text("Seal if required", x: seal.minX + 8, y: y + 7, size: 9, color: muted)
        }
    }
}
