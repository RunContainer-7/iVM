import XCTest

@testable import iVM

/// The released Info.plist is what makes a tap in Files reach iVM at all, so
/// the declaration is pinned here instead of being remembered by a human.
final class DocumentTypesTests: XCTestCase {
    private var info: [String: Any] {
        Bundle.main.infoDictionary ?? [:]
    }

    func testDiscImagesAreDeclaredWithSystemTypesAndExtensions() {
        let types = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        let disc = types.first { ($0["CFBundleTypeName"] as? String) == "Disc image" }
        guard let disc = disc else {
            return XCTFail("the app declares no disc document type")
        }

        let contentTypes = disc["LSItemContentTypes"] as? [String] ?? []
        XCTAssertTrue(contentTypes.contains("public.iso-image"), "ISO images are not claimed")
        XCTAssertTrue(contentTypes.contains("public.disk-image"), "disk images are not claimed")

        let extensions = disc["CFBundleTypeExtensions"] as? [String] ?? []
        XCTAssertTrue(extensions.contains("iso"), "the .iso extension is missing")
        XCTAssertTrue(extensions.contains("img"), "the .img extension is missing")

        XCTAssertEqual(disc["LSHandlerRank"] as? String, "Owner")
    }

    func testRiscvProgramsAreDeclared() {
        let types = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        let program = types.first { ($0["CFBundleTypeName"] as? String) == "RISC-V program" }
        guard let program = program else {
            return XCTFail("the app declares no program document type")
        }
        XCTAssertTrue((program["LSItemContentTypes"] as? [String] ?? []).contains("com.compuxter.ivm.riscv-binary"))
        XCTAssertTrue((program["CFBundleTypeExtensions"] as? [String] ?? []).contains("bin"))
    }
}
