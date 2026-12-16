// swift-tools-version: 6.0
// open_scanner: scan photos on the Epson FastFoto FF-680W into Apple Photos.
// Build needs Homebrew's boost (headers) and libusb: brew install boost libusb
import PackageDescription

let homebrew = "/opt/homebrew"

let package = Package(
    name: "open_scanner",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "Scanner", targets: ["Scanner"]),
        .executable(name: "osscan", targets: ["osscan"]),
    ],
    targets: [
        // Epson's ES2Command (LGPL-2.1+, patched for macOS; see epson/CHANGES.md)
        // plus a small C interface in include/ScannerCore.h.
        .target(
            name: "ScannerCore",
            exclude: [
                "epson/COPYING",
                "epson/CHANGES.md",
                "epson/THIRD_PARTY_LICENSES.txt",
                "thirdparty/rapidjson/license.txt",
            ],
            cSettings: [
                .headerSearchPath("thirdparty/sha1"),
            ],
            cxxSettings: [
                .headerSearchPath("epson"),
                .headerSearchPath("epson/Include"),
                .headerSearchPath("epson/Include/ES2Command"),
                .headerSearchPath("epson/ES2Command/Src"),
                .headerSearchPath("epson/CommonUtility"),
                .headerSearchPath("thirdparty/sha1"),
                .headerSearchPath("thirdparty/rapidjson/include"),
                .unsafeFlags([
                    "-I\(homebrew)/include", "-I\(homebrew)/include/libusb-1.0",
                    "-w", "-Wno-multichar",
                ]),
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(homebrew)/lib"]),
                .linkedLibrary("usb-1.0"),
            ]
        ),
        // Swift interface to the scanner.
        .target(
            name: "Scanner",
            dependencies: ["ScannerCore"],
            resources: [.copy("Resources")]
        ),
        // Command-line tool for testing: osscan status | osscan scan FOLDER
        .executableTarget(
            name: "osscan",
            dependencies: ["Scanner"]
        ),
    ],
    cxxLanguageStandard: .cxx14
)
