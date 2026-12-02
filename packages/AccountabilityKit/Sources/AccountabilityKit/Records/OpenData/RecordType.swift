import Foundation

/// The taxonomy of open record types this project watches. Keep `rawValue` stable — it is the key used in
/// allowlists, saved searches, agent tools and the Hub UI. Each type maps to a per-type field allowlist
/// (see `OpenDataAllowlist`) that redacts private-individual data at ingestion.
public enum RecordType: String, Sendable, CaseIterable, Codable, Identifiable {
    // Police/public safety
    case cad                    = "cad"                     // calls for service / incident reports
    case arrests                = "arrests"
    case useOfForce             = "use_of_force"
    case stops                  = "stops"                   // traffic and pedestrian stops
    case ois                    = "ois"                     // officer-involved shootings
    case complaints             = "complaints"              // citizen complaints / internal affairs
    case training               = "training"
    case alprSurveillance       = "alpr_surveillance"       // ALPR and surveillance-technology inventories
    case bodycam                = "bodycam"                 // body/dash-camera inventories and policies
    case jail                   = "jail"
    case crimeStats             = "crime_stats"
    case tows                   = "tows"
    case fireEms                = "fire_ems"

    // People/pay
    case roster                 = "roster"
    case payroll                = "payroll"
    case overtime               = "overtime"
    case positionsOrg           = "positions_org"
    case pension                = "pension"
    case discipline             = "discipline"
    case disclosures            = "disclosures"
    case diversity              = "diversity"

    // Money
    case checkbook              = "checkbook"
    case contracts              = "contracts"
    case purchaseOrders         = "purchase_orders"
    case budgets                = "budgets"
    case grants                 = "grants"
    case claimsSettlements      = "claims_settlements"
    case surplus                = "surplus"
    case lobbyistsCampaign      = "lobbyists_campaign"

    // Vehicles/assets
    case fleetInventory         = "fleet_inventory"
    case fuel                   = "fuel"
    case fleetMaintenance       = "fleet_maintenance"
    case avlGps                 = "avl_gps"
    case assets                 = "assets"
    case parkingCitations       = "parking_citations"

    // Traffic/cameras
    case trafficCameras         = "traffic_cameras"
    case crashes                = "crashes"
    case redlightSpeedCameras   = "redlight_speed_cameras"
    case streetMaintenance      = "street_maintenance"

    // Government operations
    case meetings               = "meetings"
    case foiaLog                = "foia_log"
    case permitsCode            = "permits_code"
    case businessLicenses       = "business_licenses"
    case property               = "property"
    case inspections            = "inspections"
    case three11                = "311"
    case courtCases             = "court_cases"
    case elections              = "elections"

    public var id: String { rawValue }

    /// Human-readable label for the Hub UI.
    public var label: String {
        switch self {
        case .cad:                    return "Calls for service / incident reports"
        case .arrests:                return "Arrests"
        case .useOfForce:             return "Use of force"
        case .stops:                  return "Traffic & pedestrian stops"
        case .ois:                    return "Officer-involved shootings"
        case .complaints:             return "Complaints / internal affairs"
        case .training:               return "Training records"
        case .alprSurveillance:       return "ALPR & surveillance inventory"
        case .bodycam:                return "Body/dash camera inventory & policy"
        case .jail:                   return "Jail / detention records"
        case .crimeStats:             return "Crime statistics"
        case .tows:                   return "Tows & impounds"
        case .fireEms:                return "Fire / EMS runs"
        case .roster:                 return "Employee rosters"
        case .payroll:                return "Payroll"
        case .overtime:               return "Overtime"
        case .positionsOrg:           return "Positions / org chart"
        case .pension:                return "Pension / retirement"
        case .discipline:             return "Discipline records"
        case .disclosures:            return "Financial disclosures"
        case .diversity:              return "Diversity / EEO reports"
        case .checkbook:              return "Checkbook / expenditures"
        case .contracts:              return "Contracts"
        case .purchaseOrders:         return "Purchase orders"
        case .budgets:                return "Budgets"
        case .grants:                 return "Grants"
        case .claimsSettlements:      return "Claims & settlements"
        case .surplus:                return "Surplus property"
        case .lobbyistsCampaign:      return "Lobbyists & campaign finance"
        case .fleetInventory:         return "Fleet inventory"
        case .fuel:                   return "Fuel transactions"
        case .fleetMaintenance:       return "Fleet maintenance"
        case .avlGps:                 return "AVL / GPS (vehicle-level only)"
        case .assets:                 return "Asset inventory"
        case .parkingCitations:       return "Parking citations (no civilian plates)"
        case .trafficCameras:         return "Traffic cameras"
        case .crashes:                return "Crashes (aggregate/unit-level)"
        case .redlightSpeedCameras:   return "Red-light / speed cameras"
        case .streetMaintenance:      return "Street maintenance"
        case .meetings:               return "Public meetings"
        case .foiaLog:                return "FOIA request log"
        case .permitsCode:            return "Permits & code enforcement"
        case .businessLicenses:       return "Business licenses"
        case .property:               return "Property records (aggregate/agency)"
        case .inspections:            return "Inspections"
        case .three11:                return "311 service requests"
        case .courtCases:             return "Court cases (docket-level)"
        case .elections:              return "Elections / voter data (aggregate)"
        }
    }

