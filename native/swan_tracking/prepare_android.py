"""Apply the legacy PICO metadata to this project's installed Android template."""
from pathlib import Path
import xml.etree.ElementTree as ET

ANDROID = "http://schemas.android.com/apk/res/android"
TOOLS = "http://schemas.android.com/tools"
ET.register_namespace("android", ANDROID)
ET.register_namespace("tools", TOOLS)
manifest = Path(__file__).resolve().parents[2] / "android/build/src/main/AndroidManifest.xml"
tree = ET.parse(manifest)
application = tree.getroot().find("application")
assert application is not None, "Android template has no application element"
name = f"{{{ANDROID}}}name"
value = f"{{{ANDROID}}}value"
key = "pvr.app.et_tob_advance"
item = next((node for node in application.findall("meta-data") if node.get(name) == key), None)
if item is None:
    item = ET.SubElement(application, "meta-data", {name: key})
item.set(value, "true")
tree.write(manifest, encoding="utf-8", xml_declaration=True)
print(f"Prepared advanced PICO eye metadata in {manifest}")
