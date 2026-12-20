import Foundation
import Testing
@testable import RunPlayCore

/// A FIT file's recorded altitude counts as barometric only when a
/// `device_info` message declares a local (5) barometer (4). The FIT profile
/// citations live on `FITAltitudeSensorEvidence`.
@Suite struct FITAltitudeSensorEvidenceTests {
    private typealias DeviceInfoSpec = FITMultiSessionFixtureBuilder.DeviceInfoSpec

    @Test func testLocalBarometerIsBarometricEvidence() {
        let messages = [
            deviceInfo(index: 0, type: nil, source: 5),
            deviceInfo(index: 1, type: 4, source: 5),
            deviceInfo(index: 2, type: 0, source: 5),
        ]
        #expect(FITAltitudeSensorEvidence.recordedAltitudeSensor(in: messages) == .barometric)
    }

    private static let nonLocalSources: [(label: String, source: UInt8?)] = [
        ("absent source", nil),
        ("Wi-Fi (4), one below local (5)", 4),
    ]

    // Without a local source, device type 4 reads through another table or
    // none, so it is not the onboard barometer. Every source other than local
    // (5) is one partition: the cases are its two boundaries.
    @Test(arguments: FITAltitudeSensorEvidenceTests.nonLocalSources)
    func testDeviceTypeFourIsNotEvidenceWithoutALocalSource(label: String, source: UInt8?) {
        let messages = [deviceInfo(index: 1, type: 4, source: source)]
        #expect(
            FITAltitudeSensorEvidence.recordedAltitudeSensor(in: messages) == .unknown,
            Comment(rawValue: label)
        )
    }

    @Test func testFilesWithoutABarometerRecordAreUnknown() {
        #expect(FITAltitudeSensorEvidence.recordedAltitudeSensor(in: []) == .unknown)
        let gpsAndHeartRate = [
            deviceInfo(index: 2, type: 0, source: 5),
            deviceInfo(index: 4, type: 10, source: 5),
        ]
        #expect(FITAltitudeSensorEvidence.recordedAltitudeSensor(in: gpsAndHeartRate) == .unknown)
    }

    @Test func testImportedWorkoutCarriesTheEvidence() throws {
        let barometric = try importFixture(deviceInfos: [
            DeviceInfoSpec(deviceIndex: 0, deviceType: nil, sourceType: 5),
            DeviceInfoSpec(deviceIndex: 1, deviceType: 4, sourceType: 5),
        ])
        #expect(barometric.recordedAltitudeSensor == .barometric)
    }

    // MARK: - Helpers

    private func deviceInfo(index: UInt8, type: UInt8?, source: UInt8?) -> FITDeviceInfoMessage {
        var message = FITDeviceInfoMessage()
        message.deviceIndex = index
        message.deviceType = type
        message.sourceType = source
        return message
    }

    private func importFixture(deviceInfos: [DeviceInfoSpec]) throws -> RunWorkout {
        let data = FITMultiSessionFixtureBuilder.build(
            records: (0..<4).map { step in
                FITMultiSessionFixtureBuilder.RecordSpec(
                    offsetSeconds: UInt32(step * 10),
                    coordinateStep: Int32(step * 2_000)
                )
            },
            sessions: [FITMultiSessionFixtureBuilder.SessionSpec(startOffsetSeconds: 0, endOffsetSeconds: 30)],
            deviceInfos: deviceInfos
        )
        return try FITImporter().importWorkout(data: data, suggestedName: "Evidence")
    }
}
