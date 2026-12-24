#!/usr/bin/env python3
"""Build a polished, beginner-friendly macOS .dmg installer for GPT分流助手.app."""
import os
import pathlib
import shutil
import subprocess
import time
from PIL import Image, ImageDraw, ImageFont, ImageFilter

ROOT = pathlib.Path(__file__).resolve().parent.parent
APP_SRC = ROOT / "dist" / "GPT分流助手.app"
DIST = ROOT / "dist"
DMG_NAME = "GPT分流助手-安装版.dmg"
VOL_NAME = "GPT分流助手 安装"
RW_DMG = ROOT / "dist" / "_temp_rw.dmg"
FINAL_DMG = DIST / DMG_NAME
DESKTOP_DMG = pathlib.Path.home() / "Desktop" / DMG_NAME
BG_DIR_NAME = ".background"

W, H = 680, 440

def load_cjk_font(size, bold=False):
    candidates = [
        "/System/Library/Fonts/PingFang.ttc",
        "/System/Library/Fonts/STHeiti Medium.ttc" if bold else "/System/Library/Fonts/STHeiti Light.ttc",
        "/System/Library/Fonts/Hiragino Sans GB.ttc",
        "/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
    ]
    for path in candidates:
        if pathlib.Path(path).exists():
            try:
                # PingFang.ttc index: 0=Regular, 2=Semibold/Medium depending on macOS version
                idx = 2 if (bold and path.endswith("PingFang.ttc")) else 0
                return ImageFont.truetype(path, size, index=idx)
            except Exception:
                try:
                    return ImageFont.truetype(path, size)
                except Exception:
                    continue
    return ImageFont.load_default()

