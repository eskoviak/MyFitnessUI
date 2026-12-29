import AppKit
import Combine
import Foundation
import SwiftUI

// MARK: - ViewModel

@MainActor
final class PlannerViewModel: ObservableObject {
    @AppStorage("repoPath") var repoPath: String = "/Users/edmundlskoviak/local-repos/MyFitness"
    @AppStorage("mongoURI") var mongoURI: String = ""
    @AppStorage("rulesPath") var rulesPath: String = ""

    @Published var locations: [LocationOption] = [
        LocationOption(id: "6a76374ddefc0862f2f3b05a", name: "Crunch Fitness", label: "Crunch Fitness -- McKinney North", equipment_count: 25),
        LocationOption(id: "69b333e228ea31ef4e9df6a3", name: "Stephan Terrel Recreation Center", label: "Stephan Terrel Recreation Center -- Allen", equipment_count: 34),
        LocationOption(id: "69b333e228ea31ef4e9df69d", name: "Crunch Fitness", label: "Crunch Fitness -- Allen", equipment_count: 47),
    ]
    @Published var selectedLocationID: String = "6a76374ddefc0862f2f3b05a"
    @Published var codesText: String = "C1,D1,E1"
    @Published var workoutDate: Date = Date()
    @Published var globalCadence: String = ""

    @Published var rows: [PlanRow] = []
    @Published var modes: [PredictionModeOption] = [
        PredictionModeOption(id: "default", label: "Default", description: "Standard ORM * factor(reps) per set.")
    ]
    @Published var defaultMode: String = "default"
    @Published var isLoading: Bool = false
    @Published var statusMessage: String = "Ready"
    @Published var errorMessage: String?
    @Published var generatedJSONURL: URL?
    @Published var generatedPDFURL: URL?

    private var pythonPath: String {
        URL(fileURLWithPath: repoPath).appendingPathComponent("vpython3.13/bin/python").path
    }

    private var planScriptPath: String {
        URL(fileURLWithPath: repoPath).appendingPathComponent("scripts/plan_workout.py").path
    }

    private var worksheetScriptPath: String {
        URL(fileURLWithPath: repoPath).appendingPathComponent("scripts/generate_worksheet.py").path
    }

