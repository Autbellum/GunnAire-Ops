import SwiftUI
import Foundation
import UniformTypeIdentifiers
import PDFKit
import CryptoKit

// Keep edited values out of the autosaved draft until the user confirms.
// Resolve by stable ID and check the original values again after the dialog.
private enum HoodEntryChange {
    case reading(HoodMeasurement, HoodMeasurement)
    case remove([HoodMeasurement])
    case adjustment(HoodControl, HoodControl.Mode)

    var warning: String? {
        switch self {
        case let .reading(before, after):
            if before.method != after.method {
                guard before.size != nil || before.velocities.contains(where: { !$0.isEmpty }) ||
                        (before.method == .psp && !before.length.isEmpty) else { return nil }
                return "Switch to \(after.method.label) and reset this measurement?"
            }
            if before.average != after.average {
                guard before.velocities.contains(where: { !$0.isEmpty }) else { return nil }
                return "Change the averaging method and clear the FPM entries for this measurement?"
            }
            let removed = before.velocities.dropFirst(after.velocities.count)
            return removed.contains(where: { !$0.isEmpty }) ? "Reduce the number of points and discard the extra readings?" : nil
        case let .remove(rows):
            return rows.count == 1 ? "Remove this measurement and its readings?" : "Remove these measurements and their readings?"
        case let .adjustment(before, _):
            return before == HoodControl(mode: before.mode) ? nil : "Change the adjustment mode and clear the entered settings and source?"
        }
    }

    func apply(to circuit: inout HoodCircuit) {
        switch self {
        case let .reading(before, after):
            guard let index = circuit.rows.firstIndex(of: before) else { return }
            circuit.rows[index] = after
        case let .remove(rows):
            guard rows.allSatisfy({ circuit.rows.contains($0) }) else { return }
            let ids = Set(rows.map(\.id))
            circuit.rows.removeAll { ids.contains($0.id) }
        case let .adjustment(before, mode):
            guard circuit.control == before else { return }
            circuit.control = HoodControl(mode: mode)
        }
    }
}

struct HoodCircuitEditor: View {
    @Binding var circuit: HoodCircuit
    @State private var pending: HoodEntryChange?

    private func request(_ change: HoodEntryChange) {
        guard pending == nil else { return }
        if change.warning == nil { change.apply(to: &circuit) }
        else { pending = change }
    }

