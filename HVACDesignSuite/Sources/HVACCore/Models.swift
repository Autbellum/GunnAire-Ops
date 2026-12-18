import Foundation

// MARK: - Design conditions

/// Which ACCA load procedure governs a project.
public enum LoadProcedure: String, Codable, Sendable, CaseIterable, Identifiable {
    case residentialManualJ = "Manual J"
    case commercialManualN = "Manual N"
    public var id: String { rawValue }

    public var summary: String {
        switch self {
        case .residentialManualJ: "Residential — low-density occupancy, default appliance gains"
        case .commercialManualN: "Commercial — explicit lighting, occupancy and appliance gains"
        }
    }
}

/// Outdoor design weather and the indoor targets held against it.
///
/// The outdoor defaults are the values LoadSight derived from ten years of NOAA
/// Integrated Surface Database observations at Piedmont Triad International (station
/// 72317013723), 2014–2023. They are derived values, not ASHRAE published design
/// conditions, and are stated as such wherever they are printed.
public struct DesignConditions: Codable, Sendable, Equatable {
    public var siteName: String
    public var altitudeFeet: Double
    /// Site latitude, degrees north. Drives the solar geometry, so it is a real input
    /// rather than a label — a west wall at 36° N and one at 44° N see different peaks.
    public var latitude: Double
    public var longitude: Double
    /// Month the cooling design day is taken from. July in most of the United States.
    public var coolingDesignMonth: Int

    /// Dry bulb exceeded 99.6% of annual hours, °F.
    public var winterOutdoorDryBulbF: Double
    /// Dry bulb exceeded 0.4% of annual hours, °F.
    public var summerOutdoorDryBulbF: Double
    /// Mean wet bulb coincident with the summer design dry bulb, °F.
    public var summerOutdoorWetBulbF: Double
    /// Mean daily dry-bulb range of the warmest month, °F. Manual J uses this to
    /// classify a climate as low, medium or high daily range.
    public var summerDailyRangeF: Double

    public var indoorWinterDryBulbF: Double
    public var indoorSummerDryBulbF: Double
    public var indoorSummerRelativeHumidityPercent: Double

    /// Attribution for the outdoor values, carried onto any printed output.
    public var weatherSource: String

    public static let piedmontTriad = DesignConditions(
        siteName: "Piedmont Triad, NC",
        altitudeFeet: 902,
        latitude: 36.1,
        longitude: -79.94,
        coolingDesignMonth: 7,
        winterOutdoorDryBulbF: 18.0,
        summerOutdoorDryBulbF: 91.9,
        summerOutdoorWetBulbF: 74.1,
        summerDailyRangeF: 17.5,
        indoorWinterDryBulbF: 70,
        indoorSummerDryBulbF: 75,
        indoorSummerRelativeHumidityPercent: 50,
        weatherSource: "Derived from NOAA ISD observations at Piedmont Triad International "
                     + "(72317013723), 2014–2023. Not ASHRAE published design conditions.")

    /// Heating design temperature difference, °F. ΔT = indoor target − outdoor winter design.
    public var heatingDeltaT: Double { indoorWinterDryBulbF - winterOutdoorDryBulbF }

    /// Cooling design temperature difference, °F. ΔT = outdoor summer design − indoor target.
    public var coolingDeltaT: Double { summerOutdoorDryBulbF - indoorSummerDryBulbF }

    /// Whether heating or cooling dominates this *climate*.
    ///
    /// Manual S grants a heat pump 125% of the cooling load in a heating-dominant climate
    /// rather than 115%. That allowance is a property of the climate, not of the building
    /// standing in it: a glassy, well-insulated house can carry a larger cooling load than
    /// heating load in the Piedmont and still sit in a heating-dominant climate.
    /// Comparing the two design temperature differences is the climate test — in the
    /// Triad, 52 °F of heating ΔT against 17 °F of cooling ΔT is not a close call.
    public var isHeatingDominantClimate: Bool { heatingDeltaT > coolingDeltaT }

    /// Manual J daily-range classification, which drives its temperature-swing corrections.
    public var dailyRangeClass: String {
        switch summerDailyRangeF {
        case ..<16: "Low"
        case 16..<26: "Medium"
        default: "High"
        }
    }
}

// MARK: - Envelope