    private var dateString: String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: workoutDate)
    }

    func loadLocations() async {
        isLoading = true
        errorMessage = nil
        statusMessage = "Loading locations from MongoDB..."
        defer { isLoading = false }

        do {
            let data = try await runPython(script: planScriptPath, args: ["--list-locations"])
            let decoded = try JSONDecoder().decode([LocationOption].self, from: data)
            if !decoded.isEmpty {
                locations = decoded.filter { $0.equipment_count > 0 } + decoded.filter { $0.equipment_count == 0 }
                if !locations.contains(where: { $0.id == selectedLocationID }), let first = locations.first {
                    selectedLocationID = first.id
                }
            }
            statusMessage = "Loaded \(locations.count) locations"
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = "Using preset locations"
        }
    }

    func loadProposal() async {
        isLoading = true
        errorMessage = nil
        generatedJSONURL = nil
        generatedPDFURL = nil
        statusMessage = "Querying MongoDB & fitness.parquet..."
        defer { isLoading = false }

        var args = [
            "--location-id", selectedLocationID,
            "--codes", codesText,
            "--date", dateString,
            "--json-output",
        ]
        if !globalCadence.trimmingCharacters(in: .whitespaces).isEmpty {
            args.append(contentsOf: ["--cadence", globalCadence.trimmingCharacters(in: .whitespaces)])
        }
        let trimmedRules = rulesPath.trimmingCharacters(in: .whitespaces)
        if !trimmedRules.isEmpty {
            args.append(contentsOf: ["--rules", trimmedRules])
        }
        let modeOverrides = rows
            .filter { $0.mode != defaultMode }
            .map { "\($0.exercise_id)=\($0.mode)" }
        if !modeOverrides.isEmpty {
            args.append(contentsOf: ["--mode-map", modeOverrides.joined(separator: ";")])
        }

        do {
            let data = try await runPython(script: planScriptPath, args: args)
            let response = try JSONDecoder().decode(PlanResponse.self, from: data)
            if !response.modes.isEmpty {
                modes = response.modes
            }
            defaultMode = response.default_mode
            rows = response.rows
            statusMessage = "\(rows.count) exercises • Parquet \(response.parquet_rows) rows (max \(response.parquet_max_date))"
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = "Failed to load proposal"
        }
    }

    func selectEquipment(for rowIndex: Int, equipmentID: Int) {
        guard rows.indices.contains(rowIndex),
              let alt = rows[rowIndex].alternatives.first(where: { $0.equipment_id == equipmentID })
        else { return }
        rows[rowIndex].equipment_id = alt.equipment_id
        rows[rowIndex].equipment_name = alt.equipment_name
        rows[rowIndex].eq_manufacturer = alt.eq_manufacturer
        rows[rowIndex].weight_unit = alt.weight_unit
        rows[rowIndex].per_side = alt.per_side
        rows[rowIndex].weights = alt.weights
        rows[rowIndex].last_notes = alt.last_notes
        rows[rowIndex].note = alt.note
    }

    func exportWorkoutAndPDF() async {
        let activeRows = rows.filter(\.included)
        guard !activeRows.isEmpty else {
            errorMessage = "No exercises selected."
            return
        }

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let locLabel = locations.first(where: { $0.id == selectedLocationID })?.label ?? "Gym"
        let codes = codesText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }

        let sets: [[String: Any]] = activeRows.enumerated().map { idx, row in
            let orderChar = String(UnicodeScalar(97 + idx) ?? "a")
            var notes: [String] = []
            if row.per_side { notes.append("per side") }
            if row.equipment_id == 0 { notes.append("fill EQ in situ") }
            else if row.equipment_id == 101 || row.equipment_id == 180 { notes.append("assist weight") }
            return [
                "order": orderChar,
                "exercise_id": row.exercise_id,
                "equipment_id": row.equipment_id,
                "cadence": row.cadence,
                "weights": row.weights,
                "weight_unit": row.weight_unit,
                "notes": notes.joined(separator: "; "),
            ]
        }

        let workoutDoc: [String: Any] = [
            "date": "\(dateString)T08:00",
            "duration": "00:00:00",
            "active_energy": 0,
            "total_energy": 0,
            "location": locLabel,
            "location_id": ["_id": ["$oid": selectedLocationID]],
            "keywords": codes,
            "notes": "",
            "workout": [
                "sets": sets,
                "circuits": [] as [Any],
                "fitness": [] as [Any],
            ],
        ]

        let docsDir = URL(fileURLWithPath: repoPath).appendingPathComponent("Documents")
        let jsonURL = docsDir.appendingPathComponent("\(dateString)a.json")
        let pdfURL = docsDir.appendingPathComponent("\(dateString)_worksheet.pdf")
        let metaURL = FileManager.default.temporaryDirectory.appendingPathComponent("myfitness_meta_\(dateString).json")

        var exNames: [String: String] = [:]
        var eqInfo: [String: String] = [:]
        var lastNotes: [String: String] = [:]
        for r in activeRows {
            exNames[String(r.exercise_id)] = r.name
            if r.equipment_id != 0 {
                eqInfo[String(r.equipment_id)] = r.eq_manufacturer.isEmpty ? r.equipment_name : "\(r.equipment_name), \(r.eq_manufacturer)"
            }
            if !r.last_notes.isEmpty {
                lastNotes["\(r.exercise_id),\(r.equipment_id)"] = r.last_notes
            }
        }
        let metaPayload: [String: Any] = [
            "exercise_names": exNames,
            "equipment_info": eqInfo,
            "last_notes": lastNotes,
        ]

        do {
            let jsonData = try JSONSerialization.data(withJSONObject: workoutDoc, options: [.prettyPrinted, .sortedKeys])
            try jsonData.write(to: jsonURL)
            let metaData = try JSONSerialization.data(withJSONObject: metaPayload, options: [.prettyPrinted])
            try metaData.write(to: metaURL)

            _ = try await runPython(script: worksheetScriptPath, args: [jsonURL.path, pdfURL.path, "--meta", metaURL.path])
            generatedJSONURL = jsonURL
            generatedPDFURL = pdfURL
            statusMessage = "Wrote \(jsonURL.lastPathComponent) & \(pdfURL.lastPathComponent)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runPython(script: String, args: [String]) async throws -> Data {
        let py = pythonPath
        let cwd = repoPath
        var fullArgs = [script] + args
        if script == planScriptPath && !mongoURI.trimmingCharacters(in: .whitespaces).isEmpty {
            fullArgs.append(contentsOf: ["--mongo-uri", mongoURI.trimmingCharacters(in: .whitespaces)])
        }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: py)
                proc.arguments = fullArgs
                proc.currentDirectoryURL = URL(fileURLWithPath: cwd)

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                    proc.waitUntilExit()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    if proc.terminationStatus != 0 {
                        let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(throwing: NSError(
                            domain: "MyFitnessUI",
                            code: Int(proc.terminationStatus),
                            userInfo: [NSLocalizedDescriptionKey: msg?.isEmpty == false ? msg! : "Python exited with code \(proc.terminationStatus)"]
                        ))
                    } else {
                        continuation.resume(returning: outData)
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

// MARK: - Views

struct ContentView: View {
    @Binding var activeSection: AppSection
    @Binding var showPlanSheet: Bool
    @StateObject private var vm = PlannerViewModel()
    @StateObject private var entryVM = WorkoutEntryViewModel()
    @State private var showSettings = false

    init(
        activeSection: Binding<AppSection> = .constant(.plan),
        showPlanSheet: Binding<Bool> = .constant(false)
    ) {
        _activeSection = activeSection
        _showPlanSheet = showPlanSheet
    }

    var body: some View {
        Group {
            switch activeSection {
            case .plan:
                plannerTab
            case .log:
                WorkoutEntryView(vm: entryVM)
            }
        }
        .navigationTitle("MyFitness")
        .frame(minWidth: 960, minHeight: 620)
        .sheet(isPresented: $showPlanSheet) { planSheet }
        .sheet(isPresented: $showSettings) { settingsSheet }
    }

    private var plannerTab: some View {
        VStack(spacing: 0) {
            if let err = vm.errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text(err).font(.caption).textSelection(.enabled)
                    Spacer()
                    Button("Dismiss") { vm.errorMessage = nil }.buttonStyle(.borderless)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.12))
            }
            workoutList
            Divider()
            footerBar
        }
    }

    private var planSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Plan Workout")
                .font(.title2.weight(.semibold))

            Form {
                HStack(spacing: 8) {
                    Picker("Location", selection: $vm.selectedLocationID) {
                        ForEach(vm.locations) { loc in
                            Text("\(loc.label) (\(loc.equipment_count))").tag(loc.id)
                        }
                    }
                    Button {
                        Task { await vm.loadLocations() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Refresh Locations")
                    .disabled(vm.isLoading)
                }

                DatePicker("Date", selection: $vm.workoutDate, displayedComponents: .date)

                TextField("Cycle Codes (e.g. C1,D1,E1)", text: $vm.codesText)
                    .textFieldStyle(.roundedBorder)

                TextField("Global Cadence (optional, e.g. 4x10)", text: $vm.globalCadence)
                    .textFieldStyle(.roundedBorder)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    showPlanSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button("Plan It!") {
                    showPlanSheet = false
                    Task { await vm.loadProposal() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(vm.isLoading || vm.codesText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private var workoutList: some View {
        Group {
            if vm.rows.isEmpty {
                ContentUnavailableView {
                    Label("No Workout Planned Yet", systemImage: "dumbbell")
                } description: {
                    Text("Use Workout → Plan... (⌘P) to choose a location and cycle codes.")
                } actions: {
                    Button {
                        showPlanSheet = true
                    } label: {
                        Label("Plan Workout...", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.isLoading)
                }
            } else {
                List {
                    ForEach($vm.rows) { $row in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "line.3.horizontal")
                                .foregroundStyle(.tertiary)
                                .padding(.top, 5)
                                .help("Drag to reorder")

                            Toggle("", isOn: $row.included)
                                .labelsHidden()
                                .padding(.top, 4)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(row.code)
                                        .font(.caption.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.15))
                                        .cornerRadius(4)
                                    Text("EX \(row.exercise_id)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                    Text(row.name)
                                        .font(.headline)
                                }
                                if !row.note.isEmpty {
                                    Text(row.note).font(.caption).foregroundStyle(.secondary)
                                }
                                if !row.last_notes.isEmpty {
                                    Text("Last: \(row.last_notes)")
                                        .font(.caption)
                                        .italic()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(minWidth: 240, alignment: .leading)

                            Spacer()

                            if row.alternatives.count > 1 {
                                Picker("", selection: Binding(
                                    get: { row.equipment_id },
                                    set: { newEQ in
                                        if let idx = vm.rows.firstIndex(where: { $0.id == row.id }) {
                                            vm.selectEquipment(for: idx, equipmentID: newEQ)
                                        }
                                    }
                                )) {
                                    ForEach(row.alternatives) { alt in
                                        Text(alt.displayLabel).tag(alt.equipment_id)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 240)
                            } else {
                                let mfg = row.eq_manufacturer.isEmpty ? "" : " (\(row.eq_manufacturer))"
                                Text("EQ \(row.equipment_id) — \(row.equipment_name)\(mfg)")
                                    .font(.subheadline)
                                    .foregroundStyle(row.equipment_id == 0 ? .orange : .secondary)
                                    .frame(width: 240, alignment: .leading)
                            }

                            VStack(alignment: .trailing, spacing: 4) {
                                Picker("Mode", selection: $row.mode) {
                                    ForEach(vm.modes) { mode in
                                        Text(mode.label)
                                            .help(mode.description)
                                            .tag(mode.id)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .controlSize(.small)
                                .frame(maxWidth: 230)
                                .onChange(of: row.mode) { oldMode, newMode in
                                    guard newMode != oldMode, !vm.isLoading else { return }
                                    Task { await vm.loadProposal() }
                                }

                                HStack(spacing: 6) {
                                    Text("Cadence").font(.caption).foregroundStyle(.secondary)
                                    TextField("Cadence", text: $row.cadence)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 110)
                                }
                                HStack(spacing: 6) {
                                    Text(row.weight_unit).font(.caption).foregroundStyle(.secondary)
                                    TextField("Weights", text: $row.weights)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 110)
                                }
                            }
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                        .opacity(row.included ? 1.0 : 0.45)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 14))
                    }
                    .onMove { indices, newOffset in
                        vm.rows.move(fromOffsets: indices, toOffset: newOffset)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            if vm.isLoading {
                ProgressView().controlSize(.small)
            }
            Text(vm.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            if let jsonURL = vm.generatedJSONURL {
                Button("Reveal JSON") {
                    NSWorkspace.shared.activateFileViewerSelecting([jsonURL])
                }
            }
            if let pdfURL = vm.generatedPDFURL {
                Button("Open Worksheet PDF") {
                    NSWorkspace.shared.open(pdfURL)
                }
            }

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Configure Repo Path, Rules YAML & MongoDB URI")

            Button {
                Task { await vm.exportWorkoutAndPDF() }
            } label: {
                Label("Generate JSON & PDF", systemImage: "doc.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(vm.isLoading || vm.rows.filter(\.included).isEmpty)
        }
        .padding(12)
        .background(.bar)
    }

    private var settingsSheet: some View {
        Form {
            TextField("MyFitness Repo Path", text: $vm.repoPath)
            TextField("Prediction Rules YAML (optional)", text: $vm.rulesPath)
            SecureField("MONGO_URI (optional if set in env)", text: $vm.mongoURI)
            HStack {
                Spacer()
                Button("Done") { showSettings = false }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

// MARK: - Log Workout (Post-Workout Entry)

struct EditableSet: Identifiable, Equatable {
    let id = UUID()
    var order: String
    var exerciseId: Int
    var equipmentId: Int
    var cadence: String
    var weights: String
    var weightUnit: String
    var notes: String
}

struct EditableWorkout: Equatable {
    var date: String = ""
    var duration: String = "00:00:00"
    var activeEnergy: Int = 0
    var totalEnergy: Int = 0
    var location: String = ""
    var keywordsText: String = ""
    var notes: String = ""
    var sets: [EditableSet] = []
}

@MainActor
final class WorkoutEntryViewModel: ObservableObject {
    @AppStorage("repoPath") var repoPath: String = "/Users/edmundlskoviak/local-repos/MyFitness"

    @Published var availableFiles: [URL] = []
    @Published var selectedFileURL: URL?
    @Published var workout = EditableWorkout()
    @Published var statusMessage: String = "Ready"
    @Published var errorMessage: String?
    @Published var hasUnsavedChanges: Bool = false

    private var rawDocument: [String: Any] = [:]
    private var isLoadingFile = false

    private var documentsDir: URL {
        URL(fileURLWithPath: repoPath).appendingPathComponent("Documents", isDirectory: true)
    }

    init() {
        refreshFileList(autoSelectLatest: true)
    }

    func refreshFileList(autoSelectLatest: Bool = false) {
        errorMessage = nil
        do {
            let contents = try FileManager.default.contentsOfDirectory(
                at: documentsDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
            let jsonFiles = contents
                .filter { $0.pathExtension.lowercased() == "json" }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
            availableFiles = jsonFiles

            if autoSelectLatest || selectedFileURL == nil || !jsonFiles.contains(selectedFileURL!) {
                selectedFileURL = jsonFiles.first
                if selectedFileURL != nil {
                    loadSelectedFile()
                } else {
                    workout = EditableWorkout()
                    rawDocument = [:]
                    statusMessage = "No JSON files found in Documents/"
                }
            } else {
                statusMessage = "Found \(jsonFiles.count) JSON files"
            }
        } catch {
            availableFiles = []
            errorMessage = "Could not list Documents folder: \(error.localizedDescription)"
        }
    }

    func loadSelectedFile() {
        guard let url = selectedFileURL else { return }
        errorMessage = nil
        isLoadingFile = true
        defer { isLoadingFile = false }

        do {
            let data = try Data(contentsOf: url)
            guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                errorMessage = "\(url.lastPathComponent) is not a JSON object."
                return
            }
            rawDocument = dict

            let keywords = (dict["keywords"] as? [String]) ?? []
            let workoutObj = (dict["workout"] as? [String: Any]) ?? [:]
            let rawSets = (workoutObj["sets"] as? [[String: Any]]) ?? []

            let parsedSets: [EditableSet] = rawSets.enumerated().map { idx, item in
                let defaultOrder = orderLabel(for: idx)
                let order = (item["order"] as? String) ?? defaultOrder
                let exId = (item["exercise_id"] as? NSNumber)?.intValue ?? 0
                let eqId = (item["equipment_id"] as? NSNumber)?.intValue ?? 0
                let cadence = (item["cadence"] as? String) ?? ""
                let weights = (item["weights"] as? String) ?? ""
                let unit = (item["weight_unit"] as? String) ?? "lbs"
                let notes = (item["notes"] as? String) ?? ""
                return EditableSet(
                    order: order,
                    exerciseId: exId,
                    equipmentId: eqId,
                    cadence: cadence,
                    weights: weights,
                    weightUnit: unit.isEmpty ? "lbs" : unit,
                    notes: notes
                )
            }

            workout = EditableWorkout(
                date: (dict["date"] as? String) ?? "",
                duration: (dict["duration"] as? String) ?? "00:00:00",
                activeEnergy: (dict["active_energy"] as? NSNumber)?.intValue ?? 0,
                totalEnergy: (dict["total_energy"] as? NSNumber)?.intValue ?? 0,
                location: (dict["location"] as? String) ?? "",
                keywordsText: keywords.joined(separator: ", "),
                notes: (dict["notes"] as? String) ?? "",
                sets: parsedSets
            )
            hasUnsavedChanges = false
            statusMessage = "Loaded \(url.lastPathComponent) (\(parsedSets.count) sets)"
        } catch {
            errorMessage = "Failed to load \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func markDirty() {
        if !isLoadingFile {
            hasUnsavedChanges = true
        }
    }

    func addSet() {
        let nextOrder = orderLabel(for: workout.sets.count)
        workout.sets.append(
            EditableSet(
                order: nextOrder,
                exerciseId: 0,
                equipmentId: 0,
                cadence: "",
                weights: "",
                weightUnit: "lbs",
                notes: ""
            )
        )
        reletterOrders()
        hasUnsavedChanges = true
    }

    func deleteSet(id: UUID) {
        workout.sets.removeAll { $0.id == id }
        reletterOrders()
        hasUnsavedChanges = true
    }

    func moveSet(id: UUID, direction: Int) {
        guard let idx = workout.sets.firstIndex(where: { $0.id == id }) else { return }
        let target = idx + direction
        guard target >= 0 && target < workout.sets.count else { return }
        workout.sets.swapAt(idx, target)
        reletterOrders()
        hasUnsavedChanges = true
    }

    func saveJSON() {
        guard let url = selectedFileURL else { return }
        errorMessage = nil
        reletterOrders()

        var doc = rawDocument
        doc["date"] = workout.date.trimmingCharacters(in: .whitespacesAndNewlines)
        doc["duration"] = workout.duration.trimmingCharacters(in: .whitespacesAndNewlines)
        doc["active_energy"] = workout.activeEnergy
        doc["total_energy"] = workout.totalEnergy
        doc["location"] = workout.location.trimmingCharacters(in: .whitespacesAndNewlines)
        doc["keywords"] = workout.keywordsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        doc["notes"] = workout.notes

        var workoutObj = (doc["workout"] as? [String: Any]) ?? [:]
        workoutObj["sets"] = workout.sets.map { s in
            [
                "order": s.order,
                "exercise_id": s.exerciseId,
                "equipment_id": s.equipmentId,
                "cadence": s.cadence,
                "weights": s.weights,
                "weight_unit": s.weightUnit,
                "notes": s.notes
            ] as [String: Any]
        }
        doc["workout"] = workoutObj

        do {
            let data = try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted])
            try data.write(to: url, options: .atomic)
            rawDocument = doc
            hasUnsavedChanges = false
            statusMessage = "Saved \(url.lastPathComponent)"
        } catch {
            errorMessage = "Failed to save \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    private func reletterOrders() {
        for idx in workout.sets.indices {
            workout.sets[idx].order = orderLabel(for: idx)
        }
    }

    private func orderLabel(for index: Int) -> String {
        if index < 26, let scalar = UnicodeScalar(97 + index) {
            return String(scalar)
        }
        return "s\(index + 1)"
    }
}

struct WorkoutEntryView: View {
    @ObservedObject var vm: WorkoutEntryViewModel

    var body: some View {
        VStack(spacing: 0) {
            entryToolbar
            Divider()
            if let err = vm.errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text(err).font(.caption).textSelection(.enabled)
                    Spacer()
                    Button("Dismiss") { vm.errorMessage = nil }.buttonStyle(.borderless)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.12))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerSection
                    setsSection
                }
                .padding(16)
            }
            Divider()
            entryFooter
        }
        .onChange(of: vm.workout) { _, _ in
            vm.markDirty()
        }
    }

    private var entryToolbar: some View {
        HStack(spacing: 12) {
            Picker("Workout JSON", selection: $vm.selectedFileURL) {
                if vm.availableFiles.isEmpty {
                    Text("No JSON files").tag(URL?.none)
                }
                ForEach(vm.availableFiles, id: \.self) { url in
                    Text(url.lastPathComponent).tag(URL?.some(url))
                }
            }
            .frame(maxWidth: 320)
            .onChange(of: vm.selectedFileURL) { _, _ in
                vm.loadSelectedFile()
            }

            Button {
                vm.refreshFileList(autoSelectLatest: false)
            } label: {
                Label("Refresh List", systemImage: "arrow.clockwise")
            }

            Button("Reload File") {
                vm.loadSelectedFile()
            }
            .disabled(vm.selectedFileURL == nil)

            Spacer()

            if vm.hasUnsavedChanges {
                Text("Unsaved Changes")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.18))
                    .foregroundStyle(.orange)
                    .clipShape(Capsule())
            }
        }
        .padding(14)
        .background(.bar)
    }

    private var headerSection: some View {
        GroupBox("Workout Header") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    labeledField("Date (YYYY-MM-DDTHH:MM)", width: 200) {
                        TextField("2026-12-14T08:00", text: $vm.workout.date)
                            .textFieldStyle(.roundedBorder)
                    }
                    labeledField("Duration (HH:MM:SS)", width: 140) {
                        TextField("00:45:00", text: $vm.workout.duration)
                            .textFieldStyle(.roundedBorder)
                    }
                    labeledField("Location") {
                        TextField("Location", text: $vm.workout.location)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                HStack(spacing: 12) {
                    labeledField("Active Energy (kcal)", width: 140) {
                        TextField("0", value: $vm.workout.activeEnergy, format: .number)
                            .textFieldStyle(.roundedBorder)
                    }
                    labeledField("Total Energy (kcal)", width: 140) {
                        TextField("0", value: $vm.workout.totalEnergy, format: .number)
                            .textFieldStyle(.roundedBorder)
                    }
                    labeledField("Keywords (comma-separated)") {
                        TextField("C1, D1, E1", text: $vm.workout.keywordsText)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                labeledField("Notes") {
                    TextField("Workout notes...", text: $vm.workout.notes, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...4)
                }
            }
            .padding(8)
        }
    }

    private var setsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Sets (\(vm.workout.sets.count))")
                        .font(.headline)
                    Spacer()
                    Button {
                        vm.addSet()
                    } label: {
                        Label("Add Set", systemImage: "plus")
                    }
                }
                .padding(.bottom, 4)

                if vm.workout.sets.isEmpty {
                    Text("No sets in this workout. Click \"Add Set\" to add one.")
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                } else {
                    HStack(spacing: 8) {
                        Text("#").frame(width: 24, alignment: .center)
                        Text("EX").frame(width: 65, alignment: .leading)
                        Text("EQ").frame(width: 65, alignment: .leading)
                        Text("Cadence").frame(width: 100, alignment: .leading)
                        Text("Weights").frame(width: 140, alignment: .leading)
                        Text("Unit").frame(width: 78, alignment: .leading)
                        Text("Notes").frame(maxWidth: .infinity, alignment: .leading)
                        Spacer().frame(width: 82)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                    Divider()

                    ForEach(Array(vm.workout.sets.enumerated()), id: \.element.id) { idx, _ in
                        setRow(index: idx)
                        if idx < vm.workout.sets.count - 1 {
                            Divider()
                        }
                    }
                }
            }
            .padding(8)
        }
    }

    private func setRow(index: Int) -> some View {
        let setID = vm.workout.sets[index].id
        return HStack(spacing: 8) {
            Text(vm.workout.sets[index].order)
                .font(.system(.body, design: .monospaced).weight(.semibold))
                .frame(width: 24, alignment: .center)

            TextField("EX", value: $vm.workout.sets[index].exerciseId, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 65)

            TextField("EQ", value: $vm.workout.sets[index].equipmentId, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 65)

            TextField("Cadence", text: $vm.workout.sets[index].cadence)
                .textFieldStyle(.roundedBorder)
                .frame(width: 100)

            TextField("Weights", text: $vm.workout.sets[index].weights)
                .textFieldStyle(.roundedBorder)
                .frame(width: 140)

            Picker("Unit", selection: $vm.workout.sets[index].weightUnit) {
                Text("lbs").tag("lbs")
                Text("kgs").tag("kgs")
            }
            .labelsHidden()
            .frame(width: 78)

            TextField("Notes", text: $vm.workout.sets[index].notes)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 4) {
                Button {
                    vm.moveSet(id: setID, direction: -1)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)

                Button {
                    vm.moveSet(id: setID, direction: 1)
                } label: {
                    Image(systemName: "arrow.down")
                }
                .buttonStyle(.borderless)
                .disabled(index == vm.workout.sets.count - 1)

                Button(role: .destructive) {
                    vm.deleteSet(id: setID)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }
            .frame(width: 82, alignment: .trailing)
        }
    }

    private func labeledField<Content: View>(_ title: String, width: CGFloat? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
        }
        .frame(width: width, alignment: .leading)
    }

    private var entryFooter: some View {
        HStack(spacing: 12) {
            Text(vm.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            if let url = vm.selectedFileURL {
                Button("Reveal JSON") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }

            Button {
                vm.saveJSON()
            } label: {
                Label("Save JSON", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
            .disabled(vm.selectedFileURL == nil)
        }
        .padding(12)
        .background(.bar)
    }
}

#Preview {
    ContentView()
}