    /// Broad family for UI grouping and default policies.
    public var family: Family {
        switch self {
        case .cad, .arrests, .useOfForce, .stops, .ois, .complaints, .training,
             .alprSurveillance, .bodycam, .jail, .crimeStats, .tows, .fireEms:
            return .policePublicSafety
        case .roster, .payroll, .overtime, .positionsOrg, .pension, .discipline,
             .disclosures, .diversity:
            return .peoplePay
        case .checkbook, .contracts, .purchaseOrders, .budgets, .grants,
             .claimsSettlements, .surplus, .lobbyistsCampaign:
            return .money
        case .fleetInventory, .fuel, .fleetMaintenance, .avlGps, .assets, .parkingCitations:
            return .vehiclesAssets
        case .trafficCameras, .crashes, .redlightSpeedCameras, .streetMaintenance:
            return .trafficCameras
        case .meetings, .foiaLog, .permitsCode, .businessLicenses, .property,
             .inspections, .three11, .courtCases, .elections:
            return .governmentOperations
        }
    }

    public enum Family: String, Sendable, CaseIterable, Codable {
        case policePublicSafety = "Police / public safety"
        case peoplePay          = "People / pay"
        case money              = "Money"
        case vehiclesAssets     = "Vehicles / assets"
        case trafficCameras     = "Traffic / cameras"
        case governmentOperations = "Government operations"
    }

    /// Whether this type defaults to **aggregate/agency-level only** because its rows commonly contain
    /// private-individual fields (victim names, suspect names, exact addresses, civilian plates, VINs, DOB, SSN, etc.).
    /// When true, the row preview in the Hub must redact blocked columns and the default saved-search
    /// selects only allowlisted fields (counts by date/area/category, officer/unit identifiers where published).
    public var isAggregateOnlyDefault: Bool {
        switch self {
        case .cad, .arrests, .stops, .crashes, .parkingCitations, .tows, .jail,
             .three11, .courtCases, .permitsCode, .property:
            return true
        default:
            return false
        }
    }

