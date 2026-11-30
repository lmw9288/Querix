import Foundation
import AIAssistant
import TableForgeCore

enum AppThemeMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    func title(for language: AppLanguage) -> String {
        switch self {
        case .system: return language.t("跟随系统", "System")
        case .light: return language.t("浅色模式", "Light")
        case .dark: return language.t("深色模式", "Dark")
        }
    }

    private static let storageKey = "tableforge.theme_mode"

    static func loadPersisted() -> AppThemeMode {
        if let raw = UserDefaults.standard.string(forKey: storageKey),
           let parsed = AppThemeMode(rawValue: raw) {
            return parsed
        }
        return .system
    }

    static func persist(_ mode: AppThemeMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: storageKey)
    }
}

enum GridRowDensity: String, CaseIterable, Identifiable, Sendable {
    case compact
    case standard
    case comfortable

    var id: String { rawValue }

    var rowHeight: CGFloat {
        switch self {
        case .compact: return 20
        case .standard: return 24
        case .comfortable: return 30
        }
    }

    func title(for language: AppLanguage) -> String {
        switch self {
        case .compact: return language.t("紧凑 (20px)", "Compact (20px)")
        case .standard: return language.t("标准 (24px)", "Standard (24px)")
        case .comfortable: return language.t("宽松 (30px)", "Comfortable (30px)")
        }
    }

    private static let storageKey = "tableforge.grid_density"

    static func loadPersisted() -> GridRowDensity {
        if let raw = UserDefaults.standard.string(forKey: storageKey),
           let parsed = GridRowDensity(rawValue: raw) {
            return parsed
        }
        return .standard
    }

    static func persist(_ density: GridRowDensity) {
        UserDefaults.standard.set(density.rawValue, forKey: storageKey)
    }
}

