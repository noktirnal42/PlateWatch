import XCTest
@testable import AccountabilityKit
import PlateKit

final class OpenDataTests: XCTestCase {

    // MARK: - RecordType Tests

    func testRecordTypeAllCasesCount() {
        // Spec says 49 but lists 48; this test reflects the actual implementation
        XCTAssertEqual(RecordType.allCases.count, 48, "Should have exactly 48 record types (spec lists 48)")
    }

    func testRecordTypeLabels() {
        XCTAssertEqual(RecordType.cad.label, "Calls for service / incident reports")
        XCTAssertEqual(RecordType.arrests.label, "Arrests")
        XCTAssertEqual(RecordType.avlGps.label, "AVL / GPS (vehicle-level only)")
        XCTAssertEqual(RecordType.parkingCitations.label, "Parking citations (no civilian plates)")
    }

    func testRecordTypeFamilies() {
        XCTAssertEqual(RecordType.cad.family, .policePublicSafety)
        XCTAssertEqual(RecordType.roster.family, .peoplePay)
        XCTAssertEqual(RecordType.checkbook.family, .money)
        XCTAssertEqual(RecordType.fleetInventory.family, .vehiclesAssets)
        XCTAssertEqual(RecordType.trafficCameras.family, .trafficCameras)
        XCTAssertEqual(RecordType.meetings.family, .governmentOperations)
    }

    func testRecordTypeAggregateOnlyDefaults() {
        XCTAssertTrue(RecordType.cad.isAggregateOnlyDefault)
        XCTAssertTrue(RecordType.arrests.isAggregateOnlyDefault)
        XCTAssertTrue(RecordType.stops.isAggregateOnlyDefault)
        XCTAssertTrue(RecordType.crashes.isAggregateOnlyDefault)
        XCTAssertTrue(RecordType.parkingCitations.isAggregateOnlyDefault)
        XCTAssertTrue(RecordType.tows.isAggregateOnlyDefault)
        XCTAssertTrue(RecordType.jail.isAggregateOnlyDefault)
        XCTAssertTrue(RecordType.three11.isAggregateOnlyDefault)
        XCTAssertTrue(RecordType.courtCases.isAggregateOnlyDefault)
        XCTAssertTrue(RecordType.permitsCode.isAggregateOnlyDefault)
        XCTAssertTrue(RecordType.property.isAggregateOnlyDefault)

        XCTAssertFalse(RecordType.roster.isAggregateOnlyDefault)
        XCTAssertFalse(RecordType.fleetInventory.isAggregateOnlyDefault)
        XCTAssertFalse(RecordType.trafficCameras.isAggregateOnlyDefault)
        XCTAssertFalse(RecordType.meetings.isAggregateOnlyDefault)
    }

    func testRecordTypeClassification() {
        // Test classification from metadata
        let cadType = RecordType.classify(
            category: "Public Safety",
            tags: ["911", "dispatch"],
            name: "CAD Calls for Service",
            columnNames: ["incident_number", "call_type", "dispatch_time", "unit_id"]
        )
        XCTAssertEqual(cadType, .cad)

        let arrestsType = RecordType.classify(
            category: "Law Enforcement",
            tags: ["booking"],
            name: "Arrests Log",
            columnNames: ["arrest_id", "booking_number", "charge_description", "officer_id"]
        )
        XCTAssertEqual(arrestsType, .arrests)

        let fleetType = RecordType.classify(
            category: "Transportation",
            tags: ["vehicle", "asset"],
            name: "Fleet Inventory",
            columnNames: ["vehicle_id", "unit_number", "vin", "license_plate", "make", "model"]
        )
        XCTAssertEqual(fleetType, .fleetInventory)

        let unknownType = RecordType.classify(
            category: "Unknown",
            tags: [],
            name: "Random Dataset",
            columnNames: ["foo", "bar"]
        )
        XCTAssertNil(unknownType)
    }

    // MARK: - OpenDataAllowlist Tests

    func testAllowlistExistsForAllTypes() {
        for type in RecordType.allCases {
            let allowlist = OpenDataAllowlist.all[type]
            XCTAssertNotNil(allowlist, "Missing allowlist for \(type.rawValue)")
            XCTAssertEqual(allowlist?.type, type)
            XCTAssertFalse(allowlist?.allowed.isEmpty ?? true, "Allowlist for \(type.rawValue) should not be empty")
        }
    }

    func testAllowlistFiltersCorrectly() {
        let allowlist = OpenDataAllowlist.all[.cad]!
        let rawRow: [String: Any] = [
            "incident_number": "12345",
            "call_type": "traffic",
            "victim_name": "John Doe",
            "victim_address": "123 Main St",
            "officer_id": "OFC123",
            "unit_id": "U123"
        ]
        let filtered = allowlist.filter(rawRow)
        XCTAssertEqual(filtered["incident_number"] as? String, "12345")
        XCTAssertEqual(filtered["call_type"] as? String, "traffic")
        XCTAssertEqual(filtered["officer_id"] as? String, "OFC123")
        XCTAssertEqual(filtered["unit_id"] as? String, "U123")
        XCTAssertNil(filtered["victim_name"])
        XCTAssertNil(filtered["victim_address"])
    }

