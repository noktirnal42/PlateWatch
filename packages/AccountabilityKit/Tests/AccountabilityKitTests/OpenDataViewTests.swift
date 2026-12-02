import XCTest
import SwiftUI
@testable import AccountabilityKit

/// Tests for the Open Data view model and classification logic.
final class OpenDataViewTests: XCTestCase {

    // MARK: - RecordType Classification Tests

    func testUseOfForceBeatsCAD() {
        // "Use of Force" should classify as useOfForce, not cad
        let result = RecordType.classify(
            category: "Public Safety",
            tags: ["police", "force"],
            name: "Use of Force Incidents",
            columnNames: ["incident_id", "force_type", "officer_id", "subject_armed"]
        )
        XCTAssertEqual(result, .useOfForce, "Use of Force should classify as useOfForce, got \(String(describing: result))")
    }

    func testOISBeatsCAD() {
        // "Officer Involved Shooting" should classify as ois
        let result = RecordType.classify(
            category: "Public Safety",
            tags: ["shooting", "ois"],
            name: "Officer Involved Shootings",
            columnNames: ["incident_id", "officer_name", "subject_fatal", "shots_fired"]
        )
        XCTAssertEqual(result, .ois, "Officer Involved Shootings should classify as ois, got \(String(describing: result))")
    }

    func testComplaintsBeatsCAD() {
        // "Citizen Complaints" should classify as complaints
        let result = RecordType.classify(
            category: "Law Enforcement",
            tags: ["complaint", "internal affairs"],
            name: "Citizen Complaints Against Police",
            columnNames: ["complaint_id", "allegation", "finding", "officer_id"]
        )
        XCTAssertEqual(result, .complaints, "Citizen Complaints should classify as complaints, got \(String(describing: result))")
    }

    func testStopsBeatsCAD() {
        // "Traffic Stops" should classify as stops
        let result = RecordType.classify(
            category: "Public Safety",
            tags: ["traffic stop", "terry"],
            name: "Traffic and Pedestrian Stops",
            columnNames: ["stop_id", "stop_reason", "search_conducted", "officer_id"]
        )
        XCTAssertEqual(result, .stops, "Traffic Stops should classify as stops, got \(String(describing: result))")
    }

    func testCrashesBeatsCAD() {
        // "Traffic Crashes" should classify as crashes
        let result = RecordType.classify(
            category: "Transportation",
            tags: ["crash", "collision"],
            name: "Traffic Crashes",
            columnNames: ["crash_id", "crash_date", "injuries", "fatalities", "latitude", "longitude"]
        )
        XCTAssertEqual(result, .crashes, "Traffic Crashes should classify as crashes, got \(String(describing: result))")
    }

    func testRedLightCamerasBeatsCAD() {
        // "Red Light Camera" should classify as redlightSpeedCameras
        let result = RecordType.classify(
            category: "Transportation",
            tags: ["red light", "speed camera"],
            name: "Red Light Camera Violations",
            columnNames: ["camera_id", "violation_date", "speed", "revenue"]
        )
        XCTAssertEqual(result, .redlightSpeedCameras, "Red Light Camera should classify as redlightSpeedCameras, got \(String(describing: result))")
    }

    func testALPRSurveillanceBeatsCAD() {
        // "ALPR" should classify as alprSurveillance
        let result = RecordType.classify(
            category: "Public Safety",
            tags: ["alpr", "license plate reader"],
            name: "Automated License Plate Reader Locations",
            columnNames: ["camera_id", "location", "reads", "retention_days"]
        )
        XCTAssertEqual(result, .alprSurveillance, "ALPR should classify as alprSurveillance, got \(String(describing: result))")
    }

    func testBodyCameraBeatsCAD() {
        // "Body Camera" should classify as bodycam
        let result = RecordType.classify(
            category: "Public Safety",
            tags: ["body camera", "bwc"],
            name: "Body Worn Camera Deployments",
            columnNames: ["camera_id", "officer_id", "activation_date", "policy"]
        )
        XCTAssertEqual(result, .bodycam, "Body Camera should classify as bodycam, got \(String(describing: result))")
    }

