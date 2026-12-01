import SwiftUI

/// Small, fast colouring of code blocks (comments, strings, numbers, keywords) — one regex pass.
enum CodeHighlighter {
    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 300
        return c
    }()
    private final class Box { let value: AttributedString; init(_ v: AttributedString) { value = v } }

    private static let keywords: Set<String> = Set("""
    and break do else elseif end false for function if in local nil not or repeat return then true until while continue export type
    let var const func class struct enum protocol extension import from as async await throw throws try catch finally switch case
    default guard where self Self super init static private public internal final override new this null undefined typeof instanceof
    def lambda pass raise with yield None True False elif except is del global nonlocal interface implements extends package void int
    float double bool string char long fn impl match mod mut pub ref use trait unsafe go defer chan map range select
    echo fi done esac
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let slash = regex(#"//[^\n]*|/\*[\s\S]*?\*/"#)
    private static let hash = regex(#"(?<![\w$])#[^\n]*"#)
    private static let lua = regex(#"--\[\[[\s\S]*?\]\]|--[^\n]*"#)

    private static func regex(_ comment: String) -> NSRegularExpression {
        let strings = #""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`"#
        return try! NSRegularExpression(pattern: "(\(comment))|(\(strings))|(\\b\\d[\\w.]*\\b)|([A-Za-z_]\\w*)(?=\\s*\\()|([A-Za-z_]\\w*)")
    }

    static func highlight(_ code: String, language: String) -> AttributedString {
        let lang = language.lowercased()
        guard code.utf16.count < 12_000, !["", "text", "txt", "plain", "diff", "markdown", "md"].contains(lang) else { return AttributedString(code) }
        let key = "\(lang)\u{1}\(code)" as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        let re = switch lang {
        case "lua", "luau", "sql", "haskell": lua
        case "python", "py", "bash", "sh", "zsh", "shell", "yaml", "yml", "toml", "ruby", "rb", "console": hash
        default: slash
        }
        let ns = code as NSString
        var out = AttributedString()
        var end = 0
        func append(_ range: NSRange, _ color: Color?) {
            var part = AttributedString(ns.substring(with: range))
            if let color { part.foregroundColor = color }
            out += part
        }
        for m in re.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            let color: Color? = if m.range(at: 1).location != NSNotFound { Color(white: 0.5) }
            else if m.range(at: 2).location != NSNotFound { Color(red: 0.6, green: 0.79, blue: 0.5) }
            else if m.range(at: 3).location != NSNotFound { Color(red: 0.85, green: 0.63, blue: 0.43) }
            else if keywords.contains(ns.substring(with: m.range)) { Color(red: 0.78, green: 0.53, blue: 0.87) }
            else if m.range(at: 4).location != NSNotFound { Color(red: 0.42, green: 0.69, blue: 0.94) }
            else { nil }
            guard let color else { continue }
            if m.range.location > end { append(NSRange(location: end, length: m.range.location - end), nil) }
            append(m.range, color)
            end = NSMaxRange(m.range)
        }
        if end < ns.length { append(NSRange(location: end, length: ns.length - end), nil) }
        cache.setObject(Box(out), forKey: key)
        return out
    }
}
