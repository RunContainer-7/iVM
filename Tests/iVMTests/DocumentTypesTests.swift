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
        XCTAssertTrue(contentTypes.contains("com.compuxter.ivm.disc"), "the .img type is not claimed")

        let extensions = disc["CFBundleTypeExtensions"] as? [String] ?? []
        XCTAssertTrue(extensions.contains("iso"), "the .iso extension is missing")
        XCTAssertTrue(extensions.contains("img"), "the .img extension is missing")

        XCTAssertEqual(disc["LSHandlerRank"] as? String, "Default")

        // The custom type is what gives .img a concrete owner; public.disk-image
        // is abstract and does not carry an extension tag of its own.
        let utis = info["UTExportedTypeDeclarations"] as? [[String: Any]] ?? []
        let img = utis.first { ($0["UTTypeIdentifier"] as? String) == "com.compuxter.ivm.disc" }
        guard let img = img else { return XCTFail("the .img UTI is not exported") }
        XCTAssertTrue((img["UTTypeConformsTo"] as? [String] ?? []).contains("public.disk-image"))
        let tags = img["UTTypeTagSpecification"] as? [String: Any] ?? [:]
        XCTAssertTrue((tags["public.filename-extension"] as? [String] ?? []).contains("img"))
    }

    func testRiscvProgramsAreDeclared() {
        let types = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        let program = types.first { ($0["CFBundleTypeName"] as? String) == "RISC-V program" }
        guard let program = program else {
            return XCTFail("the app declares no program document type")
        }
        XCTAssertTrue((program["LSItemContentTypes"] as? [String] ?? []).contains("com.compuxter.ivm.riscv-binary"))
        let extensions = program["CFBundleTypeExtensions"] as? [String] ?? []
        XCTAssertTrue(extensions.contains("bin"))
        XCTAssertTrue(extensions.contains("elf"), "an ELF build cannot be tapped from Files")

        let utis = info["UTExportedTypeDeclarations"] as? [[String: Any]] ?? []
        let programType = utis.first { ($0["UTTypeIdentifier"] as? String) == "com.compuxter.ivm.riscv-binary" }
        guard let programType = programType else { return XCTFail("the program UTI is not exported") }
        let tags = programType["UTTypeTagSpecification"] as? [String: Any] ?? [:]
        let tagged = tags["public.filename-extension"] as? [String] ?? []
        XCTAssertTrue(tagged.contains("bin") && tagged.contains("elf"))
    }
}