enum AppLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case zhHans = "zh-Hans"
    case en = "en"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }

    private static let storageKey = "tableforge.app_language"

    static func loadPersisted() -> AppLanguage {
        if let raw = UserDefaults.standard.string(forKey: storageKey),
           let parsed = AppLanguage(rawValue: raw) {
            return parsed
        }
        return .zhHans
    }

    static func persist(_ language: AppLanguage) {
        UserDefaults.standard.set(language.rawValue, forKey: storageKey)
    }

    func t(_ zh: String, _ en: String) -> String {
        self == .zhHans ? zh : en
    }

    func localized(_ kind: DetectedCellSourceKind) -> String {
        guard self == .zhHans else { return kind.rawValue }
        switch kind {
        case .nullValue: return "空值 NULL"
        case .unixSeconds: return "Unix 时间戳 (秒)"
        case .unixMilliseconds: return "Unix 时间戳 (毫秒)"
        case .unixMicroseconds: return "Unix 时间戳 (微秒)"
        case .unixNanoseconds: return "Unix 时间戳 (纳秒)"
        case .iso8601: return "ISO 8601 日期时间"
        case .sqlDateTime: return "日期时间"
        case .jsonObject: return "JSON 对象"
        case .jsonArray: return "JSON 数组"
        case .escapedJSON: return "转义 JSON"
        case .jwt: return "JWT 令牌"
        case .base64: return "Base64 编码"
        case .hex: return "十六进制 Hex"
        case .blob: return "二进制 BLOB"
        case .url: return "URL 链接"
        case .urlEncoded: return "URL 编码"
        case .uuid: return "UUID"
        case .booleanValue: return "布尔值"
        case .integer: return "整数"
        case .decimal: return "小数"
        case .plainText: return "文本"
        }
    }

    func localizedCategory(_ category: String) -> String {
        guard self == .zhHans else { return category }
        switch category {
        case "Time": return "时间"
        case "JSON": return "JSON"
        case "Encoding": return "编码"
        case "Number": return "数值"
        case "Text": return "文本"
        case "Hash": return "哈希"
        case "Generator": return "生成"
        case "Boolean": return "布尔"
        case "JWT": return "JWT"
        case "UUID": return "UUID"
        case "Hex": return "Hex"
        default: return category
        }
    }

    func localizedTargetTitle(_ title: String) -> String {
        guard self == .zhHans else { return title }
        switch title {
        case "Current ISO 8601 (UTC)": return "当前 ISO 8601 (UTC)"
        case "Current Local DateTime": return "当前本地时间"
        case "Current Unix (s)": return "当前 Unix 秒"
        case "Current Unix (ms)": return "当前 Unix 毫秒"
        case "New UUID": return "生成新 UUID"
        case "Empty String (\"\")": return "空字符串 (\"\")"
        case "Zero (0)": return "数字 0"
        case "UTF-8 Text": return "UTF-8 文本"
        case "Hex String": return "十六进制字符串"
        case "Hex (0x...)": return "十六进制 (0x...)"
        case "Base64": return "Base64 编码"
        case "Toggle Boolean": return "布尔值取反"
        case "Integer (1 / 0)": return "整数 (1 / 0)"
        case "TRUE / FALSE": return "TRUE / FALSE"
        case "Local DateTime": return "本地日期时间"
        case "ISO 8601 (UTC)": return "ISO 8601 (UTC)"
        case "ISO 8601 (Local)": return "ISO 8601 (本地)"
        case "Date Only (YYYY-MM-DD)", "Date Only": return "仅日期 (YYYY-MM-DD)"
        case "Relative Time": return "相对时间"
        case "Unix Timestamp (s)": return "Unix 时间戳 (秒)"
        case "Unix Timestamp (ms)": return "Unix 时间戳 (毫秒)"
        case "Pretty JSON": return "格式化 JSON"
        case "Minified JSON": return "压缩 JSON"
        case "Escaped JSON String": return "转义 JSON 字符串"
        case "Unescape JSON": return "反转义 JSON"
        case "JWT Payload (Pretty JSON)": return "JWT Payload (JSON)"
        case "JWT Header + Payload": return "JWT Header + Payload"
        case "UUID (lowercase)": return "小写 UUID"
        case "UUID (UPPERCASE)": return "大写 UUID"
        case "UUID Compact (No Hyphens)": return "紧凑 UUID (无横杠)"
        case "UUID Bytes (Base64)": return "UUID 字节 (Base64)"
        case "Query Params → JSON": return "URL 参数 → JSON"
        case "URL Decode": return "URL 解码"
        case "Hex → UTF-8 Text": return "Hex → UTF-8 文本"
        case "Hex → Base64": return "Hex → Base64"
        case "Hex → Decimal": return "Hex → 十进制"
        case "Add 0x Prefix": return "添加 0x 前缀"
        case "Bare Lowercase Hex": return "纯小写 Hex"
        case "Bare Uppercase Hex": return "纯大写 Hex"
        case "Base64 Decode → UTF-8": return "Base64 解码 → UTF-8"
        case "Base64 → Pretty JSON": return "Base64 → 格式化 JSON"
        case "Base64 Decode → Hex": return "Base64 解码 → Hex"
        case "As Integer": return "转为整数"
        case "Hexadecimal (0x...)": return "十六进制 (0x...)"
        case "Binary (0b...)": return "二进制 (0b...)"
        case "Human File Size": return "文件大小格式化"
        case "Formatted Number": return "千分位数字"
        case "Boolean (true / false)": return "布尔值 (true / false)"
        case "Percentage (×100%)": return "百分比 (×100%)"
        case "Round (2 decimals)": return "四舍五入 (2位小数)"
        case "Truncate to Integer": return "取整截断"
        case "Scientific Notation": return "科学计数法"
        case "Trim Whitespace": return "去除首尾空白"
        case "Base64 Encode": return "Base64 编码"
        case "URL Encode": return "URL 编码"
        case "Hex Encode (UTF-8)": return "Hex 编码 (UTF-8)"
        default: return title
        }
    }

    func localizedMode(_ mode: AgentExecutionMode) -> String {
        guard self == .zhHans else { return mode.rawValue }
        switch mode {
        case .readOnlyExplore: return "只读探索"
        case .schemaOnly: return "仅看结构"
        }
    }

    func localizedModeSubtitle(_ mode: AgentExecutionMode) -> String {
        guard self == .zhHans else { return mode.subtitle }
        switch mode {
        case .readOnlyExplore: return "允许自动执行只读 SELECT / EXPLAIN；写操作需人工审批"
        case .schemaOnly: return "仅访问表结构与 DDL 元数据，绝不读取任何行数据"
        }
    }
}