    var body: some View {
        Section {
            TextField("Fan tag", text: $circuit.tag)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            Picker("Instrument", selection: $circuit.instrument) {
                Text("Select").tag(nil as HoodInstrument?)
                ForEach(HoodInstrument.allCases, id: \.self) { instrument in
                    Text(instrument.label).tag(Optional(instrument))
                }
            }
            HoodDrawingPicker(circuit: $circuit)
            ForEach($circuit.rows) { $row in
                HoodReadingEditor(row: $row, methods: circuit.stream.methods, instrument: circuit.instrument, request: request)
            }
            .onDelete { offsets in
                let selected = circuit.rows.indices.filter { offsets.contains($0) }.map { circuit.rows[$0] }
                if !selected.isEmpty { request(.remove(selected)) }
            }
            Button {
                let method = circuit.rows.last?.method ?? (circuit.stream == .exhaust ? .baffle : .supply)
                var row = HoodMeasurement(method: method)
                row.size = circuit.rows.last?.size
                circuit.rows.append(row)
            } label: {
                Label("Add measurement", systemImage: "plus.circle")
            }
            if let measured = try? circuit.measured() {
                LabeledContent("Measured CFM") {
                    Text(measured.total, format: .number.precision(.fractionLength(1)))
                        .font(.headline.monospacedDigit())
                }
            } else {
                Label("Complete each reading to total this fan.", systemImage: "gauge.with.dots.needle.0percent")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            HoodControlEditor(control: $circuit.control, request: request)
            if circuit.control.mode != .none {
                if let estimate = try? circuit.report().adjustment {
                    Text(estimate).font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(estimateIssue).font(.footnote).foregroundStyle(.orange)
                }
            }
        } header: {
            Text(circuit.stream.label)
        } footer: {
            Text("Measure each air path once. Use either the supply filters or the discharge plenum for the same fan.")
        }
        .confirmationDialog(pending?.warning ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { change in
            Button("Discard and continue", role: .destructive) {
                change.apply(to: &circuit)
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending = nil }
        }
    }

    private var estimateIssue: String {
        do { _ = try circuit.report(); return "" }
        catch { return error.localizedDescription }
    }
}

private struct HoodReadingEditor: View {
    @Binding var row: HoodMeasurement
    let methods: [HoodFilter]
    let instrument: HoodInstrument?
    let request: (HoodEntryChange) -> Void
    @State private var expanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Picker("Method", selection: Binding(get: { row.method }, set: { method in
                guard row.method != method else { return }
                var next = row
                next.method = method
                next.size = nil
                next.average = false
                next.velocities = Array(repeating: "", count: next.count)
                request(.reading(row, next))
            })) {
                ForEach(methods, id: \.self) { Text($0.label).tag($0) }
            }
            if row.method == .psp {
                TextField("Plenum length (in)", text: $row.length).keyboardType(.decimalPad)
                Picker("Width", selection: $row.width) {
                    ForEach(HoodAirflow.pspWidths, id: \.self) { Text("\($0)″").tag($0) }
                }
                Stepper("2″ blanks • \(row.blanks)", value: $row.blanks, in: 0...100)
                Stepper("Reading points • \(row.points)", value: Binding(get: { row.points }, set: { value in
                    guard value != row.points else { return }
                    var next = row
                    next.points = value
                    next.velocities = Array(row.velocities.prefix(value)) +
                        Array(repeating: "", count: max(0, value - row.velocities.count))
                    request(.reading(row, next))
                }), in: 1...16)
            } else {
                Picker("Filter size", selection: $row.size) {
                    Text("Select").tag(nil as HoodSize?)
                    ForEach(row.method.sizes, id: \.self) { Text($0.label).tag(Optional($0)) }
                }
                if row.method.allowsAverage {
                    Toggle("Use verified field average", isOn: Binding(get: { row.average }, set: { value in
                        guard row.average != value else { return }
                        var next = row
                        next.average = value
                        next.velocities = Array(repeating: "", count: next.count)
                        request(.reading(row, next))
                    }))
                }
            }
            ForEach(row.velocities.indices, id: \.self) { index in
                let title = row.average ? "Average FPM" : "FPM \(index + 1)"
                LabeledContent(title) {
                    TextField("Required", text: Binding(get: {
                        row.velocities.indices.contains(index) ? row.velocities[index] : ""
                    }, set: { if row.velocities.indices.contains(index) { row.velocities[index] = $0 } }))
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing).accessibilityLabel(title)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.method.label + (row.size.map { " • " + $0.label } ?? ""))
                if let instrument, let flow = try? row.flow(instrument: instrument) {
                    Text("\(flow.meanFPM.formatted()) FPM × \(flow.area.formatted(.number.precision(.fractionLength(0...4)))) ft² × \(flow.factor.formatted()) = \(flow.cfm.formatted()) CFM")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct HoodControlEditor: View {
    @Binding var control: HoodControl
    let request: (HoodEntryChange) -> Void
    var body: some View {
        Picker("Manual adjustment", selection: Binding(get: { control.mode }, set: { value in
            if value != control.mode { request(.adjustment(control, value)) }
        })) {
            ForEach(HoodControl.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        if control.mode != .none {
            let voltage = control.mode == .voltage
            TextField(voltage ? "Current volts" : "Current Hz", text: $control.current).keyboardType(.decimalPad)
            if voltage { TextField("Low volts", text: $control.lowV).keyboardType(.decimalPad) }
            TextField(voltage ? "Hz at low voltage" : "Verified minimum Hz", text: $control.lowHz).keyboardType(.decimalPad)
            if voltage { TextField("High volts", text: $control.highV).keyboardType(.decimalPad) }
            TextField(voltage ? "Hz at high voltage" : "Verified maximum Hz", text: $control.highHz).keyboardType(.decimalPad)
            TextField("Range or calibration source", text: $control.source)
            if voltage {
                Text("Use two verified points on the linear segment, outside deadband and saturation.").font(.footnote)
            }
        }
    }
}

private struct HoodDrawingPicker: View {
    @Binding var circuit: HoodCircuit
    @State private var sheet = ""
    @State private var revision = ""
    @State private var page = "1"
    @State private var picking = false
    @State private var loading = false
    @State private var results: [HoodDesign] = []
    @State private var digest = ""
    @State private var message: String?

    var body: some View {
        LabeledContent("Design CFM") {
            TextField("Required", text: Binding(get: { circuit.design }, set: { value in
                circuit.design = value
                circuit.drawing = nil
                circuit.drawingDigest = nil
            })).keyboardType(.decimalPad).multilineTextAlignment(.trailing).accessibilityLabel("Design CFM")
        }
        if let source = circuit.drawing {
            Text("\(source.sheet) • Rev \(source.revision) • Page \(source.page)\n\(source.evidence)").font(.footnote)
        }
        DisclosureGroup("Read design from PDF") {
            TextField("Sheet", text: $sheet)
            TextField("Revision", text: $revision)
            LabeledContent("PDF page") {
                TextField("Page", text: $page).keyboardType(.numberPad).multilineTextAlignment(.trailing)
            }
            Button(loading ? "Reading drawing…" : "Select drawing") { picking = true }
                .disabled(loading || sheet.isEmpty || revision.isEmpty || circuit.canonicalTag.isEmpty || (Int(page) ?? 0) < 1)
            Text("Review a tagged design reading before using it. Enter scanned or tabular values manually.")
                .font(.footnote).foregroundStyle(.secondary)
            if let message { Text(message).font(.footnote).foregroundStyle(.orange) }
            ForEach(Array(results.enumerated()), id: \.offset) { _, value in
                Button("Use \(value.evidence)") {
                    do {
                        try circuit.apply(value, digest: digest)
                        results = []
                    } catch { message = error.localizedDescription }
                }
            }
        }
        .onChange(of: [sheet, revision, page, circuit.canonicalTag]) { _, _ in results = []; message = nil }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf]) { result in
            guard case .success(let url) = result, let number = Int(page) else { return }
            let source = sheet, version = revision, tag = circuit.canonicalTag, stream = circuit.stream.rawValue
            results = []; message = nil; loading = true
            Task { @MainActor in
                defer { loading = false }
                do {
                    let (values, hash) = try await Task.detached(priority: .userInitiated) {
                        try Self.extract(url: url, sheet: source, revision: version, page: number)
                    }.value
                    guard sheet == source, revision == version, Int(page) == number, tag == circuit.canonicalTag else { return }
                    digest = hash
                    results = values.filter { $0.equipmentTag == tag && $0.stream == stream }
                    if results.isEmpty { message = "No matching tagged design CFM found on this page." }
                    if Set(results.map(\.cfm)).count > 1 { message = "Conflicting readings. Check the sheet before choosing." }
                } catch { message = error.localizedDescription }
            }
        }
    }

    nonisolated static func extract(url: URL, sheet: String, revision: String, page: Int) throws -> ([HoodDesign], String) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let limit = 100 * 1024 * 1024
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= limit else {
            throw HoodInputError("Choose a drawing no larger than 100 MB, or enter the design CFM manually.")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard page > 0, data.count <= limit, let document = PDFDocument(data: data), !document.isLocked,
              page <= document.pageCount, let text = document.page(at: page - 1)?.string else {
            throw HoodInputError("Choose a readable page or enter the design CFM manually.")
        }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return (try HoodDesign.candidates(text: text, page: page, sheet: sheet, revision: revision), hash)
    }
}
