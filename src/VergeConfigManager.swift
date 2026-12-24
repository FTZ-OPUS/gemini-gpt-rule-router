import Foundation

enum VergeConfigError: LocalizedError {
    case missingVergeDir
    case missingGeneratedYAML
    case validationFailed(String)
    case parseFailed(String)
    case networkFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingVergeDir: return "未找到 Clash Verge Rev 配置目录，请先安装并打开一次 Clash Verge"
        case .missingGeneratedYAML: return "未找到 clash-verge.yaml（请先在 Clash Verge 中导入并激活一个订阅）"
        case .validationFailed(let msg): return "配置校验未通过，已自动中止（原配置未改动）：\n\(msg)"
        case .parseFailed(let msg): return "解析配置文件失败：\(msg)"
        case .networkFailed(let msg): return "下载 GitHub 规则失败：\(msg)"
        }
    }
}

struct VergeProfileSummary {
    var currentUID: String
    var currentName: String
}

final class VergeConfigManager {
    let paths: AppPaths

    init(paths: AppPaths = .detect()) {
        self.paths = paths
        ensureHelperDirs()
    }

    func ensureHelperDirs() {
        let fm = FileManager.default
        try? fm.createDirectory(at: paths.helperDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: paths.backupsDir, withIntermediateDirectories: true)
    }

    // MARK: - Settings & Rule Bundle

    func loadSettings() -> UserSettings {
        guard let data = try? Data(contentsOf: paths.settingsFile),
              let s = try? JSONDecoder().decode(UserSettings.self, from: data) else {
            return UserSettings()
        }
        return s
    }

    func saveSettings(_ settings: UserSettings) {
        ensureHelperDirs()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(settings) {
            try? data.write(to: paths.settingsFile, options: .atomic)
        }
    }

    func loadRuleBundle() -> RuleBundle {
        let bundled: RuleBundle? = {
            guard let url = Bundle.main.url(forResource: "bundled_rules", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let b = try? JSONDecoder().decode(RuleBundle.self, from: data),
                  !b.rules.isEmpty else { return nil }
            return b
        }()
        if let data = try? Data(contentsOf: paths.rulesCacheFile),
           let cached = try? JSONDecoder().decode(RuleBundle.self, from: data),
           !cached.rules.isEmpty {
            let minSchema = bundled?.schemaVersion ?? 1
            if cached.schemaVersion >= minSchema && !(cached.geminiRules ?? []).isEmpty {
                return cached
            }
        }
        if let bundled = bundled {
            return bundled
        }
        // Fallback minimal rule set (should never be reached because bundled_rules.json is inside the .app)
        return RuleBundle(
            schemaVersion: 2,
            updatedAt: "builtin-fallback",
            sources: [
                RuleSource(name: "blackmatrix7/ios_rule_script (OpenAI)", url: Constants.blackmatrix7URL, repo: "https://github.com/blackmatrix7/ios_rule_script", count: 0),
                RuleSource(name: "MetaCubeX/meta-rules-dat (openai)", url: Constants.metacubexURL, repo: "https://github.com/MetaCubeX/meta-rules-dat", count: 0),
                RuleSource(name: "blackmatrix7/ios_rule_script (Gemini)", url: Constants.blackmatrix7GeminiURL, repo: "https://github.com/blackmatrix7/ios_rule_script", count: 0),
                RuleSource(name: "MetaCubeX/meta-rules-dat (google-gemini)", url: Constants.metacubexGeminiURL, repo: "https://github.com/MetaCubeX/meta-rules-dat", count: 0),
            ],
            rules: [
                "PROCESS-PATH-REGEX,(?i)ChatGPT\\.app/",
                "PROCESS-PATH-REGEX,(?i)CodexCLI\\.app/",
                "PROCESS-NAME,ChatGPT",
                "PROCESS-NAME,Codex",
                "PROCESS-NAME,codex",
                "DOMAIN-SUFFIX,chatgpt.com",
                "DOMAIN-SUFFIX,openai.com",
                "DOMAIN-SUFFIX,oaistatic.com",
                "DOMAIN-SUFFIX,oaiusercontent.com",
                "DOMAIN-SUFFIX,sora.com",
                "DOMAIN-SUFFIX,chat.com",
                "DOMAIN-SUFFIX,searchgpt.com",
                "DOMAIN-SUFFIX,auth0.com",
                "DOMAIN-SUFFIX,arkoselabs.com",
                "DOMAIN-SUFFIX,livekit.cloud",
                "DOMAIN-SUFFIX,challenges.cloudflare.com",
            ],
            geminiRules: [
                "PROCESS-PATH-REGEX,(?i)Gemini\\.app/",
                "PROCESS-PATH-REGEX,(?i)Antigravity\\.app/",
                "PROCESS-NAME,Gemini",
                "PROCESS-NAME,GeminiAppLauncher",
                "PROCESS-NAME,agy",
                "DOMAIN-SUFFIX,gemini.google.com",
                "DOMAIN-SUFFIX,googleapis.com",
                "DOMAIN-SUFFIX,google.com",
                "DOMAIN-SUFFIX,gstatic.com",
                "DOMAIN-SUFFIX,googleusercontent.com",
                "DOMAIN-SUFFIX,deepmind.com",
                "DOMAIN-SUFFIX,deepmind.google",
                "DOMAIN-SUFFIX,aistudio.google.com",
                "DOMAIN-SUFFIX,antigravity.google",
            ],
            dnsDomains: ["+.openai.com", "+.chatgpt.com", "+.oaistatic.com", "+.oaiusercontent.com", "+.sora.com", "+.chat.com"],
            geminiDnsDomains: ["+.gemini.google.com", "+.googleapis.com", "+.google.com", "+.gstatic.com", "+.googleusercontent.com", "+.deepmind.com", "+.clients6.google.com"],
            includeGeositeOpenAI: true,
            includeGeositeGemini: true
        )
    }

    func updateRulesFromGitHub(proxyPort: Int?) async throws -> RuleBundle {
        let portCandidates: [Int?] = proxyPort != nil ? [proxyPort, nil] : [nil]
        var bmText: String?
        var mcText: String?
        var bmGemText: String?
        var mcGemText: String?
        var lastError: String = ""

        func fetchText(_ url: String, _ label: String, _ port: Int?) async -> String? {
            do {
                let (code, data, _) = try await ProxyHTTP.fetch(urlString: url, proxyPort: port, timeoutSeconds: 15)
                if code == 200, let t = String(data: data, encoding: .utf8), t.contains("payload:") {
                    return t
                }
                lastError = "\(label) HTTP \(code)"
            } catch {
                lastError = error.localizedDescription
            }
            return nil
        }

        for p in portCandidates {
            if bmText == nil { bmText = await fetchText(Constants.blackmatrix7URL, "blackmatrix7/OpenAI", p) }
            if mcText == nil { mcText = await fetchText(Constants.metacubexURL, "MetaCubeX/openai", p) }
            if bmGemText == nil { bmGemText = await fetchText(Constants.blackmatrix7GeminiURL, "blackmatrix7/Gemini", p) }
            if mcGemText == nil { mcGemText = await fetchText(Constants.metacubexGeminiURL, "MetaCubeX/google-gemini", p) }
            if bmText != nil && mcText != nil && bmGemText != nil && mcGemText != nil { break }
        }

        guard bmText != nil || mcText != nil || bmGemText != nil || mcGemText != nil else {
            throw VergeConfigError.networkFailed(lastError.isEmpty ? "无法连接 GitHub" : lastError)
        }

        let bmRules = bmText.map(Self.parseBlackmatrix7YAML) ?? []
        let mcRules = mcText.map(Self.parseMetaCubeXYAML) ?? []
        let bmGemRules = bmGemText.map(Self.parseBlackmatrix7YAML) ?? []
        let mcGemRules = mcGemText.map(Self.parseMetaCubeXYAML) ?? []
        let prev = loadRuleBundle()

        let mergedOAI = Self.mergeRules(bmRules: bmRules, mcRules: mcRules, fallbackRules: prev.rules)
        let mergedGem = Self.mergeGeminiRules(bmRules: bmGemRules, mcRules: mcGemRules, fallbackRules: prev.geminiRules ?? [])
        let now = ISO8601DateFormatter().string(from: Date())
        let updated = RuleBundle(
            schemaVersion: 2,
            updatedAt: now,
            sources: [
                RuleSource(name: "blackmatrix7/ios_rule_script (OpenAI)", url: Constants.blackmatrix7URL, repo: "https://github.com/blackmatrix7/ios_rule_script", count: bmRules.isEmpty ? (prev.sources.first?.count ?? 0) : bmRules.count),
                RuleSource(name: "MetaCubeX/meta-rules-dat (openai)", url: Constants.metacubexURL, repo: "https://github.com/MetaCubeX/meta-rules-dat", count: mcRules.isEmpty ? (prev.sources.dropFirst().first?.count ?? 0) : mcRules.count),
                RuleSource(name: "blackmatrix7/ios_rule_script (Gemini)", url: Constants.blackmatrix7GeminiURL, repo: "https://github.com/blackmatrix7/ios_rule_script", count: bmGemRules.isEmpty ? (prev.sources.dropFirst(2).first?.count ?? 0) : bmGemRules.count),
                RuleSource(name: "MetaCubeX/meta-rules-dat (google-gemini)", url: Constants.metacubexGeminiURL, repo: "https://github.com/MetaCubeX/meta-rules-dat", count: mcGemRules.isEmpty ? (prev.sources.dropFirst(3).first?.count ?? 0) : mcGemRules.count),
            ],
            rules: mergedOAI,
            geminiRules: mergedGem,
            dnsDomains: prev.dnsDomains,
            geminiDnsDomains: prev.geminiDnsDomains,
            includeGeositeOpenAI: true,
            includeGeositeGemini: true
        )

        ensureHelperDirs()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        let data = try enc.encode(updated)
        try data.write(to: paths.rulesCacheFile, options: .atomic)
        return updated
    }

    static func parseBlackmatrix7YAML(_ text: String) -> [String] {
        var out: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("- ") else { continue }
            var item = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if item.hasPrefix("IP-ASN,") { continue }
            if item.hasSuffix(",no-resolve") {
                item = String(item.dropLast(",no-resolve".count))
            }
            if !item.isEmpty { out.append(item) }
        }
        return out
    }

