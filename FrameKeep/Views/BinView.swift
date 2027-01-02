import SwiftUI

struct TrashSheetView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<String>()
    @State private var confirmation = Set<String>()
    @State private var viewer: Media?
    @State private var alert = false
    @State private var estimatedBytes: Int64 = 0

    private let columns = [GridItem(.adaptive(minimum: 106, maximum: 170), spacing: 4)]

    var body: some View {
        NavigationStack {
            let items = library.bin
            let ids = Set(items.map(\.id))
            let chosen = selected.intersection(ids)

            Group {
                if items.isEmpty {
                    ContentUnavailableView(
                        "待删除清单为空",
                        systemImage: "trash",
                        description: Text("上滑照片或在视频页点击删除的项目会先暂存在这里。")
                    )
                } else {
                    ScrollView {
                        HStack {
                            Text(library.demo ? "仅操作演示项目，不会更改系统图库。" : "点按选择恢复或确认删除，长按全屏查看。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if estimatedBytes > 0 {
                                Text("约 \(Formatters.byteString(estimatedBytes))")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(items) { item in
                                let marked = chosen.contains(item.id)
                                Thumbnail(item: item)
                                    .squarePhoto(8)
                                    .overlay {
                                        if marked {
                                            Color.red.opacity(0.22)
                                                .clipShape(.rect(cornerRadius: 8, style: .continuous))
                                        }
                                    }
                                    .overlay(alignment: .topTrailing) {
                                        Image(systemName: marked ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, marked ? .red : .black.opacity(0.35))
                                            .shadow(radius: 3)
                                            .padding(6)
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture { toggle(item.id) }
                                    .onLongPressGesture { viewer = item }
                                    .contextMenu {
                                        Button("预览", systemImage: "arrow.up.left.and.arrow.down.right") {
                                            viewer = item
                                        }
                                        Button("恢复", systemImage: "arrow.uturn.backward") {
                                            library.restore([item.id])
                                        }
                                    }
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel("\(item.isVideo ? "视频" : "照片")，\(item.day) \(item.time)")
                                    .accessibilityIdentifier("binItem")
                                    .accessibilityAddTraits(marked ? [.isButton, .isSelected] : .isButton)
                                    .accessibilityAction { toggle(item.id) }
                                    .accessibilityAction(named: "预览") { viewer = item }
                            }
                        }
                        .padding(.horizontal, 5)
                        .padding(.bottom, 12)
                    }
                    .safeAreaInset(edge: .bottom) {
                        HStack(spacing: 12) {
                            Button {
                                library.restore(chosen)
                                selected = []
                            } label: {
                                Label("恢复", systemImage: "arrow.uturn.backward")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("restore")

                            Button(role: .destructive) {
                                if library.needsFirstDeletionPrompt {
                                    confirmation = chosen
                                    alert = true
                                } else {
                                    Task {
                                        await library.commitDeletion(chosen)
                                        selected = []
                                    }
                                }
                            } label: {
                                Label("删除 \(chosen.count) 项", systemImage: "trash")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .accessibilityIdentifier("delete")
                        }
                        .controlSize(.large)
                        .buttonBorderShape(.capsule)
                        .padding()
                        .background(.bar)
                        .disabled(chosen.isEmpty || library.busy)
                    }
                }
            }
            .navigationTitle("待删除 (\(items.count))")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !ids.isEmpty {
                        Button(chosen == ids ? "取消全选" : "全选") {
                            selected = chosen == ids ? [] : ids
                        }
                        .accessibilityIdentifier("selectAll")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("bin.close")
                }
            }
            .onAppear { selected = ids }
            .onChange(of: ids) { _, newIDs in
                selected.formIntersection(newIDs)
            }
            .task(id: items.map(\.id)) {
                estimatedBytes = await library.totalSize(for: items)
            }
            .fullScreenModal(item: $viewer) { Viewer(item: $0) }
            .alert(
                library.demo ? "删除 \(confirmation.count) 个演示项目？" : "从系统照片删除 \(confirmation.count) 个项目？",
                isPresented: $alert
            ) {
                Button("取消", role: .cancel) { confirmation = [] }
                Button("确认删除", role: .destructive) {
                    library.markFirstDeletionConfirmed()
                    let accepted = confirmation
                    Task {
                        await library.commitDeletion(accepted)
                        selected = []
                        confirmation = []
                    }
                }
            } message: {
                Text(library.demo ? "不会修改你的照片图库。首次确认后，后续删除将直接生效。" :
                    "这会从图库和所有相簿中删除所选项目，可在系统「最近删除」中找回。首次确认后，后续删除将直接调用系统确认，不再重复弹窗。")
            }
        }
        #if os(macOS)
        .frame(minWidth: 580, minHeight: 480)
        #endif
    }

    private func toggle(_ id: String) {
        if !selected.insert(id).inserted { selected.remove(id) }
    }
}
