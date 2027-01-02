import SwiftUI
import CoreLocation
import MapKit

struct ResolvedPlace: Equatable {
    let shortName: String
    let fullAddress: String
}

@MainActor
final class LocationResolver {
    static let shared = LocationResolver()

    private var cache: [String: ResolvedPlace] = [:]
    private var inFlight: [String: Task<ResolvedPlace?, Never>] = [:]

    private init() {}

    private func bucketKey(for location: CLLocation) -> String {
        String(format: "%.3f,%.3f", location.coordinate.latitude, location.coordinate.longitude)
    }

    func cachedShortName(for item: Media) -> String? {
        if let demo = item.demoPlaceName, !demo.isEmpty { return demo }
        guard let location = item.location else { return nil }
        return cache[bucketKey(for: location)]?.shortName
    }

    func resolve(for item: Media) async -> ResolvedPlace? {
        if let demo = item.demoPlaceName, !demo.isEmpty {
            return ResolvedPlace(shortName: demo, fullAddress: demo)
        }
        guard let location = item.location else { return nil }
        let key = bucketKey(for: location)
        if let hit = cache[key] { return hit }
        if let existing = inFlight[key] { return await existing.value }

        let task = Task<ResolvedPlace?, Never> {
            await Self.reverseGeocode(location)
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        if let result {
            cache[key] = result
        }
        return result
    }

    private static func reverseGeocode(_ location: CLLocation) async -> ResolvedPlace? {
        if #available(iOS 26.0, macOS 26.0, *) {
            guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
            request.preferredLocale = .china
            guard let items = try? await request.mapItems, let first = items.first else { return nil }
            let short = first.addressRepresentations?.cityWithContext
                ?? first.address?.shortAddress
                ?? first.name
            let full = first.address?.fullAddress
                ?? first.addressRepresentations?.fullAddress(includingRegion: true, singleLine: true)
                ?? short
            guard let short, !short.isEmpty else { return nil }
            return ResolvedPlace(shortName: short, fullAddress: full ?? short)
        } else {
            let geocoder = CLGeocoder()
            guard let placemarks = try? await geocoder.reverseGeocodeLocation(location, preferredLocale: .china),
                  let placemark = placemarks.first else {
                return nil
            }
            return Self.formatPlacemark(placemark)
        }
    }

    private static func formatPlacemark(_ placemark: CLPlacemark) -> ResolvedPlace? {
        let admin = placemark.administrativeArea ?? ""
        let city = placemark.locality ?? ""
        let subLocality = placemark.subLocality ?? ""
        let name = placemark.name ?? ""

        var shortParts: [String] = []
        if !city.isEmpty {
            shortParts.append(city)
        } else if !admin.isEmpty {
            shortParts.append(admin)
        }
        if !subLocality.isEmpty && subLocality != city {
            shortParts.append(subLocality)
        } else if shortParts.isEmpty && !name.isEmpty {
            shortParts.append(name)
        }

        let shortName = shortParts.joined(separator: " · ")

        var fullParts: [String] = []
        for part in [placemark.country, admin, city, subLocality, placemark.thoroughfare, name] {
            if let part, !part.isEmpty, !fullParts.contains(part) {
                fullParts.append(part)
            }
        }
        let fullAddress = fullParts.joined(separator: " ")

        guard !shortName.isEmpty || !fullAddress.isEmpty else { return nil }
        return ResolvedPlace(
            shortName: shortName.isEmpty ? fullAddress : shortName,
            fullAddress: fullAddress.isEmpty ? shortName : fullAddress
        )
    }

    static func coordinateString(_ coordinate: CLLocationCoordinate2D) -> String {
        let latDir = coordinate.latitude >= 0 ? "N" : "S"
        let lonDir = coordinate.longitude >= 0 ? "E" : "W"
        return String(format: "%.4f° %@, %.4f° %@", abs(coordinate.latitude), latDir, abs(coordinate.longitude), lonDir)
    }
}