    func testArrestsBeatsCAD() {
        // "Arrests" should classify as arrests
        let result = RecordType.classify(
            category: "Law Enforcement",
            tags: ["arrest", "booking"],
            name: "Arrests Log",
            columnNames: ["arrest_id", "booking_number", "charge", "officer_id"]
        )
        XCTAssertEqual(result, .arrests, "Arrests should classify as arrests, got \(String(describing: result))")
    }

    func testFireEMSBeatsCAD() {
        // "Fire EMS" should classify as fireEms
        let result = RecordType.classify(
            category: "Public Safety",
            tags: ["fire", "ems", "nfirs"],
            name: "Fire and EMS Incidents",
            columnNames: ["incident_number", "incident_type", "response_time", "station"]
        )
        XCTAssertEqual(result, .fireEms, "Fire EMS should classify as fireEms, got \(String(describing: result))")
    }

    func testTrafficCamerasBeatsCAD() {
        // "Traffic Cameras" should classify as trafficCameras
        let result = RecordType.classify(
            category: "Transportation",
            tags: ["traffic camera", "cctv"],
            name: "Traffic Camera Locations",
            columnNames: ["camera_id", "location", "stream_url", "status"]
        )
        XCTAssertEqual(result, .trafficCameras, "Traffic Cameras should classify as trafficCameras, got \(String(describing: result))")
    }

    func testParkingCitationsBeatsCAD() {
        // "Parking Citations" should classify as parkingCitations
        let result = RecordType.classify(
            category: "Transportation",
            tags: ["parking", "citation"],
            name: "Parking Citations",
            columnNames: ["citation_number", "violation", "fine", "location"]
        )
        XCTAssertEqual(result, .parkingCitations, "Parking Citations should classify as parkingCitations, got \(String(describing: result))")
    }

    func testTowsBeatsCAD() {
        // "Tows" should classify as tows
        let result = RecordType.classify(
            category: "Public Safety",
            tags: ["tow", "impound"],
            name: "Towed Vehicles",
            columnNames: ["tow_id", "vehicle_make", "vehicle_model", "impound_lot"]
        )
        XCTAssertEqual(result, .tows, "Tows should classify as tows, got \(String(describing: result))")
    }

    func testJailBeatsCAD() {
        // "Jail" should classify as jail
        let result = RecordType.classify(
            category: "Public Safety",
            tags: ["jail", "inmate"],
            name: "Jail Population",
            columnNames: ["booking_id", "inmate_name", "charge", "release_date"]
        )
        XCTAssertEqual(result, .jail, "Jail should classify as jail, got \(String(describing: result))")
    }

    func testRosterDoesNotMatchPoliceKeywords() {
        // Employee roster should NOT match police keywords and classify as roster
        let result = RecordType.classify(
            category: "Administration",
            tags: ["personnel", "employee"],
            name: "Employee Roster",
            columnNames: ["employee_id", "name", "title", "department", "salary"]
        )
        XCTAssertEqual(result, .roster, "Employee Roster should classify as roster, got \(String(describing: result))")
    }

    func testPayrollDoesNotMatchPoliceKeywords() {
        // Payroll should NOT match police keywords and classify as payroll
        let result = RecordType.classify(
            category: "Finance",
            tags: ["payroll", "salary"],
            name: "Payroll Data",
            columnNames: ["employee_id", "name", "base_salary", "overtime", "department"]
        )
        XCTAssertEqual(result, .payroll, "Payroll should classify as payroll, got \(String(describing: result))")
    }

    func testFleetInventoryDoesNotMatchPoliceKeywords() {
        // Fleet Inventory should NOT match police keywords and classify as fleetInventory
        let result = RecordType.classify(
            category: "Transportation",
            tags: ["fleet", "vehicle"],
            name: "Fleet Inventory",
            columnNames: ["vehicle_id", "unit_number", "vin", "license_plate", "make", "model"]
        )
        XCTAssertEqual(result, .fleetInventory, "Fleet Inventory should classify as fleetInventory, got \(String(describing: result))")
    }

    func testCADStillWorksForGeneric() {
        // Generic "911 Calls" should still classify as cad
        let result = RecordType.classify(
            category: "Public Safety",
            tags: ["911", "dispatch"],
            name: "911 Call Log",
            columnNames: ["call_id", "call_type", "dispatch_time", "priority"]
        )
        XCTAssertEqual(result, .cad, "911 Call Log should classify as cad, got \(String(describing: result))")
    }

