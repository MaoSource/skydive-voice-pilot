#!/usr/bin/env python3
"""Make the shortcut that lets Skydive start in a car, signed for import.

A shortcut names the app it belongs to, so each bundle ID needs its own. Apple's
`shortcuts` tool signs it, which needs an internet connection.
"""
import plistlib
import re
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / ".build" / "Skydive in the Car.shortcut"


def setting(name):
    value = ""
    for file in ("Project.xcconfig", "Local.xcconfig"):
        path = ROOT / "Config" / file
        if path.exists():
            for match in re.finditer(rf"^{name}[ \t]*=[ \t]*([^\s/]*)", path.read_text(), re.M):
                value = match[1]
    if not value:
        sys.exit(f"Set {name} in Config/Local.xcconfig first.")
    return value


def actions(bundle, team):
    check, group = str(uuid.uuid4()).upper(), str(uuid.uuid4()).upper()

    def skydive(intent, **values):
        app = {"BundleIdentifier": bundle, "TeamIdentifier": team, "Name": "Skydive", "AppIntentIdentifier": intent}
        return {"WFWorkflowActionIdentifier": f"{bundle}.{intent}",
                "WFWorkflowActionParameters": {"AppIntentDescriptor": app, **values}}

    def builtin(name, **values):
        return {"WFWorkflowActionIdentifier": f"is.workflow.actions.{name}", "WFWorkflowActionParameters": values}

    result = {"Value": {"OutputUUID": check, "Type": "ActionOutput", "OutputName": "Result"},
              "WFSerializationType": "WFTextTokenAttachment"}
    return [
        skydive("NeedsCellularOffIntent", UUID=check),
        # If the result is true. Condition 4 is "is".
        builtin("conditional", GroupingIdentifier=group, WFControlFlowMode=0, WFCondition=4, WFNumberValue=1,
                WFInput={"Type": "Variable", "Variable": result}),
        builtin("cellulardata.set", OnValue=False),
        skydive("WaitForPhoneIntent"),
        builtin("cellulardata.set", OnValue=True),
        builtin("conditional", GroupingIdentifier=group, WFControlFlowMode=2),
    ]


def main():
    shortcut = {
        "WFWorkflowActions": actions(setting("PROBE_BUNDLE_ID"), setting("PROBE_TEAM")),
        "WFWorkflowClientVersion": "2700.0.4",
        "WFWorkflowMinimumClientVersion": 900,
        "WFWorkflowMinimumClientVersionString": "900",
        "WFWorkflowIcon": {"WFWorkflowIconStartColor": 463140863, "WFWorkflowIconGlyphNumber": 59511},
        "WFWorkflowImportQuestions": [],
        "WFWorkflowInputContentItemClasses": [],
        "WFWorkflowOutputContentItemClasses": [],
        "WFWorkflowTypes": [],
    }
    OUTPUT.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory() as folder:
        unsigned = Path(folder) / "unsigned.shortcut"
        unsigned.write_bytes(plistlib.dumps(shortcut, fmt=plistlib.FMT_BINARY))
        subprocess.run(["shortcuts", "sign", "--mode", "anyone", "--input", str(unsigned), "--output", str(OUTPUT)], check=True)
    print(f"Made {OUTPUT.relative_to(ROOT)}. AirDrop it to your iPhone, or open it on a Mac that syncs shortcuts with it.")


if __name__ == "__main__":
    main()
