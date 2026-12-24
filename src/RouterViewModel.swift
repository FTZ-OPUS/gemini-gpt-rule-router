import Foundation
import AppKit
import SwiftUI

@MainActor
final class RouterViewModel: ObservableObject {
    @Published var isConnected = false
    @Published var isBusy = false
    @Published var busyMessage = ""
    @Published var clashVersion = "—"
    @Published var currentMode = "—"
    @Published var activeProfileName = "—"
    @Published var mixedPort: Int = 7897
    @Published var tunEnabled = false
    @Published var routingEnabled = false
    @Published var scriptInstalled = false
    @Published var chatGPTAppDetectedPath: String? = nil
    @Published var chatGPTApps: [DiscoveredApp] = []
    @Published var hasInitialBackup = false

    @Published var ruleBundle: RuleBundle
    @Published var settings: UserSettings
    @Published var supportedNodes: [ProxyNodeInfo] = []
    @Published var excludedNodeCount = 0
    @Published var currentOpenAINode = ""
    @Published var currentAutoBestNode = ""
    @Published var currentExitTrace: ExitTrace? = nil
    @Published var lastError: String? = nil

    @Published var checkItems: [CheckItem] = [
        CheckItem(id: "domestic", title: "国内直连分流", subtitle: "baidu.com 应走 DIRECT，不消耗代理流量", status: .idle, detail: "待检测", latencyMs: nil),
        CheckItem(id: "chatgpt", title: "ChatGPT 网页版", subtitle: "chatgpt.com 出口地区与专属规则命中", status: .idle, detail: "待检测", latencyMs: nil),
        CheckItem(id: "openai_api", title: "OpenAI API", subtitle: "api.openai.com 连通性与专线命中", status: .idle, detail: "待检测", latencyMs: nil),
        CheckItem(id: "gemini", title: "Gemini 网页与 API", subtitle: "gemini.google.com 与 googleapis 专线命中（排除香港）", status: .idle, detail: "待检测", latencyMs: nil),
        CheckItem(id: "desktop_app", title: "桌面端 ChatGPT / Codex", subtitle: "应用路径探测与进程分流规则", status: .idle, detail: "待检测", latencyMs: nil),
    ]

    @Published var logs: [LogEntry] = []

    let manager: VergeConfigManager
    var paths: AppPaths { manager.paths }

    init(manager: VergeConfigManager = VergeConfigManager()) {
        self.manager = manager
        self.ruleBundle = manager.loadRuleBundle()
        self.settings = manager.loadSettings()
        self.chatGPTApps = ChatGPTLocator.findAll(customPath: settings.customChatGPTPath)
        self.chatGPTAppDetectedPath = self.chatGPTApps.first?.path
        self.hasInitialBackup = manager.hasInitialBackup()
        appendLog(.info, "已加载 \(ruleBundle.rules.count) 条 OpenAI/ChatGPT 合并规则（GitHub 开源规则快照）")
    }

    var preferredRegion: RegionPreference {
        get { RegionPreference(rawValue: settings.preferredRegion) ?? .auto }
        set {
            settings.preferredRegion = newValue.rawValue
            manager.saveSettings(settings)
        }
    }

    func appendLog(_ level: LogEntry.Level, _ message: String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        logs.insert(LogEntry(timestamp: fmt.string(from: Date()), level: level, message: message), at: 0)
        if logs.count > 80 {
            logs = Array(logs.prefix(80))
        }
    }

    // MARK: - Refresh State

