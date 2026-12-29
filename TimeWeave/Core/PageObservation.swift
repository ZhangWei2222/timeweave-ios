import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Data only. A page can describe what is visible, never authorize a device action.
struct PageLine: Codable, Equatable, Sendable {
    let text: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var valid: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        text.unicodeScalars.count <= 300 && !text.utf8.contains(0) && !text.contains(where: \.isNewline) &&
        x >= 0 && y >= 0 && width > 0 && height > 0 &&
        x + width <= 1.000001 && y + height <= 1.000001
    }
}

enum PageState: String, Codable, Sendable {
    case ready, loading, empty, blocked, unknown
}

struct PageObservation: Equatable, Sendable {
    let state: PageState
    var summary: String
    let lines: [PageLine]
    var goalConfirmed = false

    var canRequestVision: Bool {
        (state == .ready || state == .unknown) && !containsSensitiveInfo
    }

    var containsSensitiveInfo: Bool {
        Self.sensitive(summary) || Self.sensitive(lines.map(\.text).joined(separator: "\n"))
    }

    static func sensitive(_ text: String, includeIdentifiers: Bool = true) -> Bool {
        let normalized = text.folding(options: [.widthInsensitive, .caseInsensitive],
                                      locale: Locale(identifier: "en_US_POSIX"))
        let plain = String(normalized.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
        })
        if ["验证码", "登录", "登入", "密码", "口令", "滑块", "安全验证", "身份验证", "操作频繁",
            "访问异常", "访问受限", "提交订单", "确认订单", "收银台", "立即支付", "付款码", "支付码",
            "银行卡", "身份证", "助记词", "私钥", "password", "signin", "login", "verificationcode",
            "one-timecode", "passcode", "securitycode", "creditcard", "checkout", "paynow", "captcha",
            "图形验证", "人机验证", "验证身份", "短信验证", "人脸验证", "实名认证", "登陆", "密钥", "令牌",
            "账户余额", "护照号码", "支付页面", "支付金额", "支付确认", "支付验证", "确认支付", "收款码",
            "付款页面", "付款金额", "向商家付款", "确认付款", "立即付款", "转账", "onetimecode",
            "apikey", "accesstoken", "confirmpayment", "paymentdetails", "paymentpage", "bankaccount"
        ].contains(where: plain.contains) { return true }
        return includeIdentifiers && plain.range(of: #"(?<!\d)(?:1[3-9]\d{9}|\d{15,19})(?!\d)"#, options: .regularExpression) != nil
    }

    var evidence: TaskPolicy.Evidence {
        switch state {
        case .unknown: .insufficient
        case .loading: .transient
        case .ready: .confirmed
        case .blocked, .empty: .blocked
        }
    }

    enum CaptureDecision: String { case keep, retry, stop }

    /// The shortcut owns the foreground and capture count. This result grants
    /// no ability to tap, read another app or send page data.
    func captureDecision(attempt: Int) -> CaptureDecision {
        if state == .blocked || state == .empty || containsSensitiveInfo { return .stop }
        return TaskPolicy.retry(.recapture, evidence: evidence, attempts: attempt) ? .retry : .keep
    }

    static func local(_ lines: [PageLine]) -> Self {
        let text = lines.map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if sensitive(text) { return Self(state: .blocked, summary: "", lines: []) }
        let folded = text.lowercased().filter { !$0.isWhitespace }
        if ["暂无结果", "未找到相关", "暂无搜索结果", "没有找到相关", "noresults"].contains(where: folded.contains) {
            return Self(state: .empty, summary: "", lines: [])
        }
        if ["加载中", "正在加载", "请稍候", "网络异常", "重新加载", "loading…", "loading..."].contains(where: folded.contains) {
            return Self(state: .loading, summary: "", lines: [])
        }
        // Short fragments can be real, but merit a second read before review.
        let usable = folded.unicodeScalars.count >= 6 && !folded.contains("�")
        return Self(state: usable ? .ready : .unknown, summary: text, lines: lines)
    }