def make_background(out_path: pathlib.Path):
    # Soft light-minimalist Apple-style installer canvas matching macOS Finder light mode gracefully
    # with crisp teal/emerald accent matching our app icon.
    base = Image.new("RGBA", (W * 2, H * 2), (244, 248, 247, 255))
    px = base.load()
    c1 = (242, 247, 249)
    c2 = (228, 244, 239)
    for y in range(H * 2):
        fy = y / (H * 2 - 1)
        for x in range(W * 2):
            fx = x / (W * 2 - 1)
            t = 0.55 * fy + 0.45 * fx
            r = int(c1[0] + (c2[0] - c1[0]) * t)
            g = int(c1[1] + (c2[1] - c1[1]) * t)
            b = int(c1[2] + (c2[2] - c1[2]) * t)
            px[x, y] = (r, g, b, 255)

    overlay = Image.new("RGBA", (W * 2, H * 2), (0, 0, 0, 0))
    d = ImageDraw.Draw(overlay)

    # Subtle rounded cards behind app icon & Applications icon
    left_cx, right_cx, icon_cy = 185 * 2, 495 * 2, 210 * 2
    card_r = 76 * 2
    for cx in (left_cx, right_cx):
        d.rounded_rectangle(
            (cx - card_r, icon_cy - card_r, cx + card_r, icon_cy + card_r),
            radius=36,
            fill=(255, 255, 255, 190),
            outline=(16, 185, 129, 65),
            width=3,
        )

    # Center glowing emerald arrow pointing left -> right
    glow = Image.new("RGBA", (W * 2, H * 2), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    ay = icon_cy
    gd.line([(295 * 2, ay), (378 * 2, ay)], fill=(16, 185, 129, 120), width=26)
    glow = glow.filter(ImageFilter.GaussianBlur(14))
    overlay.alpha_composite(glow)

    d = ImageDraw.Draw(overlay)
    d.line([(296 * 2, ay), (368 * 2, ay)], fill=(14, 178, 126, 255), width=14)
    d.polygon(
        [(390 * 2, ay), (358 * 2, ay - 22 * 2), (358 * 2, ay + 22 * 2)],
        fill=(14, 178, 126, 255),
    )

    # Title & friendly Chinese instruction text
    title_font = load_cjk_font(44, bold=True)
    sub_font = load_cjk_font(26, bold=False)
    tip_font = load_cjk_font(21, bold=False)

    title = "安装 GPT分流助手"
    tb = d.textbbox((0, 0), title, font=title_font)
    d.text(((W * 2 - (tb[2] - tb[0])) // 2, 46), title, font=title_font, fill=(17, 36, 48, 255))

    sub = "把左边的图标拖到右边「应用程序」文件夹，即可完成安装"
    sb = d.textbbox((0, 0), sub, font=sub_font)
    d.text(((W * 2 - (sb[2] - sb[0])) // 2, 108), sub, font=sub_font, fill=(75, 102, 110, 255))

    tip = "首次打开若提示“无法验证开发者”，请右键图标 →「打开」→ 再点「打开」"
    tpb = d.textbbox((0, 0), tip, font=tip_font)
    d.text(((W * 2 - (tpb[2] - tpb[0])) // 2, 816), tip, font=tip_font, fill=(96, 118, 124, 255))

    base.alpha_composite(overlay)
    final = base.resize((W, H), Image.Resampling.LANCZOS).convert("RGB")
    final.save(out_path, format="PNG")

def write_readme(path: pathlib.Path):
    path.write_text(
        """GPT分流助手（Mac 小白安装与使用指南）
====================================

第一步：安装
1. 在刚才弹出的窗口里，把左边的「GPT分流助手」图标
   按住鼠标拖到右边的「Applications（应用程序）」文件夹里。
2. 等复制完成后，关掉安装窗口，就可以在「启动台」或「应用程序」里找到它。

第二步：首次打开（重要，只需操作一次！）
因为是自编译小工具、没有上架 App Store，第一次双击可能提示“无法验证开发者”：
- 方法 A（最简单）：打开「应用程序」→ 右键点击「GPT分流助手」→ 点「打开」→ 弹窗里再点一次「打开」。
- 方法 B：打开系统「设置」→「隐私与安全性」→ 往下滑看到 GPT分流助手 → 点「仍要打开」。
- 方法 C（终端一行命令）：
  xattr -cr /Applications/GPT分流助手.app

第三步：开始使用（只需 1 个开关）
1. 先打开 Clash Verge，确认你的机场订阅已经导入并能选节点（建议把 Clash Verge 里的「TUN 模式」也打开）。
2. 打开「GPT分流助手」，打开顶部大开关「OpenAI / ChatGPT 专属分流」。
   它会自动完成：
   - 把 Clash Verge 切换成「规则模式」（国内网站直连更快，不用一直开全局）
   - 注入来自 GitHub 的 OpenAI / ChatGPT 分流规则
   - 自动找到你电脑里装的 ChatGPT（不管装在桌面、应用程序、下载还是改过名字，都能找到；万一没找到点「选择应用」手动选一下就行）
   - 自动排除香港等不支持 OpenAI 的节点，并锁定延迟最低的可用地区
3. 点「运行测试」，看到全绿勾就可以流畅使用 ChatGPT 了！

想恢复原样？
- 直接关闭顶部开关，就会恢复回原来的设置；
- 或者点底部的「恢复初始备份」，一键回到第一次使用前的样子。

适用机型：Apple Silicon Mac（M1 / M2 / M3 / M4 / M5，macOS 13 及以上）+ Clash Verge Rev。
本安装包不包含任何个人订阅信息，请放心安装使用。
""",
        encoding="utf-8",
    )

def main():
    assert APP_SRC.exists(), f"Missing app: {APP_SRC}"
    if RW_DMG.exists():
        RW_DMG.unlink()
    if FINAL_DMG.exists():
        FINAL_DMG.unlink()

    stage = pathlib.Path("/tmp/gpt_router_dmg_stage")
    if stage.exists():
        shutil.rmtree(stage)
    stage.mkdir(parents=True)

    # Copy app & preserve signature + create Applications symlink + readme + hidden background
    subprocess.run(["ditto", str(APP_SRC), str(stage / "GPT分流助手.app")], check=True)
    os.symlink("/Applications", stage / "Applications")
    write_readme(stage / "小白安装必看.txt")

    bg_dir = stage / BG_DIR_NAME
    bg_dir.mkdir(parents=True)
    bg_png = bg_dir / "background.png"
    make_background(bg_png)

    # Also copy AppIcon.icns as volume icon so mounted dmg icon looks gorgeous too
    icon_src = APP_SRC / "Contents" / "Resources" / "AppIcon.icns"
    if icon_src.exists():
        shutil.copy2(icon_src, stage / ".VolumeIcon.icns")

    print("=== 1. Creating read-write temporary DMG ===")
    subprocess.run([
        "hdiutil", "create",
        "-srcfolder", str(stage),
        "-volname", VOL_NAME,
        "-fs", "HFS+",
        "-fsargs", "-c c=64,a=16,e=16",
        "-format", "UDRW",
        "-size", "30m",
        str(RW_DMG),
    ], check=True)

    print("=== 2. Mounting RW DMG & customizing Finder layout ===")
    attach = subprocess.run(
        ["hdiutil", "attach", "-readwrite", "-noverify", "-noautoopen", str(RW_DMG)],
        capture_output=True, text=True, check=True,
    )
    mount_point = None
    dev_node = None
    for line in attach.stdout.splitlines():
        if "/Volumes/" in line:
            parts = line.split("\t")
            dev_node = parts[0].strip()
            mount_point = parts[-1].strip()
    assert mount_point and dev_node, f"Failed to parse mount info:\n{attach.stdout}"

    try:
        # Mark custom volume icon flag if SetFile exists
        if pathlib.Path("/usr/bin/SetFile").exists():
            subprocess.run(["/usr/bin/SetFile", "-c", "icnC", mount_point], check=False)
            subprocess.run(["/usr/bin/SetFile", "-a", "C", mount_point], check=False)
            subprocess.run(["/usr/bin/SetFile", "-a", "V", f"{mount_point}/{BG_DIR_NAME}"], check=False)

        applescript = f'''
tell application "Finder"
  tell disk "{VOL_NAME}"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {{200, 140, {200 + W}, {140 + H + 28}}}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 108
    set text size of viewOptions to 13
    set background picture of viewOptions to file "{BG_DIR_NAME}:background.png"
    set position of item "GPT分流助手.app" of container window to {{185, 210}}
    set position of item "Applications" of container window to {{495, 210}}
    set position of item "小白安装必看.txt" of container window to {{340, 345}}
    close
    open
    update without registering applications
    delay 2
    close
  end tell
end tell
'''
        res = subprocess.run(["osascript", "-e", applescript], capture_output=True, text=True, timeout=30)
        if res.returncode != 0:
            print("WARN: Finder styling returned non-zero (DMG still fully usable):", res.stderr.strip())
        else:
            print("Finder window layout applied successfully.")
        subprocess.run(["sync"], check=False)
        time.sleep(1)
    finally:
        subprocess.run(["hdiutil", "detach", dev_node, "-quiet"], check=False)
        # Retry force detach only if still busy
        time.sleep(1)
        if pathlib.Path(mount_point).exists():
            subprocess.run(["hdiutil", "detach", dev_node, "-force", "-quiet"], check=False)

    print("=== 3. Converting to compressed read-only UDZO DMG ===")
    subprocess.run([
        "hdiutil", "convert", str(RW_DMG),
        "-format", "UDZO",
        "-imagekey", "zlib-level=9",
        "-o", str(FINAL_DMG),
    ], check=True)
    RW_DMG.unlink(missing_ok=True)
    shutil.rmtree(stage, ignore_errors=True)

    print("=== 4. Verifying DMG integrity & copying to Desktop ===")
    subprocess.run(["hdiutil", "verify", str(FINAL_DMG)], check=True)
    shutil.copy2(FINAL_DMG, DESKTOP_DMG)
    print(f"DONE: {DESKTOP_DMG} ({DESKTOP_DMG.stat().st_size} bytes)")

if __name__ == "__main__":
    main()
