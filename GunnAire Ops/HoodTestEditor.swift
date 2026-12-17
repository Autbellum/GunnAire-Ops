import SwiftUI
import SwiftData
import Foundation
import PDFKit

struct HoodTestEditor: View {
    let jobID: UUID
    let actorEmail: String?
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var access = CompanyWorkspaceAccessController.shared
    @State private var workflow: HoodTestWorkflow?
    @State private var session: FieldFormDraftSession?
    @State private var draft = HoodTestDraft()
    @State private var saved: HoodTestDraft?
    @State private var state: FieldFormDraftState = .editing
    @State private var preview: HoodTestWorkflow.Preview?
    @State private var rendering = false
    @State private var problem: String?
    @State private var denied = false
    @State private var writeTask: Task<Void, Never>?
    @State private var removeID: UUID?

    var body: some View {
        Form {
            if let job = session?.record.content?.job, !denied {
                Section {
                    Text(job.customerName).font(.headline)
                    Text(job.siteAddress).foregroundStyle(.secondary)
                    if state == .completed {
                        Label("Unsigned PDF saved in job Files", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    } else if state == .completing {
                        Label("Recover the reviewed PDF to finish saving.", systemImage: "doc.badge.clock")
                    } else if saved == draft {
                        Label("Draft saved on this device", systemImage: "checkmark.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let problem {
                    Section {
                        Text(problem).foregroundStyle(.orange)
                        if saved != draft { Button("Retry saving draft") { flush() } }
                    }
                }
                if state == .editing {
                    details
                    ForEach($draft.circuits) { $circuit in
                        HoodCircuitEditor(circuit: $circuit)
                    }
                    Section {
                        Menu {
                            ForEach(HoodStream.allCases, id: \.self) { stream in
                                Button(stream.label) { draft.circuits.append(HoodCircuit(stream)) }
                            }
                        } label: { Label("Add fan", systemImage: "plus.circle") }
                        Menu {
                            ForEach(Array(draft.circuits.enumerated()), id: \.element.id) { index, circuit in
                                Button("\(index + 1). \(circuit.stream.label) \(circuit.tag)", role: .destructive) {
                                    removeID = circuit.id
                                }
                            }
                        } label: { Label("Remove fan", systemImage: "minus.circle") }
                    }
                    Section("Capture and containment") {
                        Picker("Observed result", selection: $draft.result) {
                            Text("Select").tag("")
                            ForEach(HoodTestDraft.results, id: \.self) { Text($0).tag($0) }
                        }
                        TextField("Test conditions and observations", text: $draft.notes, axis: .vertical).lineLimit(3...10)
                    }
                }
                Section {
                    Button { showPreview() } label: {
                        Label(state == .completed ? "View saved report" : "Review PDF", systemImage: "doc.text.magnifyingglass")
                    }.accessibilityIdentifier("ReviewHoodReport")
                    if state == .completed {
                        Button("Start another test") { load(new: true) }
                    }
                } footer: {
                    Text("This unsigned GunnAire field report is for review. Filing it stores the PDF with this job. Email and billing are separate.")
                }
            } else {
                ContentUnavailableView("Hood test unavailable", systemImage: "fanblades",
                    description: Text(problem ?? "Checking access to this job…"))
                Button("Try again") { load() }
            }
        }
        .navigationTitle("Hood Performance")
        .navigationBarBackButtonHidden(!denied && (rendering || (saved != nil && draft != saved)))
        .disabled(rendering)
        .overlay { if rendering { ProgressView("Preparing report…").padding().background(.regularMaterial) } }
        .toolbar {
            if state == .editing && session != nil && !denied {
                ToolbarItem(placement: .confirmationAction) { Button("Review") { showPreview() } }
            }
        }
        .task { if session == nil { load() } }
        .onChange(of: draft) { _, _ in queueWrite() }
        .onChange(of: phase) { _, new in
            if new == .active { recheck() } else { flush() }
        }
        .onChange(of: access.phase) { _, _ in recheck() }
        .onDisappear { flush() }
        .sheet(item: $preview) { item in
            NavigationStack {
                HoodPDFPreview(bytes: item.data)
                    .navigationTitle("Unsigned field report")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Close") { preview = nil } }
                        if state != .completed {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Save to job") { file(item) }.accessibilityIdentifier("FileHoodReport")
                            }
                        }
                    }
            }
        }
        .confirmationDialog("Remove this fan and its readings?", isPresented: Binding(
            get: { removeID != nil }, set: { if !$0 { removeID = nil } }
        ), titleVisibility: .visible) {
            Button("Remove fan", role: .destructive) { draft.circuits.removeAll { $0.id == removeID } }
        }
    }

    private var details: some View {
        Section {
            DatePicker("Test date", selection: $draft.date, in: ...Date(), displayedComponents: .date)
                .environment(\.timeZone, TimeZone(identifier: "America/New_York") ?? .current)
            Picker("NC county", selection: $draft.county) {
                Text("Select").tag("")
                ForEach(HoodTestDraft.counties, id: \.self) { Text($0).tag($0) }
            }.pickerStyle(.navigationLink)
            TextField("Permitting authority", text: $draft.authority)
            TextField("Permit number", text: $draft.permit).autocorrectionDisabled()
            TextField("Technician", text: $draft.technician)
            TextField("Witness, if present", text: $draft.witness)
        } header: {
            Text("Project and permit")
        } footer: {
            Text("Use the separate local forms for Forsyth and Mecklenburg. Confirm the permitting authority’s requirements before submitting.")
        }
    }

    private func load(new: Bool = false) {
        do {
            let flow = try HoodTestWorkflow.live(context: context, actorEmail: actorEmail)
            let opened = try flow.open(jobID: jobID, new: new)
            let value = try flow.read(opened)
            workflow = flow
            session = opened
            saved = value
            draft = value
            state = opened.record.state
            denied = false
            problem = nil
        } catch { problem = error.localizedDescription; denied = true }
    }

    private func recheck() {
        guard let workflow, let session else { return }
        do {
            try workflow.verify(session)
            if denied { denied = false; problem = nil; queueWrite() }
        } catch {
            preview = nil
            denied = true
            problem = error.localizedDescription
        }
    }

    private func queueWrite() {
        writeTask?.cancel()
        guard !denied, state == .editing, draft != saved else { return }
        writeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(550))
            if !Task.isCancelled { flush() }
        }
    }

    private func flush() {
        writeTask?.cancel()
        writeTask = nil
        guard let workflow, let session, !denied, state == .editing, draft != saved else { return }
        do {
            try workflow.persist(draft, session: session)
            saved = draft
            problem = nil
        } catch {
            problem = error.localizedDescription
            if let issue = error as? FieldFormDraftError, [.access, .changed, .contextChanged].contains(issue) {
                denied = true
            }
        }
    }

    private func showPreview() {
        flush()
        guard !denied, !rendering, let session, let workflow, saved == draft else { return }
        rendering = true
        Task { @MainActor in
            defer { rendering = false }
            do {
                let value = try await workflow.preview(session)
                guard !denied, saved == draft, self.session === session else { return }
                problem = nil
                preview = value
            } catch { problem = error.localizedDescription }
        }
    }

    private func file(_ item: HoodTestWorkflow.Preview) {
        guard let workflow, let session, !denied, saved == draft else { return }
        preview = nil
        defer { state = session.record.state }
        do {
            if let file = try workflow.file(item, session: session) {
                Task { @MainActor in await workflow.upload(file) }
            }
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}

private struct HoodPDFPreview: UIViewRepresentable {
    let bytes: Data

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(data: bytes)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}
