import SwiftUI
import UIKit

// MARK: - 按标签浏览全部内容

struct TagsBrowserView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    var initialTag: String? = nil

    @State private var selected: String? = nil
    @State private var searchText = ""
    @State private var openPage: JournalPage? = nil
    @State private var showManage = false

    private var tags: [String] { store.allTags }

    private var pages: [JournalPage] {
        var list = store.saved
        if let t = selected { list = list.filter { $0.tags.contains(t) } }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { list = list.filter { $0.matches(q) } }
        return list.sorted { $0.savedAt > $1.savedAt }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("标签") {
                    if tags.isEmpty {
                        Text("还没有标签")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                chip("全部", count: store.saved.count, active: selected == nil) {
                                    selected = nil
                                }
                                ForEach(tags, id: \.self) { t in
                                    chip("#\(t)", count: store.studioTagCount(t), active: selected == t) {
                                        selected = (selected == t) ? nil : t
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }

                Section(selected == nil ? "全部内容（\(pages.count)）" : "#\(selected ?? "")（\(pages.count)）") {
                    if pages.isEmpty {
                        Text("这里还没有内容")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(pages) { p in
                            Button {
                                openPage = p
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(p.title.isEmpty ? "未命名" : p.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("\(minuteFmt.string(from: p.savedAt)) · \(p.entries.count) 条")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "在这一组里搜索")
            .navigationTitle("标签浏览")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        showManage = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("管理标签")
                }
            }
        }
        .onAppear {
            if selected == nil { selected = initialTag }
        }
        .fullScreenCover(item: $openPage) { p in
            PageDetailView(pageID: p.id).environmentObject(store)
        }
        .sheet(isPresented: $showManage) {
            StudioTagsView().environmentObject(store)
        }
    }

    private func chip(_ label: String, count: Int, active: Bool, action: @escaping () -> Void) -> some View {
        Text("\(label) \(count)")
            .font(.caption.weight(.semibold))
            .foregroundStyle(active ? Color.paper : Color.ink(0.6))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(active ? Color.ink(0.85) : Color.ink(0.08), in: Capsule())
            .contentShape(Capsule())
            .onTapGesture {
                Haptics.select()
                withAnimation(.easeInOut(duration: 0.2)) { action() }
            }
    }
}
