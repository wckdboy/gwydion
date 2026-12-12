#!/usr/bin/env python3
"""Executable architecture fitness check for Gwydion (ADR-0001).

Enforces module dependency boundaries and static security invariants:
1. Non-UI domain/data packages must not import SwiftUI, UIKit, AppKit, or WebKit.
2. GwydionCore must remain pure domain logic (no SQLite3 or Combine imports).
3. GwydionDesignSystem must not import storage, networking, connectors, or editions.
4. No Swift source may enable XML external entity resolution (XXE).
5. No Info.plist / project.yml may enable blanket ATS exceptions (NSAllowsArbitraryLoads).
6. Package.swift must enforce Swift 6 language mode (.v6).
7. WebKit is imported only by GwydionWebSpaces (ADR-0006), which must not depend on storage, networking,
   connectors, editions or features, and must not inject scripts, bridge JavaScript, read or export cookies or
   website data, read page content, load its own HTML or schemes, start downloads, or spoof the user agent.
   The app target (Apps/) must not import WebKit either.

The web-space API checks are a heuristic: a text search of Swift sources for known API names. They catch
accidental use and obvious workarounds, not deliberately obfuscated code; code review remains the real gate.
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

# ADR-0006: web spaces show the real website and nothing else. No user scripts, injected CSS, JavaScript bridge or
# evaluation, cookie or website-data access (beyond deleting a whole store), no reading or capturing page content
# (snapshots, web archives, PDFs, find-in-page), no app-supplied HTML or URL schemes, no downloads, and no custom
# user agent. A heuristic text search (see the module docstring).
WEB_SPACES_FORBIDDEN_APIS = re.compile(
    r"\b(WKUserScript|addUserScript|WKScriptMessageHandler|WKScriptMessageHandlerWithReply|evaluateJavaScript"
    r"|callAsyncJavaScript|WKContentWorld|WKContentRuleList|httpCookieStore|WKHTTPCookieStore|getAllCookies"
    r"|fetchDataRecords|fetchData\(of|restoreData|customUserAgent|applicationNameForUserAgent"
    r"|userContentController|WKUserContentController|add\(\s*\w+\s*,\s*name(?=\s*:)|addScriptMessageHandler"
    r"|takeSnapshot|WKSnapshotConfiguration|createWebArchiveData|createPDF|WKPDFConfiguration|WKFindConfiguration"
    r"|loadHTMLString|loadFileURL|setURLSchemeHandler|WKURLSchemeHandler|startDownload|resumeDownload|WKDownload)\b"
)
# `find(` on a web view (find-in-page reads the page's text). Matches `webView.find(` and `.find("…", configuration:`.
WEB_SPACES_FIND_RE = re.compile(r"(?:[wW]eb[vV]iew\??|\bview\??)\.find\s*\(|\.find\s*\([^)]*configuration\s*:")
# Reaching a forbidden property through key-value coding, e.g. `setValue("…", forKey: "customUserAgent")` or a
# key built from pieces. Flags any KVC call on a web-space source whose key is not a plain literal we can read, and
# any literal key naming a forbidden API.
WEB_SPACES_KVC_RE = re.compile(r"\b(?:setValue|value)\s*\(\s*(?:[^()]|\([^()]*\))*?\bfor(?:Key|KeyPath|UndefinedKey)\s*:\s*([^)\n]*)")
WEB_SPACES_KVC_FORBIDDEN_KEYS = re.compile(
    r"(?i)user.?agent|cookie|script|websitedata|snapshot|archive|_|javascript|contentrule|schemehandler"
)
REEXPORTED_WEBKIT_RE = re.compile(r"^\s*@_exported\s+import\s+(?:\w+\s+)?WebKit\b", re.MULTILINE)


def web_spaces_violations(text: str) -> list[str]:
    """Forbidden web-space APIs in one Swift source (heuristic)."""
    found = [f"'{api}'" for api in sorted(set(WEB_SPACES_FORBIDDEN_APIS.findall(text)))]
    if WEB_SPACES_FIND_RE.search(text):
        found.append("find-in-page ('find(')")
    for key_expr in WEB_SPACES_KVC_RE.findall(text):
        key_expr = key_expr.strip()
        literal = re.fullmatch(r'"([A-Za-z0-9.]*)"', key_expr)
        if literal is None:
            found.append(f"key-value coding with a computed key ({key_expr!r})")
        elif WEB_SPACES_KVC_FORBIDDEN_KEYS.search(literal.group(1)):
            found.append(f"key-value coding of '{literal.group(1)}'")
    return found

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
                for api in web_spaces_violations(text):
                    violations.append(f"{rel}: {api} is forbidden in web spaces (ADR-0006: no injection or data access)")
            elif REEXPORTED_WEBKIT_RE.search(text):
                violations.append(f"{rel}: '@_exported import WebKit' re-exports WebKit outside GwydionWebSpaces")

    # Even GwydionWebSpaces must not re-export WebKit: importers would get WebKit without importing it.
    web_spaces_sources = packages_dir / "GwydionWebSpaces" / "Sources"
    if web_spaces_sources.is_dir():
        for swift_file in sorted(web_spaces_sources.rglob("*.swift")):
            if REEXPORTED_WEBKIT_RE.search(swift_file.read_text(encoding="utf-8")):
                violations.append(f"{swift_file.relative_to(ROOT)}: '@_exported import WebKit' is forbidden (ADR-0006)")

    apps_dir = ROOT / "Apps"
    if apps_dir.is_dir():
        for swift_file in sorted(apps_dir.rglob("*.swift")):
            text = swift_file.read_text(encoding="utf-8")
            rel = swift_file.relative_to(ROOT)
            for match in IMPORT_RE.finditer(text):
                if match.group(1) == "WebKit":
                    violations.append(f"{rel}: forbidden import 'WebKit' in the app target (ADR-0006: GwydionWebSpaces only)")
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