    static func parseMetaCubeXYAML(_ text: String) -> [String] {
        var out: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("- ") else { continue }
            var entry = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            entry = entry.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            if entry.isEmpty { continue }
            if entry.hasPrefix("+.") {
                out.append("DOMAIN-SUFFIX,\(entry.dropFirst(2))")
            } else {
                out.append("DOMAIN,\(entry)")
            }
        }
        return out
    }

    static func mergeRules(bmRules: [String], mcRules: [String], fallbackRules: [String]) -> [String] {
        let desktopProcess = [
            "PROCESS-PATH-REGEX,(?i)ChatGPT\\.app/",
            "PROCESS-PATH-REGEX,(?i)CodexCLI\\.app/",
            "PROCESS-PATH-REGEX,(?i)\\.codex/computer-use/",
            "PROCESS-NAME,ChatGPT",
            "PROCESS-NAME,Codex",
            "PROCESS-NAME,codex",
        ]
        let extraDomains = [
            "DOMAIN-SUFFIX,challenges.cloudflare.com",
            "DOMAIN-SUFFIX,openai.org",
            "DOMAIN-SUFFIX,chatgpt.site",
        ]
        let base = (bmRules.isEmpty && mcRules.isEmpty) ? fallbackRules : (desktopProcess + mcRules + bmRules + extraDomains)
        return pruneAndDedupeRules(base)
    }

    static func mergeGeminiRules(bmRules: [String], mcRules: [String], fallbackRules: [String]) -> [String] {
        let desktopProcess = [
            "PROCESS-PATH-REGEX,(?i)Gemini\\.app/",
            "PROCESS-PATH-REGEX,(?i)Antigravity\\.app/",
            "PROCESS-NAME,Gemini",
            "PROCESS-NAME,GeminiAppLauncher",
            "PROCESS-NAME,agy",
        ]
        let extraDomains = [
            "DOMAIN-SUFFIX,gemini.google.com",
            "DOMAIN-SUFFIX,googleapis.com",
            "DOMAIN-SUFFIX,googleapis.cn",
            "DOMAIN-SUFFIX,google.com",
            "DOMAIN-SUFFIX,gstatic.com",
            "DOMAIN-SUFFIX,googleusercontent.com",
            "DOMAIN-SUFFIX,goog",
            "DOMAIN-SUFFIX,deepmind.com",
            "DOMAIN-SUFFIX,deepmind.google",
            "DOMAIN-SUFFIX,aistudio.google.com",
            "DOMAIN-SUFFIX,antigravity.google",
            "DOMAIN-SUFFIX,antigravity.google.com",
        ]
        let base = (bmRules.isEmpty && mcRules.isEmpty) ? fallbackRules : (desktopProcess + mcRules + bmRules + extraDomains)
        return pruneAndDedupeRules(base)
    }

    static func pruneAndDedupeRules(_ base: [String]) -> [String] {
        var seen = Set<String>()
        var deduped: [String] = []
        for item in base {
            let key = item.hasPrefix("PROCESS-") ? item : item.lowercased()
            if !seen.contains(key) {
                seen.insert(key)
                deduped.append(item)
            }
        }
        let suffixes = Set(deduped.compactMap { r -> String? in
            guard r.hasPrefix("DOMAIN-SUFFIX,") else { return nil }
            return String(r.dropFirst("DOMAIN-SUFFIX,".count)).lowercased()
        })
        return deduped.filter { r in
            guard r.hasPrefix("DOMAIN,") else { return true }
            let dom = String(r.dropFirst("DOMAIN,".count)).lowercased()
            if suffixes.contains(dom) { return false }
            return !suffixes.contains { dom.hasSuffix(".\($0)") }
        }
    }

    // MARK: - Backups & Restore

    func createInitialBackupIfNeeded() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: paths.initialBackupDir.path) else { return }
        createBackup(at: paths.initialBackupDir)
    }

    func createTimestampedBackup() -> URL {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        let dir = paths.backupsDir.appendingPathComponent("backup_\(fmt.string(from: Date()))", isDirectory: true)
        createBackup(at: dir)
        pruneOldBackups(keep: 10)
        return dir
    }

    private func createBackup(at dir: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let files: [(URL, String)] = [
            (paths.vergeGlobalScript, "Script.js"),
            (paths.vergeConfigYAML, "config.yaml"),
            (paths.vergeGeneratedYAML, "clash-verge.yaml"),
            (paths.vergeProfilesYAML, "profiles.yaml"),
        ]
        for (src, name) in files {
            if fm.fileExists(atPath: src.path) {
                let dst = dir.appendingPathComponent(name)
                try? fm.removeItem(at: dst)
                try? fm.copyItem(at: src, to: dst)
            }
        }
    }

    private func pruneOldBackups(keep: Int) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: paths.backupsDir, includingPropertiesForKeys: nil) else { return }
        let stamped = items.filter { $0.lastPathComponent.hasPrefix("backup_") }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        if stamped.count > keep {
            for old in stamped.dropFirst(keep) {
                try? fm.removeItem(at: old)
            }
        }
    }

    func hasInitialBackup() -> Bool {
        FileManager.default.fileExists(atPath: paths.initialBackupDir.appendingPathComponent("clash-verge.yaml").path)
    }

    func restoreFromInitialBackup() throws {
        let fm = FileManager.default
        guard hasInitialBackup() else {
            throw VergeConfigError.parseFailed("尚未找到初始备份")
        }
        let pairs: [(String, URL)] = [
            ("Script.js", paths.vergeGlobalScript),
            ("config.yaml", paths.vergeConfigYAML),
            ("clash-verge.yaml", paths.vergeGeneratedYAML),
            ("profiles.yaml", paths.vergeProfilesYAML),
        ]
        for (name, dst) in pairs {
            let src = paths.initialBackupDir.appendingPathComponent(name)
            if fm.fileExists(atPath: src.path) {
                try fm.copyItemReplacing(src, to: dst)
            }
        }
        if let sock = paths.socketPath {
            let client = MihomoClient(socketPath: sock)
            let fallbackPayload = try? String(contentsOf: paths.vergeGeneratedYAML, encoding: .utf8)
            try? client.reloadConfig(path: paths.vergeGeneratedYAML.path, payload: fallbackPayload)
            if let mode = readMode(from: paths.vergeConfigYAML) {
                try? client.patchConfigs(["mode": mode])
            }
        }
    }

    // MARK: - Profile Inspection

    func readActiveProfile() -> VergeProfileSummary {
        guard let text = try? String(contentsOf: paths.vergeProfilesYAML, encoding: .utf8) else {
            return VergeProfileSummary(currentUID: "", currentName: "未知订阅")
        }
        let lines = text.components(separatedBy: .newlines)
        var currentUID = ""
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("current:") {
                currentUID = String(t.dropFirst("current:".count)).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                break
            }
        }
        var currentName = currentUID
        if !currentUID.isEmpty {
            var inTarget = false
            for line in lines {
                if line.hasPrefix("- uid:") {
                    let uid = String(line.dropFirst("- uid:".count)).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                    inTarget = (uid == currentUID)
                    continue
                }
                if inTarget {
                    let t = line.trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("name:") {
                        let name = String(t.dropFirst("name:".count)).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                        if !name.isEmpty && name != "null" {
                            currentName = name
                        }
                        break
                    }
                }
            }
        }
        return VergeProfileSummary(currentUID: currentUID, currentName: currentName.isEmpty ? "默认订阅" : currentName)
    }

    func readMode(from url: URL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix("mode:") {
                return String(line.dropFirst("mode:".count)).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            }
        }
        return nil
    }

    func isManagedScriptInstalled() -> Bool {
        guard let txt = try? String(contentsOf: paths.vergeGlobalScript, encoding: .utf8) else { return false }
        return txt.contains(Constants.scriptStartMarker)
    }

    // MARK: - Enable / Disable / Re-apply

    func enableRouting(bundle: RuleBundle, settings: UserSettings, lockedNode: String) throws -> (appliedRules: Int, candidateCount: Int) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.vergeDir.path) else {
            throw VergeConfigError.missingVergeDir
        }
        guard fm.fileExists(atPath: paths.vergeGeneratedYAML.path) else {
            throw VergeConfigError.missingGeneratedYAML
        }

        createInitialBackupIfNeeded()
        _ = createTimestampedBackup()

        let hasGeosite = fm.fileExists(atPath: paths.vergeGeoSite.path) && bundle.includeGeositeOpenAI
        let pref = RegionPreference(rawValue: settings.preferredRegion) ?? .auto

        // Dynamically enrich bundle rules with any non-standard/renamed ChatGPT/Codex app bundle discovered on this Mac
        let discoveredApps = ChatGPTLocator.findAll(customPath: settings.customChatGPTPath)
        let extraProcRules = ChatGPTLocator.dynamicProcessRules(for: discoveredApps)
        var effectiveBundle = bundle
        if !extraProcRules.isEmpty {
            var merged = extraProcRules + effectiveBundle.rules
            var seen = Set<String>()
            merged = merged.filter { item in
                let key = item.hasPrefix("PROCESS-") ? item : item.lowercased()
                if seen.contains(key) { return false }
                seen.insert(key)
                return true
            }
            effectiveBundle.rules = merged
        }

        // 1. Patch & validate live clash-verge.yaml FIRST (100% atomic: nothing touched on failure!)
        let originalYAML = try String(contentsOf: paths.vergeGeneratedYAML, encoding: .utf8)
        let shouldEnableTUN = settings.enableSafeTUN || isLiveTUNEnabled()
        let patched = try Self.patchClashYAML(
            originalYAML,
            bundle: effectiveBundle,
            preferredRegion: pref,
            lockedNode: lockedNode,
            includeGeosite: hasGeosite,
            targetMode: "rule",
            enableSafeTUN: shouldEnableTUN
        )
        try validateWithMihomo(yamlText: patched.yaml)

        // 2. Write Clash Verge Rev Global Extension Script (persists across subscription updates & profile switches!)
        let existingScript = (try? String(contentsOf: paths.vergeGlobalScript, encoding: .utf8)) ?? ""
        let newScript = Self.buildGlobalScript(
            existingScript: existingScript,
            bundle: effectiveBundle,
            preferredRegion: pref,
            lockedNode: lockedNode,
            includeGeosite: hasGeosite,
            enableSafeTUN: shouldEnableTUN
        )
        try writeAtomic(newScript, to: paths.vergeGlobalScript)
        try writeAtomic(patched.yaml, to: paths.vergeGeneratedYAML)

        // 3. Persist mode: rule in config.yaml, TUN in verge.yaml, and selected nodes in profiles.yaml
        updateConfigYAMLMode("rule")
        if shouldEnableTUN {
            updateVergeYAMLFlag(key: "enable_tun_mode", value: true)
            updateConfigYAMLTUN(enable: true)
        }
        let selectedTarget = lockedNode.isEmpty ? Constants.openAIAutoGroupName : lockedNode
        let selectedGeminiTarget = lockedNode.isEmpty ? Constants.geminiAutoGroupName : lockedNode
        updateProfilesYAMLSelection(group: Constants.openAIGroupName, node: selectedTarget)
        updateProfilesYAMLSelection(group: Constants.geminiGroupName, node: selectedGeminiTarget)

        // 4. Hot-reload running Mihomo kernel immediately (uses inline payload fallback for Clash Verge 2.6.0 SAFE_PATHS)
        if let sock = paths.socketPath {
            let client = MihomoClient(socketPath: sock)
            try client.reloadConfig(path: paths.vergeGeneratedYAML.path, payload: patched.yaml)
            try? client.patchConfigs(["mode": "rule"])
            try? client.selectProxy(group: Constants.openAIGroupName, node: selectedTarget)
            try? client.selectProxy(group: Constants.geminiGroupName, node: selectedGeminiTarget)
            if settings.closeStaleConnections {
                _ = client.closeMatchingConnections(hostsContaining: ["chatgpt", "openai", "oaistatic", "oaiusercontent", "codex", "gemini", "signaler-pa"])
            }
        }

        return (patched.ruleCount, patched.candidateCount)
    }

    private func isLiveTUNEnabled() -> Bool {
        guard let sock = paths.socketPath else { return false }
        let client = MihomoClient(socketPath: sock)
        guard let cfg = try? client.configs(),
              let tun = cfg["tun"] as? [String: Any] else { return false }
        return (tun["enable"] as? Bool) ?? false
    }

    func updateVergeYAMLFlag(key: String, value: Bool) {
        guard let text = try? String(contentsOf: paths.vergeSettingsYAML, encoding: .utf8) else { return }
        var lines = text.components(separatedBy: "\n")
        var found = false
        for i in lines.indices {
            if lines[i].hasPrefix("\(key):") {
                lines[i] = "\(key): \(value ? "true" : "false")"
                found = true
                break
            }
        }
        if !found { lines.append("\(key): \(value ? "true" : "false")") }
        try? writeAtomic(lines.joined(separator: "\n"), to: paths.vergeSettingsYAML)
    }

    func updateConfigYAMLTUN(enable: Bool) {
        guard let text = try? String(contentsOf: paths.vergeConfigYAML, encoding: .utf8) else { return }
        let updated = Self.ensureSafeTUNBlock(text, enable: enable)
        try? writeAtomic(updated, to: paths.vergeConfigYAML)
    }

    func disableRouting(restoreMode: String?) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.vergeDir.path) else {
            throw VergeConfigError.missingVergeDir
        }
        _ = createTimestampedBackup()

        // 1. Remove managed block from Global Script.js cleanly
        if fm.fileExists(atPath: paths.vergeGlobalScript.path) {
            let existing = (try? String(contentsOf: paths.vergeGlobalScript, encoding: .utf8)) ?? ""
            let cleaned = Self.stripManagedScript(existing)
            try writeAtomic(cleaned, to: paths.vergeGlobalScript)
        }

        // 2. Strip injected groups & rules from clash-verge.yaml
        if fm.fileExists(atPath: paths.vergeGeneratedYAML.path) {
            let current = try String(contentsOf: paths.vergeGeneratedYAML, encoding: .utf8)
            let stripped = Self.stripManagedYAML(current, newMode: restoreMode)
            try validateWithMihomo(yamlText: stripped)
            try writeAtomic(stripped, to: paths.vergeGeneratedYAML)
        }

        // 3. Optionally restore mode
        if let mode = restoreMode, !mode.isEmpty {
            updateConfigYAMLMode(mode)
        }
        removeProfilesYAMLSelection(group: Constants.openAIGroupName)
        removeProfilesYAMLSelection(group: Constants.geminiGroupName)

        // 4. Reload Mihomo immediately
        if let sock = paths.socketPath {
            let client = MihomoClient(socketPath: sock)
            let strippedPayload = try? String(contentsOf: paths.vergeGeneratedYAML, encoding: .utf8)
            try? client.reloadConfig(path: paths.vergeGeneratedYAML.path, payload: strippedPayload)
            if let mode = restoreMode, !mode.isEmpty {
                try? client.patchConfigs(["mode": mode])
            }
        }
    }

    func validateWithMihomo(yamlText: String) throws {
        guard let bin = paths.mihomoBinary else {
            // If binary isn't found in standard path, skip external validation gracefully
            return
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gpt_router_check_\(UUID().uuidString).yaml")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try yamlText.write(to: tmp, atomically: true, encoding: .utf8)

        let proc = Process()
        proc.executableURL = bin
        proc.arguments = ["-t", "-d", paths.vergeDir.path, "-f", tmp.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        proc.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if proc.terminationStatus != 0 {
            throw VergeConfigError.validationFailed(out.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    func updateConfigYAMLMode(_ mode: String) {
        guard let text = try? String(contentsOf: paths.vergeConfigYAML, encoding: .utf8) else { return }
        var lines = text.components(separatedBy: "\n")
        var replaced = false
        for i in lines.indices {
            if lines[i].hasPrefix("mode:") {
                lines[i] = "mode: \(mode)"
                replaced = true
                break
            }
        }
        if !replaced {
            lines.append("mode: \(mode)")
        }
        try? writeAtomic(lines.joined(separator: "\n"), to: paths.vergeConfigYAML)
    }

    func updateProfilesYAMLSelection(group: String, node: String) {
        guard let text = try? String(contentsOf: paths.vergeProfilesYAML, encoding: .utf8) else { return }
        let active = readActiveProfile()
        guard !active.currentUID.isEmpty else { return }

        var lines = text.components(separatedBy: "\n")
        var itemStart: Int?
        var itemEnd = lines.count
        for i in lines.indices {
            if lines[i].hasPrefix("- uid:") {
                let uid = String(lines[i].dropFirst("- uid:".count)).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                if itemStart != nil {
                    itemEnd = i
                    break
                }
                if uid == active.currentUID {
                    itemStart = i
                }
            }
        }
        guard let start = itemStart else { return }

        let quotedGroup = Self.yamlSingleQuote(group)
        let quotedNode = Self.yamlSingleQuote(node)

        // Find `selected:` within [start, itemEnd)
        var selIdx: Int?
        for i in start..<itemEnd {
            if lines[i] == "  selected:" || lines[i].hasPrefix("  selected: []") {
                selIdx = i
                break
            }
        }

        if let sIdx = selIdx {
            if lines[sIdx].contains("[]") {
                lines[sIdx] = "  selected:"
                lines.insert("    now: \(quotedNode)", at: sIdx + 1)
                lines.insert("  - name: \(quotedGroup)", at: sIdx + 1)
            } else {
                // Find end of selected list
                var j = sIdx + 1
                var existingIdx: Int?
                while j < itemEnd {
                    let l = lines[j]
                    if l.hasPrefix("  - ") || l.hasPrefix("    ") {
                        if l.hasPrefix("  - name:") {
                            let val = Self.unquoteYAML(String(l.dropFirst("  - name:".count)))
                            if val == group { existingIdx = j }
                        }
                        j += 1
                    } else {
                        break
                    }
                }
                if let eIdx = existingIdx {
                    if eIdx + 1 < lines.count && lines[eIdx + 1].hasPrefix("    now:") {
                        lines[eIdx + 1] = "    now: \(quotedNode)"
                    } else {
                        lines.insert("    now: \(quotedNode)", at: eIdx + 1)
                    }
                } else {
                    lines.insert("    now: \(quotedNode)", at: j)
                    lines.insert("  - name: \(quotedGroup)", at: j)
                }
            }
        } else {
            // Insert before `extra:` / `updated:` / `option:` or at itemEnd
            var insertAt = itemEnd
            for i in start..<itemEnd {
                if lines[i].hasPrefix("  extra:") || lines[i].hasPrefix("  updated:") || lines[i].hasPrefix("  option:") {
                    insertAt = i
                    break
                }
            }
            lines.insert("    now: \(quotedNode)", at: insertAt)
            lines.insert("  - name: \(quotedGroup)", at: insertAt)
            lines.insert("  selected:", at: insertAt)
        }
        try? writeAtomic(lines.joined(separator: "\n"), to: paths.vergeProfilesYAML)
    }

    func removeProfilesYAMLSelection(group: String) {
        guard let text = try? String(contentsOf: paths.vergeProfilesYAML, encoding: .utf8) else { return }
        let lines = text.components(separatedBy: "\n")
        var out: [String] = []
        var i = 0
        while i < lines.count {
            let l = lines[i]
            if l.hasPrefix("  - name:") && Self.unquoteYAML(String(l.dropFirst("  - name:".count))) == group {
                i += 1
                if i < lines.count && lines[i].hasPrefix("    now:") {
                    i += 1
                }
                continue
            }
            out.append(l)
            i += 1
        }
        try? writeAtomic(out.joined(separator: "\n"), to: paths.vergeProfilesYAML)
    }

    private func writeAtomic(_ text: String, to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - YAML Patcher (pure Swift, preserves all unrelated config byte-for-byte)

    static func patchClashYAML(
        _ rawYAML: String,
        bundle: RuleBundle,
        preferredRegion: RegionPreference,
        lockedNode: String,
        includeGeosite: Bool,
        targetMode: String,
        enableSafeTUN: Bool = false
    ) throws -> (yaml: String, ruleCount: Int, candidateCount: Int) {
        let stripped = stripManagedYAML(rawYAML, newMode: targetMode)
        var lines = stripped.components(separatedBy: "\n")

        // Extract all proxy node names from `proxies:` section
        let proxyNames = extractProxyNames(lines)
        guard !proxyNames.isEmpty else {
            throw VergeConfigError.parseFailed("当前配置文件中未解析到任何代理节点")
        }

        // Determine main selector group name for fallback
        let mainGroup = extractFirstSelectorGroupName(lines) ?? ""

        // Classify and filter eligible nodes
        let classified = proxyNames.map { NodeClassifier.classify($0) }
        var preferred = classified.filter { NodeClassifier.matchesPreference($0, pref: preferredRegion) && !$0.isLowPriority }
        if preferred.isEmpty {
            preferred = classified.filter { NodeClassifier.matchesPreference($0, pref: preferredRegion) }
        }
        if preferred.isEmpty {
            preferred = classified.filter { $0.isSupportedStatic && !$0.isLowPriority }
        }
        if preferred.isEmpty {
            preferred = classified.filter { $0.isSupportedStatic }
        }
        // Final safety fallback if an airport only has HK nodes
        let candidateNames: [String] = preferred.isEmpty ? proxyNames : preferred.map { $0.name }
        let allSupportedNames: [String] = {
            let list = classified.filter { $0.isSupportedStatic }.map { $0.name }
            return list.isEmpty ? proxyNames : list
        }()

        func makeGroupBlock(selectName: String, autoName: String, probeURL: String) -> [String] {
            var selectMembers: [String] = []
            if !lockedNode.isEmpty && proxyNames.contains(lockedNode) {
                selectMembers.append(lockedNode)
            }
            selectMembers.append(autoName)
            for n in allSupportedNames where !selectMembers.contains(n) {
                selectMembers.append(n)
            }
            if !mainGroup.isEmpty && !selectMembers.contains(mainGroup) {
                selectMembers.append(mainGroup)
            }
            var blk: [String] = [
                "- name: \(yamlSingleQuote(selectName))",
                "  type: select",
                "  proxies:",
            ]
            for m in selectMembers {
                blk.append("  - \(yamlSingleQuote(m))")
            }
            blk.append("- name: \(yamlSingleQuote(autoName))")
            blk.append("  type: url-test")
            blk.append("  url: \(yamlSingleQuote(probeURL))")
            blk.append("  interval: 300")
            blk.append("  tolerance: 50")
            blk.append("  proxies:")
            for n in candidateNames {
                blk.append("  - \(yamlSingleQuote(n))")
            }
            return blk
        }

        let groupBlock = makeGroupBlock(selectName: Constants.openAIGroupName, autoName: Constants.openAIAutoGroupName, probeURL: Constants.probeURL)
            + makeGroupBlock(selectName: Constants.geminiGroupName, autoName: Constants.geminiAutoGroupName, probeURL: Constants.googleProbeURL)

        // Insert proxy groups right after `proxy-groups:`
        if let pgIdx = lines.firstIndex(where: { $0 == "proxy-groups:" || $0.hasPrefix("proxy-groups: ") }) {
            if lines[pgIdx].contains("[]") {
                lines[pgIdx] = "proxy-groups:"
            }
            lines.insert(contentsOf: groupBlock, at: pgIdx + 1)
        } else {
            lines.append("proxy-groups:")
            lines.append(contentsOf: groupBlock)
        }

        // Build OpenAI + Gemini rule lines (ensuring `no-resolve` always sits AFTER the proxy group name!)
        var oaiItems = bundle.rules
        if includeGeosite && !oaiItems.contains(where: { $0.uppercased().hasPrefix("GEOSITE,OPENAI") }) {
            oaiItems.append("GEOSITE,openai")
        }
        var gemItems = bundle.geminiRules ?? []
        if includeGeosite && (bundle.includeGeositeGemini ?? true) && !gemItems.isEmpty && !gemItems.contains(where: { $0.uppercased().hasPrefix("GEOSITE,GOOGLE-GEMINI") }) {
            gemItems.append("GEOSITE,google-gemini")
        }
        let ruleLines = oaiItems.map { "- \(yamlSingleQuote(formatRule($0, target: Constants.openAIGroupName)))" }
            + gemItems.map { "- \(yamlSingleQuote(formatRule($0, target: Constants.geminiGroupName)))" }

        // Insert rules right after leading local/LAN/private/airport-CDN/ad-reject rules
        if let rIdx = lines.firstIndex(where: { $0 == "rules:" || $0.hasPrefix("rules: ") }) {
            if lines[rIdx].contains("[]") {
                lines[rIdx] = "rules:"
            }
            var insertAt = rIdx + 1
            while insertAt < lines.count {
                let l = lines[insertAt]
                if l.isEmpty || l.hasPrefix("#") || l.hasPrefix(" ") || l.hasPrefix("\t") {
                    if isTopLevelKey(l) { break }
                    insertAt += 1
                    continue
                }
                if !l.hasPrefix("- ") { break }
                let ruleVal = unquoteYAML(String(l.dropFirst(2)))
                if shouldStayBeforeOpenAIRules(ruleVal) {
                    insertAt += 1
                } else {
                    break
                }
            }
            lines.insert(contentsOf: ruleLines, at: insertAt)
        } else {
            lines.append("rules:")
            lines.append(contentsOf: ruleLines)
        }

        // Enhance dns.nameserver-policy gently if already configured
        lines = injectDNSPolicy(lines, domains: bundle.dnsDomains + (bundle.geminiDnsDomains ?? []))

        var finalYAML = lines.joined(separator: "\n")
        finalYAML = ensureSnifferBlock(finalYAML)
        if enableSafeTUN {
            finalYAML = ensureSafeTUNBlock(finalYAML, enable: true)
        }
        return (finalYAML, ruleLines.count, candidateNames.count)
    }

    static func ensureSnifferBlock(_ rawYAML: String) -> String {
        // Sniff TLS/HTTP/QUIC SNI so even apps bypassing fake-ip (or receiving poisoned DNS
        // from Tailscale MagicDNS / ISP resolvers) still get matched to OpenAI/Gemini rules
        // and have poisoned destination IPs overridden remotely.
        var lines = rawYAML.components(separatedBy: "\n")
        var insertAt = lines.count
        if let sIdx = lines.firstIndex(where: { $0 == "sniffer:" || $0.hasPrefix("sniffer: ") }) {
            var endIdx = sIdx + 1
            while endIdx < lines.count && !isTopLevelKey(lines[endIdx]) {
                endIdx += 1
            }
            lines.removeSubrange(sIdx..<endIdx)
            insertAt = sIdx
        }
        let block = [
            "sniffer:",
            "  enable: true",
            "  force-dns-mapping: true",
            "  parse-pure-ip: true",
            "  override-destination: true",
            "  sniff:",
            "    HTTP:",
            "      ports: [80, 8080-8880]",
            "      override-destination: true",
            "    TLS:",
            "      ports: [443, 8443]",
            "    QUIC:",
            "      ports: [443, 8443]",
            "  skip-domain:",
            "    - 'Mijia Cloud'",
            "    - '+.push.apple.com'",
            "    - '+.ts.net'",
        ]
        lines.insert(contentsOf: block, at: min(insertAt, lines.count))
        return lines.joined(separator: "\n")
    }

    static func ensureSafeTUNBlock(_ rawYAML: String, enable: Bool) -> String {
        var lines = rawYAML.components(separatedBy: "\n")
        let excludes = Constants.tailscaleExcludeAddresses
        if let tIdx = lines.firstIndex(where: { $0 == "tun:" || $0.hasPrefix("tun: ") }) {
            var endIdx = tIdx + 1
            var enableIdx: Int?
            var excludeIdx: Int?
            while endIdx < lines.count {
                let l = lines[endIdx]
                if isTopLevelKey(l) { break }
                let t = l.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("enable:") { enableIdx = endIdx }
                if t.hasPrefix("route-exclude-address:") { excludeIdx = endIdx }
                endIdx += 1
            }
            if let eIdx = enableIdx {
                lines[eIdx] = "  enable: \(enable ? "true" : "false")"
            } else {
                lines.insert("  enable: \(enable ? "true" : "false")", at: tIdx + 1)
                endIdx += 1
                if let ex = excludeIdx, ex > tIdx { excludeIdx = ex + 1 }
            }
            if let exIdx = excludeIdx {
                // Ensure each Tailscale CIDR is present under route-exclude-address
                var j = exIdx + 1
                var existing = Set<String>()
                while j < endIdx && lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("- ") {
                    existing.insert(unquoteYAML(String(lines[j].trimmingCharacters(in: .whitespaces).dropFirst(2))))
                    j += 1
                }
                let missing = excludes.filter { !existing.contains($0) }
                if !missing.isEmpty {
                    lines.insert(contentsOf: missing.map { "  - \(yamlSingleQuote($0))" }, at: j)
                }
            } else {
                var block = ["  route-exclude-address:"]
                block.append(contentsOf: excludes.map { "  - \(yamlSingleQuote($0))" })
                lines.insert(contentsOf: block, at: endIdx)
            }
        } else {
            var block = [
                "tun:",
                "  enable: \(enable ? "true" : "false")",
                "  stack: gvisor",
                "  auto-route: true",
                "  strict-route: false",
                "  auto-detect-interface: true",
                "  dns-hijack:",
                "  - any:53",
                "  route-exclude-address:",
            ]
            block.append(contentsOf: excludes.map { "  - \(yamlSingleQuote($0))" })
            lines.append(contentsOf: block)
        }
        return lines.joined(separator: "\n")
    }

    static func stripManagedYAML(_ rawYAML: String, newMode: String?) -> String {
        let lines = rawYAML.components(separatedBy: "\n")
        var out: [String] = []
        var section = ""
        var skippingGroup = false
        var modeUpdated = false
        let managedGroups: Set<String> = [
            Constants.openAIGroupName,
            Constants.openAIAutoGroupName,
            Constants.geminiGroupName,
            Constants.geminiAutoGroupName,
        ]

        var i = 0
        while i < lines.count {
            let line = lines[i]
            if isTopLevelKey(line) {
                skippingGroup = false
                section = String(line.prefix { $0 != ":" })
                if section == "mode", let nm = newMode, !nm.isEmpty {
                    out.append("mode: \(nm)")
                    modeUpdated = true
                } else {
                    out.append(line)
                }
                i += 1
                continue
            }

            if section == "proxy-groups" {
                if isListItemStart(line) {
                    // Inspect entire item block (handles both `- name:` and alphabetically sorted `- proxies:` / `  name:`!)
                    let itemIndent = leadingIndentCount(line)
                    var blockEnd = i + 1
                    while blockEnd < lines.count {
                        let bl = lines[blockEnd]
                        if isTopLevelKey(bl) { break }
                        if isListItemStart(bl) && leadingIndentCount(bl) <= itemIndent { break }
                        blockEnd += 1
                    }
                    let gName = extractGroupNameFromItem(lines[i..<blockEnd])
                    if managedGroups.contains(gName) {
                        i = blockEnd
                        continue
                    } else {
                        skippingGroup = false
                    }
                }
                if skippingGroup {
                    i += 1
                    continue
                }
            } else if section == "rules" {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("- ") {
                    let val = unquoteYAML(String(trimmed.dropFirst(2)))
                    if ruleTargetsManagedGroup(val) {
                        i += 1
                        continue
                    }
                }
            }

            out.append(line)
            i += 1
        }

        if let nm = newMode, !nm.isEmpty, !modeUpdated {
            out.insert("mode: \(nm)", at: 0)
        }
        return out.joined(separator: "\n")
    }

    private static func injectDNSPolicy(_ lines: [String], domains: [String]) -> [String] {
        var out = lines
        var inDNS = false
        var policyIdx: Int?
        for i in out.indices {
            if isTopLevelKey(out[i]) {
                inDNS = out[i].hasPrefix("dns:")
                continue
            }
            if inDNS && out[i].trimmingCharacters(in: .whitespaces).hasPrefix("nameserver-policy:") && out[i].hasPrefix("  ") {
                policyIdx = i
                break
            }
        }
        guard let pIdx = policyIdx else { return out }

        // Detect existing DoH server list from +.openai.com or +.chatgpt.com or first policy entry
        var existingKeys = Set<String>()
        var sampleValueLines: [String] = []
        var j = pIdx + 1
        var currentKey = ""
        var currentVals: [String] = []

        func flushKey() {
            if !currentKey.isEmpty {
                existingKeys.insert(currentKey.lowercased())
                if sampleValueLines.isEmpty && !currentVals.isEmpty {
                    if currentKey.contains("openai") || currentKey.contains("chatgpt") || currentKey.contains("google") {
                        sampleValueLines = currentVals
                    }
                }
            }
        }

        while j < out.count {
            let l = out[j]
            if isTopLevelKey(l) { break }
            if l.hasPrefix("  ") && !l.hasPrefix("    ") && !l.trimmingCharacters(in: .whitespaces).isEmpty && !l.trimmingCharacters(in: .whitespaces).hasPrefix("-") {
                break
            }
            let t = l.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("    ") && !l.hasPrefix("      ") && !t.hasPrefix("-") && t.contains(":") {
                flushKey()
                let parts = t.split(separator: ":", maxSplits: 1)
                currentKey = unquoteYAML(String(parts[0]))
                let rhs = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
                currentVals = rhs.isEmpty ? [] : [rhs]
            } else if t.hasPrefix("- ") {
                currentVals.append(l)
            }
            j += 1
        }
        flushKey()

        guard !sampleValueLines.isEmpty else { return out }
        var toInsert: [String] = []
        for dom in domains {
            if !existingKeys.contains(dom.lowercased()) {
                if sampleValueLines.count == 1 && !sampleValueLines[0].trimmingCharacters(in: .whitespaces).hasPrefix("-") {
                    toInsert.append("    \(yamlSingleQuote(dom)): \(sampleValueLines[0])")
                } else {
                    toInsert.append("    \(yamlSingleQuote(dom)):")
                    toInsert.append(contentsOf: sampleValueLines)
                }
            }
        }
        if !toInsert.isEmpty {
            out.insert(contentsOf: toInsert, at: j)
        }
        return out
    }

    private static func shouldStayBeforeOpenAIRules(_ rule: String) -> Bool {
        let upper = rule.uppercased()
        if upper.hasSuffix(",REJECT") || upper.hasSuffix(",REJECT-DROP") {
            return true
        }
        if upper.contains(",DIRECT") {
            if upper.hasPrefix("DOMAIN-SUFFIX,LOCAL,") ||
               upper.hasPrefix("DOMAIN-SUFFIX,LOCALHOST,") ||
               upper.hasPrefix("IP-CIDR,10.") ||
               upper.hasPrefix("IP-CIDR,17.") ||
               upper.hasPrefix("IP-CIDR,100.64.") ||
               upper.hasPrefix("IP-CIDR,127.") ||
               upper.hasPrefix("IP-CIDR,172.16.") ||
               upper.hasPrefix("IP-CIDR,192.168.") ||
               upper.hasPrefix("IP-CIDR,198.18.") ||
               upper.hasPrefix("IP-CIDR,224.") ||
               upper.hasPrefix("IP-CIDR6,::1/") ||
               upper.hasPrefix("IP-CIDR6,FC00::") ||
               upper.hasPrefix("IP-CIDR6,FE80::") ||
               upper.hasPrefix("DOMAIN,CDN.") {
                return true
            }
        }
        return false
    }

    private static func leadingIndentCount(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " { count += 1 }
            else if ch == "\t" { count += 2 }
            else { break }
        }
        return count
    }

    private static func isListItemStart(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t == "-" || t.hasPrefix("- ")
    }

    private static func extractGroupNameFromItem(_ slice: ArraySlice<String>) -> String {
        guard let first = slice.first else { return "" }
        let baseIndent = leadingIndentCount(first)
        let firstTrim = first.trimmingCharacters(in: .whitespaces)
        if firstTrim.hasPrefix("- name:") || firstTrim.hasPrefix("- {") {
            let n = extractInlineOrBlockName(firstTrim)
            if !n.isEmpty { return n }
        }
        for line in slice.dropFirst() {
            let ind = leadingIndentCount(line)
            let t = line.trimmingCharacters(in: .whitespaces)
            // Direct field of the list item (not nested sub-map like ws-opts / reality-opts)
            if ind == baseIndent + 2 && t.hasPrefix("name:") {
                return unquoteYAML(String(t.dropFirst("name:".count)))
            }
        }
        return ""
    }

    static func extractProxyNames(_ lines: [String]) -> [String] {
        var names: [String] = []
        var i = 0
        var inProxies = false
        var itemIndent: Int? = nil
        while i < lines.count {
            let line = lines[i]
            if isTopLevelKey(line) {
                inProxies = (line == "proxies:" || line.hasPrefix("proxies: "))
                itemIndent = nil
                i += 1
                continue
            }
            guard inProxies else {
                i += 1
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                i += 1
                continue
            }
            let ind = leadingIndentCount(line)
            if isListItemStart(line) {
                if itemIndent == nil || ind <= itemIndent! {
                    itemIndent = ind
                    var blockEnd = i + 1
                    while blockEnd < lines.count {
                        let bl = lines[blockEnd]
                        if isTopLevelKey(bl) { break }
                        if isListItemStart(bl) && leadingIndentCount(bl) <= ind { break }
                        blockEnd += 1
                    }
                    let n = extractGroupNameFromItem(lines[i..<blockEnd])
                    if !n.isEmpty && !names.contains(n) {
                        names.append(n)
                    }
                    i = blockEnd
                    continue
                }
            }
            i += 1
        }
        return names
    }

    static func extractFirstSelectorGroupName(_ lines: [String]) -> String? {
        var i = 0
        var inGroups = false
        let excluded: Set<String> = [Constants.openAIGroupName, Constants.geminiGroupName]
        while i < lines.count {
            let line = lines[i]
            if isTopLevelKey(line) {
                inGroups = (line == "proxy-groups:" || line.hasPrefix("proxy-groups: "))
                i += 1
                continue
            }
            guard inGroups else {
                i += 1
                continue
            }
            if isListItemStart(line) {
                let ind = leadingIndentCount(line)
                var blockEnd = i + 1
                while blockEnd < lines.count {
                    let bl = lines[blockEnd]
                    if isTopLevelKey(bl) { break }
                    if isListItemStart(bl) && leadingIndentCount(bl) <= ind { break }
                    blockEnd += 1
                }
                let slice = lines[i..<blockEnd]
                let name = extractGroupNameFromItem(slice)
                let isSelect = slice.contains { bl in
                    let bt = bl.trimmingCharacters(in: .whitespaces).lowercased()
                    return bt == "type: select" || bt.contains("type: select,") || bt.contains("type: select}")
                }
                if isSelect && !name.isEmpty && !excluded.contains(name) {
                    return name
                }
                i = blockEnd
                continue
            }
            i += 1
        }
        return nil
    }

    private static func extractInlineOrBlockName(_ trimmed: String) -> String {
        if trimmed.hasPrefix("- name:") {
            return unquoteYAML(String(trimmed.dropFirst("- name:".count)))
        }
        if let range = trimmed.range(of: "name:") {
            let after = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if after.hasPrefix("'") {
                let chars = Array(after.dropFirst())
                var res = ""
                var idx = 0
                while idx < chars.count {
                    if chars[idx] == "'" {
                        if idx + 1 < chars.count && chars[idx + 1] == "'" {
                            res.append("'")
                            idx += 2
                            continue
                        }
                        break
                    }
                    res.append(chars[idx])
                    idx += 1
                }
                return res
            } else if after.hasPrefix("\"") {
                let rest = after.dropFirst()
                if let end = rest.firstIndex(of: "\"") {
                    return String(rest[..<end])
                }
            } else {
                let token = after.prefix { $0 != "," && $0 != "}" }
                return String(token).trimmingCharacters(in: .whitespaces)
            }
        }
        return ""
    }

    private static func isTopLevelKey(_ line: String) -> Bool {
        guard !line.isEmpty else { return false }
        let first = line[line.startIndex]
        if first == " " || first == "\t" || first == "-" || first == "#" { return false }
        return line.contains(":")
    }

    static func formatRule(_ rawRule: String, target: String) -> String {
        var r = rawRule.trimmingCharacters(in: .whitespaces)
        var hasNoResolve = false
        if r.hasSuffix(",no-resolve") {
            hasNoResolve = true
            r = String(r.dropLast(",no-resolve".count))
        } else if r.uppercased().hasPrefix("IP-CIDR,") || r.uppercased().hasPrefix("IP-CIDR6,") || r.uppercased().hasPrefix("IP-ASN,") {
            hasNoResolve = true
        }
        return hasNoResolve ? "\(r),\(target),no-resolve" : "\(r),\(target)"
    }

    static func ruleTargetsManagedGroup(_ ruleLine: String) -> Bool {
        let parts = ruleLine.split(separator: ",").map(String.init)
        return parts.contains(Constants.openAIGroupName)
            || parts.contains(Constants.openAIAutoGroupName)
            || parts.contains(Constants.geminiGroupName)
            || parts.contains(Constants.geminiAutoGroupName)
    }

    static func yamlSingleQuote(_ s: String) -> String {
        return "'" + s.replacingOccurrences(of: "'", with: "''") + "'"
    }

    static func unquoteYAML(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("'") && s.hasSuffix("'") && s.count >= 2 {
            s = String(s.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        } else if s.hasPrefix("\"") && s.hasSuffix("\"") && s.count >= 2 {
            s = String(s.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
        }
        return s
    }

    // MARK: - Clash Verge Rev Global Script.js Generator (boa_engine safe!)

    static func stripManagedScript(_ existing: String) -> String {
        if let uStart = existing.range(of: "/* === GPT-ROUTER-USER-START === */"),
           let uEnd = existing.range(of: "/* === GPT-ROUTER-USER-END === */"),
           uStart.upperBound <= uEnd.lowerBound {
            let userChunk = String(existing[uStart.upperBound..<uEnd.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "function __gptRouterPrevMain(", with: "function main(")
            if !userChunk.isEmpty {
                return userChunk + "\n"
            }
        }
        if let sRange = existing.range(of: Constants.scriptStartMarker),
           let eRange = existing.range(of: Constants.scriptEndMarker),
           sRange.lowerBound < eRange.upperBound {
            let before = String(existing[..<sRange.lowerBound])
            let after = String(existing[eRange.upperBound...])
            let combined = (before + after).trimmingCharacters(in: .whitespacesAndNewlines)
            if combined.isEmpty {
                return """
                // Define main function (script entry)

                function main(config, profileName) {
                  return config;
                }
                """
            }
            return combined + "\n"
        }
        return existing
    }

    static func buildGlobalScript(
        existingScript: String,
        bundle: RuleBundle,
        preferredRegion: RegionPreference,
        lockedNode: String,
        includeGeosite: Bool,
        enableSafeTUN: Bool = false
    ) -> String {
        let userBase = stripManagedScript(existingScript).trimmingCharacters(in: .whitespacesAndNewlines)
        let compactUserBase = userBase
            .replacingOccurrences(of: "//.*", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        let isDefaultEmpty = compactUserBase.isEmpty
            || compactUserBase == "functionmain(config,profileName){returnconfig;}"
            || compactUserBase == "functionmain(config){returnconfig;}"

        let cfgObj: [String: Any] = [
            "enabled": true,
            "groupName": Constants.openAIGroupName,
            "autoGroupName": Constants.openAIAutoGroupName,
            "geminiGroupName": Constants.geminiGroupName,
            "geminiAutoGroupName": Constants.geminiAutoGroupName,
            "preferredRegion": preferredRegion.rawValue,
            "lockedNode": lockedNode,
            "probeURL": Constants.probeURL,
            "googleProbeURL": Constants.googleProbeURL,
            "includeGeosite": includeGeosite,
            "includeGeositeGemini": includeGeosite && (bundle.includeGeositeGemini ?? true),
            "enableSafeTUN": enableSafeTUN,
            "tailscaleExcludes": Constants.tailscaleExcludeAddresses,
            "updatedAt": bundle.updatedAt,
            "rules": bundle.rules,
            "geminiRules": bundle.geminiRules ?? [],
            "dnsDomains": bundle.dnsDomains + (bundle.geminiDnsDomains ?? []),
        ]
        let cfgJSONData = (try? JSONSerialization.data(withJSONObject: cfgObj, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
        let cfgJSON = String(data: cfgJSONData, encoding: .utf8) ?? "{}"

        let prevWrapper: String
        if isDefaultEmpty {
            prevWrapper = "var __gptRouterPrevMain = null;"
        } else {
            let renamed = userBase.replacingOccurrences(
                of: "\\bfunction\\s+main\\s*\\(",
                with: "function __gptRouterPrevMain(",
                options: .regularExpression
            )
            prevWrapper = """
            /* === GPT-ROUTER-USER-START === */
            \(renamed)
            /* === GPT-ROUTER-USER-END === */
            """
        }

        return """
        \(Constants.scriptStartMarker)
        // Auto-generated by GPT分流助手 (macOS)
        // Rule Sources: blackmatrix7/ios_rule_script + MetaCubeX/meta-rules-dat
        var GPT_ROUTER_CONFIG = \(cfgJSON);

        \(prevWrapper)

        function __gptRouterClassify(rawName) {
          var name = String(rawName || "").replace(/^\\s+|\\s+$/g, "");
          var lower = name.toLowerCase();
          var barIdx = name.indexOf("|");
          if (barIdx < 0) { barIdx = name.indexOf("｜"); }
          var primary = (barIdx > 0) ? name.slice(0, barIdx).replace(/^\\s+|\\s+$/g, "") : name;
          var pLower = primary.toLowerCase();

          var junk = ["剩余", "流量", "到期", "过期", "套餐", "官网", "网址", "公告", "群", "客服", "通知", "失联", "重置", "续费", "邀请", "返利", "说明", "地址", "更新", "建议", "维护", "版本", "订阅", "教程", "频道", "余额", "防失联"];
          for (var i = 0; i < junk.length; i++) {
            if (lower.indexOf(junk[i]) >= 0) { return { code: "INFO", ok: false, low: true }; }
          }
          var meta = ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE", "GLOBAL", GPT_ROUTER_CONFIG.groupName, GPT_ROUTER_CONFIG.autoGroupName, GPT_ROUTER_CONFIG.geminiGroupName, GPT_ROUTER_CONFIG.geminiAutoGroupName, "自动选择", "故障转移", "负载均衡"];
          for (var m = 0; m < meta.length; m++) {
            if (name === meta[m]) { return { code: "INFO", ok: false, low: true }; }
          }
          var lowPrio = ["测试", "备用", "直连", "教育", "试用", "低倍", "倍率", "下载", "伊朗用户"];
          var isLow = false;
          for (var l = 0; l < lowPrio.length; l++) {
            if (lower.indexOf(lowPrio[l]) >= 0) { isLow = true; break; }
          }
          if (primary.indexOf("🇹🇼") >= 0 || pLower.indexOf("台湾") >= 0 || pLower.indexOf("台灣") >= 0 || pLower.indexOf("taiwan") >= 0 || /(^|[^a-z])tw([^a-z]|$)/i.test(primary)) {
            return { code: "TW", ok: true, low: isLow };
          }
          if (primary.indexOf("🇭🇰") >= 0 || pLower.indexOf("香港") >= 0 || pLower.indexOf("hong kong") >= 0 || pLower.indexOf("hongkong") >= 0 || /(^|[^a-z])(hk|hkg)([^a-z]|$)/i.test(primary)) {
            return { code: "HK", ok: false, low: true };
          }
          if (primary.indexOf("🇲🇴") >= 0 || pLower.indexOf("澳门") >= 0 || pLower.indexOf("澳門") >= 0 || pLower.indexOf("macau") >= 0 || pLower.indexOf("macao") >= 0 || /(^|[^a-z])mo([^a-z]|$)/i.test(primary)) {
            return { code: "MO", ok: false, low: true };
          }
          if (primary.indexOf("🇨🇳") >= 0 || pLower.indexOf("中国") >= 0 || pLower.indexOf("内地") >= 0 || pLower.indexOf("大陆") >= 0 || pLower.indexOf("回国") >= 0 || pLower.indexOf("china") >= 0 || /(^|[^a-z])cn([^a-z]|$)/i.test(primary)) {
            return { code: "CN", ok: false, low: true };
          }
          if (primary.indexOf("🇷🇺") >= 0 || pLower.indexOf("俄罗斯") >= 0 || pLower.indexOf("russia") >= 0 || /(^|[^a-z])ru([^a-z]|$)/i.test(primary)) {
            return { code: "RU", ok: false, low: true };
          }
          if (primary.indexOf("🇧🇾") >= 0 || pLower.indexOf("白俄") >= 0 || pLower.indexOf("belarus") >= 0) {
            return { code: "BY", ok: false, low: true };
          }
          if (primary.indexOf("🇰🇵") >= 0 || pLower.indexOf("朝鲜") >= 0 || pLower.indexOf("古巴") >= 0 || pLower.indexOf("叙利亚") >= 0 || pLower.indexOf("委内瑞拉") >= 0) {
            return { code: "BLOCK", ok: false, low: true };
          }
          if (lower.indexOf("伊朗用户") < 0 && (primary.indexOf("🇮🇷") >= 0 || pLower.indexOf("伊朗") >= 0 || pLower.indexOf("iran") >= 0)) {
            return { code: "IR", ok: false, low: true };
          }
          if (primary.indexOf("🇯🇵") >= 0 || pLower.indexOf("日本") >= 0 || pLower.indexOf("东京") >= 0 || pLower.indexOf("大阪") >= 0 || /(^|[^a-z])(jp|japan|tokyo|osaka)([^a-z]|$)/i.test(primary)) {
            return { code: "JP", ok: true, low: isLow };
          }
          if (primary.indexOf("🇺🇸") >= 0 || pLower.indexOf("美国") >= 0 || pLower.indexOf("美國") >= 0 || /(^|[^a-z])(us|usa|lax|sjc|sea|nyc)([^a-z]|$)/i.test(primary)) {
            return { code: "US", ok: true, low: isLow };
          }
          if (primary.indexOf("🇸🇬") >= 0 || pLower.indexOf("新加坡") >= 0 || pLower.indexOf("狮城") >= 0 || /(^|[^a-z])(sg|singapore|sin)([^a-z]|$)/i.test(primary)) {
            return { code: "SG", ok: true, low: isLow };
          }
          if (primary.indexOf("🇬🇧") >= 0 || primary.indexOf("🇩🇪") >= 0 || primary.indexOf("🇫🇷") >= 0 || primary.indexOf("🇳🇱") >= 0 || primary.indexOf("🇮🇹") >= 0 || primary.indexOf("🇪🇸") >= 0 || primary.indexOf("🇸🇪") >= 0 || primary.indexOf("🇵🇱") >= 0 || primary.indexOf("🇧🇬") >= 0 || primary.indexOf("🇱🇻") >= 0 || primary.indexOf("🇱🇹") >= 0 || primary.indexOf("🇨🇭") >= 0) {
            return { code: "EU", ok: true, low: isLow };
          }
          return { code: "OTHER", ok: true, low: true };
        }

        function __gptRouterShouldStayFirst(rule) {
          var u = String(rule || "").toUpperCase();
          if (u.slice(-7) === ",REJECT" || u.slice(-12) === ",REJECT-DROP") { return true; }
          if (u.indexOf(",DIRECT") < 0) { return false; }
          var prefixes = ["DOMAIN-SUFFIX,LOCAL,", "DOMAIN-SUFFIX,LOCALHOST,", "IP-CIDR,10.", "IP-CIDR,17.", "IP-CIDR,100.64.", "IP-CIDR,127.", "IP-CIDR,172.16.", "IP-CIDR,192.168.", "IP-CIDR,198.18.", "IP-CIDR,224.", "IP-CIDR6,::1/", "IP-CIDR6,FC00::", "IP-CIDR6,FE80::", "DOMAIN,CDN."];
          for (var i = 0; i < prefixes.length; i++) {
            if (u.indexOf(prefixes[i]) === 0) { return true; }
          }
          return false;
        }

        function main(config, profileName) {
          if (typeof __gptRouterPrevMain === "function") {
            config = __gptRouterPrevMain(config, profileName) || config;
          }
          if (!GPT_ROUTER_CONFIG.enabled || !config) { return config; }
          var proxies = config.proxies || [];
          if (!proxies.length) { return config; }

          var gName = GPT_ROUTER_CONFIG.groupName;
          var aName = GPT_ROUTER_CONFIG.autoGroupName;
          var gmName = GPT_ROUTER_CONFIG.geminiGroupName || "";
          var gmaName = GPT_ROUTER_CONFIG.geminiAutoGroupName || "";
          var pref = GPT_ROUTER_CONFIG.preferredRegion || "AUTO";
          var locked = GPT_ROUTER_CONFIG.lockedNode || "";

          var allNames = [];
          var supported = [];
          var preferred = [];
          var preferredHigh = [];

          for (var i = 0; i < proxies.length; i++) {
            var pname = proxies[i] && proxies[i].name;
            if (!pname) { continue; }
            allNames.push(pname);
            var info = __gptRouterClassify(pname);
            if (info.ok) {
              supported.push(pname);
              var matchPref = (pref === "AUTO" || pref === "ALL" || info.code === pref);
              if (matchPref) {
                preferred.push(pname);
                if (!info.low) { preferredHigh.push(pname); }
              }
            }
          }

          var autoList = preferredHigh.length ? preferredHigh : (preferred.length ? preferred : (supported.length ? supported : allNames));
          var basePool = supported.length ? supported : allNames;

          function buildSelectList(autoGrpName, mainGrpName) {
            var lst = [];
            if (locked && allNames.indexOf(locked) >= 0) { lst.push(locked); }
            lst.push(autoGrpName);
            for (var s = 0; s < basePool.length; s++) {
              if (lst.indexOf(basePool[s]) < 0) { lst.push(basePool[s]); }
            }
            if (mainGrpName && lst.indexOf(mainGrpName) < 0) { lst.push(mainGrpName); }
            return lst;
          }

          var groups = config["proxy-groups"] || [];
          var filteredGroups = [];
          var mainGroup = "";
          for (var g = 0; g < groups.length; g++) {
            var grp = groups[g];
            if (!grp || !grp.name) { continue; }
            if (grp.name === gName || grp.name === aName || grp.name === gmName || grp.name === gmaName) { continue; }
            if (!mainGroup && grp.type === "select") { mainGroup = grp.name; }
            filteredGroups.push(grp);
          }

          var newGroups = [
            { name: gName, type: "select", proxies: buildSelectList(aName, mainGroup) },
            { name: aName, type: "url-test", url: GPT_ROUTER_CONFIG.probeURL, interval: 300, tolerance: 50, proxies: autoList }
          ];
          if (gmName && gmaName) {
            newGroups.push({ name: gmName, type: "select", proxies: buildSelectList(gmaName, mainGroup) });
            newGroups.push({ name: gmaName, type: "url-test", url: GPT_ROUTER_CONFIG.googleProbeURL || "https://www.google.com/generate_204", interval: 300, tolerance: 50, proxies: autoList });
          }
          config["proxy-groups"] = newGroups.concat(filteredGroups);

          var rawRules = config.rules || [];
          var keptRules = [];
          for (var r = 0; r < rawRules.length; r++) {
            var rv = String(rawRules[r] || "");
            if (rv.indexOf("," + gName) >= 0 || rv.indexOf("," + aName) >= 0 || (gmName && rv.indexOf("," + gmName) >= 0) || (gmaName && rv.indexOf("," + gmaName) >= 0)) { continue; }
            keptRules.push(rv);
          }

          function pushFormattedRules(targetArr, srcList, targetGroup) {
            for (var k = 0; k < srcList.length; k++) {
              var baseRule = String(srcList[k] || "").replace(/^\\s+|\\s+$/g, "");
              var noResolve = false;
              if (baseRule.slice(-11) === ",no-resolve") {
                noResolve = true;
                baseRule = baseRule.slice(0, -11);
              } else if (/^(IP-CIDR|IP-CIDR6|IP-ASN),/i.test(baseRule)) {
                noResolve = true;
              }
              targetArr.push(noResolve ? (baseRule + "," + targetGroup + ",no-resolve") : (baseRule + "," + targetGroup));
            }
          }

          var insertRules = [];
          pushFormattedRules(insertRules, GPT_ROUTER_CONFIG.rules || [], gName);
          if (GPT_ROUTER_CONFIG.includeGeosite) {
            insertRules.push("GEOSITE,openai," + gName);
          }
          if (gmName && GPT_ROUTER_CONFIG.geminiRules && GPT_ROUTER_CONFIG.geminiRules.length) {
            pushFormattedRules(insertRules, GPT_ROUTER_CONFIG.geminiRules, gmName);
            if (GPT_ROUTER_CONFIG.includeGeositeGemini) {
              insertRules.push("GEOSITE,google-gemini," + gmName);
            }
          }

          var splitIdx = 0;
          while (splitIdx < keptRules.length && __gptRouterShouldStayFirst(keptRules[splitIdx])) {
            splitIdx++;
          }
          config.rules = keptRules.slice(0, splitIdx).concat(insertRules).concat(keptRules.slice(splitIdx));

          // Sniff TLS/HTTP/QUIC SNI to defeat poisoned DNS / Tailscale MagicDNS / direct IP connections
          config.sniffer = {
            enable: true,
            "force-dns-mapping": true,
            "parse-pure-ip": true,
            "override-destination": true,
            sniff: {
              HTTP: { ports: [80, "8080-8880"], "override-destination": true },
              TLS: { ports: [443, 8443] },
              QUIC: { ports: [443, 8443] }
            },
            "skip-domain": ["Mijia Cloud", "+.push.apple.com", "+.ts.net"]
          };

          // Preserve / enable safe TUN excluding Tailscale CIDR so Gemini.app / CLI never leak direct
          if (GPT_ROUTER_CONFIG.enableSafeTUN) {
            config.tun = config.tun || { stack: "gvisor", "auto-route": true, "strict-route": false, "auto-detect-interface": true, "dns-hijack": ["any:53"] };
            config.tun.enable = true;
            var excl = config.tun["route-exclude-address"] || [];
            var tsEx = GPT_ROUTER_CONFIG.tailscaleExcludes || ["100.64.0.0/10", "fd7a:115c:a1e0::/48"];
            for (var te = 0; te < tsEx.length; te++) {
              if (excl.indexOf(tsEx[te]) < 0) { excl.push(tsEx[te]); }
            }
            config.tun["route-exclude-address"] = excl;
          }

          // Enhance dns.nameserver-policy gently if already present
          if (config.dns && config.dns["nameserver-policy"]) {
            var np = config.dns["nameserver-policy"];
            var sample = np["+.openai.com"] || np["+.chatgpt.com"] || np["+.google.com"];
            if (sample) {
              var doms = GPT_ROUTER_CONFIG.dnsDomains || [];
              for (var d = 0; d < doms.length; d++) {
                if (!np[doms[d]]) { np[doms[d]] = sample; }
              }
            }
          }

          return config;
        }
        \(Constants.scriptEndMarker)

        """
    }
}

private extension FileManager {
    func copyItemReplacing(_ src: URL, to dst: URL) throws {
        if fileExists(atPath: dst.path) {
            try removeItem(at: dst)
        }
        try copyItem(at: src, to: dst)
    }
}