    // MARK: - Allowlist Tests

    func testUseOfForceAllowlistExists() {
        let allowlist = OpenDataAllowlist.all[.useOfForce]
        XCTAssertNotNil(allowlist)
        XCTAssertTrue(allowlist?.allowed.contains("force_type") ?? false)
        XCTAssertTrue(allowlist?.allowed.contains("officer_id") ?? false)
        XCTAssertFalse(allowlist?.allowed.contains("subject_name") ?? true, "subject_name should be blocked")
    }

    func testOISAllowlistExists() {
        let allowlist = OpenDataAllowlist.all[.ois]
        XCTAssertNotNil(allowlist)
        XCTAssertTrue(allowlist?.allowed.contains("officer_id") ?? false)
        XCTAssertTrue(allowlist?.allowed.contains("subject_fatal") ?? false)
        XCTAssertFalse(allowlist?.allowed.contains("subject_name") ?? true, "subject_name should be blocked")
    }

    func testComplaintsAllowlistBlocksPrivateFields() {
        let allowlist = OpenDataAllowlist.all[.complaints]
        XCTAssertNotNil(allowlist)
        XCTAssertTrue(allowlist?.allowed.contains("officer_id") ?? false)
        XCTAssertTrue(allowlist?.allowed.contains("finding") ?? false)
        XCTAssertFalse(allowlist?.allowed.contains("complainant_name") ?? true)
        XCTAssertFalse(allowlist?.allowed.contains("victim_name") ?? true)
    }

    func testStopsAllowlistBlocksPrivateFields() {
        let allowlist = OpenDataAllowlist.all[.stops]
        XCTAssertNotNil(allowlist)
        XCTAssertTrue(allowlist?.allowed.contains("officer_id") ?? false)
        XCTAssertTrue(allowlist?.allowed.contains("stop_reason") ?? false)
        XCTAssertFalse(allowlist?.allowed.contains("driver_name") ?? true)
        XCTAssertFalse(allowlist?.allowed.contains("vehicle_plate") ?? true)
        XCTAssertFalse(allowlist?.allowed.contains("vehicle_vin") ?? true)
    }

    func testCrashesAllowlistBlocksPrivateFields() {
        let allowlist = OpenDataAllowlist.all[.crashes]
        XCTAssertNotNil(allowlist)
        XCTAssertTrue(allowlist?.allowed.contains("crash_id") ?? false)
        XCTAssertTrue(allowlist?.allowed.contains("number_of_injuries") ?? false)
        XCTAssertFalse(allowlist?.allowed.contains("driver_1_name") ?? true)
        XCTAssertFalse(allowlist?.allowed.contains("vehicle_1_plate") ?? true)
        XCTAssertFalse(allowlist?.allowed.contains("vehicle_1_vin") ?? true)
    }

    // MARK: - Regression Tests with Real Dataset Fixtures

