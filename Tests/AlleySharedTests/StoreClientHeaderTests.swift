import Foundation
import Testing

@testable import AlleyShared

@Suite("스토어 앱 기기 머리글")
struct StoreClientHeaderTests {
    private let device = UUID()

    @Test("만든 값을 그대로 다시 읽는다")
    func roundTrips() {
        for mode in StoreClientHeader.Mode.allCases {
            let header = StoreClientHeader(deviceID: device, build: "61", osVersion: "15.2.1", mode: mode)
            #expect(StoreClientHeader(parsing: header.value) == header)
        }
    }

    @Test("칸 순서와 공백은 따지지 않는다")
    func acceptsAnyOrder() {
        let raw = "mode=background;os=14.7 ; build=1.8.25;device=\(device.uuidString)"
        #expect(StoreClientHeader(parsing: raw)
            == StoreClientHeader(deviceID: device, build: "1.8.25", osVersion: "14.7", mode: .background))
    }

    @Test("어긋나면 통째로 버린다", arguments: [
        "",
        "device=not-a-uuid; build=60; os=15.2; mode=foreground",
        "build=60; os=15.2; mode=foreground",
        "device=00000000-0000-0000-0000-000000000000; build=60; os=15.2; mode=sideways",
        "device=00000000-0000-0000-0000-000000000000; build=6 0; os=15.2; mode=foreground",
        "device=00000000-0000-0000-0000-000000000000; build=; os=15.2; mode=foreground",
        "device=00000000-0000-0000-0000-000000000000; build=60; os=15.2; mode=foreground; extra=1",
        "device=00000000-0000-0000-0000-000000000000; build=60; build=61; os=15.2; mode=foreground",
        "device=00000000-0000-0000-0000-000000000000; build=60; os=15.2; mode=foreground;",
        "device=00000000-0000-0000-0000-000000000000; build=\(String(repeating: "9", count: 33)); os=15.2; mode=foreground",
        "device=00000000-0000-0000-0000-000000000000; build=육십; os=15.2; mode=foreground",
    ])
    func rejectsMalformed(_ raw: String) {
        #expect(StoreClientHeader(parsing: raw) == nil)
    }

    @Test("너무 길면 읽지 않는다")
    func rejectsLong() {
        let raw = "device=\(device.uuidString); build=60; os=15.2; mode=foreground"
            + String(repeating: " ", count: StoreClientHeader.maximumLength)
        #expect(StoreClientHeader(parsing: raw) == nil)
    }

    @Test("실을 수 없는 값은 unknown 으로 바꿔 싣는다")
    func sanitizesOnWrite() {
        let header = StoreClientHeader(deviceID: device, build: "빌드 1", osVersion: "15.2", mode: .foreground)
        let parsed = StoreClientHeader(parsing: header.value)
        #expect(parsed?.build == "unknown")
        #expect(parsed?.osVersion == "15.2")
    }
}
