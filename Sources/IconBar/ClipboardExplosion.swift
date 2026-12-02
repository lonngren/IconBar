import Foundation

// MARK: - 剪贴板「大爆炸」：从一段文本里拆出电话、邮箱、网址、验证码等

struct ExplosionFragment: Identifiable, Equatable {
    enum Kind: String {
        case phone
        case email
        case url
        case code
        case idCard
        case tracking
        case word

        var label: String {
            switch self {
            case .phone: return "电话"
            case .email: return "邮箱"
            case .url: return "网址"
            case .code: return "验证码"
            case .idCard: return "身份证"
            case .tracking: return "快递单号"
            case .word: return "词语"
            }
        }

        var symbolName: String {
            switch self {
            case .phone: return "phone"
            case .email: return "envelope"
            case .url: return "link"
            case .code: return "number"
            case .idCard: return "person.text.rectangle"
            case .tracking: return "shippingbox"
            case .word: return "textformat"
            }
        }
    }

    var id: String { "\(kind.rawValue)-\(sourceRange.location)-\(value)" }
    let kind: Kind
    let value: String
    let sourceRange: NSRange
}

enum ClipboardExplosion {
    static func explode(_ text: String) -> [ExplosionFragment] {
        let source = text as NSString
        let full = NSRange(location: 0, length: source.length)
        guard full.length > 0 else { return [] }

        var used = IndexSet()
        var items: [ExplosionFragment] = []
        var seen = Set<String>()

        func occupy(_ range: NSRange) -> Bool {
            guard range.location != NSNotFound, range.location >= 0, range.length > 0,
                  NSMaxRange(range) <= source.length else { return false }
            let interval = range.location..<NSMaxRange(range)
            if used.contains(integersIn: interval) { return false }
            used.insert(integersIn: interval)
            return true
        }

        func add(_ kind: ExplosionFragment.Kind, value: String, range: NSRange) {
            let cleaned = (kind == .word)
                ? value.trimmingCharacters(in: .whitespacesAndNewlines)
                : compact(value)
            guard !cleaned.isEmpty else { return }
            let norm = normalize(cleaned, kind: kind)
            guard !norm.isEmpty else { return }
            // 特殊类型按内容去重；普通词/标点按位置保留，同样的字出现两次就有两块
            if kind != .word {
                guard !seen.contains(norm) else { return }
                seen.insert(norm)
            }
            guard occupy(range) else { return }
            items.append(ExplosionFragment(kind: kind, value: cleaned, sourceRange: range))
        }

        detectLinksAndPhones(in: source, range: full, add: add)
        match(phoneMobilePattern, in: source, range: full) { add(.phone, value: $0, range: $1) }
        match(phoneLandlinePattern, in: source, range: full) { add(.phone, value: $0, range: $1) }
        match(phone400Pattern, in: source, range: full) { add(.phone, value: $0, range: $1) }
        match(idCardPattern, in: source, range: full) { value, range in
            guard isValidChineseID(value) else { return }
            add(.idCard, value: value.uppercased(), range: range)
        }
        match(trackingPrefixedPattern, in: source, range: full) { add(.tracking, value: $0.uppercased(), range: $1) }
        match(trackingContextPattern, in: source, range: full, group: 1) { add(.tracking, value: $0.uppercased(), range: $1) }
        match(codeContextPattern, in: source, range: full, group: 1) { value, range in
            guard isPlausibleCode(value) else { return }
            add(.code, value: value, range: range)
        }
        match(codeTrailingContextPattern, in: source, range: full, group: 1) { value, range in
            guard isPlausibleCode(value) else { return }
            add(.code, value: value, range: range)
        }
        addBareCodes(in: source, full: full, add: add)

        // 特殊类型按出现顺序排在前面，再拆剩下的词
        items.sort { $0.sourceRange.location < $1.sourceRange.location }
        // 不要再把 used 以 inout 传进去：add/occupy 已捕获并修改 used。
        // 若同时 inout 传入，Swift 独占访问检查会在分词时 abort。
        addWords(in: source, full: full, add: add)

        if items.count > maxFragments {
            items = Array(items.prefix(maxFragments))
        }
        return items
    }

    private static let maxFragments = 250

    // MARK: 系统检测器（邮箱、网址、电话）

