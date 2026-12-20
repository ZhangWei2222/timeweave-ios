import SwiftUI

struct CategoryDraft: Identifiable {
    let id = UUID()
    let category: TimeCategory?
}

struct CategoriesView: View {
    @EnvironmentObject private var store: TimeStore
    @State private var draft: CategoryDraft?
    var body: some View {
        List {
            Section {
                ForEach(store.ledger.categories) { category in
                    let count = store.ledger.entries.filter { $0.categoryID == category.id }.count
                    HStack {
                        Button { draft = CategoryDraft(category: category) } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "tag.fill").foregroundStyle(category.color.tint)
                                    .frame(width: 38, height: 38).background(category.color.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(category.name)
                                    Text("\(count) 条记录").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "pencil").foregroundStyle(.secondary)
                            }.padding(.vertical, 4).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("编辑分类，\(category.name)")
                        .accessibilityValue("\(count) 条记录")
                        DeleteCategoryButton(category: category, recordCount: count, compact: true)
                            .buttonStyle(.borderless)
                    }
                }
            } footer: {
                Text(store.ledger.categories.count == 1
                     ? "至少需要保留一个分类。"
                     : "修改名称与颜色会同步到历史记录。删除有记录的分类时，请选择接收记录的新分类。")
            }
            Section { Button { draft = CategoryDraft(category: nil) } label: { Label("新增分类", systemImage: "plus") } }
            Section {
                if store.scope == nil {
                    Label("登录后可同步分类和记录", systemImage: "icloud")
                    Text("在「账号」中登录，再将本机账本导入空白账号。").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Label(store.syncStatus, systemImage: "icloud")
                    Text("删除和迁移也会同步。可在「账号」中查看进度。").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("我的分类")
        .sheet(item: $draft) { draft in CategoryEditor(category: draft.category) }
    }
}

private struct DeleteCategoryButton: View {
    @EnvironmentObject private var store: TimeStore
    let category: TimeCategory
    let recordCount: Int
    var compact = false
    var onDelete: () -> Void = {}
    @State private var confirming = false
    @State private var error: String?

    var body: some View {
        Button(role: .destructive) { confirming = true } label: {
            if compact {
                Image(systemName: "trash").frame(width: 44, height: 44).contentShape(Rectangle())
                    .accessibilityLabel("删除分类，\(category.name)")
            } else {
                Text("删除分类")
            }
        }
        .disabled(store.ledger.categories.count <= 1)
        .confirmationDialog("删除「\(category.name)」？", isPresented: $confirming, titleVisibility: .visible) {
            if recordCount == 0 {
                Button("确认删除", role: .destructive) { delete(replacement: nil) }
            } else {
                ForEach(store.ledger.categories.filter { $0.id != category.id }) { target in
                    Button("迁移到「\(target.name)」并删除原分类", role: .destructive) {
                        delete(replacement: target.id)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            if recordCount > 0 { Text("请选择新分类，保留全部 \(recordCount) 条历史记录。") }
        }
        .alert("无法删除分类", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func delete(replacement: UUID?) {
        do {
            try store.requireUnchanged(category)
            try store.deleteCategory(category.id, replacement: replacement)
            onDelete()
        } catch { self.error = error.localizedDescription }
    }
}

struct CategoryEditor: View {
    @EnvironmentObject private var store: TimeStore
    @Environment(\.dismiss) private var dismiss
    let existing: TimeCategory?
    @State private var name: String
    @State private var color: CategoryColor
    @State private var error: String?

    init(category: TimeCategory?) {
        existing = category
        _name = State(initialValue: category?.name ?? "")
        _color = State(initialValue: category?.color ?? .teal)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("名称") { TextField("例如：运动", text: $name).accessibilityIdentifier("categoryName") }
                Section("颜色") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 65))], spacing: 14) {
                        ForEach(CategoryColor.allCases, id: \.self) { value in
                            Button { color = value } label: {
                                VStack(spacing: 7) {
                                    ZStack {
                                        Circle().fill(value.tint).frame(width: 36, height: 36)
                                        if color == value { Image(systemName: "checkmark").fontWeight(.bold).foregroundStyle(.white) }
                                    }
                                    Text(value.title).font(.caption).foregroundStyle(.primary)
                                }.frame(minHeight: 58)
                            }.buttonStyle(.plain).accessibilityLabel(value.title)
                                .accessibilityAddTraits(color == value ? [.isSelected] : [])
                        }
                    }.padding(.vertical, 8)
                }
                if let error { Section { Text(error).foregroundStyle(.red).font(.subheadline) } }
                if let existing {
                    let count = store.ledger.entries.filter { $0.categoryID == existing.id }.count
                    Section {
                        DeleteCategoryButton(category: existing, recordCount: count) { dismiss() }
                    } footer: {
                        if store.ledger.categories.count <= 1 {
                            Text("至少需要保留一个分类。")
                        } else if count > 0 {
                            Text("删除时将为 \(count) 条历史记录选择新分类。")
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "新增分类" : "编辑分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") {
                    do {
                        try store.requireUnchanged(existing)
                        try store.save(TimeCategory(id: existing?.id ?? UUID(), name: name, color: color))
                        dismiss()
                    }
                    catch { self.error = error.localizedDescription }
                }.fontWeight(.semibold).accessibilityIdentifier("saveCategory") }
            }
        }
    }
}