    /// Regression test for Seattle Use of Force dataset (cos-data.seattle.gov / ppi5-g2bj).
    /// The portal returns columns: uniqueid, incident_num, incident_type, occured_date_time,
    /// precinct, sector, beat, officer_id, subject_id, subject_race, subject_gender.
    /// These must be recognized by the useOfForce allowlist and rows must not be dropped.
    func testSeattleUseOfForceDatasetRowsNotDropped() {
        let seattleRow: [String: Any] = [
            ":id": "row-1",
            "uniqueid": "2017UOF-0140-1282-10707",
            "incident_num": 14170,
            "incident_type": "Level 1 - Use of Force",
            "occured_date_time": "2017-01-20T14:25:00.000",
            "precinct": "North",
            "sector": "UNION",
            "beat": "U1",
            "officer_id": 1611,
            "subject_id": 11611,
            "subject_race": "Black or African American",
            "subject_gender": "Male"
        ]
        
        let datasetRef = OpenDataRow.DatasetRef(domain: "cos-data.seattle.gov", datasetID: "ppi5-g2bj")
        let row = OpenDataRow(raw: seattleRow, datasetRef: datasetRef, recordType: .useOfForce)
        
        XCTAssertNotNil(row, "Row should not be nil - allowlist should match Seattle columns")
        XCTAssertEqual(row?.id, "row-1")
        
        // Check that Seattle's columns are recognized
        let fields = row?.allowlistedFields ?? [:]
        XCTAssertTrue(fields.keys.contains("uniqueid"), "uniqueid should be allowlisted")
        XCTAssertTrue(fields.keys.contains("incident_num"), "incident_num should be allowlisted")
        XCTAssertTrue(fields.keys.contains("incident_type"), "incident_type should be allowlisted")
        XCTAssertTrue(fields.keys.contains("occured_date_time"), "occured_date_time should be allowlisted")
        XCTAssertTrue(fields.keys.contains("precinct"), "precinct should be allowlisted")
        XCTAssertTrue(fields.keys.contains("sector"), "sector should be allowlisted")
        XCTAssertTrue(fields.keys.contains("beat"), "beat should be allowlisted")
        XCTAssertTrue(fields.keys.contains("officer_id"), "officer_id should be allowlisted")
        XCTAssertTrue(fields.keys.contains("subject_id"), "subject_id should be allowlisted")
        XCTAssertTrue(fields.keys.contains("subject_race"), "subject_race should be allowlisted")
        XCTAssertTrue(fields.keys.contains("subject_gender"), "subject_gender should be allowlisted")
        
        // Row should have data, not be empty
        XCTAssertFalse(fields.isEmpty, "Row should have allowlisted fields populated")
        
        // Check citation is created
        XCTAssertNotNil(row?.citation)
        XCTAssertEqual(row?.citation.sourceType, .openDataPortal)
    }

    /// Regression test: allowlist matching must be case-insensitive.
    /// Seattle uses lowercase column names but allowlist has mixed case.
    func testAllowlistMatchingIsCaseInsensitive() {
        let rawRow: [String: Any] = [
            ":id": "row-1",
            "UNIQUEID": "2017UOF-0140-1282-10707",
            "INCIDENT_NUM": 14170,
            "INCIDENT_TYPE": "Level 1 - Use of Force",
            "OFFICER_ID": 1611,
        ]
        
        let datasetRef = OpenDataRow.DatasetRef(domain: "cos-data.seattle.gov", datasetID: "ppi5-g2bj")
        let parsedRow = OpenDataRow(raw: rawRow, datasetRef: datasetRef, recordType: .useOfForce)
        
        XCTAssertNotNil(parsedRow)
        let fields = parsedRow?.allowlistedFields ?? [:]
        XCTAssertTrue(fields.keys.contains("UNIQUEID") || fields.keys.contains("uniqueid"))
        XCTAssertTrue(fields.keys.contains("INCIDENT_NUM") || fields.keys.contains("incident_num"))
        XCTAssertTrue(fields.keys.contains("INCIDENT_TYPE") || fields.keys.contains("incident_type"))
        XCTAssertTrue(fields.keys.contains("OFFICER_ID") || fields.keys.contains("officer_id"))
    }

    /// Test that unknown columns are tracked separately and not dropped silently.
    func testUnknownColumnsAreTracked() {
        let rawRow: [String: Any] = [
            ":id": "row-1",
            "uniqueid": "2017UOF-0140-1282-10707",
            "incident_num": 14170,
            "some_unknown_column": "unknown_value",
            "another_unknown": 123,
        ]
        
        let datasetRef = OpenDataRow.DatasetRef(domain: "cos-data.seattle.gov", datasetID: "ppi5-g2bj")
        let parsedRow = OpenDataRow(raw: rawRow, datasetRef: datasetRef, recordType: .useOfForce)
        
        XCTAssertNotNil(parsedRow)
        let unknown = parsedRow?.unknownFields ?? [:]
        XCTAssertTrue(unknown.keys.contains("some_unknown_column"), "Unknown column should be tracked")
        XCTAssertTrue(unknown.keys.contains("another_unknown"), "Unknown column should be tracked")
        XCTAssertEqual(unknown["some_unknown_column"], "unknown_value")
        XCTAssertEqual(unknown["another_unknown"], "123")
    }
}