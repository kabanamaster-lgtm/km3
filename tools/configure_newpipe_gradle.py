#!/usr/bin/env python3
"""Configure the generated Android Gradle project for NewPipe Extractor."""
from pathlib import Path
import re
import sys

root = Path("android")
if not root.exists():
    raise SystemExit("Android project was not generated")

def first_existing(*paths):
    for path in paths:
        if path.exists():
            return path
    return None

settings = first_existing(root / "settings.gradle.kts", root / "settings.gradle")
root_gradle = first_existing(root / "build.gradle.kts", root / "build.gradle")
app_gradle = first_existing(root / "app" / "build.gradle.kts", root / "app" / "build.gradle")
if app_gradle is None:
    raise SystemExit("Could not find android/app Gradle build file")

kotlin_dsl = app_gradle.suffix == ".kts"
repo_line = 'maven(url = uri("https://jitpack.io"))' if kotlin_dsl else "maven { url 'https://jitpack.io' }"

# JitPack must be a dependency repository, not only a plugin repository.
settings_text = settings.read_text() if settings else ""
if settings and "dependencyResolutionManagement" in settings_text:
    if "https://jitpack.io" not in settings_text:
        marker = "repositories {"
        start = settings_text.find("dependencyResolutionManagement")
        pos = settings_text.find(marker, start)
        if pos < 0:
            raise SystemExit("Could not locate dependencyResolutionManagement.repositories")
        insert_at = pos + len(marker)
        settings_text = settings_text[:insert_at] + "\n        " + repo_line + settings_text[insert_at:]
        settings.write_text(settings_text)
elif root_gradle:
    root_text = root_gradle.read_text()
    if "https://jitpack.io" not in root_text:
        marker = "repositories {"
        pos = root_text.find(marker)
        if pos < 0:
            raise SystemExit("Could not locate root repositories block for JitPack")
        insert_at = pos + len(marker)
        root_text = root_text[:insert_at] + "\n        " + repo_line + root_text[insert_at:]
        root_gradle.write_text(root_text)
else:
    raise SystemExit("Could not locate a dependency repository block")

text = app_gradle.read_text()
dependency = (
    'implementation("com.github.teamnewpipe:NewPipeExtractor:v0.27.1")'
    if kotlin_dsl else
    'implementation "com.github.teamnewpipe:NewPipeExtractor:v0.27.1"'
)
desugar = (
    'coreLibraryDesugaring("com.android.tools:desugar_jdk_libs_nio:2.1.5")'
    if kotlin_dsl else
    'coreLibraryDesugaring "com.android.tools:desugar_jdk_libs_nio:2.1.5"'
)
if "NewPipeExtractor:v0.27.1" not in text or "desugar_jdk_libs_nio" not in text:
    match = re.search(r"dependencies\s*\{", text)
    additions = []
    if "NewPipeExtractor:v0.27.1" not in text:
        additions.append(dependency)
    if "desugar_jdk_libs_nio" not in text:
        additions.append(desugar)

    if match:
        # Some Flutter templates already provide a dependencies block.
        insert_at = match.end()
        block = "\n    " + "\n    ".join(additions) + "\n"
        text = text[:insert_at] + block + text[insert_at:]
    else:
        # Some Flutter templates omit dependencies entirely. A top-level
        # Gradle dependencies block is valid; create it rather than failing.
        block = "\ndependencies {\n    " + "\n    ".join(additions) + "\n}\n"
        text = text.rstrip() + block

compile_match = re.search(r"compileOptions\s*\{", text)
if not compile_match:
    android_match = re.search(r"android\s*\{", text)
    if not android_match:
        raise SystemExit("Could not locate app android block")
    insert_at = android_match.end()
    block = (
        "\n    compileOptions {\n"
        "        sourceCompatibility = JavaVersion.VERSION_17\n"
        "        targetCompatibility = JavaVersion.VERSION_17\n"
        "        isCoreLibraryDesugaringEnabled = true\n"
        "    }\n"
        if kotlin_dsl else
        "\n    compileOptions {\n"
        "        sourceCompatibility JavaVersion.VERSION_17\n"
        "        targetCompatibility JavaVersion.VERSION_17\n"
        "        coreLibraryDesugaringEnabled true\n"
        "    }\n"
    )
    text = text[:insert_at] + block + text[insert_at:]
else:
    block_start = compile_match.end()
    block_end = text.find("}", block_start)
    if block_end < 0:
        raise SystemExit("Malformed compileOptions block")
    block = text[block_start:block_end]
    if "VERSION_17" not in block:
        block = re.sub(r"JavaVersion\.VERSION_\d+", "JavaVersion.VERSION_17", block)
    if "CoreLibraryDesugaringEnabled" not in block and "coreLibraryDesugaringEnabled" not in block:
        line = "\n        isCoreLibraryDesugaringEnabled = true" if kotlin_dsl else "\n        coreLibraryDesugaringEnabled true"
        block += line
    text = text[:block_start] + block + text[block_end:]

# The extractor is compiled for Java 17.
if kotlin_dsl:
    text = re.sub(r'jvmTarget\s*=\s*JavaVersion\.VERSION_\d+\.toString\(\)',
                  'jvmTarget = JavaVersion.VERSION_17.toString()', text)
    text = re.sub(r'jvmTarget\s*=\s*"1[0-9]"',
                  'jvmTarget = "17"', text)
else:
    text = re.sub(r"jvmTarget\s*=\s*['\"]1[0-9]['\"]",
                  "jvmTarget = '17'", text)

app_gradle.write_text(text)
print("Configured JitPack, NewPipe Extractor 0.27.1 and core library desugaring.")
