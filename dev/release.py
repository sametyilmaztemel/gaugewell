"""Prepares a release: release.py <tag> <folder with the packages and their signatures>
Checks that the tag and the versions agree, and writes latest.json, which installed copies read, and notes.md."""
import datetime, json, pathlib, re, sys

root = pathlib.Path(__file__).parents[1]
# What an installed copy calls its system, and the package that updates it.
UPDATES = {"windows-x86_64": "Gaugewell_{}_x64-setup.exe", "darwin-aarch64": "Gaugewell_{}_universal.app.tar.gz", "darwin-x86_64": "Gaugewell_{}_universal.app.tar.gz",
           "linux-x86_64-deb": "Gaugewell_{}_amd64.deb", "linux-x86_64-appimage": "Gaugewell_{}_amd64.AppImage"}
INSTALL = """

---
**Windows 10 and 11:** open the `.exe`. It needs no administrator. It is not signed for Windows yet, so Windows may say that it protected your PC: choose "More info", then "Run anyway". With Smart App Control on, Windows 11 does not run it.

**macOS 12 and later:** open the `.dmg` and move Gaugewell to Applications. It is not notarized yet, so macOS stops the first start: open System Settings › Privacy & Security and press "Open Anyway".

**Linux, 64-bit Intel or AMD:** on Ubuntu 22.04, Debian 12 and later, open the `.deb` with the software centre, or run `sudo apt install ./Gaugewell_*_amd64.deb`. Elsewhere, make the `.AppImage` executable and open it.

From then on the app updates itself when you press Update. The `.tar.gz` is for that and not for you.
"""


def version():
    app = json.loads((root / "app/tauri.conf.json").read_text())["version"]
    cargo = re.search(r'^version = "(.+)"$', (root / "Cargo.toml").read_text(), re.M)[1]
    if app != cargo: sys.exit(f"tauri.conf.json says {app}, Cargo.toml says {cargo}")
    return app


def main(tag, folder=None):
    if tag != f"v{version()}": sys.exit(f"The tag is {tag}, the version is {version()}")
    found = re.search(rf"^## {re.escape(version())}\n(.+?)(?=^## |\Z)", (root / "CHANGELOG.md").read_text(), re.M | re.S)
    if not found: sys.exit(f"CHANGELOG.md has no part for {version()}")
    if not folder: return
    folder, notes, platforms = pathlib.Path(folder), found[1].strip(), {}
    for system, name in UPDATES.items():
        package = folder / name.format(version())
        if not package.exists(): sys.exit(f"{package.name} is missing")
        platforms[system] = {"signature": pathlib.Path(f"{package}.sig").read_text().strip(), "url": f"https://github.com/sametyilmaztemel/gaugewell/releases/download/{tag}/{package.name}"}
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    (folder / "latest.json").write_text(json.dumps({"version": version(), "notes": notes, "pub_date": now, "platforms": platforms}, indent=2))
    (folder / "notes.md").write_text(notes + INSTALL)


main(*sys.argv[1:])
