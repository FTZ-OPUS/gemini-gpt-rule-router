import SwiftUI
import AppKit

struct GPTRouterHelperApp: App {
    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup(Constants.appName) {
            ContentView()
        }
        .windowResizability(.contentSize)
    }
}

enum CLIRunner {
    @MainActor
    static func run(args: [String]) async -> Int32 {
        let cmd = args[0]
        let vm = RouterViewModel()
        switch cmd {
        case "status":
            await vm.refreshState()
            let info: [String: Any] = [
                "connected": vm.isConnected,
                "version": vm.clashVersion,
                "mode": vm.currentMode,
                "profile": vm.activeProfileName,
                "routingEnabled": vm.routingEnabled,
                "scriptInstalled": vm.scriptInstalled,
                "currentOpenAINode": vm.currentOpenAINode,
                "currentAutoBestNode": vm.currentAutoBestNode,
                "supportedNodeCount": vm.supportedNodes.count,
                "excludedNodeCount": vm.excludedNodeCount,
                "chatGPTAppPath": vm.chatGPTAppDetectedPath ?? "",
                "tunEnabled": vm.tunEnabled,
                "chatGPTAppSources": vm.chatGPTApps.map { ["path": $0.path, "bundleId": $0.bundleId, "executable": $0.executable, "source": $0.source] },
                "ruleCount": vm.ruleBundle.rules.count,
                "geminiRuleCount": vm.ruleBundle.geminiRules?.count ?? 0,
            ]
            printJSON(info)
            return 0

        case "enable":
            await vm.refreshState()
            await vm.setRoutingEnabled(true)
            let out: [String: Any] = [
                "routingEnabled": vm.routingEnabled,
                "mode": vm.currentMode,
                "lockedNode": vm.currentOpenAINode,
                "exitLoc": vm.currentExitTrace?.loc ?? "",
                "exitColo": vm.currentExitTrace?.colo ?? "",
                "exitIP": vm.currentExitTrace?.ip ?? "",
                "exitLatencyMs": vm.currentExitTrace?.latencyMs ?? -1,
                "error": vm.lastError ?? "",
            ]
            printJSON(out)
            return vm.lastError == nil ? 0 : 1

        case "disable":
            await vm.refreshState()
            await vm.setRoutingEnabled(false)
            printJSON([
                "routingEnabled": vm.routingEnabled,
                "mode": vm.currentMode,
                "error": vm.lastError ?? "",
            ])
            return vm.lastError == nil ? 0 : 1

        case "auto-lock":
            await vm.refreshState()
            if args.count > 1, let pref = RegionPreference(rawValue: args[1].uppercased()) {
                vm.preferredRegion = pref
            }
            await vm.autoLockBestNode()
            printJSON([
                "lockedNode": vm.currentOpenAINode,
                "exitLoc": vm.currentExitTrace?.loc ?? "",
                "exitColo": vm.currentExitTrace?.colo ?? "",
                "exitLatencyMs": vm.currentExitTrace?.latencyMs ?? -1,
                "error": vm.lastError ?? "",
            ])
            return vm.lastError == nil ? 0 : 1

        case "test":
            await vm.refreshState()
            await vm.runVerificationTests()
            let items = vm.checkItems.map { item -> [String: Any] in
                [
                    "id": item.id,
                    "title": item.title,
                    "status": "\(item.status)",
                    "detail": item.detail,
                    "latencyMs": item.latencyMs ?? -1,
                ]
            }
            printJSON([
                "mode": vm.currentMode,
                "routingEnabled": vm.routingEnabled,
                "currentOpenAINode": vm.currentOpenAINode,
                "checks": items,
            ])
            return vm.checkItems.contains(where: { $0.status == .failed }) ? 1 : 0

        case "update-rules":
            await vm.refreshState()
            await vm.updateRulesFromGitHub()
            printJSON([
                "ruleCount": vm.ruleBundle.rules.count,
                "updatedAt": vm.ruleBundle.updatedAt,
                "error": vm.lastError ?? "",
            ])
            return vm.lastError == nil ? 0 : 1

        case "restore":
            await vm.restoreOriginalBackup()
            printJSON([
                "mode": vm.currentMode,
                "routingEnabled": vm.routingEnabled,
                "error": vm.lastError ?? "",
            ])
            return vm.lastError == nil ? 0 : 1

        case "selftest":
            return runSelfTests()

        case "emit-script":
            let mgr = VergeConfigManager()
            let bundle = mgr.loadRuleBundle()
            let js = VergeConfigManager.buildGlobalScript(
                existingScript: "",
                bundle: bundle,
                preferredRegion: .auto,
                lockedNode: "🇯🇵日本高速-亚马逊",
                includeGeosite: true
            )
            print(js)
            return 0

        default:
            fputs("Unknown CLI command: \(cmd)\n", stderr)
            return 2
        }
    }

