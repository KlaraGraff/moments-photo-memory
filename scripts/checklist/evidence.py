"""Exports the checklist's screenshots from every result bundle into
results/screens, adds the PNGs the workflow and tests wrote, and prints each
evidence screenshot as a small base64 JPEG between EVIDENCE markers so it can
be read from the log. Usage: evidence.py <results> <work>"""
import base64, glob, json, os, shutil, subprocess, sys, tempfile

results, work = sys.argv[1], sys.argv[2]
screens = os.path.join(results, "screens")
os.makedirs(screens, exist_ok=True)
for bundle in sorted(glob.glob(os.path.join(results, "*.xcresult"))):
    out = tempfile.mkdtemp()
    subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", bundle, "--output-path", out], capture_output=True)
    manifest = os.path.join(out, "manifest.json")
    if not os.path.exists(manifest):
        continue
    for test in json.load(open(manifest)):
        for item in test.get("attachments", []):
            name = item.get("suggestedHumanReadableName", "")
            source = os.path.join(out, item["exportedFileName"])
            base = name.rsplit("_", 3)[0] if "_" in name else name
            ext = os.path.splitext(source)[1] or ".bin"
            safe = "".join(c if c.isalnum() or c in "-_. " else "_" for c in base)[:120]
            shutil.copy(source, os.path.join(screens, f"{safe}{ext}"))
for png in glob.glob(os.path.join(work, "*-evidence.png")) + glob.glob(os.path.join(results, "*.png")):
    shutil.copy(png, screens)
for path in sorted(glob.glob(os.path.join(screens, "*"))):
    name = os.path.basename(path)
    if not name.lower().endswith((".png", ".jpg", ".jpeg")):
        continue
    jpg = os.path.join(tempfile.mkdtemp(), "shot.jpg")
    subprocess.run(["sips", "-Z", "1000", "-s", "format", "jpeg", "-s", "formatOptions", "65", path, "--out", jpg], capture_output=True)
    if not os.path.exists(jpg):
        continue
    data = base64.b64encode(open(jpg, "rb").read()).decode()
    print(f"EVIDENCE-BEGIN {name}")
    for start in range(0, len(data), 4000):
        print(data[start:start + 4000])
    print(f"EVIDENCE-END {name}")
for path in sorted(glob.glob(os.path.join(screens, "[0-9]*.txt"))):
    name = os.path.basename(path)
    print(f"TEXT-BEGIN {name}")
    print(open(path, errors="replace").read()[:20000])
    print(f"TEXT-END {name}")
print("files:", sorted(os.listdir(screens)))
