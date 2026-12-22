import MapKit
import Pipeline
import SwiftUI

/// Search for a place (Apple Maps suggestions as you type), then fine-tune it by clicking on the map.
struct LocationField: View {
    @Binding var location: PhotoLocation?
    @State private var query = ""
    @State private var search = PlaceSearch()
    @State private var camera: MapCameraPosition = .automatic
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var focused: Bool
    private var history: PlaceHistory { .shared }

    /// Recent and frequent places show when the field is clicked and nothing new is typed.
    private var showsHistory: Bool {
        focused && isEnabled && (query.isEmpty || query == location?.name) && !history.isEmpty
    }

    var body: some View {
        HStack(spacing: 6) {
            TextField("Place", text: $query, prompt: Text("Search for a place"))
                .labelsHidden()
                .focused($focused)
                .onChange(of: query) {
                    if query != location?.name { search.update(query) }
                }
                .onSubmit { if let first = search.results.first { choose(first) } }
            if location != nil || !query.isEmpty {
                ClearButton("Remove location") {
                    location = nil
                    query = ""
                    search.update("")
                }
            }
        }
        .onAppear { query = location?.name ?? ""; recentre() }
        .onChange(of: location) { query = location?.name ?? ""; recentre() }

        if showsHistory {
            let recent = history.recent
            let frequent = history.frequent(excluding: recent)
            if !recent.isEmpty { historyList("Recent", systemImage: "clock", recent) }
            if !frequent.isEmpty { historyList("Frequent", systemImage: "star", frequent) }
        }

        if isEnabled && !search.results.isEmpty && query != location?.name {
            ForEach(search.results.prefix(5), id: \.self) { result in
                Button { choose(result) } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(result.title)
                        if !result.subtitle.isEmpty {
                            Text(result.subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }

        if let location {
            MapReader { proxy in
                Map(position: $camera, interactionModes: isEnabled ? .all : []) {
                    Marker(location.name, coordinate: CLLocationCoordinate2D(latitude: location.latitude,
                                                                            longitude: location.longitude))
                }
                .onTapGesture { point in
                    // Click the map to move the pin to the exact spot.
                    guard isEnabled, let c = proxy.convert(point, from: .local) else { return }
                    self.location = PhotoLocation(name: location.name, latitude: c.latitude, longitude: c.longitude)
                }
            }
            .frame(height: 140)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .help(isEnabled ? "Click the map to move the pin" : "")
        }
    }

    @ViewBuilder private func historyList(_ title: String, systemImage: String, _ places: [PhotoLocation]) -> some View {
        Label(title, systemImage: systemImage).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        ForEach(places, id: \.self) { place in
            Button { use(place) } label: {
                Text(place.name).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func use(_ place: PhotoLocation) {
        location = place
        query = place.name
        history.record(place)
        focused = false
    }

    private func recentre() {
        guard let location else { return }
        camera = .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude),
            latitudinalMeters: 4000, longitudinalMeters: 4000))
    }

    private func choose(_ result: MKLocalSearchCompletion) {
        Task {
            guard let place = await search.resolve(result) else { return }
            use(place)
            search.update("")
        }
    }
}

/// Apple Maps place suggestions for what's typed.
@MainActor @Observable
final class PlaceSearch: NSObject, MKLocalSearchCompleterDelegate {
    var results: [MKLocalSearchCompletion] = []
    @ObservationIgnored private lazy var completer: MKLocalSearchCompleter = {
        let c = MKLocalSearchCompleter()
        c.resultTypes = [.address, .pointOfInterest]
        c.delegate = self
        return c
    }()

    func update(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { results = []; completer.cancel() } else { completer.queryFragment = text }
    }

    func resolve(_ completion: MKLocalSearchCompletion) async -> PhotoLocation? {
        // The completion-handler form, taking out only the coordinate: the macOS 15 SDK doesn't mark
        // MKLocalSearch.Response as Sendable, so the async start() doesn't compile there.
        let search = MKLocalSearch(request: MKLocalSearch.Request(completion: completion))
        let found: CLLocationCoordinate2D? = await withCheckedContinuation { done in
            search.start { response, _ in done.resume(returning: response?.mapItems.first?.placemark.coordinate) }
        }
        guard let c = found else { return nil }
        let name = completion.subtitle.isEmpty ? completion.title : "\(completion.title), \(completion.subtitle)"
        return PhotoLocation(name: name, latitude: c.latitude, longitude: c.longitude)
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        MainActor.assumeIsolated { results = self.completer.results }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        MainActor.assumeIsolated { results = [] }
    }
}

/// Places chosen before, kept between launches: when each was last chosen and how often.
/// Two places are the same only if they are exactly the same (name and spot).
@MainActor @Observable
final class PlaceHistory {
    static let shared = PlaceHistory()

    struct Entry: Codable {
        var place: PhotoLocation
        var count: Int
        var lastUsed: Date
    }

    private static let key = "placeHistory"
    private(set) var entries: [Entry]

    init() {
        entries = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    var isEmpty: Bool { entries.isEmpty }

    /// The last 5 chosen, newest first.
    var recent: [PhotoLocation] { entries.sorted { $0.lastUsed > $1.lastUsed }.prefix(5).map(\.place) }

    /// The 5 chosen most often, leaving out those already in `excluding`.
    func frequent(excluding shown: [PhotoLocation]) -> [PhotoLocation] {
        entries.filter { !shown.contains($0.place) }
            .sorted { ($0.count, $0.lastUsed) > ($1.count, $1.lastUsed) }
            .prefix(5).map(\.place)
    }

    func record(_ place: PhotoLocation) {
        if let i = entries.firstIndex(where: { $0.place == place }) {
            entries[i].count += 1
            entries[i].lastUsed = Date()
        } else {
            entries.append(Entry(place: place, count: 1, lastUsed: Date()))
        }
        // Keep the list small: drop the least used of the oldest.
        if entries.count > 200 {
            entries = Array(entries.sorted { ($0.count, $0.lastUsed) > ($1.count, $1.lastUsed) }.prefix(200))
        }
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