struct PhotoLocationSheet: View {
    let item: Media
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    @State private var place: ResolvedPlace?
    @State private var resolvingPlace = true
    @State private var fileSizeBytes: Int64?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let location = item.location {
                        mapSection(location: location)
                    } else {
                        ContentUnavailableView(
                            "暂无拍摄地点",
                            systemImage: "location.slash",
                            description: Text("这张\(item.isVideo ? "视频" : "照片")没有记录 GPS 位置信息。")
                        )
                        .frame(minHeight: 180)
                    }

                    metadataSection
                }
                .padding(18)
            }
            .background(Color.appGroupedBackground.ignoresSafeArea())
            .navigationTitle("拍摄地点与详情")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("location.close")
                }
            }
            .task(id: item.id) {
                resolvingPlace = item.location != nil
                place = await LocationResolver.shared.resolve(for: item)
                resolvingPlace = false
                fileSizeBytes = await library.loadFileSize(for: item)
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #else
        .presentationDetents(horizontalSizeClass == .regular ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private func mapSection(location: CLLocation) -> some View {
        let coord = location.coordinate
        let region = MKCoordinateRegion(
            center: coord,
            span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)
        )
        let markerTitle = place?.shortName ?? "拍摄地点"

        return VStack(alignment: .leading, spacing: 14) {
            ZStack(alignment: .topTrailing) {
                Map(initialPosition: .region(region)) {
                    Marker(markerTitle, coordinate: coord)
                        .tint(.red)
                }
                .frame(height: 230)
                .clipShape(.rect(cornerRadius: 18, style: .continuous))

                if location.altitude.isFinite && abs(location.altitude) >= 1 {
                    Text("海拔 \(Int(location.altitude.rounded())) m")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(10)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(place?.shortName ?? (resolvingPlace ? "正在解析地点…" : "已定位坐标"))
                    .font(.headline)
                    .accessibilityIdentifier("location.placeName")
                if let full = place?.fullAddress, full != place?.shortName {
                    Text(full)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(LocationResolver.coordinateString(coord))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }

            Button {
                openInAppleMaps(location: location, title: markerTitle)
            } label: {
                Label("在苹果地图中打开", systemImage: "map")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .foregroundStyle(.primary)
                    .background(Color.appTertiaryFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("location.openMaps")
        }
        .padding(16)
        .background(Color.appCardBackground, in: .rect(cornerRadius: 22, style: .continuous))
    }

    private var metadataSection: some View {
        VStack(spacing: 0) {
            infoRow(title: "拍摄时间", value: item.time.isEmpty ? item.day : "\(item.day) \(item.time)")
            Divider().padding(.leading, 16)
            infoRow(title: "类型", value: mediaTypeLabel)
            if item.pixelWidth > 0 && item.pixelHeight > 0 {
                Divider().padding(.leading, 16)
                infoRow(title: "分辨率", value: "\(item.pixelWidth) × \(item.pixelHeight)")
            }
            if item.isVideo {
                Divider().padding(.leading, 16)
                infoRow(title: "时长", value: item.duration)
            }
            if let bytes = fileSizeBytes, bytes > 0 {
                Divider().padding(.leading, 16)
                infoRow(title: "文件大小", value: Formatters.byteString(bytes))
            }
        }
        .background(Color.appCardBackground, in: .rect(cornerRadius: 22, style: .continuous))
    }

    private var mediaTypeLabel: String {
        if item.isVideo { return "视频" }
        if item.isLoopingVideoImage { return "循环实况" }
        if item.isLive { return "实况照片" }
        if item.isAnimated { return "动图 (GIF)" }
        if item.isScreenshot { return "截屏" }
        return "照片"
    }

    private func infoRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func openInAppleMaps(location: CLLocation, title: String) {
        let encoded = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let lat = location.coordinate.latitude
        let lon = location.coordinate.longitude
        if let url = URL(string: "https://maps.apple.com/?ll=\(lat),\(lon)&q=\(encoded)") {
            openURL(url)
        }
    }
}
