import SwiftUI

struct PhotoHomeView: View {
    @Environment(Library.self) private var library
    @State private var selectedPackID: UUID?
    @State private var showTrashSheet = false
    @State private var selectionTrigger = 0

    var body: some View {
        let packs = library.photoPacks

        VStack(spacing: 0) {
            topBar

            if packs.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                albumsStage(packs: packs)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                Text("轻点任意相册 · 每组 \(library.batchSize) 张")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.38))
                    .padding(.bottom, 12)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .toolbarColorScheme(.dark, for: .tabBar)
        .sensoryFeedback(.selection, trigger: selectionTrigger)
        .fullScreenCover(
            isPresented: Binding(
                get: { selectedPackID != nil },
                set: { if !$0 { selectedPackID = nil } }
            )
        ) {
            if let packID = selectedPackID {
                PhotoBatchView(
                    initialPackID: packID,
                    onClose: { selectedPackID = nil }
                )
                .preferredColorScheme(.dark)
                .modifier(FailureAlert())
            }
        }
        .sheet(isPresented: $showTrashSheet) {
            TrashSheetView().modifier(FailureAlert())
        }
    }

    // MARK: - Top Minimal Bar

    private var topBar: some View {
        @Bindable var library = library
        return HStack(spacing: 10) {
            Menu {
                Section("整理顺序") {
                    Picker("整理顺序", selection: $library.photoSort) {
                        ForEach(PhotoSortOrder.allCases) { order in
                            Label(order.rawValue, systemImage: order.symbol).tag(order)
                        }
                    }
                }
                Section("照片范围") {
                    Picker("照片范围", selection: $library.photoFilter) {
                        ForEach(PhotoFilter.allCases) { filter in
                            Label(filter.rawValue, systemImage: filter.symbol).tag(filter)
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: library.photoSort.symbol)
                        .font(.footnote.weight(.semibold))
                    Text(library.photoSort.rawValue)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if library.photoFilter != .all {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                    }
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .opacity(0.68)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 13)
                .frame(height: 36)
                .floating(Capsule(), onImage: true)
            }
            .tint(.white)
            .accessibilityIdentifier("photo.sortMenu")

            if library.demo {
                Text("演示")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.12), in: Capsule())
            }

            Spacer()

            if library.loading || library.busy {
                ProgressView()
                    .tint(.white)
                    .controlSize(.small)
            }

            if !library.bin.isEmpty {
                Button { showTrashSheet = true } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                            .font(.caption.weight(.semibold))
                        Text("\(library.bin.count)")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(.red.opacity(0.84), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("photo.binBadge")
                .accessibilityLabel("待删除 \(library.bin.count) 项")
            }

            Button {
                selectionTrigger += 1
                withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
                    library.generatePhotoPacks(allowRevisit: library.unreviewedPhotoCount == 0)
                }
            } label: {
                Image(systemName: "arrow.trianglehead.2.clockwise")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .floating(Circle(), onImage: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("photo.shufflePacks")
            .accessibilityLabel("换三组相册")
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    // MARK: - QuLiu-Style 3 Random Photo Stacks Stage

    private func albumsStage(packs: [PhotoAlbumPack]) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let cardW = min(w * 0.425, h * 0.295, 198)
            let cardH = cardW * 1.18

            ZStack {
                ForEach(Array(packs.enumerated()), id: \.element.id) { idx, pack in
                    let layout = stackSlot(index: idx, total: packs.count, width: w, height: h)
                    let photos = library.items(in: pack.id)

                    if let cover = photos.first {
                        Button {
                            selectionTrigger += 1
                            selectedPackID = pack.id
                        } label: {
                            PhotoStackCard(
                                cover: cover,
                                backFirst: photos.count > 1 ? photos[1] : nil,
                                backSecond: photos.count > 2 ? photos[2] : nil,
                                count: photos.count,
                                subtitle: pack.subtitle,
                                alignTrailing: packs.count == 3 && idx == 1,
                                width: cardW,
                                height: cardH
                            )
                        }
                        .buttonStyle(StackPressStyle())
                        .rotationEffect(.degrees(layout.angle))
                        .position(x: layout.x, y: layout.y)
                        .zIndex(Double(idx + 1))
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                        .accessibilityIdentifier("photo.pack.\(idx)")
                        .accessibilityLabel("随机相册 \(idx + 1)，共 \(photos.count) 张照片")
                    }
                }
            }
            .frame(width: w, height: h)
            .animation(.spring(response: 0.44, dampingFraction: 0.84), value: library.packsToken)
        }
    }

    private func stackSlot(index: Int, total: Int, width: CGFloat, height: CGFloat) -> (x: CGFloat, y: CGFloat, angle: Double) {
        switch total {
        case 1:
            return (width * 0.50, height * 0.48, -2.0)
        case 2:
            if index == 0 {
                return (width * 0.34, height * 0.32, -4.5)
            } else {
                return (width * 0.66, height * 0.66, 4.5)
            }
        default:
            switch index {
            case 0:
                return (width * 0.29, height * 0.20, -4.8)
            case 1:
                return (width * 0.72, height * 0.50, 4.5)
            default:
                return (width * 0.30, height * 0.80, -3.0)
            }
        }
    }

    // MARK: - Empty State

    @ViewBuilder
    private var emptyState: some View {
        if library.loading {
            ProgressView("正在读取照片…")
                .tint(.white)
                .foregroundStyle(.white.opacity(0.8))
        } else if library.allPhotos.isEmpty && !library.demo {
            ContentUnavailableView {
                Label("还没有可用的照片", systemImage: "photo.on.rectangle")
            } description: {
                Text("可在「统计」页中调整照片访问权限或刷新图库。")
            } actions: {
                Button("刷新图库") { Task { await library.reload() } }
                    .callToAction()
            }
        } else if library.photoFilter != .all {
            ContentUnavailableView {
                Label("该筛选下没有更多照片", systemImage: library.photoFilter.symbol)
            } description: {
                Text("切换为全部照片，或重新随机回顾。")
            } actions: {
                Button("显示全部照片") { library.photoFilter = .all }
                    .callToAction()
            }
        } else {
            ContentUnavailableView {
                Label("照片已全部整理完", systemImage: "checkmark.circle")
            } description: {
                Text("已累计浏览 \(library.reviewedPhotoCount) 张照片，待删除 \(library.binPhotos.count) 张。")
            } actions: {
                Button("再来三组随机回顾") {
                    library.generatePhotoPacks(allowRevisit: true)
                }
                .callToAction()
                .accessibilityIdentifier("photo.revisit")

                if !library.bin.isEmpty {
                    Button("查看待删除 (\(library.bin.count))") { showTrashSheet = true }
                }
            }
        }
    }
}

