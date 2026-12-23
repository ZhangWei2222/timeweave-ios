import Foundation
import ImageIO
import Vision

/// The phone and the paired-Mac test tool use exactly the same offline reader.
/// No images or recognized text are stored in the conversation or sent to a model.
enum ShoppingVision {
    enum Issue: Error { case unreadable }

    static func quote(query: String, source: String, data: Data) throws -> AssistantQuote {
        guard data.count <= 20 * 1024 * 1024,
              let input = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(input, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 3600
              ] as CFDictionary) else { throw Issue.unreadable }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        request.regionOfInterest = CGRect(x: 0, y: 0.015, width: 1, height: 0.921)
        try VNImageRequestHandler(cgImage: image).perform([request])
        let lines = (request.results ?? []).compactMap { item -> ShoppingLine? in
            guard let first = item.topCandidates(1).first else { return nil }
            let rect = item.boundingBox
            return ShoppingLine(text: first.string, x: rect.minX, y: 1 - rect.maxY,
                                width: rect.width, height: rect.height)
        }
        // Do not treat an unrelated screen, a splash or a stale search as a quote.
        let top = lines.filter { $0.y < 0.12 }.map(\.text).joined()
            .filter { !$0.isWhitespace }.lowercased()
        let term = query.filter { !$0.isWhitespace }.lowercased()
        guard !term.isEmpty, top.contains(term.prefix(12)),
              lines.contains(where: { line in
                  line.y < 0.55 && ["综合", "销量", "筛选"].contains(where: { line.text.contains($0) })
              }) else {
            return AssistantQuote(source: source, terms: "未确认目标搜索页，请检查页面是否加载完成")
        }
        return ShoppingComparison.quote(query: query, source: source, lines: lines)
    }
}