/// What kind of envelope element a surface is. The category selects which design
/// temperature difference applies and whether solar gain is computed.
public enum SurfaceCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case wall = "Exterior Wall"
    case roof = "Roof / Ceiling"
    case window = "Window / Glazing"
    case door = "Door"
    case floor = "Floor"
    public var id: String { rawValue }

    /// Only glazing carries a solar gain term in this engine.
    public var admitsSolarGain: Bool { self == .window }
}

/// Compass orientation, used for the fenestration solar term.
public enum Orientation: String, Codable, Sendable, CaseIterable, Identifiable {
    case north = "N", northEast = "NE", east = "E", southEast = "SE"
    case south = "S", southWest = "SW", west = "W", northWest = "NW"
    case horizontal = "Horizontal"
    public var id: String { rawValue }

}

/// How a surface is built.
///
/// A surface no longer carries a bare R-value typed in from a book. It names a
/// construction, and the U-value follows from it. `manual` remains for the case where an
/// engineer genuinely has a certified figure the library does not cover — but it is the
/// exception, not the way the tool is meant to be used.
public enum Construction: Codable, Sendable, Equatable {
    case assembly(Assembly)
    case glazing(GlazingType, Shading)
    case manual(rValue: Double, shgc: Double)

    public var uValue: Double {
        switch self {
        case .assembly(let assembly): assembly.uValue
        case .glazing(let glazing, _): glazing.uFactor
        case .manual(let r, _): r > 0 ? 1 / r : 0
        }
    }

    public var rValue: Double { uValue > 0 ? 1 / uValue : 0 }

    /// Solar gain admitted, after shading. Opaque construction admits none.
    public var solarHeatGainCoefficient: Double {
        switch self {
        case .assembly: 0
        case .glazing(let glazing, let shading): glazing.effectiveSHGC(shading: shading)
        case .manual(_, let shgc): shgc
        }
    }

    public var name: String {
        switch self {
        case .assembly(let assembly): assembly.name
        case .glazing(let glazing, let shading):
            shading.factor < 1 ? "\(glazing.name) + \(shading.name.lowercased())" : glazing.name
        case .manual: "Entered by hand"
        }
    }

    /// One line describing where the numbers came from, for the load detail.
    public var basis: String {
        switch self {
        case .assembly(let assembly):
            String(format: "Computed from layers — nominal R-%.0f, effective R-%.1f%@",
                   assembly.nominalR, assembly.effectiveR,
                   assembly.framingDescription.map { ", " + $0 } ?? "")
        case .glazing(let glazing, let shading):
            String(format: "%@ — U %.2f, SHGC %.2f%@",
                   glazing.isCertified ? "NFRC certified" : "Typical for construction",
                   glazing.uFactor, glazing.solarHeatGainCoefficient,
                   shading.factor < 1 ? String(format: ", shaded to %.2f", glazing.effectiveSHGC(shading: shading)) : "")
        case .manual: "Entered by hand"
        }
    }
}

/// One envelope element.
///
/// Stored as a value type: copying a `Zone` copies its surfaces, so nothing in the
/// calculation chain can mutate a caller's model behind its back. Stored properties are
/// `var` because SwiftUI forms bind to them directly; value semantics, not immutable
/// members, is what supplies the decoupling the brief asked for.
public struct Surface: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var category: SurfaceCategory
    public var areaSquareFeet: Double
    public var construction: Construction
    public var orientation: Orientation
    /// Optional cooling equivalent temperature difference, °F.
    ///
    /// Plain ΔT understates a sunlit roof badly, because it ignores the sol-air rise of a
    /// dark surface under peak irradiance. Setting this overrides plain ΔT for cooling.
    public var coolingEquivalentDeltaTF: Double?

    public init(id: UUID = UUID(), name: String, category: SurfaceCategory,
                areaSquareFeet: Double, construction: Construction,
                orientation: Orientation = .north,
                coolingEquivalentDeltaTF: Double? = nil) {
        self.id = id; self.name = name; self.category = category
        self.areaSquareFeet = areaSquareFeet; self.construction = construction
        self.orientation = orientation
        self.coolingEquivalentDeltaTF = coolingEquivalentDeltaTF
    }

    /// Kept so an engineer with a certified figure, or an older saved file, still works.
    public init(id: UUID = UUID(), name: String, category: SurfaceCategory,
                areaSquareFeet: Double, rValue: Double,
                orientation: Orientation = .north,
                solarHeatGainCoefficient: Double = 0.30,
                coolingEquivalentDeltaTF: Double? = nil) {
        self.init(id: id, name: name, category: category, areaSquareFeet: areaSquareFeet,
                  construction: .manual(rValue: rValue, shgc: solarHeatGainCoefficient),
                  orientation: orientation, coolingEquivalentDeltaTF: coolingEquivalentDeltaTF)
    }

    /// U = 1 / R, Btu/(h·ft²·°F).
    public var uValue: Double { construction.uValue }
    public var rValue: Double { construction.rValue }
    public var solarHeatGainCoefficient: Double { construction.solarHeatGainCoefficient }

    public var isValid: Bool { areaSquareFeet > 0 && uValue > 0 }
}

