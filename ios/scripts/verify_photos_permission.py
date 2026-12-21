#!/usr/bin/env python3
"""Verify the separately executed, real simulator Photos permission step."""
import hashlib
import json
from pathlib import Path
import re
import sys
import uuid

sys.dont_write_bytecode = True
import source_manifest


def validate(directory):
    directory = Path(directory)
    log = directory / "xcodebuild-photos-permission.log"
    text = log.read_text(errors="replace")
    summary = source_manifest.xctest_summary(text, 1, "Photos permission UI preparation")
    decoder = json.JSONDecoder()
    reports = []
    for match in re.finditer(r"PHOTOS_PERMISSION_REPORT (?=\{)", text):
        try:
            report, _ = decoder.raw_decode(text, match.end())
        except json.JSONDecodeError:
            continue
        reports.append(report)
    if len(reports) != 1 or not isinstance(reports[0], dict):
        raise ValueError("Exactly one successful real Photos permission report is required.")
    report = reports[0]
    expected = {
        "fixtureOnly": True, "success": True, "identityVerified": True,
        "bundleIdentifier": "app.dylan.downloader", "readWriteStatus": 3, "addOnlyStatus": 3,
        "backgroundDownloadButtonVisible": True,
        "gifDownloadButtonVisible": True,
        "authorizationMethod": "public-PhotoKit-system-permission-ui",
    }
    for key, value in expected.items():
        if type(report.get(key)) is not type(value) or report[key] != value:
            raise ValueError("Invalid Photos permission UI evidence: " + key)
    simulator = uuid.UUID((directory / "disposable-simulator-id.txt").read_text().strip())
    for key in ("simulatorUDID", "expectedSimulatorUDID"):
        if uuid.UUID(report.get(key, "")) != simulator:
            raise ValueError("Photos permission UI ran on a different simulator.")
    return {"status": "passed", "testSummary": summary, "report": report,
            "logSHA256": hashlib.sha256(log.read_bytes()).hexdigest()}


def main():
    directory = Path(sys.argv[1])
    status = int(sys.argv[2])
    try:
        if status != 0:
            raise ValueError("Photos permission UI exited with status " + str(status))
        evidence = validate(directory)
    except (OSError, ValueError, TypeError, KeyError) as error:
        print("Photos permission UI preparation failed: " + str(error), file=sys.stderr)
        return 1
    (directory / "photos-permission-preparation.json").write_text(
        json.dumps(evidence, indent=2, sort_keys=True) + "\n")
    print("Photos permission UI preparation passed: 1 test; exact simulator; read/write and add-only authorized.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
