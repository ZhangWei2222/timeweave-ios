import Foundation
import ImageIO
import Vision

/// The phone and the paired-Mac test tool use exactly the same offline reader.
/// No images or recognized text are stored in the conversation or sent to a model.
enum ShoppingVision {
    enum Issue: Error { case unreadable }

    static func quote(query: String, source: String, data: Data) throws -> AssistantQuote {
        guard data.count <= 20 * 1024 * 1024,
              let input = CGImageSourceCreateWithData(data as CFData, nil) else { throw Issue.unreadable }
        return try read(query: query, source: source) { smallText in
            // Re-sample the original, not the first pass's text. Changes in
            // glyph scale can separate a model identifier from the capacity.
            let limit = smallText ? 2400 : 3600
            guard let image = CGImageSourceCreateThumbnailAtIndex(input, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit
            ] as CFDictionary) else { throw Issue.unreadable }
            return try recognize(image, smallText: smallText)
        }
    }

    // A second pass uses the same image. Never combine a name from one read
    // with a price from another or override an ambiguous or blocked result.
    static func read(query: String, source: String,
                     recognize: (Bool) throws -> [ShoppingLine]) rethrows -> AssistantQuote {
        let first = searchResult(query: query, source: source, lines: try recognize(false))
        guard first.shouldRetryCapture, !Task.isCancelled else { return first }
        let second = searchResult(query: query, source: source, lines: try recognize(true))
        if first.evidence == .noMatch && second.evidence == .pageUnconfirmed { return first }
        return second
    }

    private static func recognize(_ image: CGImage, smallText: Bool) throws -> [ShoppingLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        if smallText { request.minimumTextHeight = 0.006 }
        request.regionOfInterest = CGRect(x: 0, y: 0.015, width: 1, height: 0.921)
        try VNImageRequestHandler(cgImage: image).perform([request])
        let lines = (request.results ?? []).compactMap { item -> ShoppingLine? in
            guard let first = item.topCandidates(1).first else { return nil }
            let rect = item.boundingBox
            return ShoppingLine(text: first.string, x: rect.minX, y: 1 - rect.maxY,
                                width: rect.width, height: rect.height)
        }
        return lines
    }

    // A query is evidence for the search page only. The offer must still match
    // independently, without borrowing a model or pack size from the header.
    static func searchResult(query: String, source: String, lines: [ShoppingLine]) -> AssistantQuote {
        if let stop = ShoppingComparison.stopReason(source: source, lines: lines) { return stop }
        let top = lines.filter { $0.y < 0.12 }.sorted { $0.x < $1.x }
        let term = headerText(query)
        let header = headerText(top.map(\.text).joined())
        let clipped = top.contains { line in
            let field = headerText(line.text)
            guard let end = field.range(of: #"(?:…|\.{3})$"#, options: .regularExpression) else { return false }
            let prefix = field[..<end.lowerBound]
            return prefix.count >= 8 && term.hasPrefix(prefix)
        }
        guard !term.isEmpty, header.contains(term) || clipped,
              lines.contains(where: { line in
                  line.y < 0.55 && ["综合", "销量", "筛选"].contains(where: { line.text.contains($0) })
              }) else {
            return AssistantQuote(source: source, terms: "未确认目标搜索页，请检查页面是否加载完成",
                                  evidence: .pageUnconfirmed)
        }
        return ShoppingComparison.quote(query: query, source: source, lines: lines)
    }

    private static func headerText(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { !$0.isWhitespace }
            .replacingOccurrences(of: "毫升", with: "ml")
            .replacingOccurrences(of: #"(?<=\d)m[1i](?=\d|[×*x.…]|$)"#, with: "ml", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=ml)[×*x](?=\d)"#, with: "", options: .regularExpression)
    }
}
