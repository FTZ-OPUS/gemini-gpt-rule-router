import Foundation
import AppKit

enum Constants {
    static let appName = "GPT分流助手"
    static let bundleId = "local.gpt-router.helper"
    static let openAIGroupName = "🤖 OpenAI 专线"
    static let openAIAutoGroupName = "🤖 OpenAI 自动优选"
    static let geminiGroupName = "✨ Gemini 专线"
    static let geminiAutoGroupName = "✨ Gemini 自动优选"
    static let scriptStartMarker = "/* === GPT-ROUTER-START === */"
    static let scriptEndMarker = "/* === GPT-ROUTER-END === */"
    static let probeURL = "https://chatgpt.com/cdn-cgi/trace"
    static let googleProbeURL = "https://www.google.com/generate_204"
    static let blackmatrix7URL = "https://raw.githubusercontent.com/blackmatrix7/ios_rule_script/master/rule/Clash/OpenAI/OpenAI.yaml"
    static let metacubexURL = "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/openai.yaml"
    static let blackmatrix7GeminiURL = "https://raw.githubusercontent.com/blackmatrix7/ios_rule_script/master/rule/Clash/Gemini/Gemini.yaml"
    static let metacubexGeminiURL = "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/google-gemini.yaml"
    static let tailscaleExcludeAddresses = ["100.64.0.0/10", "fd7a:115c:a1e0::/48"]
    static let unsupportedCountryCodes: Set<String> = ["HK", "MO", "CN", "RU", "BY", "IR", "KP", "CU", "SY", "VE"]
    static let defaultTimeoutMs = 3500
}

struct RuleSource: Codable, Equatable, Identifiable {
    var id: String { name }
    let name: String
    let url: String
    let repo: String
    let count: Int
}

struct RuleBundle: Codable, Equatable {
    var schemaVersion: Int
    var updatedAt: String
    var sources: [RuleSource]
    var rules: [String]
    var geminiRules: [String]?
    var dnsDomains: [String]
    var geminiDnsDomains: [String]?
    var includeGeositeOpenAI: Bool
    var includeGeositeGemini: Bool?
}

enum RegionPreference: String, CaseIterable, Identifiable, Codable {
    case auto = "AUTO"
    case jp = "JP"
    case us = "US"
    case sg = "SG"
    case tw = "TW"
    case eu = "EU"
    case all = "ALL"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "自动最优"
        case .jp: return "🇯🇵 日本"
        case .us: return "🇺🇸 美国"
        case .sg: return "🇸🇬 新加坡"
        case .tw: return "🇨🇳 台湾"
        case .eu: return "🇪🇺 欧洲"
        case .all: return "全部支持区"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: return "自动"
        case .jp: return "日本"
        case .us: return "美国"
        case .sg: return "新加坡"
        case .tw: return "台湾"
        case .eu: return "欧洲"
        case .all: return "全部"
        }
    }
}

struct ProxyNodeInfo: Identifiable, Equatable, Hashable {
    var id: String { name }
    let name: String
    let regionCode: String // "JP", "US", "SG", "TW", "GB", "DE", "FR", "NL", "SE", "PL", "IT", "ES", "AE", "OTHER", "HK", etc.
    let isSupportedStatic: Bool
    let isLowPriority: Bool
    var delayMs: Int?
    var verifiedExitLoc: String?
    var verifiedColo: String?
    var verifiedIP: String?
}

struct ExitTrace: Equatable, Codable {
    var ip: String
    var loc: String
    var colo: String
    var warp: String
    var httpVersion: String
    var latencyMs: Int

    var isOpenAISupported: Bool {
        !loc.isEmpty && !Constants.unsupportedCountryCodes.contains(loc.uppercased())
    }
}

enum CheckStatus: Equatable {
    case idle
    case running
    case passed
    case warning
    case failed
}

struct CheckItem: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    var status: CheckStatus
    var detail: String
    var latencyMs: Int?
}

struct UserSettings: Codable, Equatable {
    var preferredRegion: String = RegionPreference.auto.rawValue
    var lockedNode: String = ""
    var previousMode: String = ""
    var autoLockOnEnable: Bool = true
    var closeStaleConnections: Bool = true
    var customChatGPTPath: String = ""
    var enableSafeTUN: Bool = true
}

struct DiscoveredApp: Equatable {
    let path: String
    let bundleId: String
    let executable: String
    let source: String
}

enum ChatGPTLocator {
    static let knownBundleIDs = [
        "com.openai.codex",
        "com.openai.chat",
        "com.openai.chatgpt",
        "com.openai.desktop",
        "com.openai.atlas",
    ]