// MARK: - Internal gains

/// Occupancy and equipment gains for a space. Cooling only — Manual J and Manual N both
/// disregard internal gains for heating, since design heating occurs at night with the
/// building unoccupied and lights off.
public struct InternalGains: Codable, Sendable, Equatable {
    public var occupantCount: Double
    /// Sensible gain per person, Btu/h. Manual J's low-density residential default.
    public var sensiblePerOccupant: Double
    /// Latent gain per person, Btu/h.
    public var latentPerOccupant: Double

    /// Manual N lighting density, W/ft². Converted at 3.412 Btu/h per watt.
    public var lightingWattsPerSquareFoot: Double
    /// Manual N explicit appliance gains, Btu/h.
    public var applianceSensibleBtuh: Double
    public var applianceLatentBtuh: Double

    public static let residentialDefault = InternalGains(
        occupantCount: 0, sensiblePerOccupant: 230, latentPerOccupant: 200,
        lightingWattsPerSquareFoot: 0, applianceSensibleBtuh: 0, applianceLatentBtuh: 0)

    public static let commercialDefault = InternalGains(
        occupantCount: 0, sensiblePerOccupant: 250, latentPerOccupant: 200,
        lightingWattsPerSquareFoot: 1.0, applianceSensibleBtuh: 0, applianceLatentBtuh: 0)

    public static let wattsToBtuh = 3.412142
}

/// How outdoor air enters a space.
public struct AirExchange: Codable, Sendable, Equatable {
    /// Infiltration expressed as air changes per hour at design conditions.
    public var airChangesPerHour: Double
    /// Mechanical ventilation delivered to the space, CFM.
    public var ventilationCFM: Double

    public static let tight = AirExchange(airChangesPerHour: 0.25, ventilationCFM: 0)
    public static let average = AirExchange(airChangesPerHour: 0.50, ventilationCFM: 0)

    /// Infiltration airflow, CFM, from ACH and room volume: CFM = ACH · volume / 60.
    public func infiltrationCFM(volumeCubicFeet: Double) -> Double {
        airChangesPerHour * volumeCubicFeet / 60
    }
}

// MARK: - Zone

/// A conditioned space. Manual J calls it a room; Manual N calls it a zone.
public struct Zone: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var floorAreaSquareFeet: Double
    public var ceilingHeightFeet: Double
    public var surfaces: [Surface]
    public var internalGains: InternalGains
    public var airExchange: AirExchange

    public init(id: UUID = UUID(), name: String,
                floorAreaSquareFeet: Double, ceilingHeightFeet: Double = 8,
                surfaces: [Surface] = [],
                internalGains: InternalGains = .residentialDefault,
                airExchange: AirExchange = .average) {
        self.id = id; self.name = name
        self.floorAreaSquareFeet = floorAreaSquareFeet
        self.ceilingHeightFeet = ceilingHeightFeet
        self.surfaces = surfaces
        self.internalGains = internalGains
        self.airExchange = airExchange
    }

    public var volumeCubicFeet: Double { floorAreaSquareFeet * ceilingHeightFeet }
}

// MARK: - Equipment

public enum EquipmentType: String, Codable, Sendable, CaseIterable, Identifiable {
    case airConditioner = "Air Conditioner"
    case heatPump = "Heat Pump"
    case furnace = "Furnace"
    public var id: String { rawValue }
}