    private static func runSelfTests() -> Int32 {
        var failures: [String] = []
        func assert(_ cond: Bool, _ msg: String) {
            if !cond { failures.append(msg) }
        }

        // 1. NodeClassifier checks (transit tags & Taiwan flag quirk!)
        let jpTransitHK = NodeClassifier.classify("🇯🇵日本高速01 |HK-BGP")
        assert(jpTransitHK.regionCode == "JP" && jpTransitHK.isSupportedStatic, "JP via HK-BGP should be supported JP")

        let usTransitHK = NodeClassifier.classify("🇺🇸美国高速01 |HK-BGP")
        assert(usTransitHK.regionCode == "US" && usTransitHK.isSupportedStatic, "US via HK-BGP should be supported US")

        let twFlagCN = NodeClassifier.classify("🇨🇳台湾高速 |HK-BGP")
        assert(twFlagCN.regionCode == "TW" && twFlagCN.isSupportedStatic, "Taiwan with CN flag should be supported TW")

        let hkDirect = NodeClassifier.classify("🇭🇰香港高速-亚马逊")
        assert(hkDirect.regionCode == "HK" && !hkDirect.isSupportedStatic, "HK exit must be excluded")

        let cnExit = NodeClassifier.classify("🇨🇳上海电信")
        assert(cnExit.regionCode == "CN" && !cnExit.isSupportedStatic, "CN exit must be excluded")

        let infoNode = NodeClassifier.classify("剩余流量：120GB")
        assert(!infoNode.isSupportedStatic, "Info node must be excluded")

        let expireNode = NodeClassifier.classify("套餐到期：2027-01-01")
        assert(!expireNode.isSupportedStatic, "Expire node must be excluded")

        let deIranUser = NodeClassifier.classify("🇩🇪德国-直连-伊朗用户用")
        assert(deIranUser.regionCode == "DE" && deIranUser.isSupportedStatic && deIranUser.isLowPriority, "DE for Iran users should be supported but low priority")

        // 2. YAML patch idempotency & flow-YAML support check
        let sampleFlowYAML = """
        mode: global
        mixed-port: 7897
        proxies:
        - { name: '🇭🇰香港高速01 |HK-BGP', type: ss, server: example.com, port: 443 }
        - { name: '🇯🇵日本高速01 |HK-BGP', type: ss, server: example.com, port: 443 }
        - { name: '🇺🇸美国节点''A', type: ss, server: example.com, port: 443 }
        proxy-groups:
        - { name: '测试机场', type: select, proxies: ['自动选择', '🇭🇰香港高速01 |HK-BGP'] }
        rules:
        - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
        - DOMAIN-SUFFIX,local,DIRECT
        - DOMAIN-KEYWORD,admarvel,REJECT
        - DOMAIN-SUFFIX,baidu.com,DIRECT
        - MATCH,测试机场
        """
        let mgr = VergeConfigManager()
        let bundle = mgr.loadRuleBundle()
        do {
            let p1 = try VergeConfigManager.patchClashYAML(sampleFlowYAML, bundle: bundle, preferredRegion: .auto, lockedNode: "🇯🇵日本高速01 |HK-BGP", includeGeosite: false, targetMode: "rule", enableSafeTUN: true)
            let p2 = try VergeConfigManager.patchClashYAML(p1.yaml, bundle: bundle, preferredRegion: .auto, lockedNode: "🇯🇵日本高速01 |HK-BGP", includeGeosite: false, targetMode: "rule", enableSafeTUN: true)
            assert(p1.yaml == p2.yaml, "patchClashYAML must be 100% idempotent")
            assert(p1.yaml.contains("mode: rule"), "mode must be rule")
            assert(p1.yaml.contains("'🇺🇸美国节点''A'"), "single quotes in node name must be YAML-escaped")
            assert(p1.yaml.contains("IP-CIDR,24.199.123.28/32,\(Constants.openAIGroupName),no-resolve"), "IP-CIDR no-resolve must follow proxy group name")
            assert(p1.yaml.contains(Constants.geminiGroupName), "Gemini group must be injected")
            assert(p1.yaml.contains("DOMAIN-SUFFIX,gemini.google.com,\(Constants.geminiGroupName)"), "Gemini rule must be injected")
            assert(p1.yaml.contains("100.64.0.0/10"), "Safe TUN must exclude Tailscale CGNAT")
            let stripped = VergeConfigManager.stripManagedYAML(p1.yaml, newMode: "global")
            assert(!stripped.contains(Constants.openAIGroupName), "stripManagedYAML must remove OpenAI group")
            assert(!stripped.contains(Constants.geminiGroupName), "stripManagedYAML must remove Gemini group")
            assert(!stripped.contains("IP-CIDR,24.199.123.28/32"), "stripManagedYAML must remove IP-CIDR rules with trailing no-resolve")
            assert(stripped.contains("mode: global"), "stripManagedYAML must restore mode")
            let localIdx = p1.yaml.range(of: "DOMAIN-SUFFIX,local,DIRECT")?.lowerBound
            let gptIdx = p1.yaml.range(of: "DOMAIN-SUFFIX,chatgpt.com")?.lowerBound
            assert(localIdx != nil && gptIdx != nil && localIdx! < gptIdx!, "local rule must stay before OpenAI rules")
            let baiduIdx = p1.yaml.range(of: "DOMAIN-SUFFIX,baidu.com,DIRECT")?.lowerBound
            assert(baiduIdx != nil && gptIdx != nil && gptIdx! < baiduIdx!, "OpenAI rules must precede generic rules")
        } catch {
            failures.append("patchClashYAML threw: \(error.localizedDescription)")
        }

        // 3. Script.js round-trip & custom user script preservation
        let customScript = """
        function main(config, profileName) {
          config.customTag = "keep-me";
          return config;
        }
        """
        let built = VergeConfigManager.buildGlobalScript(existingScript: customScript, bundle: bundle, preferredRegion: .jp, lockedNode: "🇯🇵日本高速-亚马逊", includeGeosite: true)
        assert(built.contains("__gptRouterPrevMain"), "Custom user script must be chained")
        assert(built.contains(Constants.scriptStartMarker), "Script must contain start marker")
        let restored = VergeConfigManager.stripManagedScript(built)
        assert(restored.contains("keep-me") && !restored.contains(Constants.scriptStartMarker), "stripManagedScript must restore custom user script cleanly")

        // 4. Dynamic ChatGPTLocator rule generation test (handles renamed .app in any folder!)
        let renamedApp = DiscoveredApp(path: "/Users/friend/Downloads/MyCustomGPT.app", bundleId: "com.openai.codex", executable: "MyGPTBin", source: "测试")
        let dynRules = ChatGPTLocator.dynamicProcessRules(for: [renamedApp])
        assert(dynRules.contains("PROCESS-PATH-REGEX,(?i)MyCustomGPT\\.app/"), "Renamed .app must generate dynamic PROCESS-PATH-REGEX rule")
        assert(dynRules.contains("PROCESS-NAME,MyGPTBin"), "Renamed executable must generate dynamic PROCESS-NAME rule")

        // 5. Clash Verge 2.6.0 alphabetically sorted YAML keys test (alterId before name!)
        let sortedYAML = """
        mode: global
        mixed-port: 7897
        proxies:
        - alterId: 0
          cipher: auto
          name: '🇭🇰香港高速-亚马逊'
          port: 443
          type: vless
        - alterId: 0
          cipher: auto
          name: '🇯🇵日本高速-亚马逊'
          port: 443
          type: vless
        proxy-groups:
        - name: 大佬云
          proxies:
          - DIRECT
          type: select
        rules:
        - DOMAIN-SUFFIX,local,DIRECT
        - MATCH,大佬云
        """
        do {
            let sp = try VergeConfigManager.patchClashYAML(sortedYAML, bundle: bundle, preferredRegion: .auto, lockedNode: "🇯🇵日本高速-亚马逊", includeGeosite: false, targetMode: "rule", enableSafeTUN: true)
            assert(sp.yaml.contains(Constants.openAIGroupName) && sp.yaml.contains(Constants.geminiGroupName), "Alphabetical YAML must parse proxies and inject both groups")
            assert(!sp.yaml.contains("url-test\n  url: 'https://chatgpt.com/cdn-cgi/trace'\n  interval: 300\n  tolerance: 50\n  proxies:\n  - '🇭🇰香港"), "HK must be excluded from auto group on alphabetical YAML")
        } catch {
            failures.append("Alphabetical YAML patch threw: \(error.localizedDescription)")
        }

        printJSON([
            "passed": failures.isEmpty,
            "failureCount": failures.count,
            "failures": failures,
        ])
        return failures.isEmpty ? 0 : 1
    }

    private static func printJSON(_ obj: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    }
}

@main
struct EntryPoint {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--cli" {
            let subArgs = Array(args.dropFirst())
            let sem = DispatchSemaphore(value: 0)
            var exitCode: Int32 = 0
            Task { @MainActor in
                exitCode = await CLIRunner.run(args: subArgs.isEmpty ? ["status"] : subArgs)
                sem.signal()
            }
            // Pump main RunLoop so @MainActor tasks execute cleanly in CLI mode
            while sem.wait(timeout: .now()) == .timedOut {
                RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
            }
            exit(exitCode)
        } else {
            GPTRouterHelperApp.main()
        }
    }
}