    func testAllowlistCaseInsensitive() {
        let allowlist = OpenDataAllowlist.all[.cad]!
        let rawRow: [String: Any] = [
            "INCIDENT_NUMBER": "12345",
            "Call_Type": "traffic",
            "OFFICER_ID": "OFC123"
        ]
        let filtered = allowlist.filter(rawRow)
        XCTAssertEqual(filtered.count, 3)
    }

    func testArrestsAllowlistBlocksPrivateFields() {
        let allowlist = OpenDataAllowlist.all[.arrests]!
        let rawRow: [String: Any] = [
            "arrest_id": "A123",
            "arrestee_name": "Jane Smith",
            "arrestee_dob": "1990-01-01",
            "arrestee_ssn": "123-45-6789",
            "arrestee_address": "456 Oak Ave",
            "officer_id": "OFC456",
            "charge_description": "DUI"
        ]
        let filtered = allowlist.filter(rawRow)
        XCTAssertEqual(filtered["arrest_id"] as? String, "A123")
        XCTAssertEqual(filtered["officer_id"] as? String, "OFC456")
        XCTAssertEqual(filtered["charge_description"] as? String, "DUI")
        XCTAssertNil(filtered["arrestee_name"])
        XCTAssertNil(filtered["arrestee_dob"])
        XCTAssertNil(filtered["arrestee_ssn"])
        XCTAssertNil(filtered["arrestee_address"])
    }

    func testParkingCitationsAllowlistBlocksCivilianPlates() {
        let allowlist = OpenDataAllowlist.all[.parkingCitations]!
        let rawRow: [String: Any] = [
            "citation_number": "PC123",
            "vehicle_plate": "ABC123",
            "vehicle_vin": "1HGCM82633A123456",
            "registered_owner": "John Doe",
            "violation_code": "OVERTIME",
            "officer_id": "OFC789"
        ]
        let filtered = allowlist.filter(rawRow)
        XCTAssertEqual(filtered["citation_number"] as? String, "PC123")
        XCTAssertEqual(filtered["violation_code"] as? String, "OVERTIME")
        XCTAssertEqual(filtered["officer_id"] as? String, "OFC789")
        XCTAssertNil(filtered["vehicle_plate"])
        XCTAssertNil(filtered["vehicle_vin"])
        XCTAssertNil(filtered["registered_owner"])
    }

    // MARK: - SoQLQuery Tests

    func testSoQLQueryValidConstruction() throws {
        let query = try SoQLQuery(
            domain: "data.seattle.gov",
            datasetID: "abcd-1234",
            select: ["column1", "column2"],
            whereClause: "column1 > 100",
            orderBy: "column1 DESC",
            limit: 50,
            offset: 0,
            fullText: "search term",
            recordType: .cad,
            allowedDomains: ["data.seattle.gov", "data.cityofchicago.org"]
        )
        XCTAssertEqual(query.domain, "data.seattle.gov")
        XCTAssertEqual(query.datasetID, "abcd-1234")
        XCTAssertEqual(query.select, ["column1", "column2"])
        XCTAssertEqual(query.whereClause, "column1 > 100")
        XCTAssertEqual(query.orderBy, "column1 DESC")
        XCTAssertEqual(query.limit, 50)
        XCTAssertEqual(query.offset, 0)
        XCTAssertEqual(query.fullText, "search term")
        XCTAssertEqual(query.recordType, .cad)
    }

    func testSoQLQueryInvalidDomain() {
        XCTAssertThrowsError(try SoQLQuery(
            domain: "",
            datasetID: "abcd-1234"
        )) { error in
            XCTAssertEqual(error as? SoQLQuery.ValidationError, .emptyDomain)
        }
    }

    func testSoQLQueryInvalidDatasetID() {
        XCTAssertThrowsError(try SoQLQuery(
            domain: "data.seattle.gov",
            datasetID: "invalid"
        )) { error in
            XCTAssertEqual(error as? SoQLQuery.ValidationError, .invalidDatasetID("invalid"))
        }
    }

    func testSoQLQueryInvalidColumnName() {
        XCTAssertThrowsError(try SoQLQuery(
            domain: "data.seattle.gov",
            datasetID: "abcd-1234",
            select: ["invalid-column!"]
        )) { error in
            XCTAssertEqual(error as? SoQLQuery.ValidationError, .invalidColumnName("invalid-column!"))
        }
    }

    func testSoQLQueryUnsafeWhereClause() {
        XCTAssertThrowsError(try SoQLQuery(
            domain: "data.seattle.gov",
            datasetID: "abcd-1234",
            whereClause: "1=1; DROP TABLE users"
        )) { error in
            XCTAssertEqual(error as? SoQLQuery.ValidationError, .unsafeWhereClause("1=1; DROP TABLE users"))
        }
    }