    static let candidateBundleNames = [
        "ChatGPT.app",
        "ChatGPT Atlas.app",
        "Codex.app",
    ]

    static func findAll(customPath: String = "") -> [DiscoveredApp] {
        var found: [DiscoveredApp] = []
        var seenPaths = Set<String>()
        let fm = FileManager.default

        func addIfValid(_ rawPath: String, source: String) {
            let clean = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            guard !clean.isEmpty, clean.hasSuffix(".app"), !seenPaths.contains(clean) else { return }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: clean, isDirectory: &isDir), isDir.boolValue else { return }
            let infoURL = URL(fileURLWithPath: clean).appendingPathComponent("Contents/Info.plist")
            let info = NSDictionary(contentsOf: infoURL)
            let bid = (info?["CFBundleIdentifier"] as? String) ?? ""
            let exec = (info?["CFBundleExecutable"] as? String) ?? ""
            seenPaths.insert(clean)
            found.append(DiscoveredApp(path: clean, bundleId: bid, executable: exec, source: source))
        }

        // Layer 1: User-selected manual path
        if !customPath.isEmpty {
            addIfValid(customPath, source: "手动指定")
        }

        // Layer 2: Currently running OpenAI / ChatGPT / Codex processes (works even if renamed or on external drive!)
        for app in NSWorkspace.shared.runningApplications {
            let bid = (app.bundleIdentifier ?? "").lowercased()
            let name = (app.localizedName ?? "").lowercased()
            let isMatch = knownBundleIDs.contains(bid)
                || bid.hasPrefix("com.openai.")
                || name == "chatgpt"
                || name == "codex"
            if isMatch, let url = app.bundleURL {
                addIfValid(url.path, source: "运行中进程")
            }
        }

        // Layer 3: macOS LaunchServices registry by Bundle Identifier (zero permissions, instant, finds anywhere!)
        for bid in knownBundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                addIfValid(url.path, source: "LaunchServices (\(bid))")
            }
        }

        // Layer 4: Common folders + 1-level subfolders (handles Downloads/Documents/custom folders & unlaunched apps)
        let home = fm.homeDirectoryForCurrentUser.path
        let roots = [
            "/Applications",
            "\(home)/Applications",
            "\(home)/Desktop",
            "\(home)/Downloads",
            "\(home)/Documents",
        ]
        for root in roots {
            for bname in candidateBundleNames {
                addIfValid("\(root)/\(bname)", source: "常见目录")
            }
            if let children = try? fm.contentsOfDirectory(atPath: root) {
                for child in children where !child.hasPrefix(".") {
                    let childPath = "\(root)/\(child)"
                    if child.hasSuffix(".app") {
                        let infoURL = URL(fileURLWithPath: childPath).appendingPathComponent("Contents/Info.plist")
                        if let info = NSDictionary(contentsOf: infoURL),
                           let bid = info["CFBundleIdentifier"] as? String,
                           bid.lowercased().hasPrefix("com.openai.") {
                            addIfValid(childPath, source: "目录扫描")
                        }
                    } else {
                        for bname in candidateBundleNames {
                            addIfValid("\(childPath)/\(bname)", source: "子目录扫描")
                        }
                    }
                }
            }
        }

        // Layer 5: Spotlight (mdfind) fallback for deeply nested folders or other volumes
        if found.isEmpty {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
            proc.arguments = ["kMDItemCFBundleIdentifier == 'com.openai.codex' || kMDItemCFBundleIdentifier == 'com.openai.chat' || kMDItemCFBundleIdentifier == 'com.openai.chatgpt' || kMDItemCFBundleIdentifier == 'com.openai.atlas'"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = Pipe()
            if (try? proc.run()) != nil {
                proc.waitUntilExit()
                let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                for line in out.components(separatedBy: .newlines) {
                    let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { addIfValid(t, source: "Spotlight") }
                }
            }
        }

        return found
    }

    static func dynamicProcessRules(for apps: [DiscoveredApp]) -> [String] {
        var extra: [String] = []
        for app in apps {
            let bundleName = URL(fileURLWithPath: app.path).lastPathComponent
            if bundleName.lowercased() != "chatgpt.app" && !bundleName.isEmpty {
                let escaped = NSRegularExpression.escapedPattern(for: bundleName)
                extra.append("PROCESS-PATH-REGEX,(?i)\(escaped)/")
            }
            if !app.executable.isEmpty && !["ChatGPT", "Codex", "codex"].contains(app.executable) {
                extra.append("PROCESS-NAME,\(app.executable)")
            }
        }
        return extra
    }
}

