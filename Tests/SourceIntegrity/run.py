#!/usr/bin/env python3
"""Native entry-point regression harness with synthetic external boundaries.

AppModel is compiled verbatim. The actual ZmanProvider and ZmanEntry source
declarations are extracted because the same file's ActivityKit/SwiftUI extension
UI targets iOS. Only protocol conformance and Context's type name are adapted;
provider method bodies are unchanged. The extraction and hashes are recorded.
"""
import argparse
import datetime
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import time


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def execute(argv, timeout=120):
    start = time.monotonic()
    p = subprocess.run([str(x) for x in argv], capture_output=True, text=True, timeout=timeout, env={**os.environ, "TZ": "UTC"})
    return {"command": [str(x) for x in argv], "returncode": p.returncode,
            "stdout": p.stdout, "stderr": p.stderr, "duration_seconds": round(time.monotonic() - start, 3)}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--source", required=True); p.add_argument("--build", required=True); p.add_argument("--evidence", required=True)
    p.add_argument("--baseline", action="store_true")
    args = p.parse_args()
    source, build, evidence = [pathlib.Path(x).resolve() for x in [args.source, args.build, args.evidence]]
    assert sys.platform == "darwin"
    for target in [build, evidence]:
        assert target != source and source not in target.parents
        target.mkdir(parents=True, exist_ok=False)
    widget = source / "Sources/Widgets/ZmanimWidgets.swift"
    text = widget.read_text()
    entry = text[text.index("struct ZmanEntry:"):text.index("final class WidgetLocationLoader:")]
    provider = text[text.index("struct ZmanProvider: TimelineProvider {"):text.index("\nenum WidgetHebcal {")]
    adapted = provider.replace("struct ZmanProvider: TimelineProvider {", "struct ZmanProvider {")
    adapted = re.sub(r"\bContext\b", "IntegrityContext", adapted)
    adapter = build / "ProviderAdapter.swift"
    adapter.write_text("import Foundation\nimport CoreLocation\nimport WidgetKit\n\n" + entry + adapted)
    relative = ["Sources/Shared/Models.swift", "Sources/App/AppModel.swift", "Sources/Widgets/ZmanimWidgets.swift",
                "Tests/SourceIntegrity/Boundaries.swift", "Tests/SourceIntegrity/IntegrityTests.swift", "Tests/SourceIntegrity/run.py"]
    if not args.baseline:
        relative.append("Sources/Shared/ZmanCachePolicy.swift")
    sources = [source / x for x in relative if x.endswith(".swift") and x != "Sources/Widgets/ZmanimWidgets.swift"] + [adapter]
    binary = build / "ZmanimSourceIntegrity"
    command = ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-g", "-Onone", "-module-cache-path", build / "modules"]
    if not args.baseline: command += ["-D", "FIXED"]
    compilation = execute(command + sources + ["-o", binary], timeout=180)
    (evidence / "compile.json").write_text(json.dumps(compilation, indent=2) + "\n")
    report = {"schema": 1, "at": datetime.datetime.now(datetime.timezone.utc).isoformat(), "mode": "baseline" if args.baseline else "fixed",
              "source_sha256": {x: sha(source / x) for x in relative}, "adapter_sha256": sha(adapter),
              "adapter_transforms": ["Extract exact ZmanEntry and ZmanProvider declarations", "Drop TimelineProvider conformance only", "Rename Context type only"],
              "toolchain": execute(["swift", "--version"]), "compiled": compilation["returncode"] == 0, "checks": []}
    if not report["compiled"]:
        (evidence / "result.json").write_text(json.dumps(report, indent=2) + "\n")
        print(json.dumps({"status": "COMPILE_FAILED", "evidence": str(evidence)})); return 1
    names = ["app-next-day", "widget-next-day"] if args.baseline else [
        "app-next-day", "app-same-day", "app-selected-midnight", "app-device-midnight",
        "app-dst-short-day", "app-dst-long-day", "app-empty-cache", "app-fetch-failure",
        "app-empty-response", "app-midnight-during-fetch", "app-fixed-city", "app-fixed-resolve-failure",
        "widget-next-day", "widget-same-day", "widget-selected-midnight", "widget-device-midnight",
        "widget-dst-short-day", "widget-dst-long-day", "widget-fixed-preserved", "widget-fixed-changed",
        "widget-legacy-fixed", "widget-fixed-resolve-failure", "widget-fixed-empty-query",
        "widget-fetch-failure-retry", "widget-empty-response", "widget-stale-response",
        "widget-mixed-response", "widget-midnight-during-fetch", "widget-new-current-zone",
        "widget-invalid-zone", "widget-empty-cache", "widget-stale-preview", "widget-location-unavailable", "refresh-midnight-deadline"]
    for name in names:
        result = execute([binary, name], timeout=30)
        expected = "same-location stale day remained cached" if name == "app-next-day" else "stale widget snapshot repeatedly returned success"
        passed = (result["returncode"] == 2 and expected in result["stderr"]) if args.baseline else result["returncode"] == 0
        report["checks"].append({"name": name, "passed": passed, **result})
    report["passed"] = sum(x["passed"] for x in report["checks"]); report["failed"] = len(report["checks"]) - report["passed"]
    (evidence / "result.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps({"passed": report["passed"], "failed": report["failed"], "evidence": str(evidence)}))
    return int(report["failed"] != 0)


if __name__ == "__main__":
    raise SystemExit(main())
