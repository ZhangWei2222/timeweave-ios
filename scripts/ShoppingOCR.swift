import Foundation

@main
enum ShoppingOCR {
    static func main() {
        guard CommandLine.arguments.count == 4 else { exit(2) }
        let args = CommandLine.arguments
        do {
            let image = try Data(contentsOf: URL(fileURLWithPath: args[3]), options: .mappedIfSafe)
            let quote = try ShoppingVision.quote(query: args[1], source: args[2], data: image)
            let output: [String: Any] = ["source": quote.source, "price": quote.price,
                                         "terms": quote.terms, "candidates": quote.candidates]
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: output))
        } catch {
            FileHandle.standardError.write(Data("无法识别本次商品截图。\n".utf8))
            exit(1)
        }
    }
}
