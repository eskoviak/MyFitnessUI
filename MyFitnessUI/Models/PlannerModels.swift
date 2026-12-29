import Foundation

struct LocationOption: Identifiable, Hashable, Decodable {
    let id: String
    let name: String
    let label: String
    let equipment_count: Int
}

struct EquipmentAlternative: Identifiable, Hashable, Decodable {
    var id: Int { equipment_id }
    let equipment_id: Int
    let equipment_name: String
    let eq_manufacturer: String
    let weight_unit: String
    let per_side: Bool
    let cadence: String
    let weights: String
    let last_notes: String
    let note: String

    var displayLabel: String {
        let mfg = eq_manufacturer.isEmpty ? "" : " (\(eq_manufacturer))"
        return "EQ \(equipment_id) — \(equipment_name)\(mfg)"
    }
}

struct PredictionModeOption: Identifiable, Decodable, Hashable {
    let id: String
    let label: String
    let description: String
}

struct PlanRow: Identifiable, Decodable {
    var id: Int { exercise_id }
    let exercise_id: Int
    let code: String
    let name: String
    var equipment_id: Int
    var equipment_name: String
    var eq_manufacturer: String
    var weight_unit: String
    var per_side: Bool
    var cadence: String
    var weights: String
    var mode: String
    var last_notes: String
    var note: String
    let status: String
    let alternatives: [EquipmentAlternative]
    var included: Bool = true

    enum CodingKeys: String, CodingKey {
        case exercise_id, code, name, equipment_id, equipment_name, eq_manufacturer
        case weight_unit, per_side, cadence, weights, mode, last_notes, note, status, alternatives
    }
}

struct PlanResponse: Decodable {
    struct LocInfo: Decodable {
        let id: String
        let label: String
    }
    let location: LocInfo
    let codes: [String]
    let parquet_rows: Int
    let parquet_max_date: String
    let default_mode: String
    let modes: [PredictionModeOption]
    let rows: [PlanRow]
}
