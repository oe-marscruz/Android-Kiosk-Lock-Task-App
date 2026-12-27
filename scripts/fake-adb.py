#!/usr/bin/env python3
"""Stateful Fake-ADB CLI shim for watchable macOS VM tests & interactive demos.

Simulates 2 Lenovo Android 15 tablets (LENOVO-TAB-01, LENOVO-TAB-02), validates
real APK files on `install -r` (existence, ZIP CRC-32, AndroidManifest.xml, DEX
classes, optional SHA-256 match), and appends a JSON-lines forensic ledger.
"""
import hashlib
import json
import os
import re
import sys
import time
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO_ROOT / "tools"))
from check_apk_components import dex_classes  # noqa: E402

PACKAGE = "com.example.webkiosk"
ADMIN = "com.example.webkiosk/.KioskDeviceAdminReceiver"
HOME = "com.example.webkiosk/com.example.kiosklauncher.LauncherActivity"
LOCK_PACKAGES = ["com.android.chrome", "com.android.settings", "com.example.webkiosk"]
RESTRICTIONS = ["no_factory_reset", "no_safe_boot", "no_usb_file_transfer"]
EXPECTED_CLASSES = {
    "com.example.kiosklauncher.LauncherActivity",
    "com.example.webkiosk.KioskDeviceAdminReceiver",
}


def default_state(scenario: str) -> dict:
    def make_tablet(owner=None, model="Lenovo_Tab_K11_Gen_2"):
        return {
            "model": model,
            "owner": owner,
            "home": "com.vendor.home/.Home",
            "disabled": [],
            "locked": False,
            "user": "0",
            "policy_packages": list(LOCK_PACKAGES),
            "features": 0,
            "android16": scenario == "android16-policy",
        }

    owner_override = "com.afwsamples.testdpc/.DeviceAdminReceiver" if scenario == "foreign-owner" else None
    return {
        "scenario": scenario,
        "tablets": {
            "LENOVO-TAB-01": make_tablet(owner=owner_override),
            "LENOVO-TAB-02": make_tablet(owner=None),
        },
    }


