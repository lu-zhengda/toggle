import XCTest
@testable import Toggle

final class SystemParsingTests: XCTestCase {
    func testVersionComparisonUsesNumericComponents() {
        XCTAssertTrue(SystemParsing.isVersion("v1.10.0", newerThan: "1.9.9"))
        XCTAssertFalse(SystemParsing.isVersion("v1.2.5", newerThan: "1.2.5"))
        XCTAssertFalse(SystemParsing.isVersion("v1.2", newerThan: "1.2.0"))
        XCTAssertTrue(SystemParsing.isVersion("2.0.0-beta.1", newerThan: "1.9.9"))
    }

    func testVersionParserIgnoresNonSemverTitleSuffixes() {
        XCTAssertEqual(SystemParsing.versionParts("v1.2.5"), [1, 2, 5])
        XCTAssertEqual(SystemParsing.versionParts("1.2.5 - 20 fixes"), [1, 2, 5])
        XCTAssertEqual(SystemParsing.versionParts("Toggle 1.2.5"), [])
    }

    func testDefaultsBooleanParsing() {
        for value: Any in [true, 1, "1", "YES", "true\n"] {
            XCTAssertEqual(SystemParsing.boolPreference(value), true)
        }
        for value: Any in [false, 0, "0", "no", "FALSE"] {
            XCTAssertEqual(SystemParsing.boolPreference(value, defaultValue: true), false)
        }
        XCTAssertNil(SystemParsing.boolPreference(""))
        XCTAssertEqual(SystemParsing.boolPreference(nil, defaultValue: true), true)
    }

    func testLowPowerAvailabilityRequiresAnExactKeyAndRecognizedValue() {
        for text in ["notlowpowermode 1", "lowpowermode", "lowpowermode unknown", "lowpowermode 2"] {
            XCTAssertNil(SystemParsing.lowPowerModeValue(in: text), text)
        }
        XCTAssertEqual(SystemParsing.lowPowerModeValue(in: "lowpowermode n/a\n lowpowermode 1"), true)
    }

    func testLowPowerModeParsing() {
        let enabled = """
        System-wide power settings:
         lowpowermode         1
        """
        XCTAssertEqual(SystemParsing.lowPowerModeValue(in: enabled), true)
        XCTAssertEqual(SystemParsing.lowPowerModeValue(in: "lowpowermode 0"), false)
        XCTAssertNil(SystemParsing.lowPowerModeValue(in: "sleep 1"))
    }
}
