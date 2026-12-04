"""Run the opt-in, two-process audio isolation regression on an authorized Mac."""
import os
import plistlib
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="capture-shield-tones-") as temporary:
    work = Path(temporary).resolve()
    binary = work / "Tone"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6",
                    str(root / "Tests/AudioIsolation/TonePlayer.swift"), "-o", binary], check=True)
    token = uuid.uuid4().hex
    for name, frequency in (("First", 440.0), ("Second", 880.0)):
        bundle = work / (name + ".app")
        macos = bundle / "Contents/MacOS"
        macos.mkdir(parents=True)
        target = macos / "Tone"
        target.write_bytes(binary.read_bytes())
        target.chmod(0o755)
        (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": f"dev.naivee2000.captureshield.tone.{token}.{name.lower()}",
            "CFBundleExecutable": "Tone", "CFBundleName": name, "CFBundlePackageType": "APPL",
            "LSUIElement": True, "ToneFrequency": frequency}))
        subprocess.run(["codesign", "--force", "--sign", "-", bundle], check=True)
    result = subprocess.run(["bash", str(root / "scripts/test.sh"), "--filter", "AudioIsolationTests",
                             *sys.argv[1:]], cwd=root,
                            env={**os.environ, "CAPTURESHIELD_TONE_FIXTURES": str(work)})
    sys.exit(result.returncode)