    private static func detectLinksAndPhones(
        in source: NSString,
        range: NSRange,
        add: (ExplosionFragment.Kind, String, NSRange) -> Void
    ) {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue | NSTextCheckingResult.CheckingType.phoneNumber.rawValue) else {
            return
        }
        detector.enumerateMatches(in: source as String, options: [], range: range) { result, _, _ in
            guard let result else { return }
            if result.resultType.contains(.link), let url = result.url {
                if url.scheme?.lowercased() == "mailto" {
                    let email = url.absoluteString.replacingOccurrences(of: "mailto:", with: "", options: .caseInsensitive)
                    add(.email, email, result.range)
                } else if url.scheme?.lowercased() == "tel" {
                    add(.phone, source.substring(with: result.range), result.range)
                } else {
                    add(.url, url.absoluteString, result.range)
                }
            } else if result.resultType.contains(.phoneNumber) {
                let raw = result.phoneNumber ?? source.substring(with: result.range)
                add(.phone, raw, result.range)
            }
        }
        match(emailPattern, in: source, range: range) { add(.email, $0, $1) }
        match(urlPattern, in: source, range: range) { add(.url, $0, $1) }
    }

    // MARK: 验证码（无上下文时更保守）

    private static func addBareCodes(
        in source: NSString,
        full: NSRange,
        add: (ExplosionFragment.Kind, String, NSRange) -> Void
    ) {
        let trimmed = (source as String).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^[0-9A-Za-z]{4,8}$"#, options: .regularExpression) != nil,
           isPlausibleCode(trimmed),
           !isYearLike(trimmed) {
            add(.code, trimmed, full)
            return
        }

        // 无关键词时只收独立的 6 位数字，避免把年份、门牌等收进来
        match(#"(?<![0-9])(\d{6})(?![0-9])"#, in: source, range: full, group: 1) { value, range in
            guard isPlausibleCode(value), !isYearLike(value) else { return }
            add(.code, value, range)
        }
    }

    private static func isPlausibleCode(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...8).contains(trimmed.count) else { return false }
        guard trimmed.range(of: #"^[0-9A-Za-z]+$"#, options: .regularExpression) != nil else { return false }
        // 至少有一位数字，避免把 Hello、Apple 一类单词当成验证码
        return trimmed.contains(where: { $0.isNumber })
    }

    // MARK: 词语（中文按字，英文按词，数字可带单位，标点单独成块）

    private static func addWords(
        in source: NSString,
        full: NSRange,
        add: (ExplosionFragment.Kind, String, NSRange) -> Void
    ) {
        addLexicalTokens(in: source, full: full, add: add)
    }

    private static let chineseUnits: [String] = [
        "千克", "公斤", "毫升", "毫克", "毫米", "厘米",
        "克", "斤", "两", "升", "米", "个", "杯", "份", "盒", "袋", "罐"
    ]

    private static func addLexicalTokens(
        in source: NSString,
        full: NSRange,
        add: (ExplosionFragment.Kind, String, NSRange) -> Void
    ) {
        let string = source as String
        guard let limit = Range(full, in: string) else { return }
        var index = limit.lowerBound
        while index < limit.upperBound {
            let character = string[index]
            if character.isWhitespace || character.isNewline {
                index = string.index(after: index)
                continue
            }
            let end = tokenEnd(in: string, from: index, to: limit.upperBound)
            guard end > index else {
                index = string.index(after: index)
                continue
            }
            let value = String(string[index..<end])
            let range = NSRange(index..<end, in: string)
            add(.word, value, range)
            index = end
        }
    }

    private static func tokenEnd(in string: String, from start: String.Index, to limit: String.Index) -> String.Index {
        let character = string[start]
        if character.isNumber {
            return numberTokenEnd(in: string, from: start, to: limit)
        }
        if isASCIILetter(character) {
            return latinWordEnd(in: string, from: start, to: limit)
        }
        // 汉字、假名等各成一块；标点和其他符号也各成一块
        return string.index(after: start)
    }

    private static func numberTokenEnd(in string: String, from start: String.Index, to limit: String.Index) -> String.Index {
        var index = string.index(after: start)
        while index < limit, string[index].isNumber {
            index = string.index(after: index)
        }
        if index < limit, string[index] == "." {
            let next = string.index(after: index)
            if next < limit, string[next].isNumber {
                index = next
                while index < limit, string[index].isNumber {
                    index = string.index(after: index)
                }
            }
        }
        var unitStart = index
        if unitStart < limit, string[unitStart] == " " {
            let afterSpace = string.index(after: unitStart)
            if afterSpace < limit, isLatinUnitCharacter(string[afterSpace]) || startsChineseUnit(string, from: afterSpace, to: limit) {
                unitStart = afterSpace
            }
        }
        if unitStart < limit, isLatinUnitCharacter(string[unitStart]) {
            var unit = unitStart
            while unit < limit, isLatinUnitCharacter(string[unit]) {
                unit = string.index(after: unit)
            }
            return unit
        }
        if let unitEnd = chineseUnitEnd(in: string, from: unitStart, to: limit) {
            return unitEnd
        }
        return index
    }

    private static func latinWordEnd(in string: String, from start: String.Index, to limit: String.Index) -> String.Index {
        var index = string.index(after: start)
        while index < limit {
            let character = string[index]
            if isASCIILetter(character) {
                index = string.index(after: index)
                continue
            }
            if character == "'" || character == "\u{2019}" || character == "-" {
                let next = string.index(after: index)
                if next < limit, isASCIILetter(string[next]) {
                    index = next
                    continue
                }
            }
            break
        }
        return index
    }

    private static func isASCIILetter(_ character: Character) -> Bool {
        character.isASCII && character.isLetter
    }

    private static func isLatinUnitCharacter(_ character: Character) -> Bool {
        if character == "%" || character == "µ" || character == "μ" { return true }
        return isASCIILetter(character)
    }

    private static func startsChineseUnit(_ string: String, from start: String.Index, to limit: String.Index) -> Bool {
        chineseUnitEnd(in: string, from: start, to: limit) != nil
    }

    private static func chineseUnitEnd(in string: String, from start: String.Index, to limit: String.Index) -> String.Index? {
        let rest = string[start..<limit]
        for unit in chineseUnits {
            if rest.hasPrefix(unit) {
                return string.index(start, offsetBy: unit.count, limitedBy: limit) ?? limit
            }
        }
        return nil
    }

        private static func isYearLike(_ value: String) -> Bool {
        if value.range(of: #"^(19|20)\d{2}$"#, options: .regularExpression) != nil { return true }
        // 202401 这类年月，不当成验证码
        return value.range(of: #"^(19|20)\d{2}(?:0[1-9]|1[0-2])$"#, options: .regularExpression) != nil
    }

    // MARK: 正则

    /// 国内手机，可带 +86 / 86 / 分隔
    private static let phoneMobilePattern = #"(?<![0-9])(?:\+?86|0086)?[\s-]*1[3-9]\d[\s-]?\d{4}[\s-]?\d{4}(?![0-9])"#
    /// 国内区号座机，如 010-88886666、(0755)1234567
    private static let phoneLandlinePattern = #"(?<![0-9])(?:\(0\d{2,3}\)[\s-]?|0\d{2,3}[\s-]?)\d{7,8}(?![0-9])"#
    private static let phone400Pattern = #"(?<![0-9])[48]00[\s-]?\d{3}[\s-]?\d{4}(?![0-9])"#
    private static let emailPattern = #"(?i)(?<![A-Z0-9._%+-])[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}(?![A-Z0-9._%+-])"#
    private static let urlPattern = #"(?i)(?<![A-Z0-9])(?:https?://|www\.)[^\s<>\"'，。；、]+"#
    private static let idCardPattern = #"(?<![0-9])[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[0-9Xx](?![0-9A-Za-z])"#
    private static let trackingPrefixedPattern = #"(?i)(?<![A-Z0-9])(?:SF|JD|YTO|YT|ZTO|STO|YUNDA|YD|EMS|UC|DB|JT|HTKY|BEST)[\s-]?\d{10,18}(?![A-Z0-9])"#
    private static let trackingContextPattern = #"(?:快递单号|运单号|物流单号|快递号)[^\n0-9A-Za-z]{0,8}([A-Z0-9]{8,20})"#
    private static let codeContextPattern = #"(?i)(?:验证码|校验码|动态码|短信码|确认码|安全码|验证代码|校验代码|verification code|auth code|\botp\b|\bpin\b|\bcode\b)[^\n0-9A-Za-z]{0,12}([0-9A-Za-z]{4,8})"#
    private static let codeTrailingContextPattern = #"([0-9A-Za-z]{4,8})[^\n0-9A-Za-z]{0,8}(?:是您的)?(?:验证码|校验码|动态码)"#

    private static func match(
        _ pattern: String,
        in source: NSString,
        range: NSRange,
        group: Int = 0,
        body: (String, NSRange) -> Void
    ) {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
        regex.enumerateMatches(in: source as String, options: [], range: range) { result, _, _ in
            guard let result, result.numberOfRanges > group else { return }
            let capture = result.range(at: group)
            guard capture.location != NSNotFound, capture.length > 0 else { return }
            body(source.substring(with: capture), capture)
        }
    }

    private static func compact(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // 去掉结尾常见中文标点，避免网址把句号带上
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "，。；、.,;:）)】]>"))
    }

    private static func normalize(_ value: String, kind: ExplosionFragment.Kind) -> String {
        switch kind {
        case .phone, .idCard, .tracking, .code:
            return value.uppercased().filter { $0.isNumber || $0.isLetter || $0 == "+" }
        case .email:
            return value.lowercased()
        case .url:
            return value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        case .word:
            return value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    /// 18 位身份证校验位，减少误伤
    private static func isValidChineseID(_ value: String) -> Bool {
        let compact = value.filter { $0.isNumber || $0 == "X" || $0 == "x" }.uppercased()
        guard compact.count == 18 else { return false }
        let weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        let codes = Array("10X98765432")
        var sum = 0
        for (idx, weight) in weights.enumerated() {
            guard let digit = compact[compact.index(compact.startIndex, offsetBy: idx)].wholeNumberValue else {
                return false
            }
            sum += digit * weight
        }
        return codes[sum % 11] == compact.last
    }
}