    func refreshState() async {
        let p = AppPaths.detect(customChatGPTPath: settings.customChatGPTPath)
        chatGPTApps = p.chatGPTApps
        chatGPTAppDetectedPath = p.chatGPTAppPath
        activeProfileName = manager.readActiveProfile().currentName
        scriptInstalled = manager.isManagedScriptInstalled()
        hasInitialBackup = manager.hasInitialBackup()

        guard let sock = p.socketPath else {
            isConnected = false
            clashVersion = "未启动"
            currentMode = "—"
            routingEnabled = false
            appendLog(.warning, "未检测到 Clash Verge 内核接口（请先启动 Clash Verge）")
            return
        }

        let client = MihomoClient(socketPath: sock)
        do {
            let ver = try client.version()
            let cfg = try client.configs()
            let proxies = try client.proxies()

            isConnected = true
            clashVersion = "mihomo \(ver)"
            currentMode = (cfg["mode"] as? String) ?? "unknown"
            if let mp = cfg["mixed-port"] as? Int, mp > 0 {
                mixedPort = mp
            } else if let mp = cfg["port"] as? Int, mp > 0 {
                mixedPort = mp
            }
            if let tun = cfg["tun"] as? [String: Any] {
                tunEnabled = (tun["enable"] as? Bool) ?? false
            }

            let hasGroup = proxies[Constants.openAIGroupName] != nil
            routingEnabled = hasGroup && scriptInstalled && currentMode == "rule"

            if let g = proxies[Constants.openAIGroupName] {
                currentOpenAINode = (g["now"] as? String) ?? ""
            } else {
                currentOpenAINode = ""
            }
            if let ag = proxies[Constants.openAIAutoGroupName] {
                currentAutoBestNode = (ag["now"] as? String) ?? ""
            } else {
                currentAutoBestNode = ""
            }

            // Collect real leaf proxy nodes (exclude selectors/url-test/built-ins)
            let excludedTypes: Set<String> = ["Selector", "URLTest", "Fallback", "LoadBalance", "Relay", "Direct", "Reject", "RejectDrop", "Pass", "Compatible"]
            var allLeafNames: [String] = []
            for (name, info) in proxies {
                let type = (info["type"] as? String) ?? ""
                if !excludedTypes.contains(type) {
                    allLeafNames.append(name)
                }
            }
            let classified = allLeafNames.map { NodeClassifier.classify($0) }
            let existingDelays = Dictionary(uniqueKeysWithValues: supportedNodes.compactMap { n in n.delayMs.map { (n.name, $0) } })
            let existingLocs = Dictionary(uniqueKeysWithValues: supportedNodes.compactMap { n in n.verifiedExitLoc.map { (n.name, $0) } })

            supportedNodes = classified
                .filter { $0.isSupportedStatic }
                .map { item in
                    var m = item
                    m.delayMs = existingDelays[item.name]
                    m.verifiedExitLoc = existingLocs[item.name]
                    return m
                }
                .sorted { a, b in
                    let da = a.delayMs ?? 99999
                    let db = b.delayMs ?? 99999
                    if a.isLowPriority != b.isLowPriority { return !a.isLowPriority }
                    if da != db { return da < db }
                    let sa = NodeClassifier.regionScoreBonus(a.regionCode)
                    let sb = NodeClassifier.regionScoreBonus(b.regionCode)
                    if sa != sb { return sa < sb }
                    return a.name < b.name
                }
            excludedNodeCount = classified.count - supportedNodes.count
        } catch {
            isConnected = false
            lastError = error.localizedDescription
            appendLog(.error, "状态刷新失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Master ON/OFF Toggle

    func setRoutingEnabled(_ enable: Bool) async {
        guard !isBusy else { return }
        lastError = nil
        isBusy = true
        busyMessage = enable ? "正在配置规则模式并注入 OpenAI 专属分流…" : "正在关闭分流并恢复配置…"
        defer {
            isBusy = false
            busyMessage = ""
        }

        if enable {
            if settings.previousMode.isEmpty && !currentMode.isEmpty && currentMode != "—" {
                settings.previousMode = currentMode
                manager.saveSettings(settings)
            }
            do {
                let res = try manager.enableRouting(bundle: ruleBundle, settings: settings, lockedNode: settings.lockedNode)
                hasInitialBackup = manager.hasInitialBackup()
                appendLog(.success, "已启用规则模式 + 注入 \(res.appliedRules) 条 OpenAI 分流规则（候选支持节点 \(res.candidateCount) 个）")
                await refreshState()

                if settings.autoLockOnEnable {
                    isBusy = true
                    busyMessage = "正在自动测速并锁定最佳 GPT 位置…"
                    await performAutoLockInternal()
                } else {
                    currentExitTrace = await ProxyHTTP.fetchChatGPTTrace(proxyPort: mixedPort)
                }
            } catch {
                lastError = error.localizedDescription
                appendLog(.error, error.localizedDescription)
            }
        } else {
            do {
                let restoreMode = settings.previousMode.isEmpty ? nil : settings.previousMode
                try manager.disableRouting(restoreMode: restoreMode)
                currentExitTrace = nil
                appendLog(.success, "已关闭 OpenAI 专属分流\(restoreMode != nil ? "，已恢复为 \(modeDisplayName(restoreMode!))" : "")")
                await refreshState()
            } catch {
                lastError = error.localizedDescription
                appendLog(.error, error.localizedDescription)
            }
        }
    }

    // MARK: - Auto-Lock Best GPT Location

    func autoLockBestNode() async {
        guard !isBusy else { return }
        lastError = nil
        isBusy = true
        busyMessage = "正在探测可用节点并验证真实 GPT 出口地区…"
        defer {
            isBusy = false
            busyMessage = ""
        }

        if !routingEnabled {
            do {
                if settings.previousMode.isEmpty && !currentMode.isEmpty && currentMode != "—" {
                    settings.previousMode = currentMode
                    manager.saveSettings(settings)
                }
                _ = try manager.enableRouting(bundle: ruleBundle, settings: settings, lockedNode: settings.lockedNode)
                await refreshState()
            } catch {
                lastError = error.localizedDescription
                appendLog(.error, error.localizedDescription)
                return
            }
        }
        await performAutoLockInternal()
    }

    private func performAutoLockInternal() async {
        guard let sock = AppPaths.detect().socketPath else {
            lastError = "未连接到 Clash Verge 内核"
            return
        }
        let pref = preferredRegion
        let pool = supportedNodes.filter { NodeClassifier.matchesPreference($0, pref: pref) }
        var candidates = pool.filter { !$0.isLowPriority }
        if candidates.isEmpty { candidates = pool }
        if candidates.isEmpty { candidates = supportedNodes }

        // Keep probe snappy: test up to 24 prioritized nodes concurrently in batches of 6
        let prioritized = candidates.sorted { a, b in
            let sa = NodeClassifier.regionScoreBonus(a.regionCode)
            let sb = NodeClassifier.regionScoreBonus(b.regionCode)
            if sa != sb { return sa < sb }
            return a.name < b.name
        }
        let probeList = Array(prioritized.prefix(24))
        appendLog(.info, "开始探测 \(probeList.count) 个候选节点（偏好：\(pref.label)）…")

        let measured: [(name: String, gptMs: Int, googleMs: Int, score: Int)] = await withTaskGroup(of: (String, Int?, Int?).self) { group in
            for node in probeList {
                group.addTask {
                    let c = MihomoClient(socketPath: sock)
                    let gptD = c.testDelay(proxyName: node.name, url: Constants.probeURL, timeoutMs: 3200)
                    let gooD = c.testDelay(proxyName: node.name, url: Constants.googleProbeURL, timeoutMs: 3200)
                    return (node.name, gptD, gooD)
                }
            }
            var ok: [(String, Int, Int, Int)] = []
            for await (name, gptD, gooD) in group {
                if let gd = gptD {
                    let gg = gooD ?? 9999
                    // Heavily prefer nodes stable for BOTH ChatGPT and Gemini/Google!
                    let score = gooD != nil ? (gd + gg) / 2 : (gd + 5000)
                    ok.append((name, gd, gg, score))
                }
            }
            return ok
        }

        let delayDict = Dictionary(uniqueKeysWithValues: measured.map { ($0.name, $0.gptMs) })
        for idx in supportedNodes.indices {
            if let d = delayDict[supportedNodes[idx].name] {
                supportedNodes[idx].delayMs = d
            }
        }

        let sortedOK = measured.sorted { $0.score < $1.score }
        guard !sortedOK.isEmpty else {
            lastError = "当前偏好区域（\(pref.label)）下没有节点通过 ChatGPT 连通测试，可尝试切换为「自动最优」"
            appendLog(.error, lastError!)
            return
        }

        // Verify actual exit country via chatgpt.com/cdn-cgi/trace AND stability on a 2nd probe!
        let client = MihomoClient(socketPath: sock)
        var locked: (node: String, trace: ExitTrace, delay: Int)? = nil
        for cand in sortedOK.prefix(6) {
            let name = cand.name
            let delay = cand.gptMs
            busyMessage = "正在双校验 GPT + Gemini：\(name)（\(delay)ms）…"
            do {
                try client.selectProxy(group: Constants.openAIGroupName, node: name)
                try? client.selectProxy(group: Constants.geminiGroupName, node: name)
                _ = client.closeMatchingConnections(hostsContaining: ["chatgpt.com/cdn-cgi"])
                try? await Task.sleep(nanoseconds: 250_000_000)
                if let trace = await ProxyHTTP.fetchChatGPTTrace(proxyPort: mixedPort, timeoutSeconds: 6) {
                    if let idx = supportedNodes.firstIndex(where: { $0.name == name }) {
                        supportedNodes[idx].verifiedExitLoc = trace.loc
                        supportedNodes[idx].verifiedColo = trace.colo
                        supportedNodes[idx].verifiedIP = trace.ip
                    }
                    if trace.isOpenAISupported && trace.latencyMs < 2500 {
                        locked = (name, trace, delay)
                        break
                    } else if trace.isOpenAISupported && locked == nil {
                        // Keep as fallback if no sub-2.5s candidate passes
                        locked = (name, trace, delay)
                    } else if !trace.isOpenAISupported {
                        appendLog(.warning, "跳过节点 \(name)：实际出口地区为 \(trace.loc)（OpenAI 不支持）")
                    }
                }
            } catch {
                appendLog(.warning, "校验节点 \(name) 出错：\(error.localizedDescription)")
            }
        }

        guard let winner = locked else {
            lastError = "前 6 个最快节点均未能通过 OpenAI 支持地区校验，请尝试更换地区或节点"
            appendLog(.error, lastError!)
            return
        }

        settings.lockedNode = winner.node
        manager.saveSettings(settings)
        currentExitTrace = winner.trace
        currentOpenAINode = winner.node

        // Persist locked node into Script.js + profiles.yaml + live clash-verge.yaml
        _ = try? manager.enableRouting(bundle: ruleBundle, settings: settings, lockedNode: winner.node)
        await refreshState()

        let regionText = NodeClassifier.countryDisplayName(winner.trace.loc)
        appendLog(.success, "已锁定最佳 GPT 位置：\(regionText) · \(winner.trace.colo) · \(winner.delay)ms · 节点「\(winner.node)」")
    }

    func selectManualNode(_ nodeName: String) async {
        guard !isBusy else { return }
        lastError = nil
        settings.lockedNode = (nodeName == Constants.openAIAutoGroupName) ? "" : nodeName
        manager.saveSettings(settings)

        if !routingEnabled {
            await setRoutingEnabled(true)
            return
        }
        guard let sock = AppPaths.detect().socketPath else { return }
        let client = MihomoClient(socketPath: sock)
        let node = nodeName
        let geminiTarget = (nodeName == Constants.openAIAutoGroupName) ? Constants.geminiAutoGroupName : nodeName
        do {
            try client.selectProxy(group: Constants.openAIGroupName, node: node)
            try? client.selectProxy(group: Constants.geminiGroupName, node: geminiTarget)
            manager.updateProfilesYAMLSelection(group: Constants.openAIGroupName, node: node)
            manager.updateProfilesYAMLSelection(group: Constants.geminiGroupName, node: geminiTarget)
            // Update Script.js so subscription updates preserve choice
            let existing = (try? String(contentsOf: paths.vergeGlobalScript, encoding: .utf8)) ?? ""
            let updatedScript = VergeConfigManager.buildGlobalScript(
                existingScript: existing,
                bundle: ruleBundle,
                preferredRegion: preferredRegion,
                lockedNode: settings.lockedNode,
                includeGeosite: FileManager.default.fileExists(atPath: paths.vergeGeoSite.path) && ruleBundle.includeGeositeOpenAI,
                enableSafeTUN: settings.enableSafeTUN || tunEnabled
            )
            try updatedScript.write(to: paths.vergeGlobalScript, atomically: true, encoding: .utf8)
            _ = client.closeMatchingConnections(hostsContaining: ["chatgpt", "openai", "gemini", "signaler-pa"])
            currentOpenAINode = nodeName
            currentExitTrace = await ProxyHTTP.fetchChatGPTTrace(proxyPort: mixedPort, timeoutSeconds: 6)
            let loc = currentExitTrace.map { "\(NodeClassifier.countryDisplayName($0.loc)) (\($0.latencyMs)ms)" } ?? "校验中"
            appendLog(.success, "已切换 OpenAI 专线节点为「\(nodeName)」 · 当前出口：\(loc)")
        } catch {
            lastError = error.localizedDescription
            appendLog(.error, "切换节点失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Live Verification Tests

    func runVerificationTests() async {
        guard !isBusy else { return }
        lastError = nil
        isBusy = true
        busyMessage = "正在执行连通性与分流规则实测…"
        defer {
            isBusy = false
            busyMessage = ""
        }

        for i in checkItems.indices {
            checkItems[i].status = .running
            checkItems[i].detail = "检测中…"
            checkItems[i].latencyMs = nil
        }

        let sock = AppPaths.detect().socketPath
        let client = sock.map { MihomoClient(socketPath: $0) }

        // Helper to inspect recent matching connection chain in Mihomo
        func findChain(hostSubstring: String) -> (chains: [String], rule: String)? {
            guard let conns = client?.connections() else { return nil }
            let target = hostSubstring.lowercased()
            for c in conns.reversed() {
                let meta = c["metadata"] as? [String: Any] ?? [:]
                let host = (meta["host"] as? String ?? "").lowercased()
                if host.contains(target) {
                    let chains = (c["chains"] as? [String]) ?? []
                    let rule = (c["rule"] as? String) ?? ""
                    return (chains, rule)
                }
            }
            return nil
        }

        // 1. Domestic direct check
        do {
            let (status, _, ms) = try await ProxyHTTP.fetch(urlString: "https://www.baidu.com", proxyPort: mixedPort, timeoutSeconds: 8)
            let hit = findChain(hostSubstring: "baidu.com")
            let isDirect = (hit?.chains.first == "DIRECT") || (hit?.chains.contains("DIRECT") == true)
            if (200...399).contains(status) && (currentMode == "rule" && isDirect) {
                checkItems[0] = CheckItem(id: "domestic", title: "国内直连分流", subtitle: "baidu.com 应走 DIRECT，不消耗代理流量", status: .passed, detail: "HTTP \(status) · 命中 DIRECT（直连）", latencyMs: ms)
            } else if (200...399).contains(status) && currentMode != "rule" {
                checkItems[0] = CheckItem(id: "domestic", title: "国内直连分流", subtitle: "baidu.com 应走 DIRECT，不消耗代理流量", status: .warning, detail: "HTTP \(status) · 当前为 \(modeDisplayName(currentMode))，建议开启分流", latencyMs: ms)
            } else {
                checkItems[0] = CheckItem(id: "domestic", title: "国内直连分流", subtitle: "baidu.com 应走 DIRECT，不消耗代理流量", status: .warning, detail: "HTTP \(status) · 链路：\(hit?.chains.joined(separator: " → ") ?? "未知")", latencyMs: ms)
            }
        } catch {
            checkItems[0] = CheckItem(id: "domestic", title: "国内直连分流", subtitle: "baidu.com 应走 DIRECT，不消耗代理流量", status: .failed, detail: error.localizedDescription, latencyMs: nil)
        }

        // 2. ChatGPT Web + exit region trace
        if let trace = await ProxyHTTP.fetchChatGPTTrace(proxyPort: mixedPort, timeoutSeconds: 8) {
            currentExitTrace = trace
            let hit = findChain(hostSubstring: "chatgpt.com")
            let viaDedicated = hit?.chains.contains(Constants.openAIGroupName) ?? false
            let locLabel = NodeClassifier.countryDisplayName(trace.loc)
            if trace.isOpenAISupported && viaDedicated {
                checkItems[1] = CheckItem(id: "chatgpt", title: "ChatGPT 网页版", subtitle: "chatgpt.com 出口地区与专属规则命中", status: .passed, detail: "\(locLabel) · \(trace.colo) · 已命中「\(Constants.openAIGroupName)」", latencyMs: trace.latencyMs)
            } else if trace.isOpenAISupported {
                checkItems[1] = CheckItem(id: "chatgpt", title: "ChatGPT 网页版", subtitle: "chatgpt.com 出口地区与专属规则命中", status: .warning, detail: "\(locLabel) · 链路：\(hit?.chains.joined(separator: " → ") ?? "GLOBAL")", latencyMs: trace.latencyMs)
            } else {
                checkItems[1] = CheckItem(id: "chatgpt", title: "ChatGPT 网页版", subtitle: "chatgpt.com 出口地区与专属规则命中", status: .failed, detail: "当前出口 \(locLabel) 不支持 OpenAI", latencyMs: trace.latencyMs)
            }
        } else {
            checkItems[1] = CheckItem(id: "chatgpt", title: "ChatGPT 网页版", subtitle: "chatgpt.com 出口地区与专属规则命中", status: .failed, detail: "无法访问 chatgpt.com/cdn-cgi/trace", latencyMs: nil)
        }

        // 3. OpenAI API reachability (401/403/404 JSON without key still proves reachable & unblocked vs geo-block)
        do {
            let (status, data, ms) = try await ProxyHTTP.fetch(urlString: "https://api.openai.com/v1/models", proxyPort: mixedPort, timeoutSeconds: 8)
            let body = (String(data: data, encoding: .utf8) ?? "").lowercased()
            let hit = findChain(hostSubstring: "api.openai.com")
            let viaDedicated = hit?.chains.contains(Constants.openAIGroupName) ?? false
            let geoBlocked = body.contains("unsupported_country") || body.contains("country, region, or territory not supported")
            if geoBlocked {
                checkItems[2] = CheckItem(id: "openai_api", title: "OpenAI API", subtitle: "api.openai.com 连通性与专线命中", status: .failed, detail: "地区被 OpenAI 拒绝，请更换节点", latencyMs: ms)
            } else if status == 401 || (200...299).contains(status) {
                let tag = viaDedicated ? "已命中专属分流" : (hit?.chains.joined(separator: " → ") ?? "未知")
                checkItems[2] = CheckItem(id: "openai_api", title: "OpenAI API", subtitle: "api.openai.com 连通性与专线命中", status: viaDedicated ? .passed : .warning, detail: "连通正常 (HTTP \(status)) · \(tag)", latencyMs: ms)
            } else {
                checkItems[2] = CheckItem(id: "openai_api", title: "OpenAI API", subtitle: "api.openai.com 连通性与专线命中", status: .warning, detail: "HTTP \(status) · \(hit?.chains.joined(separator: " → ") ?? "")", latencyMs: ms)
            }
        } catch {
            checkItems[2] = CheckItem(id: "openai_api", title: "OpenAI API", subtitle: "api.openai.com 连通性与专线命中", status: .failed, detail: error.localizedDescription, latencyMs: nil)
        }

        // 4. Gemini Web + Google APIs (must hit ✨ Gemini 专线 and never HK!)
        do {
            let (status, _, ms) = try await ProxyHTTP.fetch(urlString: "https://gemini.google.com/app", proxyPort: mixedPort, timeoutSeconds: 8)
            let (apiStatus, _, _) = (try? await ProxyHTTP.fetch(urlString: "https://daily-cloudcode-pa.googleapis.com", proxyPort: mixedPort, timeoutSeconds: 8)) ?? (0, Data(), 0)
            let hit = findChain(hostSubstring: "gemini.google.com") ?? findChain(hostSubstring: "googleapis.com")
            let viaGemini = hit?.chains.contains(Constants.geminiGroupName) ?? false
            let hitHK = hit?.chains.contains { NodeClassifier.classify($0).regionCode == "HK" } ?? false
            if (200...399).contains(status) && viaGemini && !hitHK {
                checkItems[3] = CheckItem(id: "gemini", title: "Gemini 网页与 API", subtitle: "gemini.google.com 与 googleapis 专线命中（排除香港）", status: .passed, detail: "HTTP \(status) · API \(apiStatus) · 已命中「\(Constants.geminiGroupName)」", latencyMs: ms)
            } else if hitHK {
                checkItems[3] = CheckItem(id: "gemini", title: "Gemini 网页与 API", subtitle: "gemini.google.com 与 googleapis 专线命中（排除香港）", status: .failed, detail: "命中了香港节点：\(hit?.chains.joined(separator: " → ") ?? "")", latencyMs: ms)
            } else if (200...399).contains(status) {
                checkItems[3] = CheckItem(id: "gemini", title: "Gemini 网页与 API", subtitle: "gemini.google.com 与 googleapis 专线命中（排除香港）", status: .warning, detail: "HTTP \(status) · 链路：\(hit?.chains.joined(separator: " → ") ?? "未知")", latencyMs: ms)
            } else {
                checkItems[3] = CheckItem(id: "gemini", title: "Gemini 网页与 API", subtitle: "gemini.google.com 与 googleapis 专线命中（排除香港）", status: .failed, detail: "HTTP \(status) · 连接失败", latencyMs: ms)
            }
        } catch {
            checkItems[3] = CheckItem(id: "gemini", title: "Gemini 网页与 API", subtitle: "gemini.google.com 与 googleapis 专线命中（排除香港）", status: .failed, detail: error.localizedDescription, latencyMs: nil)
        }

        // 5. Desktop ChatGPT / Codex detection & process rule
        let foundApps = ChatGPTLocator.findAll(customPath: settings.customChatGPTPath)
        chatGPTApps = foundApps
        chatGPTAppDetectedPath = foundApps.first?.path
        let appPath = foundApps.first?.path
        let sourceTag = foundApps.first.map { " · 来源：\($0.source)" } ?? ""
        let hasProcessRule = ruleBundle.rules.contains { $0.contains("ChatGPT") }
        if let path = appPath, hasProcessRule && routingEnabled {
            checkItems[4] = CheckItem(id: "desktop_app", title: "桌面端 ChatGPT / Codex", subtitle: "应用路径探测与进程分流规则", status: .passed, detail: "已锁定 \(path)\(sourceTag)\(tunEnabled ? "（TUN + 域名双保障）" : "（建议在 Clash Verge 开启 TUN）")", latencyMs: nil)
        } else if let path = appPath {
            checkItems[4] = CheckItem(id: "desktop_app", title: "桌面端 ChatGPT / Codex", subtitle: "应用路径探测与进程分流规则", status: .warning, detail: "已检测到 \(path)\(sourceTag)，开启分流后自动生效", latencyMs: nil)
        } else if routingEnabled {
            checkItems[4] = CheckItem(id: "desktop_app", title: "桌面端 ChatGPT / Codex", subtitle: "应用路径探测与进程分流规则", status: .passed, detail: "未检测到桌面端（网页版 + 通用 ChatGPT 进程规则已生效，可点右侧手动选择）", latencyMs: nil)
        } else {
            checkItems[4] = CheckItem(id: "desktop_app", title: "桌面端 ChatGPT / Codex", subtitle: "应用路径探测与进程分流规则", status: .idle, detail: "未检测到桌面端，开启后网页版分流自动生效（可手动指定）", latencyMs: nil)
        }

        appendLog(.info, "连通性与分流测试已完成")
    }

    // MARK: - GitHub Rules Update & Utilities

    func updateRulesFromGitHub() async {
        guard !isBusy else { return }
        lastError = nil
        isBusy = true
        busyMessage = "正在从 GitHub 同步最新 OpenAI 分流规则…"
        defer {
            isBusy = false
            busyMessage = ""
        }
        do {
            let updated = try await manager.updateRulesFromGitHub(proxyPort: isConnected ? mixedPort : nil)
            ruleBundle = updated
            appendLog(.success, "已从 GitHub 同步 \(updated.rules.count) 条最新规则")
            if routingEnabled {
                _ = try manager.enableRouting(bundle: updated, settings: settings, lockedNode: settings.lockedNode)
                appendLog(.success, "已热更新并重新加载 Clash Verge 规则")
            }
            await refreshState()
        } catch {
            lastError = error.localizedDescription
            appendLog(.error, error.localizedDescription)
        }
    }

    func restoreOriginalBackup() async {
        guard !isBusy else { return }
        lastError = nil
        isBusy = true
        busyMessage = "正在恢复初始备份…"
        defer {
            isBusy = false
            busyMessage = ""
        }
        do {
            try manager.restoreFromInitialBackup()
            settings.lockedNode = ""
            manager.saveSettings(settings)
            currentExitTrace = nil
            appendLog(.success, "已恢复至启用分流前的初始 Clash Verge 配置")
            await refreshState()
        } catch {
            lastError = error.localizedDescription
            appendLog(.error, error.localizedDescription)
        }
    }

    func openClashVerge() {
        if let appURL = AppPaths.detect().clashVergeApp {
            NSWorkspace.shared.open(appURL)
        } else {
            lastError = "未找到 Clash Verge.app"
        }
    }

    func pickChatGPTAppManually() {
        let panel = NSOpenPanel()
        panel.title = "选择你的 ChatGPT 或 Codex 应用（.app）"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        if #available(macOS 12.0, *) {
            panel.allowedContentTypes = [.applicationBundle]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.customChatGPTPath = url.path
        manager.saveSettings(settings)
        chatGPTApps = ChatGPTLocator.findAll(customPath: url.path)
        chatGPTAppDetectedPath = chatGPTApps.first?.path
        appendLog(.success, "已手动锁定桌面端位置：\(url.path)")
        if routingEnabled {
            Task {
                _ = try? manager.enableRouting(bundle: ruleBundle, settings: settings, lockedNode: settings.lockedNode)
                await refreshState()
            }
        }
    }

    func exportForFriend() {
        let savePanel = NSSavePanel()
        savePanel.title = "导出 GPT分流助手 给朋友"
        savePanel.nameFieldStringValue = "GPT分流助手-Mac分享版.zip"
        savePanel.canCreateDirectories = true
        guard savePanel.runModal() == .OK, let dest = savePanel.url else { return }

        let appURL = Bundle.main.bundleURL
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gpt_router_export_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let copiedApp = tempDir.appendingPathComponent("\(Constants.appName).app")
            try FileManager.default.copyItem(at: appURL, to: copiedApp)
            let readme = """
            # GPT分流助手（Mac 分享版）使用说明

            1. 将 `GPT分流助手.app` 拖到「应用程序」或「桌面」。
            2. 首次打开若 macOS 提示“无法验证开发者”（因为是本地自编译工具，未上架 App Store）：
               - 方法 A：右键点击图标 -> 选择「打开」-> 再次点击「打开」。
               - 方法 B：在终端执行：`xattr -cr ~/Desktop/GPT分流助手.app`（如果放在应用程序目录，请改成 `/Applications/GPT分流助手.app`）。
            3. 确保已打开 **Clash Verge** 并导入你自己的机场订阅（本软件不包含任何个人订阅信息，完全自动适配你的订阅节点）。
            4. 打开 `GPT分流助手`，开启主开关即可自动：
               - 切换 Clash Verge 为 **规则模式**（国内直连、海外走代理）
               - 注入来自 GitHub（`blackmatrix7/ios_rule_script` + `MetaCubeX/meta-rules-dat`）的 OpenAI / ChatGPT 分流规则
               - 自动排除香港/内地等不支持 OpenAI 的节点，并锁定延迟最低且验证可用的 GPT 节点
               - 兼容网页版 ChatGPT 及桌面端 ChatGPT.app / Codex
            5. 点击「运行连通性与分流测试」即可查看实测结果。
            """
            try readme.write(to: tempDir.appendingPathComponent("使用说明.md"), atomically: true, encoding: .utf8)

            try? FileManager.default.removeItem(at: dest)
            let zipProc = Process()
            zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            zipProc.arguments = ["-c", "-k", "--sequesterRsrc", tempDir.path, dest.path]
            try zipProc.run()
            zipProc.waitUntilExit()
            if zipProc.terminationStatus == 0 {
                appendLog(.success, "已导出分享包：\(dest.path)")
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } else {
                lastError = "打包失败（ditto exit \(zipProc.terminationStatus)）"
            }
        } catch {
            lastError = "导出失败：\(error.localizedDescription)"
        }
    }

    func modeDisplayName(_ mode: String) -> String {
        switch mode.lowercased() {
        case "rule": return "规则模式"
        case "global": return "全局模式"
        case "direct": return "直连模式"
        default: return mode
        }
    }
}
