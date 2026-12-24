#!/usr/bin/env python3
"""Merge blackmatrix7/ios_rule_script + MetaCubeX/meta-rules-dat OpenAI & Gemini rules
into a single clean, offline-safe JSON bundle embedded inside GPT分流助手.app.
"""
import datetime
import json
import pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
RES = ROOT / "resources"

def parse_blackmatrix7(path: pathlib.Path):
    rules = []
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line.startswith("- "):
            continue
        item = line[2:].strip()
        if item.startswith("IP-ASN,"):
            continue
        if item.endswith(",no-resolve"):
            item = item[:-len(",no-resolve")]
        rules.append(item)
    return rules

def parse_metacubex(path: pathlib.Path):
    rules = []
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line.startswith("- "):
            continue
        entry = line[2:].strip().strip("'\"")
        if not entry:
            continue
        if entry.startswith("+."):
            rules.append(f"DOMAIN-SUFFIX,{entry[2:]}")
        else:
            rules.append(f"DOMAIN,{entry}")
    return rules

def dedupe(items):
    seen = set()
    out = []
    for item in items:
        key = item if item.startswith("PROCESS-") else item.lower()
        if key not in seen:
            seen.add(key)
            out.append(item)
    return out

def prune_redundant_domains(raw_rules):
    rules = dedupe(raw_rules)
    suffixes = {
        r.split(",", 1)[1].lower()
        for r in rules
        if r.startswith("DOMAIN-SUFFIX,")
    }
    cleaned = []
    for r in rules:
        if r.startswith("DOMAIN,"):
            dom = r.split(",", 1)[1].lower()
            if dom in suffixes or any(dom.endswith("." + s) for s in suffixes):
                continue
        cleaned.append(r)
    return cleaned

def main():
    bm_oai = parse_blackmatrix7(RES / "blackmatrix7_OpenAI.yaml")
    mc_oai = parse_metacubex(RES / "metacubex_openai.yaml")
    bm_gem = parse_blackmatrix7(RES / "blackmatrix7_Gemini.yaml")
    mc_gem = parse_metacubex(RES / "metacubex_gemini.yaml")

    openai_process = [
        "PROCESS-PATH-REGEX,(?i)ChatGPT\\.app/",
        "PROCESS-PATH-REGEX,(?i)CodexCLI\\.app/",
        "PROCESS-PATH-REGEX,(?i)\\.codex/computer-use/",
        "PROCESS-NAME,ChatGPT",
        "PROCESS-NAME,Codex",
        "PROCESS-NAME,codex",
    ]
    openai_extra = [
        "DOMAIN-SUFFIX,challenges.cloudflare.com",
        "DOMAIN-SUFFIX,openai.org",
        "DOMAIN-SUFFIX,chatgpt.site",
    ]
    openai_rules = prune_redundant_domains(openai_process + mc_oai + bm_oai + openai_extra)

    gemini_process = [
        "PROCESS-PATH-REGEX,(?i)Gemini\\.app/",
        "PROCESS-PATH-REGEX,(?i)Antigravity\\.app/",
        "PROCESS-NAME,Gemini",
        "PROCESS-NAME,GeminiAppLauncher",
        "PROCESS-NAME,agy",
    ]
    # Include core Google/googleapis/gstatic/googleusercontent suffixes so auth,
    # signaler-pa RPC streams, and session cookies share the same non-HK exit IP.
    gemini_extra = [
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
    gemini_rules = prune_redundant_domains(gemini_process + mc_gem + bm_gem + gemini_extra)

    dns_domains = [
        "+.openai.com",
        "+.chatgpt.com",
        "+.oaistatic.com",
        "+.oaiusercontent.com",
        "+.sora.com",
        "+.chat.com",
        "+.searchgpt.com",
        "+.ai.com",
        "+.auth0.com",
        "+.arkoselabs.com",
        "+.livekit.cloud",
        "+.statsig.com",
        "+.statsigapi.net",
        "+.oaistatsig.com",
        "+.featuregates.org",
        "+.challenges.cloudflare.com",
        "+.openai.org",
        "+.openaifoundation.org",
    ]
    gemini_dns_domains = [
        "+.gemini.google.com",
        "+.googleapis.com",
        "+.google.com",
        "+.gstatic.com",
        "+.googleusercontent.com",
        "+.deepmind.com",
        "+.deepmind.google",
        "+.generativeai.google",
        "+.aistudio.google.com",
        "+.antigravity.google",
        "+.antigravity.google.com",
        "+.antigravity-unleash.goog",
        "+.clients6.google.com",
    ]

    bundle = {
        "schemaVersion": 2,
        "updatedAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "sources": [
            {
                "name": "blackmatrix7/ios_rule_script (OpenAI)",
                "url": "https://raw.githubusercontent.com/blackmatrix7/ios_rule_script/master/rule/Clash/OpenAI/OpenAI.yaml",
                "repo": "https://github.com/blackmatrix7/ios_rule_script",
                "count": len(bm_oai),
            },
            {
                "name": "MetaCubeX/meta-rules-dat (openai)",
                "url": "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/openai.yaml",
                "repo": "https://github.com/MetaCubeX/meta-rules-dat",
                "count": len(mc_oai),
            },
            {
                "name": "blackmatrix7/ios_rule_script (Gemini)",
                "url": "https://raw.githubusercontent.com/blackmatrix7/ios_rule_script/master/rule/Clash/Gemini/Gemini.yaml",
                "repo": "https://github.com/blackmatrix7/ios_rule_script",
                "count": len(bm_gem),
            },
            {
                "name": "MetaCubeX/meta-rules-dat (google-gemini)",
                "url": "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/google-gemini.yaml",
                "repo": "https://github.com/MetaCubeX/meta-rules-dat",
                "count": len(mc_gem),
            },
        ],
        "rules": openai_rules,
        "geminiRules": gemini_rules,
        "dnsDomains": dns_domains,
        "geminiDnsDomains": gemini_dns_domains,
        "includeGeositeOpenAI": True,
        "includeGeositeGemini": True,
    }

    out = RES / "bundled_rules.json"
    out.write_text(json.dumps(bundle, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Wrote {out}: OpenAI={len(openai_rules)} (bm={len(bm_oai)}, mc={len(mc_oai)}), Gemini={len(gemini_rules)} (bm={len(bm_gem)}, mc={len(mc_gem)})")

if __name__ == "__main__":
    main()
