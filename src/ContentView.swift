import SwiftUI

struct ContentView: View {
    @StateObject private var vm = RouterViewModel()
    @State private var showLogs = false
    @State private var showRestoreConfirm = false

    private let accentEmerald = Color(red: 0.06, green: 0.78, blue: 0.56)
    private let accentTeal = Color(red: 0.08, green: 0.65, blue: 0.75)

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(nsColor: .windowBackgroundColor), Color(nsColor: .underPageBackgroundColor)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 14) {
                    headerView
                    heroToggleCard
                    locationLockCard
                    verificationCard
                    ruleSourceCard
                    if showLogs {
                        logsCard
                    }
                }
                .padding(18)
            }

            if vm.isBusy {
                busyOverlay
            }
        }
        .frame(minWidth: 580, idealWidth: 610, minHeight: 720, idealHeight: 780)
        .task {
            await vm.refreshState()
            if vm.isConnected && vm.routingEnabled {
                vm.currentExitTrace = await ProxyHTTP.fetchChatGPTTrace(proxyPort: vm.mixedPort, timeoutSeconds: 5)
            }
        }
        .alert("恢复初始 Clash Verge 配置", isPresented: $showRestoreConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认恢复", role: .destructive) {
                Task { await vm.restoreOriginalBackup() }
            }
        } message: {
            Text("这将恢复到首次启用本工具前备份的 Script.js、config.yaml、clash-verge.yaml 与 profiles.yaml。")
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(spacing: 12) {
            if let icon = NSImage(named: "AppIcon") ?? NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .shadow(color: accentEmerald.opacity(0.25), radius: 8, y: 3)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(Constants.appName)
                        .font(.system(size: 20, weight: .bold))
                    statusBadge(
                        text: vm.isConnected ? "已连接" : "未连接",
                        color: vm.isConnected ? accentEmerald : .orange
                    )
                }
                Text("Clash Verge 规则模式 · OpenAI & Gemini 双专线智能分流")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                Task { await vm.refreshState() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .help("刷新状态")
        }
    }

    // MARK: - Hero Toggle Card

    private var heroToggleCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("OpenAI & Gemini 专属分流")
                            .font(.system(size: 16, weight: .semibold))
                        Text(heroSubtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(vm.routingEnabled ? accentEmerald : .secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { vm.routingEnabled },
                        set: { newVal in
                            Task { await vm.setRoutingEnabled(newVal) }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(accentEmerald)
                    .controlSize(.large)
                    .disabled(!vm.isConnected || vm.isBusy)
                }

                Divider()

                LazyVGrid(columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8),
                ], spacing: 8) {
                    infoPill(title: "当前订阅", value: vm.activeProfileName, icon: "doc.text")
                    infoPill(title: "运行模式", value: vm.modeDisplayName(vm.currentMode), icon: "arrow.triangle.branch", highlight: vm.currentMode == "rule")
                    infoPill(title: "内核", value: vm.clashVersion, icon: "cpu")
                    infoPill(
                        title: "桌面端",
                        value: vm.chatGPTAppDetectedPath != nil ? "已自动锁定" : "网页模式",
                        icon: "app.badge.checkmark",
                        highlight: vm.chatGPTAppDetectedPath != nil
                    )
                    .help(vm.chatGPTAppDetectedPath ?? "未检测到桌面端（网页版和通用 ChatGPT 进程规则仍自动生效，也可在下方手动指定 .app）")
                }

                if let err = vm.lastError, !err.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.system(size: 12))
                        Text(err)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button {
                            vm.lastError = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private var heroSubtitle: String {
        if !vm.isConnected {
            return "请先启动 Clash Verge，本工具将自动接管分流配置"
        }
        if vm.routingEnabled {
            return "规则模式 + 安全 TUN 运行中 · 国内直连，ChatGPT 与 Gemini 均避开香港节点"
        }
        if vm.currentMode == "global" {
            return "当前处于全局模式 · 打开开关自动切为规则模式并锁定 GPT 位置"
        }
        return "未启用专属分流 · 打开开关一键注入 GitHub OpenAI 规则"
    }

    // MARK: - Auto-Lock Location Card

    private var locationLockCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("GPT 位置自动锁定", systemImage: "location.viewfinder")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text("已过滤 \(vm.excludedNodeCount) 个不支持/信息节点")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                // Current locked exit readout
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(LinearGradient(colors: [accentEmerald.opacity(0.18), accentTeal.opacity(0.14)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 44, height: 44)
                        Image(systemName: vm.currentExitTrace?.isOpenAISupported == true ? "checkmark.shield.fill" : "globe.asia.australia.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(vm.currentExitTrace?.isOpenAISupported == true ? accentEmerald : accentTeal)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(currentExitTitle)
                                .font(.system(size: 14, weight: .semibold))
                            if let trace = vm.currentExitTrace {
                                statusBadge(
                                    text: trace.isOpenAISupported ? "OpenAI 可用" : "地区受限",
                                    color: trace.isOpenAISupported ? accentEmerald : .red
                                )
                            }
                        }
                        Text(currentExitDetail)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.7))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                // Region preference picker
                HStack(spacing: 8) {
                    Text("地区偏好")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 58, alignment: .leading)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(RegionPreference.allCases) { pref in
                                let selected = vm.preferredRegion == pref
                                Button {
                                    vm.preferredRegion = pref
                                } label: {
                                    Text(pref.label)
                                        .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(selected ? accentEmerald.opacity(0.18) : Color(nsColor: .controlBackgroundColor))
                                        .foregroundStyle(selected ? accentEmerald : .primary)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7)
                                                .stroke(selected ? accentEmerald.opacity(0.6) : Color.secondary.opacity(0.2), lineWidth: 1)
                                        )
                                        .clipShape(RoundedRectangle(cornerRadius: 7))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                // Manual node selector + Auto-lock CTA
                HStack(spacing: 10) {
                    Picker("锁定节点", selection: Binding(
                        get: { vm.currentOpenAINode.isEmpty ? Constants.openAIAutoGroupName : vm.currentOpenAINode },
                        set: { newNode in
                            Task { await vm.selectManualNode(newNode) }
                        }
                    )) {
                        Text("自动优选（最快可用节点）").tag(Constants.openAIAutoGroupName)
                        ForEach(vm.supportedNodes) { node in
                            Text(nodeDisplayLabel(node)).tag(node.name)
                        }
                    }
                    .labelsHidden()
                    .disabled(!vm.isConnected || vm.supportedNodes.isEmpty)

                    Button {
                        Task { await vm.autoLockBestNode() }
                    } label: {
                        Label("自动锁定最佳位置", systemImage: "scope")
                            .font(.system(size: 12.5, weight: .semibold))
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accentEmerald)
                    .disabled(!vm.isConnected || vm.isBusy)
                }
            }
        }
    }

    private var currentExitTitle: String {
        if let trace = vm.currentExitTrace {
            let colo = trace.colo.isEmpty ? "" : " · \(trace.colo)"
            return "\(NodeClassifier.countryDisplayName(trace.loc))\(colo) · \(trace.latencyMs)ms"
        }
        if !vm.currentOpenAINode.isEmpty {
            return vm.currentOpenAINode
        }
        return "尚未锁定出口"
    }

    private var currentExitDetail: String {
        if !vm.currentOpenAINode.isEmpty {
            let extra = vm.currentOpenAINode == Constants.openAIAutoGroupName && !vm.currentAutoBestNode.isEmpty
                ? "（当前自动选中：\(vm.currentAutoBestNode)）"
                : ""
            return "专线节点：\(vm.currentOpenAINode)\(extra)"
        }
        return "点击「自动锁定最佳位置」将实测并锁定延迟最低的可用地区"
    }

    private func nodeDisplayLabel(_ node: ProxyNodeInfo) -> String {
        let d = node.delayMs.map { " (\($0)ms)" } ?? ""
        return "\(node.name)\(d)"
    }

    // MARK: - Verification Card

    private var verificationCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("连通性与分流实测", systemImage: "checkmark.circle.badge.questionmark")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Button {
                        Task { await vm.runVerificationTests() }
                    } label: {
                        Label("运行测试", systemImage: "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .disabled(!vm.isConnected || vm.isBusy)
                }

                VStack(spacing: 8) {
                    ForEach(vm.checkItems) { item in
                        HStack(spacing: 10) {
                            checkIcon(item.status)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(item.detail)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            if item.id == "desktop_app" {
                                Button("选择应用") {
                                    vm.pickChatGPTAppManually()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help("如果 ChatGPT 改过名字或放在移动硬盘等特殊位置，可手动指定 .app")
                            } else if let ms = item.latencyMs {
                                Text("\(ms) ms")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(ms < 250 ? accentEmerald : (ms < 600 ? .orange : .red))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color(nsColor: .controlBackgroundColor))
                                    .clipShape(Capsule())
                            }
                        }
                        .padding(8)
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func checkIcon(_ status: CheckStatus) -> some View {
        switch status {
        case .idle:
            Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        case .running:
            ProgressView().controlSize(.small)
        case .passed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(accentEmerald)
        case .warning:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    // MARK: - GitHub Rule Source Card

    private var ruleSourceCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("GitHub 开源规则引擎", systemImage: "shippingbox.fill")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text("\(vm.ruleBundle.rules.count + (vm.ruleBundle.geminiRules?.count ?? 0)) 条规则 · OpenAI + Gemini 双引擎")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(vm.ruleBundle.sources) { src in
                        HStack(spacing: 6) {
                            Image(systemName: "link")
                                .font(.system(size: 10))
                                .foregroundStyle(accentTeal)
                            Text(src.name)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            Spacer()
                            Text("\(src.count) 条源规则")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(8)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                HStack(spacing: 8) {
                    Button {
                        Task { await vm.updateRulesFromGitHub() }
                    } label: {
                        Label("更新规则", systemImage: "arrow.down.circle")
                            .font(.system(size: 11.5))
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.isBusy)

                    Button {
                        showRestoreConfirm = true
                    } label: {
                        Label("恢复初始备份", systemImage: "clock.arrow.circlepath")
                            .font(.system(size: 11.5))
                    }
                    .buttonStyle(.bordered)
                    .disabled(!vm.hasInitialBackup || vm.isBusy)

                    Button {
                        vm.openClashVerge()
                    } label: {
                        Label("Clash Verge", systemImage: "arrow.up.forward.app")
                            .font(.system(size: 11.5))
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button {
                        vm.exportForFriend()
                    } label: {
                        Label("导出给朋友", systemImage: "square.and.arrow.up")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .tint(accentTeal)
                }

                HStack {
                    Text("上次同步：\(vm.ruleBundle.updatedAt)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(showLogs ? "隐藏运行日志" : "查看运行日志") {
                        withAnimation(.easeInOut(duration: 0.2)) { showLogs.toggle() }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }
            }
        }
    }

    // MARK: - Logs Card

    private var logsCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 6) {
                Text("运行日志")
                    .font(.system(size: 12.5, weight: .semibold))
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(vm.logs.prefix(20)) { entry in
                        HStack(alignment: .top, spacing: 6) {
                            Text(entry.timestamp)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Text(entry.message)
                                .font(.system(size: 11))
                                .foregroundStyle(logColor(entry.level))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private func logColor(_ level: LogEntry.Level) -> Color {
        switch level {
        case .info: return .primary
        case .success: return accentEmerald
        case .warning: return .orange
        case .error: return .red
        }
    }

    // MARK: - Helpers

    private func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(14)
            .background(.regularMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.05), radius: 8, y: 2)
    }

    private func infoPill(title: String, value: String, icon: String, highlight: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5))
                Text(title)
                    .font(.system(size: 10))
            }
            .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(highlight ? accentEmerald : .primary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func statusBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.14))
            .clipShape(Capsule())
    }

    private var busyOverlay: some View {
        ZStack {
            Color.black.opacity(0.22).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text(vm.busyMessage.isEmpty ? "处理中…" : vm.busyMessage)
                    .font(.system(size: 13, weight: .medium))
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .background(.ultraThickMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 20, y: 8)
        }
    }
}
