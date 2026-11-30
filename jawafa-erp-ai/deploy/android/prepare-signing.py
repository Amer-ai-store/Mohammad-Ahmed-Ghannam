"""Configure the generated ERP Android host with its dedicated private signer."""

import base64
import os
from pathlib import Path

keyfile = Path(os.environ["RUNNER_TEMP"]) / "jawafa-erp-upload.jks"
for name in ("ERP_ANDROID_STORE_PASSWORD", "ERP_ANDROID_KEY_ALIAS", "ERP_ANDROID_KEY_PASSWORD"):
    if not os.environ.get(name):
        raise SystemExit("Missing dedicated Android signing binding")
encoded = base64.b64decode(os.environ["ERP_ANDROID_KEYSTORE_BASE64"], validate=True)
descriptor = os.open(keyfile, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
with os.fdopen(descriptor, "wb") as f:
    f.write(encoded)
path = Path("android/app/build.gradle.kts")
text = path.read_text()
if text.count("signingConfig = signingConfigs.getByName(\"debug\")") != 1:
    raise SystemExit("Generated Gradle signing template changed")
signing = """signingConfigs {
        create("release") {
            storeFile = file(System.getenv("JAWAFA_ERP_KEYSTORE"))
            storePassword = System.getenv("ERP_ANDROID_STORE_PASSWORD")
            keyAlias = System.getenv("ERP_ANDROID_KEY_ALIAS")
            keyPassword = System.getenv("ERP_ANDROID_KEY_PASSWORD")
        }
    }
    buildTypes {"""
if text.count("buildTypes {") != 1:
    raise SystemExit("Generated Gradle build types template changed")
text = text.replace("buildTypes {", signing).replace(
    'signingConfig = signingConfigs.getByName("debug")',
    'signingConfig = signingConfigs.getByName("release")',
)
path.write_text(text)
