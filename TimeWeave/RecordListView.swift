import SwiftUI

struct RecordListView: View {
    @EnvironmentObject private var store: TimeStore
    @Environment(\.dismiss) private var dismiss
    @State private var query: RecordQuery
    @State private var draft: EntryDraft?
    @State private var editingCategory: CategoryDraft?
    @FocusState private var searching: Bool
    private let fixedCategoryID: UUID?
    private let showsCategoryActions: Bool

    init(period: RecordPeriod = .all, categoryID: UUID? = nil, showsCategoryActions: Bool = true) {
        _query = State(initialValue: RecordQuery(period: period, categoryID: categoryID))
        fixedCategoryID = categoryID
        self.showsCategoryActions = showsCategoryActions
    }

    private var category: TimeCategory? { fixedCategoryID.flatMap(store.category) }

    var body: some View {
        let results = query.results(in: store.ledger.entries)
        ScrollViewReader { proxy in
            List {
                Section {
                    searchField
                    RecordPeriodPicker(period: $query.period, allowsAll: true)
                        .buttonStyle(.borderless)
                    RecordSummary(results: results)
                    if let category, let range = trendRange(results) {
                        NavigationLink {
                            CategoryTrendsView(category: category, entries: results.matches.map(\.entry), interval: range)
                        } label: {
                            Label("时间趋势与时段分布", systemImage: "chart.xyaxis.line").font(.subheadline)
                        }
                    }
                }
                .id("filters")

                if results.matches.isEmpty {
                    EmptyState(icon: "magnifyingglass", title: "没有符合条件的记录", detail: "试试其他关键词或时间范围。")
                        .listRowBackground(Color.clear)
                } else {
                    recordSections(results)
                }

                if let category, showsCategoryActions {
                    let count = store.ledger.entries.filter { $0.categoryID == category.id }.count
                    Section {
                        DeleteCategoryButton(category: category, recordCount: count, onViewRecords: {
                            query = RecordQuery(categoryID: category.id)
                            searching = false
                            proxy.scrollTo("filters", anchor: .top)
                        }, onDelete: { dismiss() })
                    } footer: {
                        if store.ledger.categories.count <= 1 {
                            Text("至少需要保留一个分类。")
                        } else if count > 0 {
                            Text("此分类共关联 \(count) 条记录。删除分类时会迁移全部记录，不受筛选条件影响。")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.immediately)
        }
        .navigationTitle(category?.name ?? "记录明细")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let category, showsCategoryActions {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("编辑分类") {
                        searching = false
                        editingCategory = CategoryDraft(category: category)
                    }
                }
            }
        }
        .sheet(item: $editingCategory) { draft in CategoryEditor(category: draft.category) }
        .onChange(of: store.ledger.categories) { categories in
            guard let id = query.categoryID, !categories.contains(where: { $0.id == id }) else { return }
            if fixedCategoryID != nil { dismiss() } else { query.categoryID = nil }
        }
        .entryEditor(draft: $draft, date: draft?.entry?.start ?? Date())
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            if fixedCategoryID == nil {
                Menu {
                    Picker("筛选分类", selection: $query.categoryID) {
                        Text("全部分类").tag(UUID?.none)
                        ForEach(store.ledger.categories) { item in
                            Text(item.name).tag(Optional(item.id))
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(query.categoryID.flatMap(store.category)?.name ?? "全部分类")
                            .lineLimit(1).truncationMode(.tail)
                        Image(systemName: "chevron.down").font(.caption2.bold())
                    }.font(.subheadline.weight(.medium)).frame(maxWidth: 110, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("recordCategoryFilter")
                Divider()
            }
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索备注", text: $query.note)
                .focused($searching)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("recordNoteSearch")
            if !query.note.isEmpty {
                Button { query.note = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless).accessibilityLabel("清除关键词")
            }
        }
        .frame(minHeight: 38)
    }

    private func trendRange(_ results: RecordQuery.Results) -> DateInterval? {
        guard let first = results.days.min(), let last = results.days.max() else { return nil }
        return query.period.interval() ?? RecordPeriod.custom(first, last).interval()
    }

    @ViewBuilder
    private func recordSections(_ results: RecordQuery.Results) -> some View {
        // Keep one editable row per original entry, even when it spans several days.
        let grouped = Dictionary(grouping: results.matches) { Calendar.current.startOfDay(for: $0.overlap.start) }
        ForEach(grouped.keys.sorted(by: >), id: \.self) { day in
            Section {
                ForEach(grouped[day] ?? []) { match in
                    Button {
                        searching = false
                        draft = EntryDraft(entry: match.entry)
                    } label: {
                        RecordRow(match: match, category: store.category(match.entry.categoryID), keyword: query.keyword)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("recordResult")
                }
            } header: {
                Text(day, format: .dateTime.year().month().day().weekday(.wide))
            }
        }
    }
}

private struct RecordSummary: View {
    let results: RecordQuery.Results

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 127), spacing: 12)], alignment: .leading, spacing: 12) {
            metric("记录天数", "\(results.days.count) 天")
            metric("累计时长", durationText(results.duration))
            metric("日均时长", durationText(results.average))
                .accessibilityHint("按有匹配记录的天数计算")
            metric("记录次数", "\(results.matches.count) 次")
        }
        .padding(.vertical, 6)
    }

    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
        }.accessibilityElement(children: .combine)
    }
}

private struct RecordRow: View {
    let match: RecordQuery.Match
    let category: TimeCategory?
    let keyword: String
    private var entry: TimeEntry { match.entry }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    if let category { CategoryDot(category: category).font(.subheadline.weight(.semibold)) }
                    Spacer()
                    Text(durationText(match.overlap.duration))
                        .font(.subheadline.monospacedDigit())
                }
                Text(highlightedNote)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(keyword.isEmpty ? 3 : nil)
                Text(timeSpan).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if match.overlap.start != entry.start || match.overlap.end != entry.end {
                    Text("跨期记录 · 时长仅计所选范围").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var timeSpan: String {
        let format: Date.FormatStyle = Calendar.current.isDate(entry.start, inSameDayAs: entry.end)
            ? .dateTime.hour().minute() : .dateTime.year().month().day().hour().minute()
        let style = format.locale(Locale(identifier: "zh_CN"))
        return entry.start.formatted(style) + " – " + entry.end.formatted(style)
    }

    private var highlightedNote: AttributedString {
        if entry.note.isEmpty { return AttributedString("无备注") }
        guard !keyword.isEmpty else { return AttributedString(entry.note) }
        var text = AttributedString()
        var remaining = entry.note[...]
        while let range = remaining.range(of: keyword, options: .caseInsensitive), !range.isEmpty {
            text += AttributedString(remaining[..<range.lowerBound])
            var hit = AttributedString(remaining[range])
            hit.backgroundColor = .yellow.opacity(0.45)
            hit.foregroundColor = .primary
            text += hit
            remaining = remaining[range.upperBound...]
        }
        text += AttributedString(remaining)
        return text
    }
}
