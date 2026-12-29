import Foundation

/// The very same JPEGs that the owner previews are the only allowed upload.
struct ShoppingUpload: Encodable, Sendable {
    let product: String
    let model: String
    let images: [Data]

    init?(product: String, model: AssistantModel, screenshots: [String: Data]) {
        guard let query = ShoppingRequest.normalized(product), !PageObservation.sensitive(query),
              screenshots.count == ShoppingRequest.platforms.count else { return nil }
        var ordered: [Data] = []
        for source in ShoppingRequest.platforms {
            guard let jpeg = screenshots[source], jpeg.starts(with: [0xff, 0xd8]),
                  jpeg.count <= 2 * 1024 * 1024 else { return nil }
            ordered.append(jpeg)
        }
        self.product = query
        self.model = model.rawValue
        self.images = ordered
    }
}

struct ShoppingComparison: Decodable, Sendable {
    struct Offer: Decodable, Equatable, Sendable {
        enum Status: String, Decodable, Sendable {
            case match, conditional, mismatch, unknown, missing
        }
        let source: String
        let title: String
        let spec: String
        let price: String
        let terms: String
        let evidence: String
        let status: Status

        var amount: Decimal? {
            guard status == .match, ![title, spec, evidence].contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  terms.isEmpty else { return nil }
            return AssistantQuote(source: source, price: price).amount
        }
    }

    let offers: [Offer]

    /// Never forward free text from images to the tool loop. Explanations and
    /// evidence belong to the local card, alongside the original platform labels.
    var quotes: [DeviceToolPayload.Quote]? {
        guard offers.map(\.source) == ShoppingRequest.platforms, offers.allSatisfy({ offer in
            [offer.title, offer.spec, offer.evidence, offer.terms, offer.price].allSatisfy {
                $0.unicodeScalars.count <= 160 && !$0.utf8.contains(0) && !PageObservation.sensitive($0)
            }
        }) else { return nil }
        let comparable = offers.filter { $0.amount != nil }
        let sameSpec = Set(comparable.map(\.spec)).count <= 1
        return offers.map { offer in
            let note: String
            switch offer.status {
            case .match where !sameSpec: note = "规格不一致，待核对"
            case .match where offer.amount != nil:
                return .init(source: offer.source, price: offer.price, note: "同款同规格标价，结算价待核实", offer: offer)
            case .conditional: note = "有优惠条件，未参与比价"
            case .mismatch: note = "款式或规格不符"
            case .missing: note = "未看到可用报价"
            default: note = "规格或价格待核实"
            }
            return .init(source: offer.source, price: nil, note: note, offer: offer)
        }
    }
}

extension DeviceToolPayload {
    struct Quote: Encodable, Equatable, Sendable {
        enum CodingKeys: CodingKey { case source, price, note }
        let source: String
        let price: String?
        let note: String
        var offer: ShoppingComparison.Offer? = nil
        var amount: Decimal? { price.flatMap { AssistantQuote(source: source, price: $0).amount } }
    }
}

// Manual entry stays available offline. Only parse a single decimal amount,
// never extract or guess a price from arbitrary text.
struct AssistantQuote: Identifiable, Equatable, Sendable {
    let id = UUID()
    var source: String
    var price = ""
    var terms = ""

    var amount: Decimal? {
        let token = price.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard let whole = parts.first, (1...8).contains(whole.count),
              parts.count == 1 || (parts.count == 2 && (1...2).contains(parts[1].count)),
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let value = Decimal(string: token, locale: Locale(identifier: "en_US_POSIX")), value > 0 else { return nil }
        return value
    }

    static func ranked(_ offers: [Self]) -> [Self] {
        offers.filter { $0.amount != nil && !$0.source.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { ($0.amount ?? 0) < ($1.amount ?? 0) }
    }
}
