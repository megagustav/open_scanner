import Foundation
import Pipeline
import AppKit
import SwiftUI

/// User settings (Settings window), stored in UserDefaults.
enum SettingKey {
    static let output = "output"
    static let quality = "quality"
    static let skewCorrection = "skewCorrection"
    static let autoRotate = "autoRotate"
    static let removeLines = "removeLines"
    static let readBacks = "readBacks"
    static let detectDates = "detectDates"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            output: Pipeline.Output.optimised.rawValue,
            quality: 90,
            skewCorrection: true,
            autoRotate: true,
            removeLines: true,
            readBacks: true,
            detectDates: false,
        ])
    }
}

/// A snapshot of the settings, taken when a scan starts.
struct ScanSettings: Sendable {
    var output: Pipeline.Output
    var quality: Int
    var skewCorrection: Bool
    var autoRotate: Bool
    var removeLines: Bool
    var readBacks: Bool
    var detectDates: Bool

    static func current() -> ScanSettings {
        let d = UserDefaults.standard
        let q = d.integer(forKey: SettingKey.quality)
        return ScanSettings(
            output: Pipeline.Output(rawValue: d.string(forKey: SettingKey.output) ?? "") ?? .optimised,
            quality: [80, 90, 100].contains(q) ? q : 90,
            skewCorrection: d.bool(forKey: SettingKey.skewCorrection),
            autoRotate: d.bool(forKey: SettingKey.autoRotate),
            removeLines: d.bool(forKey: SettingKey.removeLines),
            readBacks: d.bool(forKey: SettingKey.readBacks),
            detectDates: d.bool(forKey: SettingKey.detectDates))
    }

    /// Raw output is the scanner's own image: no straightening either.
    var scannerSkewCorrection: Bool { output == .optimised && skewCorrection }

    var pipelineOptions: Pipeline.Options {
        var o = Pipeline.Options()
        o.output = output
        o.readBack = false  // read in the background instead (see ScanSession.readBack)
        o.autoRotate = autoRotate
        o.removeLines = removeLines
        o.quality = quality
        return o
    }
}

struct SettingsView: View {
    @AppStorage(SettingKey.output) private var output = Pipeline.Output.optimised.rawValue
    @AppStorage(SettingKey.quality) private var quality = 90
    @AppStorage(SettingKey.skewCorrection) private var skewCorrection = true
    @AppStorage(SettingKey.autoRotate) private var autoRotate = true
    @AppStorage(SettingKey.removeLines) private var removeLines = true
    @AppStorage(SettingKey.readBacks) private var readBacks = true
    @AppStorage(SettingKey.detectDates) private var detectDates = false

    private var optimised: Bool { output == Pipeline.Output.optimised.rawValue }

    /// The two output sections switch each other: exactly one is on.
    private func outputBinding(_ which: Pipeline.Output) -> Binding<Bool> {
        Binding(get: { output == which.rawValue },
                set: { on in output = (on ? which : (which == .optimised ? .raw : .optimised)).rawValue })
    }

    private func header(_ title: String, _ which: Pipeline.Output) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: outputBinding(which)).labelsHidden().toggleStyle(.switch)
        }
    }

    /// Closes the sheet.
    var done: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
        Form {
            Section {
                Group {
                    LabeledContent("Quality") {
                        VStack(alignment: .leading, spacing: 2) {
                            NotchedSlider(value: $quality, values: [80, 90, 100])
                                .frame(width: Self.sliderWidth)
                            HStack {
                                Text("80%")
                                Spacer()
                                Text("90%")
                                Spacer()
                                Text("100%")
                            }
                            .font(.caption)
                            Text(qualityNote).font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                        }
                        .frame(width: Self.sliderWidth)
                    }
                    Toggle(isOn: $skewCorrection) {
                        Text("Straighten crooked photos")
                        Text("The scanner straightens and crops each photo; edges of a crooked photo may be cut slightly.")
                    }
                    Toggle("Turn photos upright (uses faces)", isOn: $autoRotate)
                    Toggle("Remove scan lines", isOn: $removeLines)
                }
                .disabled(!optimised)
            } header: {
                header("Optimised Output", .optimised)
            }

            Section {
                Text("The scanner's own JPEG at quality 100, about 7–8 MB per photo. Nothing is straightened, filtered or re-compressed.")
                    .font(.caption).foregroundStyle(.secondary)
                    .disabled(optimised)
            } header: {
                header("Raw Output", .raw)
            }

            // Not about the output like the two above: a line sets it apart.
            Section {
                Text("Automatically reads a photo's date from the front or back of the print, and adds written "
                     + "notes to the photo's caption.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                VStack(spacing: 14) {
                    Divider()
                    HStack {
                        Text("Autodetect Metadata")
                        Spacer()
                        // One switch for both: reading the date and reading what's written on the back.
                        Toggle("Autodetect Metadata", isOn: Binding(get: { detectDates && readBacks },
                                                                    set: { detectDates = $0; readBacks = $0 }))
                            .labelsHidden().toggleStyle(.switch)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .scrollContentBackground(.hidden)
        HStack {
            Text("Applies to the next scan.").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Done", action: done).keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20).padding(.bottom, 16)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static let sliderWidth: CGFloat = 200

    private var qualityNote: String {
        switch quality {
        case 80: "About 1 MB per photo"
        case 100: "About 9–10 MB per photo"
        default: "About 2–2.5 MB per photo"
        }
    }
}

/// A Mac slider that snaps to a few values and shows a tick mark for each.
struct NotchedSlider: NSViewRepresentable {
    @Binding var value: Int
    let values: [Int]

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: 0, minValue: 0, maxValue: Double(values.count - 1),
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.numberOfTickMarks = values.count
        slider.allowsTickMarkValuesOnly = true
        slider.tickMarkPosition = .below
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.parent = self
        slider.doubleValue = Double(values.firstIndex(of: value) ?? values.count / 2)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject {
        var parent: NotchedSlider
        init(_ parent: NotchedSlider) { self.parent = parent }
        @objc func changed(_ sender: NSSlider) {
            let i = Int(sender.doubleValue.rounded())
            parent.value = parent.values[max(0, min(parent.values.count - 1, i))]
        }
    }
}
