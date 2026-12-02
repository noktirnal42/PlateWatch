import Foundation
import PlateKit

/// Per-`RecordType` field allowlists. **Allowlist, don't blocklist** (SOCRATA-RECORDS-BROWSER-SPEC.md §Privacy).
/// Only fields about *public bodies, public employees in their public capacity, vehicles/units, money and procedures*
/// are kept. Fields identifying private individuals (victims, witnesses, suspects/arrestees, juveniles, exact home
/// addresses, phone, DOB, SSN, driver's licence, civilian plates, VINs) are never persisted.
///
/// Each allowlist entry is a Socrata field name. The `OpenDataRow` initializer keeps only these fields verbatim.
/// Column names are matched case-insensitively.
public struct OpenDataAllowlist: Sendable, Hashable, Codable {
    public let type: RecordType
    /// Field names that are always allowed for this record type.
    public let allowed: Set<String>
    /// Field names that are explicitly blocked even if they appear in `allowed` (defense in depth).
    public let blocked: Set<String>
    /// When `true`, the default query for this type selects only `allowed` fields (aggregate/agency-level).
    /// When `false`, all columns are requested but only `allowed` are stored.
    public let defaultSelectAllowedOnly: Bool

    public init(type: RecordType, allowed: Set<String>, blocked: Set<String> = [], defaultSelectAllowedOnly: Bool? = nil) {
        self.type = type
        self.allowed = allowed
        self.blocked = blocked
        self.defaultSelectAllowedOnly = defaultSelectAllowedOnly ?? type.isAggregateOnlyDefault
    }

    /// Returns the field names to request in `$select` for a dataset of this type.
    public var selectFields: [String] { Array(allowed).sorted() }

    /// Filters a row dictionary to keep only allowlisted fields (case-insensitive match).
    /// Returns all matched columns; if no columns match, returns an empty dict (row will be kept but empty).
    public func filter(_ row: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for (k, v) in row {
            let key = k.lowercased()
            if allowed.contains(where: { $0.lowercased() == key }), !blocked.contains(where: { $0.lowercased() == key }) {
                out[k] = v
            }
        }
        return out
    }
    
    /// Filters a row and returns both matched and unmatched (unknown) columns.
    /// Useful for showing what was withheld.
    public func filterWithUnknown(_ row: [String: Any]) -> (matched: [String: Any], unknown: [String: Any]) {
        var matched: [String: Any] = [:]
        var unknown: [String: Any] = [:]
        for (k, v) in row {
            let key = k.lowercased()
            if blocked.contains(where: { $0.lowercased() == key }) {
                // Blocked columns are never included
                continue
            }
            if allowed.contains(where: { $0.lowercased() == key }) {
                matched[k] = v
            } else {
                unknown[k] = v
            }
        }
        return (matched, unknown)
    }

