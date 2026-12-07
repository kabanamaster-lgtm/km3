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

# InnerTubeX v0.13.2 is published with Kotlin 2.4.21. Match the
# compiler/toolchain used by its upstream Android build before compiling it.
if settings:
    settings_text = re.sub(
        r'(id\(["\']org\.jetbrains\.kotlin\.android["\']\)\s+version\s+["\'])[^"\']+',
        r'\g<1>2.4.21',
        settings_text,
    )
    settings_text = re.sub(
        r'(id\(["\']com\.android\.application["\']\)\s+version\s+["\'])[^"\']+',
        r'\g<1>9.5.3',
        settings_text,
    )
    settings.write_text(settings_text)

wrapper = root / "gradle" / "wrapper" / "gradle-wrapper.properties"
if wrapper.exists():
    wrapper_text = wrapper.read_text()
    wrapper_text = re.sub(
        r'gradle-[0-9.]+-(?:bin|all)\.zip',
        'gradle-9.6.0-bin.zip',
        wrapper_text,
    )
    wrapper.write_text(wrapper_text)

text = app_gradle.read_text()

# Pin the Android package identity. It must not drift between generated builds,
# otherwise Android treats an update as a different application.
application_id = "com.example.km_app"
namespace_pattern = r'(?m)^(\\s*namespace\\s*(?:=\\s*)?)[\\"\\'][^\\"\\']+[\\"\\']'
application_pattern = r'(?m)^(\\s*applicationId\\s*(?:=\\s*)?)[\\"\\'][^\\"\\']+[\\"\\']'
text, namespace_count = re.subn(namespace_pattern, rf'\\g<1>"{application_id}"', text)
text, application_count = re.subn(application_pattern, rf'\\g<1>"{application_id}"', text)
if namespace_count != 1 or application_count != 1:
    raise SystemExit("Could not pin Android namespace and applicationId to com.example.km_app")


# InnerTubeX, OkHttp 5 and QuackJS publish AAR metadata requiring API 37.
# compileSdk can be raised independently of targetSdk/minSdk.
compile_sdk_pattern = r"(?m)^(\s*)compileSdk(?:Version)?\s*(?:=\s*)?(?:flutter\.compileSdkVersion|[0-9]+)\s*$"
compile_sdk_replacement = r"\g<1>compileSdk = 37" if kotlin_dsl else r"\g<1>compileSdkVersion 37"
text, compile_sdk_count = re.subn(compile_sdk_pattern, compile_sdk_replacement, text)
if compile_sdk_count == 0:
    raise SystemExit("Could not locate compileSdk declaration to raise it to API 37")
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
# TorrentStream-Android uses libtorrent4j 2.0.6-26. Keep all supported
# Android ABIs available so both TV boxes and phones can use free magnet sources.
torrent_coordinates = [
    "org.libtorrent4j:libtorrent4j:2.0.6-26",
    "org.libtorrent4j:libtorrent4j-android-arm:2.0.6-26",
    "org.libtorrent4j:libtorrent4j-android-arm64:2.0.6-26",
    "org.libtorrent4j:libtorrent4j-android-x86:2.0.6-26",
    "org.libtorrent4j:libtorrent4j-android-x86_64:2.0.6-26",
]
torrent_dependencies = [
    f'implementation("{coordinate}")' if kotlin_dsl
    else f'implementation "{coordinate}"'
    for coordinate in torrent_coordinates
]
if ("NewPipeExtractor:v0.27.1" not in text or
        "desugar_jdk_libs_nio" not in text or
        any(coordinate not in text for coordinate in torrent_coordinates)):
    match = re.search(r"dependencies\s*\{", text)
    additions = []
    if "NewPipeExtractor:v0.27.1" not in text:
        additions.append(dependency)
    if "desugar_jdk_libs_nio" not in text:
        additions.append(desugar)
    for coordinate, line in zip(torrent_coordinates, torrent_dependencies):
        if coordinate not in text:
            additions.append(line)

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

# Rhino (used by NewPipe Extractor) contains an optional JavaBeans adapter.
# Android does not provide java.beans; suppress only these optional references
# so R8 can finish while leaving all other missing-class checks enabled.
rules_file = root / "app" / "proguard-rules.pro"
rules = rules_file.read_text() if rules_file.exists() else ""
java_beans_rule = "-dontwarn java.beans.**"
if java_beans_rule not in rules:
    rules = rules.rstrip() + ("\n" if rules.strip() else "") + java_beans_rule + "\n"
rules_file.write_text(rules)

# Ensure the generated release build actually consumes the rules file.
def matching_brace(source, open_pos):
    depth = 0
    for index in range(open_pos, len(source)):
        if source[index] == "{":
            depth += 1
        elif source[index] == "}":
            depth -= 1
            if depth == 0:
                return index
    return -1

build_types = re.search(r"\bbuildTypes\s*\{", text)
if not build_types:
    raise SystemExit("Could not locate android buildTypes block for R8 rules")
build_open = text.find("{", build_types.start())
build_close = matching_brace(text, build_open)
if build_close < 0:
    raise SystemExit("Malformed android buildTypes block")
release_match = re.search(r"\brelease\s*\{", text[build_open + 1:build_close])
if not release_match:
    raise SystemExit("Could not locate release buildType for R8 rules")
release_open = build_open + 1 + release_match.end() - 1
release_close = matching_brace(text, release_open)
if release_close < 0 or release_close > build_close:
    raise SystemExit("Malformed release buildType block")
release_body = text[release_open + 1:release_close]
if "proguard-rules.pro" not in release_body:
    proguard_line = (
        '\n            proguardFiles("proguard-rules.pro")'
        if kotlin_dsl else
        "\n            proguardFiles 'proguard-rules.pro'"
    )
    text = text[:release_open + 1] + proguard_line + text[release_open + 1:]

exoplayer_dependencies = [
    "com.google.android.exoplayer:exoplayer:2.19.1",
    "com.google.android.exoplayer:exoplayer-hls:2.19.1",
    "com.google.android.exoplayer:exoplayer-dash:2.19.1",
    "com.github.MetrolistGroup.innertubex:innertubex:v0.13.2",
    "io.ktor:ktor-client-okhttp:3.6.0",
    "io.ktor:ktor-client-content-negotiation:3.6.0",
    "io.ktor:ktor-serialization-kotlinx-json:3.6.0",
]
match = re.search(r"dependencies\s*\{", text)
if not match:
    raise SystemExit("Could not locate dependencies block for ExoPlayer")
additions = []
for dependency_coordinate in exoplayer_dependencies:
    if dependency_coordinate not in text:
        additions.append(
            f'implementation("{dependency_coordinate}")'
            if kotlin_dsl else
            f'implementation "{dependency_coordinate}"'
        )
if additions:
    text = text[:match.end()] + "\n    " + "\n    ".join(additions) + "\n" + text[match.end():]

app_gradle.write_text(text)
print("Configured JitPack, NewPipe Extractor, InnerTubeX, Ktor, ExoPlayer, Java 17, desugaring and targeted R8 JavaBeans rule.")
