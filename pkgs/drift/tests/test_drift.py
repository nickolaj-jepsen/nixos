import plistlib
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).parent.parent))

import drift


def write(domain, key, value):
    plist = plistlib.dumps(value).decode().replace("'", "'\\''")
    return f"""launchctl asuser "$(id -u -- me)" sudo --user=me -- defaults write {domain} {key} '{plist}'\n"""


def dock(*paths):
    return [{"tile-data": {"file-data": {"_CFURLString": p, "_CFURLStringType": 0}}} if p else GAP for p in paths]


GAP = {"tile-data": {}, "tile-type": "small-spacer-tile"}
LIVE_ZED = {
    "tile-data": {"file-data": {"_CFURLString": "file:///Applications/Zed.app/", "_CFURLStringType": 15}, "x": 1}
}
LIVE_TEAMS = {"tile-data": {"file-data": {"_CFURLString": "file:///Applications/Microsoft%20Teams.app/"}}}


def settings(script, **live):
    return drift.check_settings('# Set defaults\necho >&2 "user defaults..."\n' + script, lambda domain: live[domain])


def test_settings_that_match():
    script = write("a", "On", True) + write("a", "Delay", 0.2) + write("a", "Size", 40) + write("a", "Name", "it's")
    assert settings(script, a={"On": 1, "Delay": 0.20000000298, "Size": 40, "Name": "it's", "Other": 1}) == []


def test_settings_that_differ():
    script = write("a", "On", False) + write("a", "Gone", "x")
    assert settings(script, a={"On": True}) == [
        "a On: false in Nix, true here",
        'a Gone: "x" in Nix, not set here',
    ]


def test_dock_as_macos_rewrites_it():
    script = write("dock", "apps", dock("/Applications/Zed.app", None, "/Applications/Microsoft Teams.app"))
    gap = {"tile-data": {"file-label": ""}, "tile-type": "small-spacer-tile", "GUID": 1}
    assert settings(script, dock={"apps": [LIVE_ZED, gap, LIVE_TEAMS]}) == []
    assert settings(script, dock={"apps": [LIVE_TEAMS, gap]}) == [
        "dock apps: [Zed, gap, Microsoft Teams] in Nix, [Microsoft Teams, gap] here"
    ]


def test_empty_list_is_not_everything():
    script = write("dock", "others", [])
    assert settings(script, dock={"others": []}) == []
    assert settings(script, dock={"others": [LIVE_ZED]}) == ["dock others: [] in Nix, [Zed] here"]


def test_diff_summary():
    diffs = """\
--- zed (nix)
+++ zed (live)
@@ -1 +1,2 @@
-a
+b
+c
--- pi (nix)
+++ pi (live)
+++x
"""
    assert [line.split(" lines")[0] for line in drift.summarize_diffs(diffs)] == ["zed: +2 -1", "pi: +1 -0"]
    assert drift.summarize_diffs("") == []
    binary = drift.summarize_diffs("Binary files zed (nix) and zed (live) differ")
    assert binary == ["zed: no longer text, the next switch replaces it"]


def test_disabled_jobs():
    listing = 'disabled services = {\n "org.nixos.colima" => disabled\n "org.nixos.x" => enabled\n "org.nixos.gone" => disabled\n}'
    assert drift.disabled_jobs(listing, {"org.nixos.colima", "org.nixos.x"}) == [
        "org.nixos.colima is declared but switched off in System Settings"
    ]


@pytest.mark.parametrize(("same", "expected"), [(True, []), (False, ["reboot to load the new kernel"])])
def test_reboot(tmp_path, same, expected):
    for system, kernel in (("booted", "k1"), ("current", "k1" if same else "k2")):
        (tmp_path / kernel).touch()
        (tmp_path / system).mkdir()
        (tmp_path / system / "kernel").symlink_to(tmp_path / kernel)
    assert drift.check_reboot(tmp_path / "booted", tmp_path / "current") == expected


def test_apps(tmp_path, monkeypatch):
    for app in ("Zed", "Tailscale", "Karabiner", "Steam", "Teams", "Xcode"):
        (tmp_path / f"{app}.app/Contents").mkdir(parents=True)
    (tmp_path / "Xcode.app/Contents/_MASReceipt").mkdir()
    (tmp_path / "Safari.app").symlink_to(tmp_path / "Zed.app")
    monkeypatch.setattr(drift, "cask_contents", lambda casks: ({"Zed.app"}, {"io.tailscale"}, [r"org\.pqrs\..*"]))
    monkeypatch.setattr(drift, "installers", lambda app: ["org.pqrs.K"] if app.stem == "Karabiner" else [])
    (tmp_path / "Tailscale.app/Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "io.tailscale"}))
    assert drift.check_apps(["zed"], ["Team*"], tmp_path) == ["Steam", "Xcode (App Store)"]


def test_broken_app_is_still_listed(tmp_path, monkeypatch):
    (tmp_path / "Bad.app/Contents").mkdir(parents=True)
    (tmp_path / "Bad.app/Contents/Info.plist").write_text('<?xml version="1.0"?>\n<plist version="1.0"><dict>')
    monkeypatch.setattr(drift, "installers", lambda app: [])
    assert drift.check_apps([], [], tmp_path) == ["Bad"]


def test_profile_manifests(tmp_path):
    (tmp_path / "manifest.json").write_text('{"version": 3, "elements": {"ripgrep": {}}}')
    assert drift.profile_packages(tmp_path) == ["ripgrep"]
    (tmp_path / "manifest.json").write_text('{"version": 2, "elements": [{"storePaths": ["/nix/store/x-fd"]}]}')
    assert drift.profile_packages(tmp_path) == ["/nix/store/x-fd"]


def test_missing_tool_is_reported():
    with pytest.raises(drift.CheckError, match="is not installed"):
        drift.run("no-such-command-here")
