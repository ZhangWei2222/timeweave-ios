import PhotosUI
import SwiftUI

struct AssistantCompare: View {
    let onCompose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var product = ""
    @State private var offers = ["淘宝", "京东", "拼多多"].map { AssistantQuote(source: $0) }
    @State private var error: String?
    @State private var reader: Task<Void, Never>?
    @State private var reading: UUID?
    private var ranked: [AssistantQuote] { AssistantQuote.ranked(offers) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("商品、容量、版本等", text: $product)
                        .accessibilityIdentifier("comparisonProduct")
                } footer: {
                    Text("按同一规格填写实际报价，或从截图选择金额。请核对优惠资格、分期与旧机抵扣。")
                }
                if ranked.count > 1, let lowest = ranked.first?.amount {
                    Section("已填报价 · 由低到高") {
                        ForEach(ranked) { quote in
                            if let price = quote.amount {
                                HStack {
                                    Text(quote.source)
                                    Spacer()
                                    Text("¥" + money(price)).monospacedDigit()
                                    Text(price == lowest ? "最低" : "+" + money(price - lowest))
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(price == lowest ? Palette.accent : .secondary)
                                }
                            }
                        }
                        Button("生成比价分析草稿") {
                            let items = ranked.map { "\($0.source)  ¥\($0.price)  \($0.terms)" }.joined(separator: "\n")
                            let text = "请根据下列手动核对的报价比较价差、优惠条件、售后风险和选择建议。没有证据时标注待核实。\n\(product)\n" + items
                            dismiss()
                            onCompose(text)
                        }
                    }
                }
                ForEach($offers) { $quote in
                    Section {
                        HStack {
                            TextField("平台", text: $quote.source).frame(maxWidth: 100)
                            Text("¥").foregroundStyle(.secondary)
                            TextField("到手价", text: $quote.price).keyboardType(.decimalPad)
                                .accessibilityIdentifier("price_" + quote.source)
                            if reading == quote.id { ProgressView() }
                            else {
                                QuotePicker { item in recognize(item, id: quote.id) }
                                    .disabled(reader != nil)
                            }
                        }
                        if !quote.price.isEmpty && quote.amount == nil {
                            Text("请填正数，最多两位小数").font(.caption).foregroundStyle(.red)
                        }
                        if !quote.candidates.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack {
                                    ForEach(quote.candidates, id: \.self) { value in
                                        Button("¥" + value) { quote.price = value }.buttonStyle(.bordered)
                                    }
                                }
                            }
                        }
                        TextField("优惠条件、保修或版本差异", text: $quote.terms)
                            .font(.subheadline)
                    }
                }
                Section {
                    Button("添加其他报价") { offers.append(.init(source: "")) }.disabled(offers.count >= 8)
                } footer: {
                    Text("比较在本机完成。生成草稿只带入上面填写的商品和报价，发送前仍可修改。")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("商品比价").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .alert("无法提取报价", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("知道了") {}
            } message: { Text(error ?? "") }
        }.onDisappear { reader?.cancel() }
    }

    private func money(_ value: Decimal) -> String {
        value.formatted(.number.precision(.fractionLength(2)))
    }

    private func recognize(_ item: PhotosPickerItem, id: UUID) {
        guard reader == nil else { return }
        reading = id
        reader = Task {
            defer { reading = nil; reader = nil }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw AssistantImport.Issue.unreadableImage }
                let tokens = AssistantQuote.prices(in: try await AssistantReader.image(data))
                try Task.checkCancellation()
                guard let index = offers.firstIndex(where: { $0.id == id }) else { return }
                offers[index].candidates = tokens
                if tokens.isEmpty { error = "没有识别到明确的人民币报价，请手动填写。" }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

private struct QuotePicker: View {
    let ready: (PhotosPickerItem) -> Void
    @State private var item: PhotosPickerItem?
    var body: some View {
        PhotosPicker(selection: $item, matching: .images) {
            Label("选图", systemImage: "photo").font(.subheadline)
        }.buttonStyle(.borderless).onChange(of: item) { next in
            guard let next else { return }
            item = nil
            ready(next)
        }
    }
}
