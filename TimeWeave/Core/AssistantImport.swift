import Foundation

enum AssistantImport {
    static let maxScalars = 12_000
    static let maxPhotos = 5
    static let maxBytes = 20 * 1024 * 1024

    enum Issue: LocalizedError {
        case empty, tooLong, tooManyPhotos, invalidText, tooLarge, unreadableImage, unreadablePDF

        var errorDescription: String? {
            switch self {
            case .empty: "没有识别出文字。请选取更清晰的图片或可复制文字的文件。"
            case .tooLong: "内容超过 12,000 字。请减少图片数量或复制需要的段落。"
            case .tooManyPhotos: "每次最多选择 5 张图片。"
            case .invalidText: "无法读取文本。请选用 UTF-8 或带编码标记的 UTF-16 文本。"
            case .tooLarge: "单个文件或图片不能超过 20 MB。"
            case .unreadableImage: "图片无法读取，请重新选择或截屏后再试。"
            case .unreadablePDF: "无法读取此 PDF。请选取可复制文字且未加密的文件。"
            }
        }
    }

    static func draft(_ source: String) throws -> String {
        let text = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Issue.empty }
        guard text.unicodeScalars.count <= maxScalars else { throw Issue.tooLong }
        guard !text.utf8.contains(0) else { throw Issue.invalidText }
        return text
    }

    static func photos(_ texts: [String]) throws -> String {
        guard texts.count <= maxPhotos else { throw Issue.tooManyPhotos }
        let sections = try texts.enumerated().map { index, text in
            "【图片 \(index + 1)】\n" + (try draft(text))
        }
        return try draft(sections.joined(separator: "\n\n"))
    }

    static func documentText(_ data: Data) throws -> String {
        guard data.count <= maxBytes else { throw Issue.tooLarge }
        let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
        guard let text = String(data: data, encoding: utf16 ? .utf16 : .utf8) else { throw Issue.invalidText }
        return try draft(text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text)
    }
}