struct AppPaths {
    let home: URL
    let vergeDir: URL
    let vergeProfilesDir: URL
    let vergeGlobalScript: URL
    let vergeConfigYAML: URL
    let vergeGeneratedYAML: URL
    let vergeProfilesYAML: URL
    let vergeSettingsYAML: URL
    let vergeGeoSite: URL
    let mihomoBinary: URL?
    let clashVergeApp: URL?
    let socketPath: String?
    let chatGPTAppPath: String?
    let chatGPTApps: [DiscoveredApp]
    let helperDir: URL
    let backupsDir: URL
    let initialBackupDir: URL
    let rulesCacheFile: URL
    let settingsFile: URL

    static func detect(customChatGPTPath: String = "") -> AppPaths {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let appSupport = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        let vergeDir = appSupport.appendingPathComponent("io.github.clash-verge-rev.clash-verge-rev", isDirectory: true)
        let vergeProfilesDir = vergeDir.appendingPathComponent("profiles", isDirectory: true)
        let helperDir = appSupport.appendingPathComponent("GPTRouterHelper", isDirectory: true)
        let backupsDir = helperDir.appendingPathComponent("backups", isDirectory: true)
        let initialBackupDir = backupsDir.appendingPathComponent("initial_original", isDirectory: true)

        let vergeAppCandidates = [
            "/Applications/Clash Verge.app",
            home.appendingPathComponent("Applications/Clash Verge.app").path,
            home.appendingPathComponent("Desktop/Clash Verge.app").path,
        ]
        let clashVergeApp = vergeAppCandidates.first { fm.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }

        let mihomoCandidates: [String] = [
            clashVergeApp.map { $0.appendingPathComponent("Contents/MacOS/verge-mihomo").path },
            clashVergeApp.map { $0.appendingPathComponent("Contents/MacOS/clash-meta").path },
            "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo",
        ].compactMap { $0 }
        let mihomoBinary = mihomoCandidates.first { fm.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }

        var socketCandidates: [String] = [
            "/var/run/clash-verge-service/users/\(getuid())/verge-mihomo.sock",
            "/tmp/verge/verge-mihomo.sock",
            "/var/tmp/verge/verge-mihomo.sock",
        ]
        let cfgYAML = vergeDir.appendingPathComponent("config.yaml")
        if let cfgText = try? String(contentsOf: cfgYAML, encoding: .utf8) {
            for line in cfgText.components(separatedBy: .newlines) {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("external-controller-unix:") {
                    let val = String(t.dropFirst("external-controller-unix:".count))
                        .trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                    if !val.isEmpty { socketCandidates.append(val) }
                }
            }
        }
        if let users = try? fm.contentsOfDirectory(atPath: "/var/run/clash-verge-service/users") {
            for u in users {
                socketCandidates.append("/var/run/clash-verge-service/users/\(u)/verge-mihomo.sock")
            }
        }
        let socketPath = socketCandidates.first { fm.fileExists(atPath: $0) }

        let discoveredApps = ChatGPTLocator.findAll(customPath: customChatGPTPath)
        let chatGPTAppPath = discoveredApps.first?.path

        return AppPaths(
            home: home,
            vergeDir: vergeDir,
            vergeProfilesDir: vergeProfilesDir,
            vergeGlobalScript: vergeProfilesDir.appendingPathComponent("Script.js"),
            vergeConfigYAML: vergeDir.appendingPathComponent("config.yaml"),
            vergeGeneratedYAML: vergeDir.appendingPathComponent("clash-verge.yaml"),
            vergeProfilesYAML: vergeDir.appendingPathComponent("profiles.yaml"),
            vergeSettingsYAML: vergeDir.appendingPathComponent("verge.yaml"),
            vergeGeoSite: vergeDir.appendingPathComponent("geosite.dat"),
            mihomoBinary: mihomoBinary,
            clashVergeApp: clashVergeApp,
            socketPath: socketPath,
            chatGPTAppPath: chatGPTAppPath,
            chatGPTApps: discoveredApps,
            helperDir: helperDir,
            backupsDir: backupsDir,
            initialBackupDir: initialBackupDir,
            rulesCacheFile: helperDir.appendingPathComponent("rules_cache.json"),
            settingsFile: helperDir.appendingPathComponent("settings.json")
        )
    }
}

struct LogEntry: Identifiable, Equatable {
    let id = UUID()
    let timestamp: String
    let level: Level
    let message: String

    enum Level {
        case info, success, warning, error
    }
}
