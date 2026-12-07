#!/usr/bin/env python3
"""Attach the persistent GitHub Actions release keystore to the generated Android app."""
from pathlib import Path
import re
import sys

root = Path("android")
app_gradle = next((p for p in (root / "app" / "build.gradle.kts",
                               root / "app" / "build.gradle") if p.exists()), None)
if app_gradle is None:
    raise SystemExit("Could not find generated android/app Gradle file")

def matching_brace(source: str, open_pos: int) -> int:
    depth = 0
    for index in range(open_pos, len(source)):
        if source[index] == "{":
            depth += 1
        elif source[index] == "}":
            depth -= 1
            if depth == 0:
                return index
    return -1

text = app_gradle.read_text()
kotlin_dsl = app_gradle.suffix == ".kts"

android_match = re.search(r"\\bandroid\\s*\\{", text)
if not android_match:
    raise SystemExit("Could not locate android block")

if "kmRelease" not in text:
    if kotlin_dsl:
        signing_block = '''
    signingConfigs {
        create("kmRelease") {
            storeFile = file(System.getenv("KM_KEYSTORE_PATH"))
            storePassword = System.getenv("KM_KEYSTORE_PASSWORD")
            keyAlias = System.getenv("KM_KEY_ALIAS")
            keyPassword = System.getenv("KM_KEY_PASSWORD")
        }
    }
'''
    else:
        signing_block = '''
    signingConfigs {
        kmRelease {
            storeFile file(System.getenv('KM_KEYSTORE_PATH'))
            storePassword System.getenv('KM_KEYSTORE_PASSWORD')
            keyAlias System.getenv('KM_KEY_ALIAS')
            keyPassword System.getenv('KM_KEY_PASSWORD')
        }
    }
'''
    text = text[:android_match.end()] + signing_block + text[android_match.end():]

build_match = re.search(r"\\bbuildTypes\\s*\\{", text)
if not build_match:
    raise SystemExit("Could not locate buildTypes block")
build_open = text.find("{", build_match.start())
build_close = matching_brace(text, build_open)
if build_close < 0:
    raise SystemExit("Malformed buildTypes block")
release_match = re.search(r"\\brelease\\s*\\{", text[build_open + 1:build_close])
if not release_match:
    raise SystemExit("Could not locate release build type")
release_open = build_open + 1 + release_match.end() - 1
release_close = matching_brace(text, release_open)
if release_close < 0 or release_close > build_close:
    raise SystemExit("Malformed release build type")

body = text[release_open + 1:release_close]
if kotlin_dsl:
    body, count = re.subn(
        r'signingConfig\\s*=\\s*signingConfigs\\.getByName\\(["\\']debug["\\']\\)',
        'signingConfig = signingConfigs.getByName("kmRelease")',
        body,
    )
    if count == 0 and "kmRelease" not in body:
        body = '\\n            signingConfig = signingConfigs.getByName("kmRelease")' + body
else:
    body, count = re.subn(
        r'signingConfig\\s+signingConfigs\\.debug',
        'signingConfig signingConfigs.kmRelease',
        body,
    )
    if count == 0 and "kmRelease" not in body:
        body = "\\n            signingConfig signingConfigs.kmRelease" + body

text = text[:release_open + 1] + body + text[release_close:]
app_gradle.write_text(text)
print("Configured KM release signing from protected GitHub Actions secrets.")