def load_state(state_file: Path, scenario: str) -> dict:
    if state_file.exists():
        try:
            return json.loads(state_file.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            pass
    return default_state(scenario)


def save_state(state_file: Path, state: dict) -> None:
    state_file.parent.mkdir(parents=True, exist_ok=True)
    tmp = state_file.with_suffix(".tmp")
    tmp.write_text(json.dumps(state, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    os.replace(tmp, state_file)


def append_ledger(ledger_file: str | None, record: dict) -> None:
    if not ledger_file:
        return
    path = Path(ledger_file)
    path.parent.mkdir(parents=True, exist_ok=True)
    record["ts"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    with path.open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(record, sort_keys=True) + "\n")


def verify_apk(apk_path: str, expected_sha256: str) -> dict:
    p = Path(apk_path)
    if not p.is_file():
        return {"ok": False, "error": f"APK not found: {apk_path}"}
    raw = p.read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    sha_ok = (not expected_sha256) or (digest.lower() == expected_sha256.lower())
    dex_ok = False
    error = None
    try:
        with zipfile.ZipFile(p) as zf:
            bad = zf.testzip()
            if bad is not None:
                raise ValueError(f"Corrupt ZIP entry: {bad}")
            names = set(zf.namelist())
            if "AndroidManifest.xml" not in names:
                raise ValueError("Missing AndroidManifest.xml")
            dex_files = [n for n in names if re.fullmatch(r"classes(?:[2-9]|[1-9][0-9]+)?\.dex", n)]
            if not dex_files:
                raise ValueError("No DEX files in APK")
            classes = set()
            for df in dex_files:
                classes.update(dex_classes(zf.read(df)))
            missing = EXPECTED_CLASSES - classes
            if missing:
                raise ValueError(f"Missing DEX classes: {sorted(missing)}")
            dex_ok = True
    except Exception as exc:
        error = str(exc)

    return {
        "ok": sha_ok and dex_ok,
        "sha256": digest,
        "sha256_verified": sha_ok,
        "dex_verified": dex_ok,
        "error": error or (None if sha_ok else "APK SHA-256 mismatch"),
    }


def main() -> int:
    args = sys.argv[1:]
    scenario = os.environ.get("FAKE_ADB_SCENARIO", "happy-2-tablets")
    state_file = Path(os.environ.get("FAKE_ADB_STATE_FILE", "/tmp/kiosk-fake-adb-state.json"))
    ledger_file = os.environ.get("FAKE_ADB_LEDGER_FILE")
    expected_sha = os.environ.get("FAKE_ADB_EXPECTED_APK_SHA256", "")

    if args == ["version"]:
        out = "Android Debug Bridge version 1.0.41\nVersion 35.0.0-fake-vm-shim\n"
        sys.stdout.write(out)
        append_ledger(ledger_file, {"args": args, "rc": 0})
        return 0

    state = load_state(state_file, scenario)
    if args == ["devices", "-l"]:
        lines = ["List of devices attached"]
        for serial, tab in sorted(state["tablets"].items()):
            lines.append(f"{serial:<20} device model:{tab['model']} transport_id:1")
        sys.stdout.write("\n".join(lines) + "\n")
        append_ledger(ledger_file, {"args": args, "rc": 0})
        return 0

    if len(args) < 3 or args[0] != "-s":
        sys.stderr.write(f"error: unbound or invalid fake-adb command: {args}\n")
        append_ledger(ledger_file, {"args": args, "rc": 1, "error": "unbound"})
        return 1

    serial = args[1]
    cmd = args[2:]
    tablet = state["tablets"].get(serial)
    if tablet is None:
        sys.stderr.write(f"error: device '{serial}' not found\n")
        append_ledger(ledger_file, {"serial": serial, "args": cmd, "rc": 1, "error": "missing"})
        return 1

    record = {"serial": serial, "args": cmd, "rc": 0}

    if cmd[:2] == ["install", "-r"]:
        if scenario == "signing-mismatch":
            sys.stdout.write("Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match]\n")
            record["rc"] = 1
            append_ledger(ledger_file, record)
            return 1
        apk_path = cmd[2] if len(cmd) > 2 else ""
        check = verify_apk(apk_path, expected_sha)
        record["apk_sha256"] = check.get("sha256")
        record["apk_sha256_verified"] = check.get("sha256_verified", False)
        record["apk_dex_verified"] = check.get("dex_verified", False)
        if not check["ok"]:
            sys.stderr.write(f"Failure [INSTALL_FAILED_INVALID_APK: {check.get('error')}]\n")
            record["rc"] = 1
            record["error"] = check.get("error")
            append_ledger(ledger_file, record)
            return 1
        sys.stdout.write("Performing Streamed Install\nSuccess\n")
    elif cmd == ["shell", "am", "get-current-user"]:
        sys.stdout.write(tablet["user"] + "\n")
    elif cmd == ["shell", "dumpsys", "device_policy"]:
        out = "Current Device Policy Manager state:\n"
        if tablet["owner"]:
            out += f"  Device Owner:\n    admin=ComponentInfo{{{tablet['owner']}}}\n    User ID: 0\n"
        if tablet.get("android16"):
            pkgs = ", ".join(sorted(tablet["policy_packages"]))
            out += (
                "  Local Policies:\n"
                "    User 0:\n"
                "      DefaultPolicyKey lockTask\n"
                "        Per-admin Policy:\n"
                f"          EnforcingAdmin {{ mPackageName= {PACKAGE} }}\n"
                f"            LockTaskPolicy {{mPackages= {pkgs}; mFlags= {tablet['features']} }}\n"
                "        Resolved Policy (TopPriority):\n"
                f"          LockTaskPolicy {{mPackages= {pkgs}; mFlags= {tablet['features']} }}\n"
            )
        sys.stdout.write(out)
    elif cmd == ["shell", "dumpsys", "user"]:
        body = "".join(f"      {r}\n" for r in RESTRICTIONS)
        sys.stdout.write(f"Users:\n  UserInfo{{0:Owner:c13}}\n    Effective restrictions:\n{body}")
    elif cmd[:3] == ["shell", "dpm", "set-device-owner"]:
        tablet["owner"] = ADMIN
        save_state(state_file, state)
        sys.stdout.write(f"Success: Device owner set to package {PACKAGE}\n")
    elif cmd[:3] == ["shell", "dumpsys", "package"]:
        sys.stdout.write(f"Package [{cmd[-1]}]\n User 0: installed=true hidden=false suspended=false enabled=0\n")
    elif "query-activities" in cmd:
        sys.stdout.write("com.google.android.youtube/.HomeActivity\ncom.vendor.unknown/.Home\n")
    elif cmd[:3] == ["shell", "settings", "get"]:
        sys.stdout.write("null\n")
    elif cmd == ["shell", "pm", "list", "packages", "-d", "--user", "0"]:
        sys.stdout.write("".join(f"package:{p}\n" for p in sorted(tablet["disabled"])))
    elif cmd[:3] == ["shell", "pm", "disable-user"]:
        pkg = cmd[-1]
        if pkg not in tablet["disabled"]:
            tablet["disabled"].append(pkg)
            save_state(state_file, state)
        sys.stdout.write(f"Package {pkg} new state: disabled-user\n")
    elif cmd[:3] == ["shell", "pm", "enable"]:
        pkg = cmd[-1]
        tablet["disabled"] = [p for p in tablet["disabled"] if p != pkg]
        save_state(state_file, state)
        sys.stdout.write(f"Package {pkg} new state: enabled\n")
    elif cmd[:4] == ["shell", "cmd", "package", "set-home-activity"]:
        tablet["home"] = cmd[-1]
        save_state(state_file, state)
        sys.stdout.write("Success\n")
    elif "resolve-activity" in cmd:
        sys.stdout.write(tablet["home"] + "\n")
    elif cmd[:3] == ["shell", "am", "start"]:
        tablet["locked"] = True
        save_state(state_file, state)
        sys.stdout.write("Status: ok\n")
    elif cmd == ["shell", "dumpsys", "activity", "activities"]:
        if scenario == "disconnect-mid-verify":
            sys.stderr.write("error: device offline\n")
            record["rc"] = 1
            append_ledger(ledger_file, record)
            return 1
        mode = "LOCKED" if tablet["locked"] else "NONE"
        pkgs = ", ".join(sorted(tablet["policy_packages"]))
        out = (
            f"topResumedActivity=ActivityRecord{{fff u0 {HOME} t1}}\n"
            f"  mLockTaskModeState={mode}\n"
            f"  mLockTaskModeTasks=\n    #0 Task{{a A=10000:{PACKAGE} U=0}}\n"
            f"  mLockTaskPackages (userId:packages)=\n    u0:[{pkgs}]\n"
        )
        if not tablet.get("android16"):
            out += f"  mLockTaskFeatures (userId:flags)=\n    u0:{tablet['features']}\n"
        sys.stdout.write(out)
    elif cmd[:3] == ["shell", "am", "force-stop"]:
        tablet["locked"] = False
        save_state(state_file, state)
    elif cmd == ["shell", "recovery", "--wipe_data"]:
        tablet["owner"] = None
        tablet["locked"] = False
        tablet["disabled"] = []
        tablet["home"] = "com.vendor.home/.Home"
        save_state(state_file, state)
        sys.stdout.write("Wipe data requested\n")
    else:
        sys.stderr.write(f"error: unexpected command: {cmd}\n")
        record["rc"] = 1
        append_ledger(ledger_file, record)
        return 1

    append_ledger(ledger_file, record)
    return 0


if __name__ == "__main__":
    sys.exit(main())