    /// The canonical allowlists for all 49 record types. Keep in sync with `RecordType` cases.
    public static let all: [RecordType: OpenDataAllowlist] = [
        // Police/public safety
        .cad: .init(type: .cad, allowed: [
            "incident_number", "cad_event_number", "call_type", "call_type_description",
            "priority", "dispatch_time", "arrival_time", "clear_time", "beat", "sector", "zone",
            "agency", "unit_id", "officer_id", "officer_name", "disposition", "address_type",
            "block_address", "hundred_block", "neighborhood", "council_district", "police_district",
            "latitude", "longitude", "location", "common_place", "cross_street"
        ], blocked: [
            "victim_name", "victim_address", "victim_phone", "victim_dob", "victim_ssn",
            "complainant_name", "complainant_address", "complainant_phone", "complainant_dob",
            "caller_name", "caller_address", "caller_phone", "exact_address", "apt_unit",
            "full_address", "street_number", "street_name"
        ]),

        .arrests: .init(type: .arrests, allowed: [
            "arrest_id", "booking_number", "arrest_date", "arrest_time", "arrest_location_type",
            "arrest_block", "arrest_neighborhood", "arrest_district", "arrest_agency",
            "officer_id", "officer_name", "officer_badge", "unit_id", "charge_count",
            "charge_description", "charge_category", "charge_level", "statute_code",
            "booking_agency", "booking_facility"
        ], blocked: [
            "arrestee_name", "arrestee_first", "arrestee_last", "arrestee_middle",
            "arrestee_dob", "arrestee_age", "arrestee_race", "arrestee_sex", "arrestee_ethnicity",
            "arrestee_address", "arrestee_city", "arrestee_state", "arrestee_zip",
            "arrestee_phone", "arrestee_ssn", "arrestee_dl", "arrestee_height",
            "arrestee_weight", "arrestee_hair", "arrestee_eyes", "booking_photo",
            "fingerprint", "criminal_history", "prior_arrests", "warrant_number"
        ], defaultSelectAllowedOnly: true),

        .useOfForce: .init(type: .useOfForce, allowed: [
            // Common standardized names
            "incident_id", "report_number", "date", "time", "location_type", "block_address",
            "district", "beat", "force_type", "force_description", "weapon_type",
            "subject_armed", "subject_resistance", "injury_officer", "injury_subject",
            "officer_id", "officer_name", "officer_rank", "unit_id", "supervisor_id",
            "review_status", "review_date", "policy_compliance",
            // Seattle / real-world variants
            "uniqueid", "incident_num", "incident_type", "occured_date_time", "precinct",
            "sector", "subject_id", "subject_race", "subject_gender"
        ], blocked: [
            "subject_name", "subject_dob", "subject_age", "subject_sex",
            "subject_address", "subject_phone", "subject_ssn", "subject_dl", "subject_medical",
            "witness_name", "witness_address", "witness_phone", "witness_statement",
            "civilian_name", "civilian_address", "civilian_phone"
        ]),

        .stops: .init(type: .stops, allowed: [
            "stop_id", "stop_date", "stop_time", "duration_minutes", "location_type",
            "block_address", "district", "beat", "neighborhood", "stop_reason",
            "stop_outcome", "search_conducted", "search_basis", "contraband_found",
            "officer_id", "officer_name", "officer_badge", "unit_id", "vehicle_type",
            "vehicle_make", "vehicle_model", "vehicle_color", "vehicle_year"
        ], blocked: [
            "driver_name", "driver_dob", "driver_race", "driver_sex", "driver_address",
            "driver_phone", "driver_license", "driver_license_state", "passenger_name",
            "passenger_dob", "passenger_race", "passenger_sex", "passenger_address",
            "passenger_phone", "vehicle_plate", "vehicle_vin", "registered_owner",
            "registered_address", "insurance_company", "insurance_policy"
        ], defaultSelectAllowedOnly: true),

        .ois: .init(type: .ois, allowed: [
            "incident_id", "case_number", "date", "time", "location_type", "block_address",
            "district", "officer_id", "officer_name", "officer_rank", "officer_years_service",
            "officer_assignment", "subject_armed", "weapon_type", "shots_fired",
            "officer_injured", "subject_injured", "subject_fatal", "investigation_status",
            "review_board", "grand_jury", "policy_finding"
        ], blocked: [
            "subject_name", "subject_dob", "subject_age", "subject_race", "subject_sex",
            "subject_address", "subject_phone", "subject_criminal_history",
            "witness_name", "witness_address", "witness_phone", "witness_statement",
            "family_notified", "next_of_kin", "autopsy_report", "toxicology"
        ], defaultSelectAllowedOnly: true),

        .complaints: .init(type: .complaints, allowed: [
            "complaint_id", "received_date", "closed_date", "status", "allegation_category",
            "allegation_description", "finding", "discipline_imposed", "officer_id",
            "officer_name", "officer_rank", "unit_id", "division", "complainant_type",
            "investigation_type", "review_board", "appeal_status"
        ], blocked: [
            "complainant_name", "complainant_address", "complainant_phone", "complainant_email",
            "complainant_dob", "complainant_race", "complainant_sex", "witness_name",
            "witness_address", "witness_phone", "victim_name", "victim_address",
            "victim_phone", "investigator_notes", "medical_records", "internal_memo"
        ]),

        .training: .init(type: .training, allowed: [
            "course_id", "course_name", "course_category", "hours", "start_date", "end_date",
            "provider", "instructor", "location", "officer_id", "officer_name",
            "officer_rank", "unit_id", "completion_status", "certification_earned",
            "mandatory", "curriculum_version"
        ], blocked: [
            "officer_ssn", "officer_dob", "officer_address", "officer_phone",
            "personal_identifier", "employee_id_number"
        ]),

        .alprSurveillance: .init(type: .alprSurveillance, allowed: [
            "system_id", "system_name", "vendor", "model", "camera_count", "deployment_date",
            "location_type", "jurisdiction", "agency", "retention_days", "access_policy",
            "audit_frequency", "data_sharing", "grant_funded", "grant_number", "cost",
            "annual_operating_cost", "warrant_required", "supervisor_approval"
        ], blocked: []),

        .bodycam: .init(type: .bodycam, allowed: [
            "program_id", "program_name", "vendor", "model", "camera_count", "deployment_date",
            "agency", "policy_url", "activation_policy", "retention_days", "footage_access",
            "audit_frequency", "public_release_policy", "grant_funded", "grant_number",
            "cost", "annual_operating_cost", "storage_type", "storage_capacity_tb"
        ], blocked: []),

        .jail: .init(type: .jail, allowed: [
            "facility_id", "facility_name", "booking_date", "booking_time", "release_date",
            "release_time", "charge_category", "charge_description", "bond_amount",
            "bond_type", "court_date", "court_type", "housing_unit", "classification",
            "agency", "arresting_agency", "officer_id", "officer_name"
        ], blocked: [
            "inmate_name", "inmate_first", "inmate_last", "inmate_middle", "inmate_dob",
            "inmate_age", "inmate_race", "inmate_sex", "inmate_address", "inmate_phone",
            "inmate_ssn", "inmate_dl", "inmate_medical", "inmate_mental_health",
            "next_of_kin", "emergency_contact", "visitation_log", "phone_calls",
            "commissary", "disciplinary_report", "grievance"
        ], defaultSelectAllowedOnly: true),

        .crimeStats: .init(type: .crimeStats, allowed: [
            "report_date", "year", "month", "offense_category", "offense_code",
            "offense_description", "count", "rate_per_100k", "district", "beat",
            "neighborhood", "cleared", "clearance_rate", "agency", "ucr_code", "nibrs_code"
        ], blocked: [
            "victim_name", "victim_address", "victim_phone", "victim_dob", "victim_ssn",
            "suspect_name", "suspect_address", "suspect_phone", "exact_location",
            "street_number", "street_name", "apt_unit", "case_number"
        ]),

        .tows: .init(type: .tows, allowed: [
            "tow_id", "tow_date", "tow_time", "tow_reason", "tow_type", "tow_company",
            "tow_company_license", "storage_facility", "storage_address", "vehicle_type",
            "vehicle_make", "vehicle_model", "vehicle_year", "vehicle_color", "fees",
            "auction_date", "auction_result", "agency", "officer_id", "officer_name",
            "requesting_unit", "hold_type", "hold_authority"
        ], blocked: [
            "vehicle_plate", "vehicle_vin", "registered_owner", "registered_address",
            "owner_phone", "owner_dob", "owner_dl", "lienholder", "lienholder_address",
            "personal_property", "inventory_list", "release_to", "release_date_time"
        ], defaultSelectAllowedOnly: true),

        .fireEms: .init(type: .fireEms, allowed: [
            "incident_number", "incident_date", "incident_time", "incident_type",
            "incident_type_description", "response_time", "arrival_time", "clear_time",
            "station", "apparatus", "unit_id", "shift", "battalion", "district",
            "property_use", "property_use_description", "action_taken", "action_taken_description",
            "casualties", "injuries", "fatalities", "property_loss", "contents_loss",
            "detector_present", "sprinkler_present", "cause", "cause_description",
            "aid_given_or_received"
        ], blocked: [
            "address", "street_number", "street_name", "apt_unit", "full_address",
            "owner_name", "owner_address", "owner_phone", "occupant_name",
            "occupant_address", "occupant_phone", "occupant_dob", "patient_name",
            "patient_dob", "patient_age", "patient_sex", "patient_address",
            "patient_phone", "patient_ssn", "medical_record", "hospital",
            "transport_destination", "ems_unit", "ems_crew"
        ]),

        // People/pay
        .roster: .init(type: .roster, allowed: [
            "employee_id", "first_name", "last_name", "middle_initial", "name",
            "job_title", "title_description", "department", "division", "unit",
            "bureau", "rank", "grade", "step", "hire_date", "separation_date",
            "employment_status", "full_time_part_time", "salary", "hourly_rate",
            "annual_salary", "pay_basis", "bargaining_unit", "eeo_category",
            "work_location", "work_phone", "work_email"
        ], blocked: [
            "ssn", "dob", "date_of_birth", "age", "home_address", "home_phone",
            "home_email", "personal_phone", "personal_email", "gender", "race",
            "ethnicity", "marital_status", "dependents", "veteran_status",
            "disability", "bank_account", "direct_deposit", "emergency_contact",
            "beneficiary"
        ]),

        .payroll: .init(type: .payroll, allowed: [
            "employee_id", "name", "job_title", "department", "pay_period_start",
            "pay_period_end", "base_salary", "regular_gross_paid", "total_ot_paid",
            "total_other_pay", "ot_hours", "pay_basis", "fiscal_year", "pay_year",
            "agency", "fund", "org_code", "object_code"
        ], blocked: [
            "ssn", "dob", "date_of_birth", "home_address", "home_phone", "gender",
            "race", "ethnicity", "marital_status", "dependents", "bank_account",
            "direct_deposit_amount", "net_pay", "deductions", "tax_withholding",
            "benefits_cost", "garnishment", "child_support"
        ]),

        .overtime: .init(type: .overtime, allowed: [
            "employee_id", "name", "job_title", "department", "unit", "overtime_date",
            "overtime_hours", "overtime_type", "overtime_pay", "authorization",
            "supervisor_approval", "project_code", "grant_funded", "fiscal_year"
        ], blocked: [
            "ssn", "dob", "home_address", "home_phone", "gender", "race", "ethnicity",
            "bank_account", "direct_deposit"
        ]),

        .positionsOrg: .init(type: .positionsOrg, allowed: [
            "position_id", "position_title", "job_code", "grade", "step", "department",
            "division", "unit", "bureau", "reports_to_position", "fte", "vacancy_status",
            "funding_source", "budgeted_salary_min", "budgeted_salary_max", "bargaining_unit",
            "civil_service_title", "exempt_non_exempt", "location"
        ], blocked: [
            "incumbent_name", "incumbent_ssn", "incumbent_dob", "incumbent_address",
            "incumbent_phone", "incumbent_gender", "incumbent_race", "incumbent_ethnicity"
        ]),

        .pension: .init(type: .pension, allowed: [
            "member_id", "name", "plan_name", "tier", "retirement_date", "benefit_type",
            "monthly_benefit", "annual_benefit", "service_credit_years", "final_avg_salary",
            "option_selected", "beneficiary_type", "cola", "employer", "department",
            "retirement_system", "vesting_date"
        ], blocked: [
            "ssn", "dob", "date_of_birth", "home_address", "home_phone", "spouse_name",
            "spouse_dob", "spouse_ssn", "beneficiary_name", "beneficiary_ssn",
            "beneficiary_address", "bank_account", "direct_deposit", "medical_deduction",
            "tax_withholding", "garnishment"
        ]),

        .discipline: .init(type: .discipline, allowed: [
            "case_number", "incident_date", "officer_id", "officer_name", "officer_rank",
            "unit", "allegation", "allegation_category", "finding", "discipline_type",
            "discipline_description", "days_suspended", "demotion", "termination",
            "resignation_in_lieu", "appeal_filed", "appeal_outcome", "review_board",
            "sustained_date", "closed_date"
        ], blocked: [
            "complainant_name", "complainant_address", "complainant_phone", "witness_name",
            "witness_address", "witness_phone", "victim_name", "victim_address",
            "victim_phone", "officer_ssn", "officer_dob", "officer_home_address",
            "officer_home_phone", "medical_records", "psychological_eval", "legal_memo"
        ]),

        .disclosures: .init(type: .disclosures, allowed: [
            "filing_id", "filer_name", "filer_title", "filer_agency", "filing_year",
            "filing_date", "filing_type", "income_source", "income_type", "income_amount",
            "asset_description", "asset_value_range", "liability_description", "liability_value_range",
            "gift_source", "gift_value", "travel_source", "travel_value", "position_held",
            "organization_name", "relationship"
        ], blocked: [
            "ssn", "dob", "home_address", "home_phone", "spouse_name", "spouse_ssn",
            "spouse_dob", "dependent_name", "dependent_dob", "bank_account_number",
            "investment_account_number", "exact_asset_value", "exact_liability_value",
            "personal_financial_detail"
        ]),

        .diversity: .init(type: .diversity, allowed: [
            "report_year", "agency", "department", "category", "demographic_group",
            "count", "percentage", "total_employees", "job_category", "eeo_job_group",
            "hiring_count", "promotion_count", "separation_count", "applicant_pool",
            "qualified_applicants", "selected_applicants"
        ], blocked: [
            "employee_name", "employee_id", "employee_ssn", "employee_dob",
            "employee_address", "employee_phone", "individual_salary", "individual_demographics"
        ]),

        // Money
        .checkbook: .init(type: .checkbook, allowed: [
            "check_number", "check_date", "payee_name", "payee_type", "amount",
            "fund", "department", "program", "account", "object_code", "project_code",
            "grant_number", "contract_number", "vendor_number", "invoice_number",
            "description", "purpose", "void_date", "void_reason", "reissue_date"
        ], blocked: [
            "payee_ssn", "payee_ein", "payee_address", "payee_phone", "payee_bank_account",
            "payee_routing_number", "employee_reimbursement_name", "employee_reimbursement_ssn",
            "confidential_payee", "legal_settlement_payee", "medical_payee"
        ]),

        .contracts: .init(type: .contracts, allowed: [
            "contract_id", "contract_number", "vendor_name", "vendor_type", "contract_title",
            "description", "start_date", "end_date", "original_amount", "current_amount",
            "amendment_count", "department", "division", "procurement_type", "award_method",
            "funding_source", "grant_number", "project_code", "certifications", "mwbe_status",
            "performance_period", "deliverables", "contract_officer", "contract_manager"
        ], blocked: [
            "vendor_ssn", "vendor_ein", "vendor_address", "vendor_phone", "vendor_bank_account",
            "vendor_routing_number", "owner_name", "owner_ssn", "owner_address", "owner_phone",
            "subcontractor_ssn", "subcontractor_ein", "personal_guarantor", "confidential_terms"
        ]),

        .purchaseOrders: .init(type: .purchaseOrders, allowed: [
            "po_number", "po_date", "vendor_name", "vendor_number", "department", "division",
            "item_description", "quantity", "unit_price", "total_amount", "account_code",
            "project_code", "grant_number", "contract_number", "buyer_name", "buyer_title",
            "approval_date", "approved_by", "receipt_date", "received_by", "status"
        ], blocked: [
            "vendor_ssn", "vendor_ein", "vendor_bank_account", "vendor_routing_number",
            "employee_ssn", "employee_home_address", "confidential_item"
        ]),

        .budgets: .init(type: .budgets, allowed: [
            "fiscal_year", "fund", "department", "division", "program", "account",
            "object_code", "project_code", "grant_number", "original_budget", "revised_budget",
            "actual_expenditure", "encumbrance", "available_balance", "budget_type",
            "revenue_source", "expenditure_category", "position_count", "fte_count"
        ], blocked: []),

        .grants: .init(type: .grants, allowed: [
            "grant_id", "grant_number", "grant_title", "federal_cfda", "state_program",
            "awarding_agency", "pass_through_agency", "recipient_agency", "recipient_type",
            "award_amount", "match_amount", "total_project_cost", "start_date", "end_date",
            "project_description", "objectives", "performance_measures", "reporting_frequency",
            "compliance_requirements", "grant_manager", "program_officer"
        ], blocked: [
            "pi_ssn", "pi_dob", "pi_home_address", "pi_phone", "key_personnel_ssn",
            "key_personnel_dob", "subrecipient_ein", "subrecipient_bank_account",
            "confidential_budget_detail"
        ]),

        .claimsSettlements: .init(type: .claimsSettlements, allowed: [
            "claim_number", "claim_date", "claim_type", "claimant_type", "incident_date",
            "incident_type", "department", "division", "legal_counsel", "status",
            "reserve_amount", "paid_amount", "settlement_amount", "judgment_amount",
            "attorney_fees", "court_costs", "expert_fees", "settlement_date",
            "court", "case_number", "disposition", "policy_limit"
        ], blocked: [
            "claimant_name", "claimant_address", "claimant_phone", "claimant_ssn",
            "claimant_dob", "claimant_medical", "plaintiff_name", "plaintiff_address",
            "plaintiff_phone", "plaintiff_ssn", "plaintiff_dob", "attorney_name",
            "attorney_firm", "insurance_policy", "insurance_limit", "confidential_terms",
            "medical_records", "expert_report", "deposition"
        ]),

        .surplus: .init(type: .surplus, allowed: [
            "asset_id", "asset_description", "asset_category", "manufacturer", "model",
            "serial_number", "year", "condition", "acquisition_date", "original_cost",
            "book_value", "estimated_value", "disposal_method", "disposal_date",
            "sale_amount", "buyer_type", "auction_number", "department", "location",
            "grant_funded", "grant_number", "federal_restrictions"
        ], blocked: [
            "vin", "license_plate", "registered_owner", "owner_address", "owner_phone",
            "personal_asset", "confidential_asset"
        ]),

        .lobbyistsCampaign: .init(type: .lobbyistsCampaign, allowed: [
            "filing_id", "filer_name", "filer_type", "filer_organization", "period",
            "year", "contribution_amount", "contribution_date", "contributor_name",
            "contributor_type", "contributor_employer", "contributor_occupation",
            "contributor_city", "contributor_state", "contributor_zip", "recipient_name",
            "recipient_office", "recipient_party", "expenditure_amount", "expenditure_date",
            "expenditure_purpose", "expenditure_payee", "loan_amount", "loan_date",
            "loan_lender", "loan_terms"
        ], blocked: [
            "contributor_ssn", "contributor_dob", "contributor_home_address",
            "contributor_home_phone", "contributor_bank_account", "recipient_ssn",
            "recipient_dob", "recipient_home_address", "recipient_home_phone",
            "personal_contribution", "family_contribution", "straw_donor"
        ]),

        // Vehicles/assets
        .fleetInventory: .init(type: .fleetInventory, allowed: [
            "vehicle_id", "unit_number", "vin", "license_plate", "year", "make", "model",
            "trim", "body_style", "color", "fuel_type", "drive_type", "gvwr", "mileage",
            "acquisition_date", "acquisition_cost", "department", "division", "unit",
            "assignment", "status", "disposal_date", "disposal_method", "disposal_amount",
            "home_base", "garage", "preventive_maintenance_schedule", "inspection_due_date",
            "insurance_policy", "insurance_expiration", "registration_expiration",
            "state_inspection_expiration", "assigned_driver_id", "assigned_driver_name"
        ], blocked: [
            "driver_ssn", "driver_dob", "driver_home_address", "driver_home_phone",
            "driver_dl", "driver_medical", "personal_vehicle", "private_use"
        ]),

        .fuel: .init(type: .fuel, allowed: [
            "transaction_id", "transaction_date", "transaction_time", "vehicle_id",
            "unit_number", "license_plate", "fuel_type", "gallons", "price_per_gallon",
            "total_cost", "odometer", "site_name", "site_address", "card_number",
            "driver_id", "driver_name", "department", "division", "unit", "vehicle_make",
            "vehicle_model", "vehicle_year", "tax_exempt", "product_code"
        ], blocked: [
            "driver_ssn", "driver_dob", "driver_home_address", "driver_home_phone",
            "driver_dl", "card_pin", "personal_card", "private_purchase"
        ]),

        .fleetMaintenance: .init(type: .fleetMaintenance, allowed: [
            "work_order_id", "work_order_date", "vehicle_id", "unit_number", "license_plate",
            "mileage", "labor_hours", "labor_cost", "parts_cost", "total_cost",
            "repair_type", "repair_category", "repair_description", "vendor_name",
            "vendor_type", "mechanic_id", "mechanic_name", "shop_location", "priority",
            "status", "completion_date", "warranty", "recall", "pm_type", "pm_interval",
            "next_pm_due", "next_pm_mileage", "department", "division", "unit"
        ], blocked: [
            "driver_name", "driver_id", "driver_ssn", "personal_vehicle", "private_repair"
        ]),

        .avlGps: .init(type: .avlGps, allowed: [
            "event_id", "event_timestamp", "vehicle_id", "unit_number", "license_plate",
            "latitude", "longitude", "speed", "heading", "status", "ignition",
            "event_type", "geofence_id", "geofence_name", "department", "division",
            "unit", "driver_id", "driver_name", "assignment"
        ], blocked: [
            "driver_ssn", "driver_dob", "driver_home_address", "driver_home_phone",
            "driver_dl", "exact_address", "street_number", "street_name", "apt_unit",
            "residence", "home_location", "personal_trip"
        ], defaultSelectAllowedOnly: true),

        .assets: .init(type: .assets, allowed: [
            "asset_id", "asset_tag", "description", "category", "subcategory", "manufacturer",
            "model", "serial_number", "year", "condition", "acquisition_date", "acquisition_cost",
            "current_value", "depreciation_method", "useful_life", "department", "division",
            "unit", "location", "building", "room", "custodian_name", "custodian_id",
            "maintenance_schedule", "last_maintenance", "next_maintenance", "disposal_date",
            "disposal_method", "disposal_amount", "grant_funded", "grant_number",
            "federal_restrictions", "insurance_coverage"
        ], blocked: [
            "custodian_ssn", "custodian_dob", "custodian_home_address", "custodian_home_phone",
            "personal_asset", "confidential_asset"
        ]),

        .parkingCitations: .init(type: .parkingCitations, allowed: [
            "citation_number", "issue_date", "issue_time", "violation_code", "violation_description",
            "fine_amount", "location_type", "block_address", "street_name", "cross_street",
            "meter_number", "zone", "officer_id", "officer_name", "officer_badge", "unit_id",
            "vehicle_make", "vehicle_model", "vehicle_color", "vehicle_year", "vehicle_body_style",
            "vehicle_state", "payment_status", "payment_date", "payment_amount", "hearing_requested",
            "hearing_date", "hearing_outcome", "agency"
        ], blocked: [
            "vehicle_plate", "vehicle_vin", "registered_owner", "registered_address",
            "owner_phone", "owner_dob", "owner_dl", "owner_ssn", "driver_name",
            "driver_address", "driver_phone", "driver_dob", "driver_dl", "driver_ssn",
            "personal_vehicle", "private_plate"
        ], defaultSelectAllowedOnly: true),

        // Traffic/cameras
        .trafficCameras: .init(type: .trafficCameras, allowed: [
            "camera_id", "camera_name", "camera_type", "location_description", "latitude",
            "longitude", "intersection", "corridor", "direction", "stream_url", "snapshot_url",
            "status", "owner_agency", "maintaining_agency", "installation_date", "model",
            "manufacturer", "resolution", "ptz", "recording", "retention_days", "public_access",
            "public_access_url"
        ], blocked: []),

        .crashes: .init(type: .crashes, allowed: [
            "crash_id", "report_number", "crash_date", "crash_time", "crash_severity",
            "crash_type", "collision_type", "weather", "lighting", "road_surface",
            "road_condition", "traffic_control", "speed_limit", "posted_speed",
            "number_of_vehicles", "number_of_injuries", "number_of_fatalities",
            "hit_and_run", "work_zone", "school_zone", "latitude", "longitude",
            "block_address", "intersection", "street_name", "cross_street", "city",
            "county", "state", "investigating_agency", "investigating_officer_id",
            "investigating_officer_name", "unit_id", "vehicle_1_type", "vehicle_1_make",
            "vehicle_1_model", "vehicle_1_year", "vehicle_1_damage", "vehicle_2_type",
            "vehicle_2_make", "vehicle_2_model", "vehicle_2_year", "vehicle_2_damage",
            "contributing_factor_1", "contributing_factor_2", "alcohol_involved",
            "drug_involved", "distracted_driving"
        ], blocked: [
            "driver_1_name", "driver_1_dob", "driver_1_address", "driver_1_phone",
            "driver_1_dl", "driver_1_ssn", "driver_1_insurance", "driver_2_name",
            "driver_2_dob", "driver_2_address", "driver_2_phone", "driver_2_dl",
            "driver_2_ssn", "driver_2_insurance", "passenger_name", "passenger_dob",
            "passenger_address", "passenger_phone", "pedestrian_name", "pedestrian_dob",
            "pedestrian_address", "pedestrian_phone", "vehicle_1_plate", "vehicle_1_vin",
            "vehicle_2_plate", "vehicle_2_vin", "owner_1_name", "owner_1_address",
            "owner_2_name", "owner_2_address", "exact_address", "street_number",
            "apt_unit", "witness_name", "witness_address", "witness_phone", "witness_statement",
            "tow_company", "tow_facility", "hospital", "ems_unit", "medical_record"
        ], defaultSelectAllowedOnly: true),

        .redlightSpeedCameras: .init(type: .redlightSpeedCameras, allowed: [
            "camera_id", "camera_name", "camera_type", "location_description", "latitude",
            "longitude", "intersection", "approach", "direction", "speed_limit",
            "threshold_speed", "violation_count", "citation_count", "revenue",
            "vendor", "contract_number", "installation_date", "calibration_date",
            "certification_date", "status", "owner_agency", "program_name", "public_access_url"
        ], blocked: [
            "vehicle_plate", "vehicle_vin", "registered_owner", "driver_name", "driver_address",
            "driver_dob", "driver_dl", "driver_ssn", "citation_number", "citation_date",
            "fine_amount", "payment_status", "image", "video", "exact_timestamp"
        ]),

        .streetMaintenance: .init(type: .streetMaintenance, allowed: [
            "work_order_id", "work_order_date", "work_type", "work_description", "street_name",
            "from_street", "to_street", "block_range", "neighborhood", "council_district",
            "ward", "contractor", "contract_number", "funding_source", "estimated_cost",
            "actual_cost", "start_date", "completion_date", "status", "inspector_id",
            "inspector_name", "material_type", "quantity", "unit", "warranty_period",
            "pavement_condition_index", "traffic_impact", "detour_route"
        ], blocked: [
            "property_owner_name", "property_owner_address", "property_owner_phone",
            "resident_name", "resident_address", "resident_phone", "complaint_name",
            "complaint_address", "complaint_phone", "private_driveway", "easement_holder"
        ]),

        // Government operations
        .meetings: .init(type: .meetings, allowed: [
            "meeting_id", "meeting_date", "meeting_time", "meeting_type", "body_name",
            "agenda_published_date", "minutes_published_date", "video_url", "audio_url",
            "document_url", "location", "virtual_meeting", "attendees", "quorum",
            "actions_taken", "votes", "public_comment_count", "duration_minutes"
        ], blocked: [
            "attendee_name", "attendee_address", "attendee_phone", "attendee_email",
            "speaker_name", "speaker_address", "speaker_phone", "speaker_email",
            "private_session", "executive_session_topic", "legal_counsel_advice"
        ]),

        .foiaLog: .init(type: .foiaLog, allowed: [
            "request_id", "request_date", "requester_type", "requester_category",
            "request_description", "status", "response_date", "fulfillment_date",
            "exemptions_cited", "fees_charged", "fees_waived", "pages_provided",
            "records_withheld", "appeal_filed", "appeal_date", "appeal_outcome",
            "litigation", "department", "division", "assigned_staff", "tracking_number"
        ], blocked: [
            "requester_name", "requester_address", "requester_phone", "requester_email",
            "requester_organization", "requester_ssn", "requester_dob", "personal_request",
            "confidential_request", "legal_hold", "privileged_records"
        ]),

        .permitsCode: .init(type: .permitsCode, allowed: [
            "permit_number", "permit_type", "permit_subtype", "issue_date", "expiration_date",
            "status", "address_type", "block_address", "street_name", "cross_street",
            "neighborhood", "council_district", "ward", "applicant_type", "owner_type",
            "contractor_name", "contractor_license", "contractor_type", "project_description",
            "valuation", "square_footage", "units", "stories", "occupancy_type",
            "zone", "inspector_id", "inspector_name", "inspection_date", "inspection_result",
            "violation_code", "violation_description", "fine_amount", "compliance_date",
            "department", "division"
        ], blocked: [
            "applicant_name", "applicant_address", "applicant_phone", "applicant_email",
            "applicant_ssn", "applicant_dob", "owner_name", "owner_address", "owner_phone",
            "owner_email", "owner_ssn", "owner_dob", "tenant_name", "tenant_address",
            "tenant_phone", "tenant_email", "exact_address", "street_number", "apt_unit",
            "suite", "floor", "unit_number", "parcel_owner", "parcel_owner_address"
        ], defaultSelectAllowedOnly: true),

        .businessLicenses: .init(type: .businessLicenses, allowed: [
            "license_number", "license_type", "license_category", "business_name", "dba_name",
            "business_type", "issue_date", "expiration_date", "renewal_date", "status",
            "address_type", "block_address", "street_name", "cross_street", "neighborhood",
            "council_district", "ward", "owner_type", "owner_count", "naics_code",
            "naics_description", "employees", "square_footage", "gross_receipts_range",
            "inspection_required", "inspection_date", "inspection_result", "department", "division"
        ], blocked: [
            "owner_name", "owner_address", "owner_phone", "owner_email", "owner_ssn",
            "owner_dob", "partner_name", "partner_address", "partner_phone", "partner_ssn",
            "partner_dob", "officer_name", "officer_address", "officer_phone", "officer_ssn",
            "officer_dob", "exact_address", "street_number", "apt_unit", "suite", "floor",
            "home_based_business", "home_address"
        ]),

        .property: .init(type: .property, allowed: [
            "parcel_id", "property_class", "property_use", "zoning", "land_area",
            "building_area", "year_built", "stories", "units", "assessment_year",
            "land_value", "building_value", "total_value", "taxable_value", "tax_amount",
            "exemptions", "owner_type", "owner_count", "sale_date", "sale_price",
            "sale_instrument", "neighborhood", "council_district", "ward", "census_tract",
            "block_group", "latitude", "longitude"
        ], blocked: [
            "owner_name", "owner_address", "owner_phone", "owner_email", "owner_ssn",
            "owner_dob", "spouse_name", "spouse_address", "spouse_phone", "spouse_ssn",
            "spouse_dob", "mailing_address", "mailing_city", "mailing_state", "mailing_zip",
            "tenant_name", "tenant_address", "tenant_phone", "tenant_email", "rent_amount",
            "lease_start", "lease_end", "mortgage_lender", "mortgage_amount", "mortgage_rate",
            "exact_address", "street_number", "street_name", "apt_unit", "suite", "floor"
        ], defaultSelectAllowedOnly: true),

        .inspections: .init(type: .inspections, allowed: [
            "inspection_id", "inspection_date", "inspection_type", "inspection_category",
            "facility_name", "facility_type", "address_type", "block_address", "street_name",
            "cross_street", "neighborhood", "council_district", "ward", "score", "grade",
            "result", "violation_count", "critical_violations", "non_critical_violations",
            "violation_code", "violation_description", "correction_date", "reinspection_date",
            "reinspection_result", "inspector_id", "inspector_name", "department", "division",
            "permit_number", "license_number"
        ], blocked: [
            "owner_name", "owner_address", "owner_phone", "owner_email", "owner_ssn",
            "owner_dob", "manager_name", "manager_address", "manager_phone", "manager_ssn",
            "manager_dob", "exact_address", "street_number", "apt_unit", "suite", "floor",
            "complainant_name", "complainant_address", "complainant_phone", "complainant_email",
            "confidential_violation", "trade_secret"
        ]),

        .three11: .init(type: .three11, allowed: [
            "request_id", "request_date", "request_time", "request_type", "request_category",
            "request_description", "status", "assigned_department", "assigned_division",
            "assigned_unit", "resolution_date", "resolution_description", "sla_met",
            "sla_days", "latitude", "longitude", "block_address", "street_name", "cross_street",
            "neighborhood", "council_district", "ward", "source", "channel", "language"
        ], blocked: [
            "requester_name", "requester_address", "requester_phone", "requester_email",
            "requester_account", "caller_name", "caller_address", "caller_phone",
            "caller_email", "exact_address", "street_number", "apt_unit", "suite", "floor",
            "callback_number", "callback_time", "personal_detail", "medical_detail",
            "veterinary_detail", "animal_detail"
        ], defaultSelectAllowedOnly: true),

        .courtCases: .init(type: .courtCases, allowed: [
            "case_number", "case_type", "case_category", "filing_date", "court", "division",
            "judge", "status", "disposition", "disposition_date", "plaintiff_type",
            "defendant_type", "plaintiff_count", "defendant_count", "amount_in_controversy",
            "damages_sought", "relief_sought", "jury_demand", "class_action", "mdl",
            "appeal", "appellate_court", "appellate_case_number", "attorney_count",
            "pro_se_count", "related_cases", "statute_cited", "cause_of_action"
        ], blocked: [
            "plaintiff_name", "plaintiff_address", "plaintiff_phone", "plaintiff_ssn",
            "plaintiff_dob", "defendant_name", "defendant_address", "defendant_phone",
            "defendant_ssn", "defendant_dob", "witness_name", "witness_address",
            "witness_phone", "expert_name", "expert_address", "expert_phone", "mediator_name",
            "mediator_address", "settlement_amount", "settlement_terms", "confidential_terms",
            "sealed_record", "juvenile", "mental_health", "medical_record", "financial_record",
            "social_security", "tax_return", "bank_record", "employment_record", "school_record"
        ], defaultSelectAllowedOnly: true),

        .elections: .init(type: .elections, allowed: [
            "election_date", "election_type", "election_name", "contest_name", "office_title",
            "district", "party", "candidate_name", "candidate_party", "incumbent",
            "votes", "vote_percentage", "total_votes", "registered_voters", "turnout_percentage",
            "precinct", "ward", "council_district", "county", "state", "ballot_type",
            "voting_method", "early_votes", "absentee_votes", "provisional_votes",
            "rejected_ballots", "certification_date", "recount", "contest_outcome"
        ], blocked: [
            "voter_name", "voter_address", "voter_phone", "voter_email", "voter_ssn",
            "voter_dob", "voter_registration_number", "voter_party", "voter_history",
            "ballot_image", "signature", "id_number", "driver_license", "passport_number",
            "military_id", "student_id", "residential_address", "mailing_address",
            "precinct_official_name", "poll_worker_name", "challenger_name", "watcher_name"
        ])
    ]
}