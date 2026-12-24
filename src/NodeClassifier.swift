import Foundation

enum NodeClassifier {
    private static let junkKeywords = [
        "剩余", "流量", "到期", "过期", "套餐", "官网", "网址", "公告", "群", "客服",
        "通知", "失联", "重置", "续费", "邀请", "返利", "说明", "地址", "更新", "建议",
        "维护", "版本", "订阅", "教程", "频道", "tg", "telegram", "email", "到期时间",
        "余额", "官网：", "官网:", "防失联"
    ]

    private static let lowPriorityKeywords = [
        "测试", "备用", "直连", "教育", "试用", "低倍", "倍率", "下载", "0.1x", "0.2x"
    ]

    private static let metaGroupNames: Set<String> = [
        "DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE", "GLOBAL",
        Constants.openAIGroupName, Constants.openAIAutoGroupName,
        Constants.geminiGroupName, Constants.geminiAutoGroupName,
        "自动选择", "故障转移", "负载均衡"
    ]

    /// Determine primary exit region code while ignoring transit tags like "|HK-BGP" or "|JP-高速BGP".
    static func classify(_ rawName: String) -> ProxyNodeInfo {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = name.lowercased()

        // Strip trailing transit description after "|" or "｜" when classifying destination country.
        let primaryPart: String = {
            if let idx = name.firstIndex(where: { $0 == "|" || $0 == "｜" }) {
                let left = String(name[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty { return left }
            }
            return name
        }()
        let pLower = primaryPart.lowercased()

        let isJunk = junkKeywords.contains { kw in lower.contains(kw) }
        // Keep "伊朗用户用" out of primary priority (wait: its exit may actually be DE/AE, still de-prioritize!)
        let isLowPriority = lowPriorityKeywords.contains { kw in lower.contains(kw) } || lower.contains("伊朗用户")

        if isJunk || metaGroupNames.contains(name) {
            return ProxyNodeInfo(name: name, regionCode: "INFO", isSupportedStatic: false, isLowPriority: true)
        }

        // Check Taiwan BEFORE generic China emoji (since some airports label Taiwan as "🇨🇳台湾高速 |HK-BGP"!)
        if matchesRegion(primaryPart, pLower, tokens: ["🇹🇼", "台湾", "台灣", "taiwan", "taipei", "tw", "tpe"]) {
            return ProxyNodeInfo(name: name, regionCode: "TW", isSupportedStatic: true, isLowPriority: isLowPriority)
        }

        // Unsupported OpenAI exit regions on primary exit segment
        if matchesRegion(primaryPart, pLower, tokens: ["🇭🇰", "香港", "hong kong", "hongkong", "hk", "hkg"]) {
            return ProxyNodeInfo(name: name, regionCode: "HK", isSupportedStatic: false, isLowPriority: true)
        }
        if matchesRegion(primaryPart, pLower, tokens: ["🇲🇴", "澳门", "澳門", "macau", "macao", "mo", "mfm"]) {
            return ProxyNodeInfo(name: name, regionCode: "MO", isSupportedStatic: false, isLowPriority: true)
        }
        if matchesRegion(primaryPart, pLower, tokens: ["中国", "内地", "大陆", "国内", "回国", "广州", "上海", "北京", "深圳", "杭州", "成都", "武汉", "南京", "china", "cn"]) {
            return ProxyNodeInfo(name: name, regionCode: "CN", isSupportedStatic: false, isLowPriority: true)
        }
        if primaryPart.contains("🇨🇳") {
            // Contains CN flag without Taiwan
            return ProxyNodeInfo(name: name, regionCode: "CN", isSupportedStatic: false, isLowPriority: true)
        }
        if matchesRegion(primaryPart, pLower, tokens: ["🇷🇺", "俄罗斯", "俄国", "russia", "moscow", "ru"]) {
            return ProxyNodeInfo(name: name, regionCode: "RU", isSupportedStatic: false, isLowPriority: true)
        }
        if matchesRegion(primaryPart, pLower, tokens: ["🇧🇾", "白俄", "belarus", "by"]) {
            return ProxyNodeInfo(name: name, regionCode: "BY", isSupportedStatic: false, isLowPriority: true)
        }
        if matchesRegion(primaryPart, pLower, tokens: ["🇰🇵", "朝鲜", "北韩", "north korea", "kp"]) {
            return ProxyNodeInfo(name: name, regionCode: "KP", isSupportedStatic: false, isLowPriority: true)
        }
        if matchesRegion(primaryPart, pLower, tokens: ["🇨🇺", "古巴", "cuba", "cu"]) {
            return ProxyNodeInfo(name: name, regionCode: "CU", isSupportedStatic: false, isLowPriority: true)
        }
        if matchesRegion(primaryPart, pLower, tokens: ["🇸🇾", "叙利亚", "syria", "sy"]) {
            return ProxyNodeInfo(name: name, regionCode: "SY", isSupportedStatic: false, isLowPriority: true)
        }
        if matchesRegion(primaryPart, pLower, tokens: ["🇻🇪", "委内瑞拉", "venezuela", "ve"]) {
            return ProxyNodeInfo(name: name, regionCode: "VE", isSupportedStatic: false, isLowPriority: true)
        }
        // Only treat "伊朗" as unsupported exit if NOT labeled "伊朗用户用" (e.g. Germany/UAE for Iran users)
        if !lower.contains("伊朗用户") && matchesRegion(primaryPart, pLower, tokens: ["🇮🇷", "伊朗", "iran", "ir"]) {
            return ProxyNodeInfo(name: name, regionCode: "IR", isSupportedStatic: false, isLowPriority: true)
        }

        // Known supported OpenAI regions
        let supportedMap: [(String, [String])] = [
            ("JP", ["🇯🇵", "日本", "东京", "大阪", "japan", "tokyo", "osaka", "jp", "nrt", "kix", "hnd"]),
            ("US", ["🇺🇸", "美国", "美國", "洛杉矶", "圣何塞", "西雅图", "纽约", "芝加哥", "达拉斯", "硅谷", "美西", "美东", "united states", "usa", "us", "lax", "sjc", "sea", "nyc", "mia", "ord"]),
            ("SG", ["🇸🇬", "新加坡", "狮城", "singapore", "sg", "sin"]),
            ("KR", ["🇰🇷", "韩国", "韓國", "首尔", "korea", "seoul", "kr", "icn"]),
            ("GB", ["🇬🇧", "英国", "英國", "伦敦", "uk", "gb", "britain", "london", "lhr"]),
            ("DE", ["🇩🇪", "德国", "德國", "法兰克福", "germany", "frankfurt", "de", "fra"]),
            ("FR", ["🇫🇷", "法国", "法國", "巴黎", "france", "paris", "fr", "cdg"]),
            ("NL", ["🇳🇱", "荷兰", "荷蘭", "阿姆斯特丹", "netherlands", "amsterdam", "nl", "ams"]),
            ("IT", ["🇮🇹", "意大利", "米兰", "italy", "milan", "it"]),
            ("ES", ["🇪🇸", "西班牙", "马德里", "spain", "madrid", "es"]),
            ("SE", ["🇸🇪", "瑞典", "斯德哥尔摩", "sweden", "stockholm", "se"]),
            ("PL", ["🇵🇱", "波兰", "华沙", "poland", "warsaw", "pl"]),
            ("BG", ["🇧🇬", "保加利亚", "bulgaria", "bg"]),
            ("LV", ["🇱🇻", "拉脱维亚", "latvia", "lv"]),
            ("LT", ["🇱🇹", "立陶宛", "lithuania", "lt"]),
            ("CH", ["🇨🇭", "瑞士", "苏黎世", "switzerland", "ch"]),
            ("CA", ["🇨🇦", "加拿大", "多伦多", "温哥华", "canada", "toronto", "ca"]),
            ("AU", ["🇦🇺", "澳大利亚", "澳洲", "悉尼", "australia", "sydney", "au"]),
            ("AE", ["🇦🇪", "阿联酋", "迪拜", "uae", "dubai", "ae"]),
            ("IN", ["🇮🇳", "印度", "孟买", "india", "mumbai", "in"]),
            ("MY", ["🇲🇾", "马来西亚", "大马", "malaysia", "my"]),
            ("TH", ["🇹🇭", "泰国", "曼谷", "thailand", "th"]),
            ("VN", ["🇻🇳", "越南", "vietnam", "vn"]),
            ("PH", ["🇵🇭", "菲律宾", "philippines", "ph"]),
        ]

        for (code, tokens) in supportedMap {
            if matchesRegion(primaryPart, pLower, tokens: tokens) {
                return ProxyNodeInfo(name: name, regionCode: code, isSupportedStatic: true, isLowPriority: isLowPriority)
            }
        }

        // Unknown region: keep eligible (will be verified via cdn-cgi/trace), mark low priority
        return ProxyNodeInfo(name: name, regionCode: "OTHER", isSupportedStatic: true, isLowPriority: true)
    }

    private static let euCodes: Set<String> = ["GB", "DE", "FR", "NL", "IT", "ES", "SE", "PL", "BG", "LV", "LT", "CH"]

    static func matchesPreference(_ node: ProxyNodeInfo, pref: RegionPreference) -> Bool {
        guard node.isSupportedStatic else { return false }
        switch pref {
        case .auto, .all:
            return true
        case .jp: return node.regionCode == "JP"
        case .us: return node.regionCode == "US"
        case .sg: return node.regionCode == "SG"
        case .tw: return node.regionCode == "TW"
        case .eu: return euCodes.contains(node.regionCode)
        }
    }

    static func countryDisplayName(_ code: String) -> String {
        switch code.uppercased() {
        case "JP": return "🇯🇵 日本"
        case "US": return "🇺🇸 美国"
        case "SG": return "🇸🇬 新加坡"
        case "TW": return "🇨🇳 台湾"
        case "KR": return "🇰🇷 韩国"
        case "GB", "UK": return "🇬🇧 英国"
        case "DE": return "🇩🇪 德国"
        case "FR": return "🇫🇷 法国"
        case "NL": return "🇳🇱 荷兰"
        case "IT": return "🇮🇹 意大利"
        case "ES": return "🇪🇸 西班牙"
        case "SE": return "🇸🇪 瑞典"
        case "PL": return "🇵🇱 波兰"
        case "BG": return "🇧🇬 保加利亚"
        case "LV": return "🇱🇻 拉脱维亚"
        case "LT": return "🇱🇹 立陶宛"
        case "CH": return "🇨🇭 瑞士"
        case "CA": return "🇨🇦 加拿大"
        case "AU": return "🇦🇺 澳大利亚"
        case "AE": return "🇦🇪 阿联酋"
        case "HK": return "🇭🇰 香港 (不支持)"
        case "MO": return "🇲🇴 澳门 (不支持)"
        case "CN": return "🇨🇳 中国内地 (不支持)"
        case "RU": return "🇷🇺 俄罗斯 (不支持)"
        case "IR": return "🇮🇷 伊朗 (不支持)"
        default: return code.isEmpty ? "未知" : code
        }
    }

    static func regionScoreBonus(_ code: String) -> Int {
        switch code.uppercased() {
        case "JP": return 0
        case "SG": return 15
        case "TW": return 15
        case "US": return 25
        case "KR": return 25
        case "GB", "DE", "NL", "FR": return 55
        default: return 80
        }
    }

    private static func matchesRegion(_ original: String, _ lower: String, tokens: [String]) -> Bool {
        for tok in tokens {
            if tok.unicodeScalars.contains(where: { $0.value > 127 }) {
                if original.contains(tok) || lower.contains(tok) {
                    return true
                }
            } else {
                let pattern = "(?<![a-z])" + NSRegularExpression.escapedPattern(for: tok) + "(?![a-z])"
                if let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    let range = NSRange(lower.startIndex..<lower.endIndex, in: lower)
                    if re.firstMatch(in: lower, options: [], range: range) != nil {
                        return true
                    }
                }
            }
        }
        return false
    }
}