/// Values transcribed from a manufacturer's expanded performance data sheet.
///
/// Manual S is explicit that selection is made against expanded performance data at the
/// design condition, not against nameplate tonnage, which is why every capacity here is
/// entered by hand rather than inferred from a model number.
public struct EquipmentSpec: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID
    public var manufacturer: String
    public var modelNumber: String
    public var type: EquipmentType

    /// Total cooling capacity at the design condition, Btu/h.
    public var totalCoolingCapacityBtuh: Double
    /// Sensible cooling capacity at the design condition, Btu/h.
    public var sensibleCoolingCapacityBtuh: Double
    /// Heating capacity at the design condition, Btu/h.
    public var heatingCapacityBtuh: Double
    /// Maximum rated blower airflow, CFM.
    public var maximumAirflowCFM: Double
    /// Blower external static pressure available at the design airflow, inches w.g.
    public var blowerExternalStaticPressure: Double

    public init(id: UUID = UUID(), manufacturer: String = "", modelNumber: String = "",
                type: EquipmentType = .heatPump,
                totalCoolingCapacityBtuh: Double = 0,
                sensibleCoolingCapacityBtuh: Double = 0,
                heatingCapacityBtuh: Double = 0,
                maximumAirflowCFM: Double = 0,
                blowerExternalStaticPressure: Double = 0.5) {
        self.id = id; self.manufacturer = manufacturer; self.modelNumber = modelNumber
        self.type = type
        self.totalCoolingCapacityBtuh = totalCoolingCapacityBtuh
        self.sensibleCoolingCapacityBtuh = sensibleCoolingCapacityBtuh
        self.heatingCapacityBtuh = heatingCapacityBtuh
        self.maximumAirflowCFM = maximumAirflowCFM
        self.blowerExternalStaticPressure = blowerExternalStaticPressure
    }

    /// Latent capacity is whatever total capacity is left after sensible, Btu/h.
    public var latentCoolingCapacityBtuh: Double {
        max(0, totalCoolingCapacityBtuh - sensibleCoolingCapacityBtuh)
    }

    /// Sensible heat ratio of the equipment at the design condition.
    public var sensibleHeatRatio: Double? {
        totalCoolingCapacityBtuh > 0 ? sensibleCoolingCapacityBtuh / totalCoolingCapacityBtuh : nil
    }
}

/// The Manual S acceptance limits.
///
/// Verified against the published Manual S equipment-selection sizing table:
///
///   Furnaces and boilers   100–140% of total heating load      (§2-2)
///   Air conditioners       up to 115% of total cooling load    (§3-4)
///   Heat pumps             up to 115% in a cooling-dominant climate,
///                          up to 125% in a heating-dominant climate   (§4-4)
///   Supplemental heat      sized from the equipment balance point     (§4-8)
///
/// The lower cooling bound defaults to 95% of the total load, the window the owner
/// specified for this suite (Dec 18, 2026). The same floor applies to sensible and latent
/// capacity, each against its own load, so a selection at 95% of total can pass only when
/// both parts also reach 95%. Each project can change the floor in its sizing limits. And a heat pump's *heating*
/// output carries no percentage cap at all — it is sized by its balance point with
/// supplemental heat covering the shortfall, because sizing the compressor to the heating
/// load would oversize cooling badly. The 125% is a *cooling* allowance granted to heat
/// pumps in heating-dominant climates, which is what the Piedmont Triad is.
public struct SizingLimits: Codable, Sendable, Equatable {
    public var coolingMinimumFraction: Double
    public var airConditionerCoolingMaximum: Double
    public var heatPumpCoolingMaximumCoolingDominant: Double
    public var heatPumpCoolingMaximumHeatingDominant: Double
    public var heatingMinimumFraction: Double
    public var furnaceHeatingMaximumFraction: Double

    public static let standard = SizingLimits(
        coolingMinimumFraction: 0.95,
        airConditionerCoolingMaximum: 1.15,
        heatPumpCoolingMaximumCoolingDominant: 1.15,
        heatPumpCoolingMaximumHeatingDominant: 1.25,
        heatingMinimumFraction: 1.00,
        furnaceHeatingMaximumFraction: 1.40)

    /// The cooling ceiling that applies to this equipment in this climate.
    public func coolingMaximum(for type: EquipmentType, heatingDominant: Bool) -> Double {
        switch type {
        case .airConditioner, .furnace: airConditionerCoolingMaximum
        case .heatPump: heatingDominant ? heatPumpCoolingMaximumHeatingDominant
                                        : heatPumpCoolingMaximumCoolingDominant
        }
    }
}