    /// Attempt to classify a Socrata dataset into a `RecordType` from its metadata.
    public static func classify(
        category: String?,
        tags: [String]?,
        name: String,
        columnNames: [String]
    ) -> RecordType? {
        let haystack = ([category] + (tags ?? []) + [name] + columnNames)
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")

        // Scoring: each type has keyword hints; the highest score wins.
        // Specific types get higher weights to beat generic types like CAD.
        // Order matters for tie-breaking: more specific types listed first.
        typealias Hint = (type: RecordType, keywords: [String], weight: Int)
        let hints: [Hint] = [
            // High-specificity types (weight 5-6) - must beat generic CAD
            (.useOfForce,             ["use.of.force", "use of force", "uof", "tasers", "oc.spray", "force.report"], 6),
            (.ois,                    ["officer.involved", "shooting", "ois", "discharge", "officer.involved.shooting"], 6),
            (.complaints,             ["complaint", "internal.affairs", "ia.", "citizen.complaint", "misconduct", "discipline"], 5),
            (.stops,                  ["stop", "traffic.stop", "pedestrian.stop", "terry", "field.contact", "traffic stop"], 5),
            (.crashes,                ["crash", "collision", "accident", "traffic.crash", "crash.report"], 5),
            (.redlightSpeedCameras,   ["red.light", "speed.camera", "automated.enforcement", "photo.enforcement", "speeding.camera"], 5),
            (.alprSurveillance,       ["alpr", "license.plate.reader", "surveillance.technology", "lpr", "plate.reader"], 5),
            (.bodycam,                ["body.camera", "bodycam", "dash.camera", "bwc", "camera.policy", "body.worn"], 5),
            (.tows,                   ["tow", "impound", "abandoned.vehicle", "impounded", "towed"], 4),
            (.jail,                   ["jail", "inmate", "booking", "detention", "corrections", "custody"], 4),
            (.arrests,                ["arrest", "booking", "arrestee", "arrestees", "booking.number"], 4),
            (.fireEms,                ["fire", "ems", "incident", "run", "nfirs", "fire.incident"], 4),
            (.redlightSpeedCameras,   ["red.light", "red light", "speed.camera", "speed camera", "automated.enforcement", "photo.enforcement", "speeding.camera", "red.light.camera", "red light camera"], 6),
            (.trafficCameras,         ["traffic.camera", "cctv", "speed.camera", "intersection.camera"], 4),
            (.parkingCitations,       ["parking", "citation", "ticket", "meter", "violation", "parking.ticket"], 4),
            // Medium-specificity types (weight 3)
            (.roster,                 ["roster", "employee", "staff", "personnel", "salary"], 3),
            (.payroll,                ["payroll", "salary", "compensation", "earnings", "wage"], 4),
            (.overtime,               ["overtime", "ot.", "extra.duty"], 3),
            (.positionsOrg,           ["position", "org.chart", "classification", "job.title"], 3),
            (.pension,                ["pension", "retirement", "retiree", "benefit"], 3),
            (.discipline,             ["discipline", "sustained", "adverse.action", "termination"], 3),
            (.disclosures,            ["disclosure", "financial.disclosure", "conflict.of.interest", "ethics"], 3),
            (.diversity,              ["diversity", "eeo", "demographics", "workforce.composition"], 3),
            (.fleetInventory,         ["fleet", "vehicle.inventory", "asset", "equipment", "rolling.stock"], 3),
            (.fuel,                   ["fuel", "gas", "diesel", "fuel.transaction", "fuel.card"], 3),
            (.fleetMaintenance,       ["maintenance", "repair", "work.order", "pm.", "service.history"], 3),
            (.avlGps,                 ["avl", "gps", "telematics", "automatic.vehicle.location", "breadcrumbs"], 3),
            (.assets,                 ["asset", "capital.asset", "fixed.asset", "equipment"], 3),
            (.checkbook,              ["checkbook", "expenditure", "spending", "payment", "warrant", "check"], 3),
            (.contracts,              ["contract", "procurement", "vendor", "bid", "rfp", "award"], 3),
            (.purchaseOrders,         ["purchase.order", "po.", "requisition"], 3),
            (.budgets,                ["budget", "appropriation", "revenue", "expenditure.plan"], 3),
            (.grants,                 ["grant", "subgrant", "award", "federal.aid"], 3),
            (.claimsSettlements,      ["claim", "settlement", "lawsuit.payout", "judgment", "tort"], 3),
            (.surplus,                ["surplus", "auction", "disposal", "excess.property"], 3),
            (.lobbyistsCampaign,      ["lobbyist", "campaign", "contribution", "political", "election.finance"], 3),
            (.training,               ["training", "academy", "in.service", "certification"], 3),
            (.permitsCode,            ["permit", "building.permit", "code.enforcement", "violation", "inspection"], 3),
            (.businessLicenses,       ["business.license", "license", "occupational.license"], 3),
            (.property,               ["property", "parcel", "assessment", "tax.roll", "zoning"], 3),
            (.inspections,            ["inspection", "health.inspection", "restaurant", "food.safety"], 3),
            (.three11,                ["311", "service.request", "non.emergency", "citizen.request"], 3),
            (.courtCases,             ["court", "docket", "case.", "litigation", "filing"], 3),
            (.elections,              ["election", "voter", "registration", "turnout", "precinct", "ballot"], 3),
            (.meetings,               ["meeting", "agenda", "minutes", "ordinance", "resolution", "hearing"], 3),
            (.foiaLog,                ["foia", "public.records.request", "pra", "open.records"], 3),
            (.crimeStats,             ["crime", "statistics", "ucr", "nibrs", "offense"], 3),
            (.streetMaintenance,      ["street", "paving", "sidewalk", "maintenance", "pothole", "resurfacing"], 3),
            // Generic type (weight 1) - lowest priority, only matches if nothing else does
            (.cad,                    ["call", "service", "incident", "911", "cad", "dispatch"], 1),
        ]

        var best: (RecordType, Int) = (.cad, -1)
        for h in hints {
            var score = 0
            for kw in h.keywords {
                if haystack.contains(kw) { score += h.weight }
            }
            if score > best.1 { best = (h.type, score) }
        }
        return best.1 > 0 ? best.0 : nil
    }
}