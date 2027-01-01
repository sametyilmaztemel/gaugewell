"""Prepares a release: release.py <tag> <folder with the installer and its signature>
Checks that the tag and the versions agree, and writes latest.json, which installed copies read, and notes.md."""
import datetime, json, pathlib, re, sys

root = pathlib.Path(__file__).parents[1]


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
    folder = pathlib.Path(folder)
    installer = folder / f"Gaugewell_{version()}_x64-setup.exe"
    if not installer.exists(): sys.exit(f"{installer.name} is missing")
    notes = found[1].strip()
    (folder / "latest.json").write_text(json.dumps({
        "version": version(), "notes": notes, "pub_date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "platforms": {"windows-x86_64": {
            "signature": pathlib.Path(f"{installer}.sig").read_text().strip(),
            "url": f"https://github.com/sametyilmaztemel/gaugewell/releases/download/{tag}/{installer.name}",
        }},
    }, indent=2))
    (folder / "notes.md").write_text(notes + """

---
**Windows 10 and 11:** open the installer. It needs no administrator. It is not signed for Windows yet, so Windows may say that it protected your PC: choose "More info", then "Run anyway". With Smart App Control on, Windows 11 does not run it. From then on the app updates itself when you press Update.
""")


main(*sys.argv[1:])
