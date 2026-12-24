# gemini/gpt 规则分流插件

一款专为 **macOS（Apple Silicon M1–M5）+ Clash Verge Rev** 打造的原生图形化工具（Swift / SwiftUI，零外部依赖），让你无需再开启「全局模式」，在**规则模式**下也能流畅使用 **ChatGPT / OpenAI / Codex** 与 **Google Gemini / Antigravity**，同时保持国内网站直连。

- **当前版本**：`v1.2.1`
- **应用名称**：`GPT分流助手.app`（桌面即开即用，带一键开关）
- **兼容客户端**：Clash Verge Rev `2.5.x` / `2.6.0+`（Mihomo 内核，自动适配新旧 Unix Socket 路径、`SAFE_PATHS` 热重载及字母排序 YAML 字段）
- **系统要求**：macOS 13.0+（`arm64`）

---

## 核心功能

1. **一键开启 OpenAI & Gemini 双专线分流**
   - 自动切换 Clash Verge 为 `rule`（规则模式），国内流量直连 `DIRECT`。
   - 注入两条独立策略组（默认置于策略组顶部）：
     - `🤖 OpenAI 专线`（+ `🤖 OpenAI 自动优选`）
     - `✨ Gemini 专线`（+ `✨ Gemini 自动优选`）
   - 同步写入 Clash Verge 全局扩展脚本 `Script.js`，更新订阅或切换机场后依然持久生效（并保留用户原有自定义脚本逻辑）。

2. **整合 GitHub 权威开源规则（共 104 条精选规则）**
   - OpenAI / ChatGPT / Codex：`blackmatrix7/ios_rule_script` (`OpenAI.yaml`) + `MetaCubeX/meta-rules-dat` (`openai.yaml`) + `GEOSITE:openai` + 桌面端进程规则
   - Gemini / Antigravity / Google AI：`blackmatrix7/ios_rule_script` (`Gemini.yaml`) + `MetaCubeX/meta-rules-dat` (`google-gemini.yaml`) + `GEOSITE:google-gemini` + `Gemini.app` / `agy` 进程规则 + `google.com` / `googleapis.com` / `gstatic.com` / `googleusercontent.com`
   - 支持一键在软件内从 GitHub 同步最新规则。

3. **自动过滤不支持节点 + 双测速锁定最佳位置**
   - 自动排除香港、中国内地、澳门、俄罗斯、伊朗等 OpenAI/Gemini 不支持地区及“剩余流量/到期时间”等信息节点。
   - 正确识别 `🇯🇵日本高速 |HK-BGP` 这类“中转在港、出口在日本”的节点及 `🇨🇳台湾` 节点，不会误杀。
   - 并发测试 `chatgpt.com/cdn-cgi/trace` 与 `www.google.com/generate_204`，自动避开高抖动节点并校验真实出口国家。

4. **安全 TUN 模式 + SNI 域名嗅探（解决直连卡死与 DNS 污染）**
   - 自动启用并保持 `tun` 模式（默认排除 Tailscale 网段 `100.64.0.0/10`、`fd7a:115c:a1e0::/48`，不影响 Tailscale / SSH 远程连接）。
   - 自动注入 Mihomo `sniffer`（TLS / HTTP / QUIC），即使收到被污染的 DNS 解析（如 ISP 或 Tailscale MagicDNS 转发场景），也能通过 SNI 嗅探准确覆盖目标并走专线。

5. **5 层自动定位桌面端 ChatGPT / Codex**
   - 顺序：手动指定 → 运行中进程 → macOS LaunchServices（Bundle ID）→ 常见目录及子目录扫描 → Spotlight 搜索。
   - 即使应用不在 `/Applications` 或被改名，也能自动生成对应 `PROCESS-PATH-REGEX` / `PROCESS-NAME` 规则；也支持在界面手动「选择应用」。

6. **安全可逆 & 内置 5 项实测**
   - 首次启用前自动创建初始备份，所有配置写入前都会先通过 `verge-mihomo -t` 校验。
   - 内置一键实测：国内直连、ChatGPT 网页版、OpenAI API、Gemini 网页与 API、桌面端进程规则。

---

## 下载与安装（小白版）