// MARK: - Duct

public enum DuctRole: String, Codable, Sendable, CaseIterable, Identifiable {
    case supplyTrunk = "Supply Trunk"
    case supplyBranch = "Supply Branch"
    case returnTrunk = "Return Trunk"
    case returnBranch = "Return Branch"
    public var id: String { rawValue }

    /// Maximum design velocity, FPM, above which a residential run is audible.
    /// Trunks tolerate more than branches because branches terminate at a register in
    /// an occupied room.
    public var maximumVelocityFPM: Double {
        switch self {
        case .supplyTrunk, .returnTrunk: 900
        case .supplyBranch: 600
        case .returnBranch: 600
        }
    }
}

/// A fitting and the equivalent length it contributes, ft.
///
/// Manual D assigns each fitting an equivalent length from its own tables. Those tables
/// are ACCA's; the values a user enters here come from their copy of the manual.
public struct Fitting: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var equivalentLengthFeet: Double
    public var count: Int

    public init(id: UUID = UUID(), name: String, equivalentLengthFeet: Double, count: Int = 1) {
        self.id = id; self.name = name
        self.equivalentLengthFeet = equivalentLengthFeet; self.count = count
    }

    public var totalEquivalentLength: Double { equivalentLengthFeet * Double(count) }
}

/// One duct run, from the air handler to a register or between trunk sections.
public struct DuctRun: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var role: DuctRole
    /// Straight, measured length of the run, ft.
    public var physicalLengthFeet: Double
    public var fittings: [Fitting]
    /// The zone this branch serves. Trunks carry no single zone.
    public var servingZoneID: UUID?
    /// Absolute roughness of the duct material, ft.
    public var roughnessFeet: Double

    public init(id: UUID = UUID(), name: String, role: DuctRole,
                physicalLengthFeet: Double, fittings: [Fitting] = [],
                servingZoneID: UUID? = nil,
                roughnessFeet: Double = DuctMaterial.galvanizedSteel.roughnessFeet) {
        self.id = id; self.name = name; self.role = role
        self.physicalLengthFeet = physicalLengthFeet
        self.fittings = fittings
        self.servingZoneID = servingZoneID
        self.roughnessFeet = roughnessFeet
    }

    /// Total equivalent length of this run, ft: measured length plus every fitting.
    public var totalEquivalentLengthFeet: Double {
        physicalLengthFeet + fittings.reduce(0) { $0 + $1.totalEquivalentLength }
    }
}

/// Absolute roughness by duct material, ft.
///
/// Standard published values for duct friction work. Flexible duct is an order of
/// magnitude rougher than sheet metal and is the most common reason a built system
/// misses its design airflow.
public enum DuctMaterial: String, Codable, Sendable, CaseIterable, Identifiable {
    case galvanizedSteel = "Galvanised Steel"
    case fibrousGlassDuctBoard = "Fibrous Glass Duct Board"
    case flexibleDuctFullyExtended = "Flexible Duct (fully extended)"
    public var id: String { rawValue }

    public var roughnessFeet: Double {
        switch self {
        case .galvanizedSteel: 0.0003
        case .fibrousGlassDuctBoard: 0.003
        case .flexibleDuctFullyExtended: 0.01
        }
    }
}

/// Pressure losses between the blower and the duct system, inches w.g.
///
/// Manual D subtracts these from blower external static pressure before any duct is
/// sized. Leaving them out is the classic way to arrive at ducts that are too small.
public struct StaticPressureBudget: Codable, Sendable, Equatable {
    public var coolingCoil: Double
    public var filter: Double
    public var supplyRegisters: Double
    public var returnGrilles: Double
    public var balancingDampers: Double
    public var other: Double

    public static let typical = StaticPressureBudget(
        coolingCoil: 0.25, filter: 0.10, supplyRegisters: 0.03,
        returnGrilles: 0.03, balancingDampers: 0.03, other: 0)

    public var total: Double {
        coolingCoil + filter + supplyRegisters + returnGrilles + balancingDampers + other
    }
}

// MARK: - Project