// MARK: - Stacked Photo Album Cover Card

private struct PhotoStackCard: View {
    let cover: Media
    let backFirst: Media?
    let backSecond: Media?
    let count: Int
    let subtitle: String?
    let alignTrailing: Bool
    let width: CGFloat
    let height: CGFloat

    private let cornerRadius: CGFloat = 18

    var body: some View {
        ZStack {
            // 3rd photo peeking softly in back
            if let backSecond {
                Picture(item: backSecond, pixels: 480)
                    .frame(width: width * 0.94, height: height * 0.94)
                    .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
                    .overlay(Color.black.opacity(0.46).clipShape(.rect(cornerRadius: cornerRadius, style: .continuous)))
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(.white.opacity(0.10), lineWidth: 0.6)
                    )
                    .rotationEffect(.degrees(6.5))
                    .offset(x: 11, y: -7)
            }

            // 2nd photo peeking slightly behind cover
            if let backFirst {
                Picture(item: backFirst, pixels: 520)
                    .frame(width: width * 0.96, height: height * 0.96)
                    .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
                    .overlay(Color.black.opacity(0.26).clipShape(.rect(cornerRadius: cornerRadius, style: .continuous)))
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(.white.opacity(0.12), lineWidth: 0.6)
                    )
                    .rotationEffect(.degrees(-4.5))
                    .offset(x: -8, y: -4)
            }

            // Cover photo (always the 1st photo in the album)
            ZStack(alignment: .bottomLeading) {
                Picture(item: cover, pixels: 760)
                    .frame(width: width, height: height)

                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.56),
                        .init(color: .black.opacity(0.72), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                HStack(alignment: .bottom) {
                    if alignTrailing { Spacer() }
                    VStack(alignment: alignTrailing ? .trailing : .leading, spacing: 2) {
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.86))
                                .lineLimit(1)
                        }
                        Text("\(count) 张")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .monospacedDigit()
                    }
                    if !alignTrailing { Spacer() }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 11)
            }
            .frame(width: width, height: height)
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(.white.opacity(0.16), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.65), radius: 18, y: 10)
        }
        .frame(width: width + 24, height: height + 18)
        .contentShape(Rectangle())
    }
}

private struct StackPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.78), value: configuration.isPressed)
    }
}
