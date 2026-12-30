import SwiftUI

struct BinView: View {
    @Environment(Library.self) private var library
    @State private var selected = Set<String>()
    @State private var confirmation = Set<String>()
    @State private var viewer: Media?
    @State private var alert = false

    var body: some View {
        NavigationStack {
            let items = library.bin
            let ids = Set(items.map(\.id))
            let chosen = selected.intersection(ids)
            Group {
                if items.isEmpty {
                    ContentUnavailableView("待删除清单为空", systemImage: "trash",
                                           description: Text("左滑的照片会先放在这里，确认前都可以恢复。"))
                } else {
                    ScrollView {
                        Text(library.demo ? "仅操作演示照片。重新体验演示即可恢复。" :
                            "这些项目仍在系统图库中。点按选择，长按查看大图。")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding()
                        LazyVGrid(columns: photoColumns, spacing: 4) {
                            ForEach(items) { item in
                                let marked = chosen.contains(item.id)
                                Thumbnail(item: item).squarePhoto(8)
                                    .overlay { if marked { Color.accentColor.opacity(0.22).clipShape(.rect(cornerRadius: 8)) } }
                                    .overlay(alignment: .topTrailing) {
                                        Image(systemName: marked ? "checkmark.circle.fill" : "circle")
                                            .font(.title2).symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, Color.accentColor).shadow(radius: 3).padding(7)
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture { toggle(item.id) }
                                    .onLongPressGesture { viewer = item }
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel("\(item.day) \(item.time)")
                                    .accessibilityIdentifier("binItem")
                                    .accessibilityAddTraits(marked ? [.isButton, .isSelected] : .isButton)
                                    .accessibilityAction { toggle(item.id) }
                                    .accessibilityAction(named: "预览") { viewer = item }
                            }
                        }.padding(.horizontal, 5)
                    }
                    .safeAreaInset(edge: .bottom) {
                        HStack(spacing: 12) {
                            Button {
                                library.restore(chosen); selected = []
                            } label: {
                                Label("恢复", systemImage: "arrow.uturn.backward")
                                    .frame(maxWidth: .infinity)
                            }.buttonStyle(.bordered).accessibilityIdentifier("restore")
                            Button(role: .destructive) {
                                confirmation = chosen
                                alert = true
                            } label: {
                                Label("删除 \(chosen.count) 项", systemImage: "trash")
                                    .frame(maxWidth: .infinity)
                            }.buttonStyle(.borderedProminent).tint(.red).accessibilityIdentifier("delete")
                        }
                        .controlSize(.large).buttonBorderShape(.capsule).padding()
                        .background(.bar).disabled(chosen.isEmpty || library.busy)
                    }
                }
            }
            .navigationTitle("待删除")
            .toolbar {
                if !ids.isEmpty {
                    Button(chosen == ids ? "取消全选" : "全选") { selected = chosen == ids ? [] : ids }
                        .accessibilityIdentifier("selectAll")
                }
            }
            .onDisappear { selected = [] }
            .onChange(of: ids) { selected.formIntersection(ids) }
            .fullScreenCover(item: $viewer) { Viewer(item: $0) }
            .alert(library.demo ? "删除 \(confirmation.count) 个演示项目？" : "从系统照片删除 \(confirmation.count) 个项目？",
                   isPresented: $alert) {
                Button("取消", role: .cancel) { confirmation = [] }
                Button("确认删除", role: .destructive) {
                    let accepted = confirmation
                    Task { await library.commitDeletion(accepted); selected = []; confirmation = [] }
                }
            } message: {
                Text(library.demo ? "不会修改你的照片图库。" :
                    "这会从图库和所有相簿中删除所选项目。使用 iCloud 照片时，删除会同步到其他设备。拾影无法撤销此操作。")
            }
        }
    }

    private func toggle(_ id: String) {
        if !selected.insert(id).inserted { selected.remove(id) }
    }
}
