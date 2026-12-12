#!/usr/bin/env python3
"""Executable architecture fitness check for Gwydion (ADR-0001).

Enforces module dependency boundaries and static security invariants:
1. Non-UI domain/data packages must not import SwiftUI, UIKit, AppKit, or WebKit.
2. GwydionCore must remain pure domain logic (no SQLite3 or Combine imports).
3. GwydionDesignSystem must not import storage, networking, connectors, or editions.
4. No Swift source may enable XML external entity resolution (XXE).
5. No Info.plist / project.yml may enable blanket ATS exceptions (NSAllowsArbitraryLoads).
6. Package.swift must enforce Swift 6 language mode (.v6).
7. WebKit is imported only by GwydionWebSpaces (ADR-0005), which must not depend on storage, networking,
   connectors, editions or features, and must not inject scripts, bridge JavaScript, read or export cookies or
   website data, or spoof the user agent.
"""

from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

IMPORT_RE = re.compile(r"^\s*(?:@\w+\s+)*import\s+(?:typealias|struct|class|enum|protocol|let|var|func)?\s*([A-Za-z_][A-Za-z0-9_]*)", re.MULTILINE)

PACKAGE_FORBIDDEN_IMPORTS: dict[str, set[str]] = {
    "GwydionCore": {"SwiftUI", "UIKit", "AppKit", "WebKit", "SQLite3", "Combine"},
    "GwydionStorage": {"SwiftUI", "UIKit", "AppKit", "WebKit"},
    "GwydionNetworking": {"SwiftUI", "UIKit", "AppKit", "WebKit", "SQLite3"},
    "GwydionConnectors": {"SwiftUI", "UIKit", "AppKit", "WebKit", "SQLite3"},
    "GwydionEditions": {"SwiftUI", "UIKit", "AppKit", "WebKit", "SQLite3"},
    "GwydionDesignSystem": {
        "GwydionStorage",
        "GwydionNetworking",
        "GwydionConnectors",
        "GwydionEditions",
        "SQLite3",
        "WebKit",
    },
    "GwydionWebSpaces": {
        "GwydionStorage",
        "GwydionNetworking",
        "GwydionConnectors",
        "GwydionEditions",
        "GwydionFeatures",
        "SQLite3",
    },
    "GwydionFeatures": {"WebKit"},
}

# ADR-0005: web spaces show the real website and nothing else. No user scripts, injected CSS, JavaScript bridge or
# evaluation, cookie or website-data access (beyond deleting a whole store), and no custom user agent.
WEB_SPACES_FORBIDDEN_APIS = re.compile(
    r"\b(WKUserScript|addUserScript|WKScriptMessageHandler|WKScriptMessageHandlerWithReply|evaluateJavaScript"
    r"|callAsyncJavaScript|WKContentWorld|WKContentRuleList|httpCookieStore|WKHTTPCookieStore|getAllCookies"
    r"|fetchDataRecords|fetchData\(of|restoreData|customUserAgent|applicationNameForUserAgent)\b"
)

XXE_FORBIDDEN_RE = re.compile(r"shouldResolveExternalEntities\s*=\s*true")
ATS_FORBIDDEN_RE = re.compile(r"NSAllowsArbitraryLoads\s*(?::\s*true|</key>\s*<true\s*/>)", re.IGNORECASE)


def check_swift_packages() -> list[str]:
    violations: list[str] = []
    packages_dir = ROOT / "Packages"
    if not packages_dir.is_dir():
        return violations

    for pkg_name, forbidden in PACKAGE_FORBIDDEN_IMPORTS.items():
        sources_dir = packages_dir / pkg_name / "Sources"
        if not sources_dir.is_dir():
            continue
        for swift_file in sorted(sources_dir.rglob("*.swift")):
            text = swift_file.read_text(encoding="utf-8")
            rel = swift_file.relative_to(ROOT)
            for match in IMPORT_RE.finditer(text):
                mod = match.group(1)
                if mod in forbidden:
                    violations.append(f"{rel}: forbidden import '{mod}' in {pkg_name}")
            if XXE_FORBIDDEN_RE.search(text):
                violations.append(f"{rel}: enables XML external entity resolution (XXE forbidden)")
            if pkg_name == "GwydionWebSpaces":
                for api in sorted(set(WEB_SPACES_FORBIDDEN_APIS.findall(text))):
                    violations.append(f"{rel}: '{api}' is forbidden in web spaces (ADR-0005: no injection or data access)")

    apps_dir = ROOT / "Apps"
    if apps_dir.is_dir():
        for swift_file in sorted(apps_dir.rglob("*.swift")):
            text = swift_file.read_text(encoding="utf-8")
            rel = swift_file.relative_to(ROOT)
            if XXE_FORBIDDEN_RE.search(text):
                violations.append(f"{rel}: enables XML external entity resolution (XXE forbidden)")

    return violations


def check_ats_and_swift6() -> list[str]:
    violations: list[str] = []
    pkg_manifest = ROOT / "Package.swift"
    if pkg_manifest.is_file():
        manifest_text = pkg_manifest.read_text(encoding="utf-8")
        if ".v6" not in manifest_text:
            violations.append("Package.swift: must specify Swift 6 language mode (.v6)")

    for cfg_name in ("project.yml",):
        cfg = ROOT / cfg_name
        if cfg.is_file() and ATS_FORBIDDEN_RE.search(cfg.read_text(encoding="utf-8")):
            violations.append(f"{cfg_name}: blanket ATS exception NSAllowsArbitraryLoads is forbidden")

    for plist in sorted(ROOT.rglob("*.plist")):
        if ".build" in plist.parts or ".agents" in plist.parts:
            continue
        if ATS_FORBIDDEN_RE.search(plist.read_text(encoding="utf-8", errors="ignore")):
            violations.append(f"{plist.relative_to(ROOT)}: blanket ATS exception NSAllowsArbitraryLoads is forbidden")

    return violations


def main() -> int:
    violations = check_swift_packages() + check_ats_and_swift6()
    if violations:
        print("check_architecture: FAILED", file=sys.stderr)
        for v in violations:
            print(f"  - {v}", file=sys.stderr)
        return 1
    print("check_architecture: ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