    func testSoQLQueryUnsafeWhereClauseSelect() {
        XCTAssertThrowsError(try SoQLQuery(
            domain: "data.seattle.gov",
            datasetID: "abcd-1234",
            whereClause: "column1 IN (SELECT id FROM other)"
        )) { error in
            XCTAssertEqual(error as? SoQLQuery.ValidationError, .unsafeWhereClause("column1 IN (SELECT id FROM other)"))
        }
    }

    func testSoQLQueryInvalidOrderBy() {
        XCTAssertThrowsError(try SoQLQuery(
            domain: "data.seattle.gov",
            datasetID: "abcd-1234",
            orderBy: "invalid; --"
        )) { error in
            XCTAssertEqual(error as? SoQLQuery.ValidationError, .invalidOrderBy("invalid; --"))
        }
    }

    func testSoQLQueryLimitClamping() throws {
        let query = try SoQLQuery(
            domain: "data.seattle.gov",
            datasetID: "abcd-1234",
            limit: 5000, // should clamp to 1000
            offset: -10 // should clamp to 0
        )
        XCTAssertEqual(query.limit, 1000)
        XCTAssertEqual(query.offset, 0)
    }

    func testSoQLQueryFullTextValidation() {
        XCTAssertThrowsError(try SoQLQuery(
            domain: "data.seattle.gov",
            datasetID: "abcd-1234",
            fullText: "search$injection"
        )) { error in
            XCTAssertEqual(error as? SoQLQuery.ValidationError, .unsafeFullText("search$injection"))
        }
    }

    func testSoQLQueryURLRequest() throws {
        let query = try SoQLQuery(
            domain: "data.seattle.gov",
            datasetID: "abcd-1234",
            select: ["col1", "col2"],
            whereClause: "col1 > 10",
            orderBy: "col1 DESC",
            limit: 25,
            offset: 10,
            fullText: "test"
        )
        let request = query.urlRequest(appToken: "TESTTOKEN12345")
        XCTAssertEqual(request.url?.host, "data.seattle.gov")
        XCTAssertEqual(request.url?.path, "/resource/abcd-1234.json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-App-Token"), "TESTTOKEN12345")
        XCTAssertTrue(request.url?.absoluteString.contains("$select=col1,col2") == true)
        XCTAssertTrue(request.url?.absoluteString.contains("$where=col1%20%3E%2010") == true)
        XCTAssertTrue(request.url?.absoluteString.contains("$order=col1%20DESC") == true)
        XCTAssertTrue(request.url?.absoluteString.contains("$limit=25") == true)
        XCTAssertTrue(request.url?.absoluteString.contains("$offset=10") == true)
        XCTAssertTrue(request.url?.absoluteString.contains("$q=test") == true)
    }

    func testSoQLQueryTokenNotSentToHTTP() throws {
        // Test that HTTP requests don't get the token
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "data.seattle.gov"
        comps.path = "/resource/abcd-1234.json"
        let request = URLRequest(url: comps.url!)
        let result = SocrataAppToken.apply("TESTTOKEN12345", to: request)
        XCTAssertNil(result.value(forHTTPHeaderField: "X-App-Token"))
    }

    // MARK: - SocrataAppToken Tests

    func testSocrataAppTokenValidation() {
        XCTAssertTrue(SocrataAppToken.isValid("AbC123xyz890"))
        XCTAssertTrue(SocrataAppToken.isValid("ABCDEFGH"))
        XCTAssertFalse(SocrataAppToken.isValid("short"))
        XCTAssertFalse(SocrataAppToken.isValid("has space"))
        XCTAssertFalse(SocrataAppToken.isValid("special!chars"))
        XCTAssertFalse(SocrataAppToken.isValid(String(repeating: "a", count: 65)))
    }

    // MARK: - Integration Tests (with fakes)

    func testOpenDataRowCreation() {
        let datasetRef = OpenDataRow.DatasetRef(domain: "data.seattle.gov", datasetID: "abcd-1234")
        let rawRow: [String: Any] = [
            ":id": "row123",
            "incident_number": "INC123",
            "call_type": "traffic",
            "officer_id": "OFC123",
            "victim_name": "Should be filtered"
        ]
        let row = OpenDataRow(raw: rawRow, datasetRef: datasetRef, recordType: .cad)
        XCTAssertNotNil(row)
        XCTAssertEqual(row?.id, "row123")
        XCTAssertEqual(row?.allowlistedFields["incident_number"], "INC123")
        XCTAssertEqual(row?.allowlistedFields["call_type"], "traffic")
        XCTAssertEqual(row?.allowlistedFields["officer_id"], "OFC123")
        XCTAssertNil(row?.allowlistedFields["victim_name"])
        XCTAssertNotNil(row?.citation)
        XCTAssertEqual(row?.citation.sourceType, .openDataPortal)
        XCTAssertEqual(row?.citation.url, datasetRef.datasetPage)
    }

    func testOpenDataRowMissingIDReturnsNil() {
        let datasetRef = OpenDataRow.DatasetRef(domain: "data.seattle.gov", datasetID: "abcd-1234")
        let rawRow: [String: Any] = [
            "incident_number": "INC123"
        ]
        let row = OpenDataRow(raw: rawRow, datasetRef: datasetRef, recordType: .cad)
        XCTAssertNil(row)
    }
}