    /// Only the explicitly reviewed text may enter a conversation. A successful
    /// page read says nothing about whether a depicted operation was executed.
    func reviewedOutput() -> String? {
        let text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canRequestVision, !text.isEmpty, text.unicodeScalars.count <= 2000, !text.utf8.contains(0),
              !Self.sensitive(text) else { return nil }
        struct Receipt: Encodable {
            let state: PageState
            let summary: String
            let goal_confirmed: Bool
            let outcome: TaskOutcome
        }
        let confirmed = goalConfirmed && state == .ready
        let receipt = Receipt(state: state, summary: text, goal_confirmed: confirmed,
                              outcome: confirmed ? .completed : .partial)
        guard let data = try? JSONEncoder().encode(receipt)
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

struct PageScan: Sendable, Identifiable {
    let id = UUID()
    let observation: PageObservation
    let jpeg: Data?
    let attempts: Int
}

enum TaskOutcome: String, Codable, Sendable {
    case completed, partial, handedOff = "handed_off", needsConfirmation = "needs_confirmation"
    case blocked, failed, declined
}

/// Only an incomplete observation or an idempotent delivery may repeat.
/// Never rerun the underlying action or silently resubmit an image.
enum TaskPolicy {
    enum Operation { case read, recapture, deliverReceipt, sideEffect, sendImage }
    enum Evidence { case confirmed, insufficient, transient, conflicting, blocked, refused }

    static func retry(_ operation: Operation, evidence: Evidence, attempts: Int) -> Bool {
        guard attempts == 1, !Task.isCancelled else { return false }
        switch operation {
        case .read, .recapture: return evidence == .insufficient || evidence == .transient
        case .deliverReceipt: return evidence == .transient
        case .sideEffect, .sendImage: return false
        }
    }

    static func read<T>(_ perform: (Bool) throws -> T, assess: (T) -> Evidence,
                        choose: (T, T) -> T) rethrows -> (value: T, attempts: Int) {
        let first = try perform(false)
        guard retry(.read, evidence: assess(first), attempts: 1) else { return (first, 1) }
        do {
            return (choose(first, try perform(true)), 2)
        } catch {
            if Task.isCancelled || error is CancellationError { throw error }
            // A failed enhancement cannot turn a partial observation into
            // a success or erase the evidence already available for review.
            return (first, 2)
        }
    }
}

enum PageReader {
    enum Issue: Error { case unreadable }

    static func input(_ data: Data) throws -> CGImageSource {
        guard !data.isEmpty, data.count <= 20 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 100_000_000 / height else { throw Issue.unreadable }
        return source
    }

    private static func thumbnail(_ source: CGImageSource, limit: Int) throws -> CGImage {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit
        ] as CFDictionary) else { throw Issue.unreadable }
        return image
    }

    static func lines(_ source: CGImageSource, smallText: Bool, region: CGRect? = nil,
                      languageCorrection: Bool = false) throws -> [PageLine] {
        try Task.checkCancellation()
        let image = try thumbnail(source, limit: smallText ? 2400 : 3600)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = languageCorrection
        if smallText { request.minimumTextHeight = 0.006 }
        if let region { request.regionOfInterest = region }
        try VNImageRequestHandler(cgImage: image).perform([request])
        try Task.checkCancellation()
        return (request.results ?? []).compactMap {
            guard let item = $0.topCandidates(1).first else { return nil }
            let rect = $0.boundingBox
            return PageLine(text: item.string, x: rect.minX, y: 1 - rect.maxY,
                            width: rect.width, height: rect.height)
        }
    }

    /// Re-encode pixels only. Neither the original file nor its EXIF/location
    /// metadata is ever the preview or upload body.
    private static func preview(_ source: CGImageSource) throws -> Data {
        let image = try thumbnail(source, limit: 1600)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Issue.unreadable }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        guard CGImageDestinationFinalize(destination), data.length <= 2 * 1024 * 1024 else { throw Issue.unreadable }
        return data as Data
    }

    static func observe(_ recognize: (Bool) throws -> [PageLine]) rethrows -> (value: PageObservation, attempts: Int) {
        try TaskPolicy.read({ PageObservation.local(try recognize($0)) }, assess: { $0.evidence }, choose: { first, second in
            if second.state == .unknown && (first.state == .loading || first.summary.count > second.summary.count) {
                return first
            }
            return second
        })
    }

    @concurrent
    static func scan(data: Data, includePreview: Bool = true) async throws -> PageScan {
        let source = try input(data)
        let result = try observe { try lines(source, smallText: $0) }
        try Task.checkCancellation()
        let jpeg = includePreview && result.value.canRequestVision ? try? preview(source) : nil
        return PageScan(observation: result.value, jpeg: jpeg, attempts: result.attempts)
    }
}
