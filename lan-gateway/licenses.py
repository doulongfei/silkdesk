"""Ship license texts for modules actually linked into the target binary."""
from pathlib import Path
import subprocess


def go(*args):
    return subprocess.check_output(["go", *args], text=True).strip()


roots = {"Go standard library": Path(go("env", "GOROOT"))}
for line in go("list", "-mod=readonly", "-buildvcs=false", "-deps", "-f",
               "{{if .Module}}{{if not .Module.Main}}{{.Module.Path}}@{{.Module.Version}} {{.Module.Dir}}{{end}}{{end}}", ".").splitlines():
    if line.strip():
        name, folder = line.split(" ", 1)
        roots[name] = Path(folder)

for name, folder in sorted(roots.items()):
    print("\n---", name, "---")
    files = sorted(f for f in folder.iterdir() if f.is_file() and
                   f.name.lower().startswith(("license", "copying", "notice", "copyright")))
    if not files:
        raise SystemExit("Missing license for " + name)
    for f in files:
        print(f.read_text(errors="replace"))
