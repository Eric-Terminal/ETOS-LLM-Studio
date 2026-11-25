import Foundation
import CoreFoundation

struct ProviderResponsePathResolver {
    /// 保留命中节点的位置，Gemini 才能从另一通道的原生回退中精确排除同一个 part.text。
    struct Node {
        var value: Any
        var location: [String] = []

        func child(_ key: String) -> Node? {
            guard let value = (value as? [String: Any])?[key] else { return nil }
            return Node(value: value, location: location + [key])
        }

        var elements: [Node] {
            (value as? [Any] ?? []).enumerated().map { Node(value: $1, location: location + [String($0)]) }
        }

        var firstElement: Node? {
            guard let first = (value as? [Any])?.first else { return nil }
            return Node(value: first, location: location + ["0"])
        }

        func select(_ path: ArraySlice<Substring>) -> [Node] {
            guard let first = path.first else { return [self] }
            if let object = child(String(first)) { return object.select(path.dropFirst()) }
            guard let array = value as? [Any] else { return [] }
            if first.utf8.allSatisfy({ (48...57).contains($0) }) {
                guard let index = Int(first), array.indices.contains(index) else { return [] }
                return Node(value: array[index], location: location + [String(index)]).select(path.dropFirst())
            }
            return elements.flatMap { $0.select(path) }
        }

        var fragments: [Node] {
            if let text = value as? String { return text.isEmpty ? [] : [self] }
            if value is [Any] { return elements.flatMap(\.fragments) }
            if let text = child("text"), text.value is String { return text.fragments }
            return []
        }
    }

    let root: Node
    let mappings: ProviderResponseFieldMappings

    /// 每条路径先检查全部局部锚点再查根。数组投影属于一次命中，保留响应中的片段顺序。
    private func match<T>(_ kind: ProviderResponseFieldKind, scopes: [[Node]], extract: ([Node]) -> T?) -> T? {
        for path in mappings[kind] {
            let segments = path.split(separator: ".")[...]
            for group in scopes + [[root]] {
                if let result = extract(group.flatMap { $0.select(segments) }) { return result }
            }
        }
        return nil
    }

    struct TextMatch {
        let value: String
        let fragments: [Node]
        var sources: Set<[String]> { Set(fragments.map(\.location)) }
    }

    func text(_ kind: ProviderResponseFieldKind, scopes: [[Node]]) -> TextMatch? {
        match(kind, scopes: scopes) { nodes in
            let fragments = nodes.flatMap(\.fragments)
            let joined = fragments.compactMap { $0.value as? String }.joined()
            let text = kind.category == .controlAndDiagnostics ? joined.trimmingCharacters(in: .whitespacesAndNewlines) : joined
            return text.isEmpty ? nil : TextMatch(value: text, fragments: fragments)
        }
    }

    func number(_ kind: ProviderResponseFieldKind, scopes: [[Node]]) -> Int? {
        match(kind, scopes: scopes) { $0.lazy.compactMap { Self.nonnegativeInteger($0.value) }.first }
    }

    /// 自定义候选无效后，动态 JSON 协议的原生数字回退也不能把同一布尔值桥接成 1。
    static func nativeTokenCount(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        return nonnegativeInteger(number)
    }

    static func nonnegativeInteger(_ value: Any) -> Int? {
        if let array = value as? [Any] { return array.lazy.compactMap(nonnegativeInteger).first }
        if let number = value as? NSNumber {
            // NSNumber 可将布尔值桥接为 Int；先检查编码，且保留超过 Double 精度的原生整数。
            let encoding = String(cString: number.objCType)
            if encoding == "B" || (encoding == "c" && CFGetTypeID(number) == CFBooleanGetTypeID()) { return nil }
            if let decimal = number as? NSDecimalNumber {
                guard decimal != NSDecimalNumber.notANumber else { return nil }
                let candidate = decimal.int64Value
                guard candidate >= 0,
                      decimal.compare(NSDecimalNumber(value: candidate)) == .orderedSame else { return nil }
                return Int(exactly: candidate)
            }
            switch encoding {
            case "f", "d":
                guard number.doubleValue >= 0 else { return nil }
                return Int(exactly: number.doubleValue)
            default:
                guard let integer = Int(number.stringValue), integer >= 0 else { return nil }
                return integer
            }
        }
        guard let string = value as? String else { return nil }
        let digits = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(digits)
    }
}