前往本仓库 **[Releases](../../releases/latest)** 下载：
- **`GPT分流助手-安装版.dmg`**：双击打开，将左边的图标拖到右边 `Applications`（应用程序）即可。
- **`GPT分流助手-Mac分享版.zip`**：解压即用。

> **首次打开提示“无法验证开发者”？**
> 因本工具为本地自编译（ad-hoc 签名，未上架 App Store），首次打开只需任选一种方式放行：
> 1. 右键点击 `GPT分流助手.app` → **打开** → 弹窗再点 **打开**；
> 2. 或在终端执行：
>    ```bash
>    xattr -cr /Applications/GPT分流助手.app
>    ```

---

## 从源码构建

需要 macOS（Apple Silicon）自带的 Xcode Command Line Tools（`swiftc`）及 Python 3（打包图标 / DMG 时需要 Pillow）：

```bash
# 1. 更新合并 GitHub 开源规则快照（可选，仓库内已内置）
python3 scripts/build_rules_bundle.py

# 2. 生成图标（可选，仓库内已内置）
python3 scripts/generate_icon.py

# 3. 编译并 ad-hoc 签名打包 .app
./scripts/build_app.sh

# 4. 运行单元测试
./dist/GPT分流助手.app/Contents/MacOS/GPTRouterHelper --cli selftest

# 5. 打包带引导背景的 .dmg（可选）
python3 scripts/build_dmg.py
```

### CLI 命令（便于自动化排查）

```bash
BIN="/Applications/GPT分流助手.app/Contents/MacOS/GPTRouterHelper"
"$BIN" --cli status        # 查看当前连接、模式、规则与探测到的应用
"$BIN" --cli enable        # 启用 OpenAI + Gemini 双专线 + 安全 TUN + SNI 嗅探
"$BIN" --cli disable       # 关闭并清理注入规则/脚本
"$BIN" --cli auto-lock AUTO # 按地区偏好（AUTO/JP/US/SG/TW/EU）双测速锁节点
"$BIN" --cli test          # 运行 5 项实时连通性与分流测试
"$BIN" --cli update-rules  # 从 GitHub 同步最新规则
"$BIN" --cli restore       # 恢复首次启用前的初始备份
```

---

## 版本更新记录

- **v1.2.1**
  - 新增 Mihomo `sniffer`（TLS/HTTP/QUIC SNI 嗅探），解决 Tailscale MagicDNS / 运营商 DNS 污染导致直连 TUN 请求失败的问题。
  - 修复 Clash Verge `2.6.0` 生成的字母排序 YAML（如 `alterId` 位于 `name` 之前）的解析与幂等性问题。
- **v1.2.0**
  - 新增 `✨ Gemini 专线` 与 `✨ Gemini 自动优选`，合并 `blackmatrix7/Gemini` + `MetaCubeX/google-gemini` + `GEOSITE:google-gemini` + `Gemini.app` / `agy` 进程规则。
  - 自动保持/启用安全 TUN 模式（排除 Tailscale CIDR `100.64.0.0/10`、`fd7a:115c:a1e0::/48`）。
  - 升级自动锁节点为 ChatGPT + Google 双测速，并新增规则库 `schemaVersion` 自动升级机制。
- **v1.1.0**
  - 适配 Clash Verge Rev `2.6.0` 新 Unix Socket 路径（`/var/run/clash-verge-service/users/<uid>/verge-mihomo.sock`）与 `SAFE_PATHS` 内联 `payload` 热重载。
- **v1.0.0**
  - 首个版本：OpenAI / ChatGPT 规则模式分流、5 层桌面端自动定位、定制图标与 DMG 安装包。

---

## 致谢与规则来源

- [blackmatrix7/ios_rule_script](https://github.com/blackmatrix7/ios_rule_script)（OpenAI / Gemini 规则）
- [MetaCubeX/meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat)（Mihomo GeoSite 规则）
- [clash-verge-rev/clash-verge-rev](https://github.com/clash-verge-rev/clash-verge-rev)

## 许可协议

本项目采用 [MIT License](LICENSE) 开源。**本仓库不包含任何个人订阅链接、节点信息或私钥。**
