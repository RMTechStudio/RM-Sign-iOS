import Foundation

/// 最小本地化輔助：目前回傳繁體中文原文，%@ 依序代入參數。
/// （多語言字典之後在此擴充，呼叫端不用改。）
func L(_ key: String, _ args: String...) -> String {
    var result = key
    for arg in args {
        guard let range = result.range(of: "%@") else { break }
        result.replaceSubrange(range, with: arg)
    }
    return result
}