/// The whole design. One value; copying it copies the entire state of the job.
public struct Project: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var customer: CustomerInformation
    public var procedure: LoadProcedure
    public var designConditions: DesignConditions
    public var zones: [Zone]
    /// One or more pieces of equipment, each with the zones it serves.
    public var systems: [HVACSystem]
    /// Materials and assemblies added for this job.
    public var customLibrary: CustomLibrary
    public var sizingLimits: SizingLimits

    public init(id: UUID = UUID(), name: String = "Untitled Project",
                customer: CustomerInformation = CustomerInformation(),
                procedure: LoadProcedure = .residentialManualJ,
                designConditions: DesignConditions = .piedmontTriad,
                zones: [Zone] = [],
                systems: [HVACSystem] = [HVACSystem()],
                customLibrary: CustomLibrary = CustomLibrary(),
                sizingLimits: SizingLimits = .standard) {
        self.id = id; self.name = name; self.customer = customer
        self.procedure = procedure; self.designConditions = designConditions
        self.zones = zones; self.systems = systems
        self.customLibrary = customLibrary; self.sizingLimits = sizingLimits
    }

    // MARK: Zone assignment

    /// Zones served by a system, in project order.
    public func zones(servedBy system: HVACSystem) -> [Zone] {
        zones.filter { system.zoneIDs.contains($0.id) }
    }

    /// Zones no system conditions. Reported rather than silently dropped: an unassigned
    /// zone still has a load, and leaving it out of every rollup is how a room ends up
    /// with no register.
    public var unassignedZones: [Zone] {
        let assigned = Set(systems.flatMap(\.zoneIDs))
        return zones.filter { !assigned.contains($0.id) }
    }

    public func system(serving zoneID: UUID) -> HVACSystem? {
        systems.first { $0.zoneIDs.contains(zoneID) }
    }

    // MARK: Legacy decoding

    private enum CodingKeys: String, CodingKey {
        case id, name, customer, procedure, designConditions, zones, systems
        case customLibrary, sizingLimits
        // Single-system files written before systems existed.
        case equipment, staticPressureBudget, ductRuns, supplyAirDeltaTF
    }

    /// Writes the current shape only. The legacy keys are read, never written, so a file
    /// opened and saved is migrated forward rather than left in two minds.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(customer, forKey: .customer)
        try container.encode(procedure, forKey: .procedure)
        try container.encode(designConditions, forKey: .designConditions)
        try container.encode(zones, forKey: .zones)
        try container.encode(systems, forKey: .systems)
        try container.encode(customLibrary, forKey: .customLibrary)
        try container.encode(sizingLimits, forKey: .sizingLimits)
    }

    /// Decodes both the current shape and the single-system shape that preceded it.
    ///
    /// A saved job is a record of work. Breaking files that already exist to tidy a model
    /// is not a trade worth making, so the old keys are read and folded into one system.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Untitled Project"
        customer = try container.decodeIfPresent(CustomerInformation.self, forKey: .customer)
            ?? CustomerInformation()
        procedure = try container.decodeIfPresent(LoadProcedure.self, forKey: .procedure)
            ?? .residentialManualJ
        designConditions = try container.decode(DesignConditions.self, forKey: .designConditions)
        zones = try container.decodeIfPresent([Zone].self, forKey: .zones) ?? []
        customLibrary = try container.decodeIfPresent(CustomLibrary.self, forKey: .customLibrary)
            ?? CustomLibrary()
        sizingLimits = try container.decodeIfPresent(SizingLimits.self, forKey: .sizingLimits)
            ?? .standard

        if let systems = try container.decodeIfPresent([HVACSystem].self, forKey: .systems) {
            self.systems = systems
        } else {
            // Legacy: one system, serving every zone in the file.
            let equipment = try container.decodeIfPresent(EquipmentSpec.self, forKey: .equipment)
                ?? EquipmentSpec()
            let budget = try container.decodeIfPresent(StaticPressureBudget.self,
                                                       forKey: .staticPressureBudget) ?? .typical
            let runs = try container.decodeIfPresent([DuctRun].self, forKey: .ductRuns) ?? []
            let deltaT = try container.decodeIfPresent(Double.self, forKey: .supplyAirDeltaTF) ?? 20
            self.systems = [HVACSystem(name: "System 1", equipment: equipment,
                                       staticPressureBudget: budget, supplyAirDeltaTF: deltaT,
                                       ductRuns: runs, zoneIDs: zones.map(\.id))]
        }
    }
}
