#!/bin/bash
# Builds Build/ShiomiOtoha.app. Unchanged work is reused:
# - Swift sources compile incrementally, so a small edit recompiles only what it affects.
# - The resource pipeline (model, motions, figure fit, arm declipping, clip packing, dialogue) is cached by the content
#   of its inputs; a build that changes only code copies the cached result.
# - Native tools rebuild only when their sources are newer.
# OTOHA_JOBS caps parallel work (default: half the cores); the build runs at lower priority so the Mac stays responsive.
# OTOHA_RELEASE=1 builds for release: whole-module optimisation, with the dSYM kept in Build/Release-<version>/ outside the app.
# OTOHA_SIGN_IDENTITY names the keychain certificate to sign with (see Tools/make-signing-cert.sh); unset means ad-hoc.
set -euo pipefail
cd "$(dirname "$0")/.."
renice -n 10 $$ >/dev/null 2>&1 || true
BUILD="${OTOHA_BUILD_DIR:-$PWD/Build}"
APP="$BUILD/ShiomiOtoha.app"
CONTENTS="$APP/Contents"
CACHE="$BUILD/cache"
JOBS="${OTOHA_JOBS:-$(( $(sysctl -n hw.ncpu) / 2 ))}"
(( JOBS >= 1 )) || JOBS=1
SIGN_IDENTITY="${OTOHA_SIGN_IDENTITY:--}"
# The character is about 500 px tall on screen, so the clothing texture ships at most this wide.
TEXTURE_MAX=2048
mkdir -p "$CONTENTS"/{MacOS,Frameworks} "$BUILD/swift-cache" "$CACHE/tools"
SWIFT_VERSION=$(swiftc --version 2>/dev/null | head -1)

# True when the output is missing or older than any input.
stale() { local out=$1; shift; [[ -e "$out" ]] || return 0; local f; for f; do [[ "$f" -nt "$out" ]] && return 0; done; return 1; }
# Content hash of files and folders, in a stable order, plus any extra text.
fingerprint() {
    { printf '%s\n' "$SWIFT_VERSION"
      local p; for p; do
          if [[ -d "$p" ]]; then find "$p" -type f ! -name .DS_Store -print0 | sort -z | xargs -0 shasum -a 256
          elif [[ -f "$p" ]]; then shasum -a 256 "$p"
          else printf 'text %s\n' "$p"; fi
      done; } | shasum -a 256 | cut -c1-20
}

# Native FBX importer.
if stale "$CACHE/tools/ufbx.o" Vendor/ufbx/ufbx.c Vendor/ufbx/ufbx.h; then
    clang -mmacosx-version-min=13 -O2 -c Vendor/ufbx/ufbx.c -o "$CACHE/tools/ufbx.o"
fi
if stale "$CACHE/tools/import-fbx" Native/import.mm "$CACHE/tools/ufbx.o"; then
    clang++ -mmacosx-version-min=13 -std=c++17 -fobjc-arc -O2 -IVendor/ufbx Native/import.mm "$CACHE/tools/ufbx.o" -framework Foundation -o "$CACHE/tools/import-fbx"
fi
cp "$CACHE/tools/import-fbx" "$CONTENTS/MacOS/import-fbx"
ditto Vendor/Sparkle/Sparkle.framework "$CONTENTS/Frameworks/Sparkle.framework"

# The app, compiled incrementally: each source keeps its object and dependency record between builds.
OBJ="$CACHE/obj/ShiomiOtoha"
mkdir -p "$OBJ"
{
    printf '{"":{"swift-dependencies":"%s/module.swiftdeps"}' "$OBJ"
    for f in "$PWD"/Sources/*.swift; do
        n=$(basename "$f" .swift)
        printf ',"%s":{"object":"%s/%s.o","swift-dependencies":"%s/%s.swiftdeps","const-values":"%s/%s.swiftconstvalues"}' \
            "$f" "$OBJ" "$n" "$OBJ" "$n" "$OBJ" "$n"
    done
    printf '}\n'
} > "$OBJ/output-file-map.json"
# Shortcuts actions (App Intents): the compiler writes the constant values of the intent types, and Xcode's
# appintentsmetadataprocessor turns them into Contents/Resources/Metadata.appintents, which Shortcuts reads.
# The processor checks the linker's dependency record for AppIntents.framework.
printf '%s' '["AnyResolverProviding","AppEntity","AppEnum","AppExtension","AppIntent","AppIntentsPackage","AppShortcutProviding","AppShortcutsProvider","AppUnionValue","AppUnionValueCasesProviding","DynamicOptionsProvider","EntityQuery","ExtensionPointDefining","IntentValueQuery","Resolver","TransientEntity","_AssistantIntentsProvider","_GenerativeFunctionExtractable","_IntentValueRepresentable"]' \
    > "$CACHE/obj/intent-protocols.json"
INTENT_FLAGS=(-emit-const-values -const-gather-protocols-list "$CACHE/obj/intent-protocols.json")
if [[ -n "${OTOHA_RELEASE:-}" ]]; then
    # Release: one whole-module compile with debug info; the dSYM goes next to the release archive, not into the app.
    version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
    REL="$CACHE/obj/Release"
    rm -rf "$REL"; mkdir -p "$REL" "$BUILD/Release-$version"
    # Run inside $REL: a whole-module compile with -g leaves module files in the current folder.
    (cd "$REL" && swiftc -O -wmo -num-threads "$JOBS" -g -target arm64-apple-macos13.0 -module-name ShiomiOtoha \
        -module-cache-path "$BUILD/swift-cache" -F "$OLDPWD/Vendor/Sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
        "${INTENT_FLAGS[@]}" -emit-const-values-path "$REL/ShiomiOtoha.swiftconstvalues" -Xlinker -dependency_info -Xlinker "$REL/link-deps.dat" \
        -lsqlite3 "$OLDPWD"/Sources/*.swift -o "$REL/ShiomiOtoha")
    CONST_VALUES=("$REL/ShiomiOtoha.swiftconstvalues")
    LINK_DEPS="$REL/link-deps.dat"
    [[ -d "$REL/ShiomiOtoha.dSYM" ]] || dsymutil "$REL/ShiomiOtoha" -o "$REL/ShiomiOtoha.dSYM"
    rm -rf "$BUILD/Release-$version/ShiomiOtoha.app.dSYM"
    mv "$REL/ShiomiOtoha.dSYM" "$BUILD/Release-$version/ShiomiOtoha.app.dSYM"
    # The debug map only points at temporary objects; the dSYM (same UUID) has the debug info.
    strip -S "$REL/ShiomiOtoha"
    cp "$REL/ShiomiOtoha" "$CONTENTS/MacOS/ShiomiOtoha"
    echo "发布构建：dSYM 在 $BUILD/Release-$version/ShiomiOtoha.app.dSYM"
else
    swiftc -O -incremental -j "$JOBS" -output-file-map "$OBJ/output-file-map.json" -target arm64-apple-macos13.0 -module-name ShiomiOtoha \
        -module-cache-path "$BUILD/swift-cache" -F Vendor/Sparkle -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
        "${INTENT_FLAGS[@]}" -Xlinker -dependency_info -Xlinker "$OBJ/link-deps.dat" \
        -lsqlite3 "$PWD"/Sources/*.swift -o "$CONTENTS/MacOS/ShiomiOtoha"
    CONST_VALUES=()
    for f in "$PWD"/Sources/*.swift; do CONST_VALUES+=("$OBJ/$(basename "$f" .swift).swiftconstvalues"); done
    LINK_DEPS="$OBJ/link-deps.dat"
fi

# Resources: reuse the cached result when none of the inputs changed.
archive="${OTOHA_ASSET_ZIP:-$BUILD/DeskMate-2.0.0.zip}"
if [[ -z "${OTOHA_DANCE_DIR:-}" && -f "$PWD/Build/dances/dance-catalog.json" ]]; then
    OTOHA_DANCE_DIR="$PWD/Build/dances"
fi
if [[ -n "${OTOHA_DANCE_DIR:-}" && ! -f "$OTOHA_DANCE_DIR/dance-catalog.json" ]]; then
    echo "找不到烘焙后的舞蹈目录" >&2
    exit 1
fi
key=$(fingerprint Assets Brand/Face Resources/companion-lines.json Tools/figure.swift Tools/declip_motion.py Tools/pack_clips.swift \
      Tools/bake_dialogue.swift Sources/ClipCodec.swift Sources/TextScore.swift ${OTOHA_DANCE_DIR:+"$OTOHA_DANCE_DIR"} \
      "archive 94c7242e65f5ef2bac3607fc1656c18d9747805b3bf2d358a098beee378cf0f5" "declip ${OTOHA_SKIP_DECLIP:-on}" "texture $TEXTURE_MAX")
RESOURCES="$CACHE/resources/$key"
if [[ -d "$RESOURCES" ]]; then
    echo "资源未变化，复用缓存 $key"
else
    echo "资源有变化，重新处理 $key"
    STAGE="$RESOURCES.partial"
    rm -rf "$STAGE"; mkdir -p "$STAGE"
    trap 'rm -rf "$STAGE"' EXIT
    if [[ -f Assets/pet.json ]]; then
        ditto Assets "$STAGE"
    else
        # A fresh checkout uses the same embedded model and motions as the released app.
        if [[ ! -f "$archive" ]]; then
            tmp=$(mktemp "$BUILD/assets.XXXXXX")
            trap 'rm -f "$tmp"; rm -rf "$STAGE"' EXIT
            curl -fL --retry 3 https://github.com/Conlin-Git/Misaka/releases/download/v2.0.0/DeskMate-2.0.0.zip -o "$tmp"
            echo "94c7242e65f5ef2bac3607fc1656c18d9747805b3bf2d358a098beee378cf0f5  $tmp" | shasum -a 256 -c -
            mv "$tmp" "$archive"
        else
            echo "94c7242e65f5ef2bac3607fc1656c18d9747805b3bf2d358a098beee378cf0f5  $archive" | shasum -a 256 -c -
        fi
        extracted=$(mktemp -d "$BUILD/resources.XXXXXX")
        ditto -x -k "$archive" "$extracted"
        resources="$extracted/桌伴.app/Contents/Resources"
        cp "$resources"/{*.bone,*.tri,*.vertex,*.weight,motion.bin,pet.json,uniform.jpg} "$STAGE/"
        ditto "$resources/Motions" "$STAGE/Motions"
        cp Assets/catalog.json "$STAGE/"
        rm -r "$extracted"
    fi
    unzip -qo Assets/OtohaModel.zip -d "$STAGE"
    # Garment layers and masks are mapped by UV, so they compose onto the smaller texture at any size.
    if (( $(sips -g pixelWidth "$STAGE/uniform.jpg" | awk '/pixelWidth/ {print $2}') > TEXTURE_MAX )); then
        sips -s formatOptions 90 -Z "$TEXTURE_MAX" "$STAGE/uniform.jpg" >/dev/null
    fi
    cp Assets/dance-show.json Assets/action-catalog.json "$STAGE/"
    if [[ -n "${OTOHA_DANCE_DIR:-}" ]]; then
        mkdir -p "$STAGE/Dances"
        cp "$OTOHA_DANCE_DIR"/dance-catalog.json "$OTOHA_DANCE_DIR"/*.clip "$STAGE/Dances/"
    fi
    if stale "$CACHE/tools/figure" Tools/figure.swift; then
        swiftc -O -module-cache-path "$BUILD/swift-cache" Tools/figure.swift -o "$CACHE/tools/figure"
    fi
    "$CACHE/tools/figure" "$STAGE" "$PWD/Assets/flick-secondary.json"
    if [[ -d "$STAGE/Dances" && -z "${OTOHA_SKIP_DECLIP:-}" ]]; then
        # Push hands and forearms out of the body in the refitted dances; unchanged clips come from the cache.
        python3 -W ignore Tools/declip_motion.py fix "$STAGE" "$STAGE/Dances" --cache "$BUILD/declip-cache" --jobs "$JOBS" > "$BUILD/declip-report.log"
    fi
    # Pack the per-action clips last, after the figure fit and the arm declipping have rewritten them.
    if stale "$CACHE/tools/pack-clips" Sources/ClipCodec.swift Tools/pack_clips.swift; then
        swiftc -O -parse-as-library -module-cache-path "$BUILD/swift-cache" Sources/ClipCodec.swift Tools/pack_clips.swift -o "$CACHE/tools/pack-clips"
    fi
    pack_dirs=("$STAGE/Motions")
    [[ -d "$STAGE/Dances" ]] && pack_dirs+=("$STAGE/Dances")
    "$CACHE/tools/pack-clips" "$STAGE" "${pack_dirs[@]}"
    ditto Brand/Face "$STAGE/Face"
    cp Resources/companion-lines.json "$STAGE/"
    if stale "$CACHE/tools/bake-dialogue" Sources/TextScore.swift Tools/bake_dialogue.swift; then
        swiftc -O -module-cache-path "$BUILD/swift-cache" Sources/TextScore.swift Tools/bake_dialogue.swift -o "$CACHE/tools/bake-dialogue"
    fi
    "$CACHE/tools/bake-dialogue" Resources/companion-lines.json "$STAGE/Dialogue"
    mv "$STAGE" "$RESOURCES"
    trap - EXIT
    # Keep the two most recent resource sets.
    ls -1dt "$CACHE/resources"/*/ 2>/dev/null | tail -n +3 | while read -r old; do rm -rf "$old"; done
fi
# A clone of the cached folder: instant on APFS and independent of the cache afterwards.
rm -rf "$CONTENTS/Resources"
cp -cR "$RESOURCES" "$CONTENTS/Resources" 2>/dev/null || ditto "$RESOURCES" "$CONTENTS/Resources"
ditto Resources/Clothing "$CONTENTS/Resources/Clothing"
python3 Tools/bake_seated.py "$CONTENTS/Resources" --install
cp Info.plist "$CONTENTS/"
cp Brand/StatusTemplate.pdf PetIcon.icns 使用说明.txt "$CONTENTS/Resources/"
cp Vendor/ufbx/LICENSE "$CONTENTS/Resources/ufbx-LICENSE.txt"
cp Vendor/Sparkle/LICENSE "$CONTENTS/Resources/Sparkle-LICENSE.txt"
# Shortcuts actions: needs Xcode (not only the Command Line Tools). Without it the app works, but Shortcuts lists no actions.
if processor=$(xcrun --find appintentsmetadataprocessor 2>/dev/null); then
    printf '%s\n' "$PWD"/Sources/*.swift > "$CACHE/obj/intent-sources.txt"
    printf '%s\n' "${CONST_VALUES[@]}" > "$CACHE/obj/intent-const-values.txt"
    "$processor" --toolchain-dir "$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")" --module-name ShiomiOtoha \
        --sdk-root "$(xcrun --show-sdk-path)" --xcode-version "$(xcodebuild -version | awk '/Build version/ {print $3}')" \
        --platform-family macOS --deployment-target 13.0 --target-triple arm64-apple-macos13.0 \
        --bundle-identifier "$(plutil -extract CFBundleIdentifier raw Info.plist)" --output "$CONTENTS/Resources" \
        --binary-file "$CONTENTS/MacOS/ShiomiOtoha" --dependency-file "$LINK_DEPS" \
        --stringsdata-file "$CACHE/obj/intent-shortcuts.stringsdata" --source-file-list "$CACHE/obj/intent-sources.txt" \
        --swift-const-vals-list "$CACHE/obj/intent-const-values.txt" --compile-time-extraction --deployment-aware-processing \
        --no-app-shortcuts-localization --force > "$CACHE/obj/intent-metadata.log" 2>&1 \
        || { cat "$CACHE/obj/intent-metadata.log" >&2; exit 1; }
    [[ -f "$CONTENTS/Resources/Metadata.appintents/extract.actionsdata" ]] \
        || { cat "$CACHE/obj/intent-metadata.log" >&2; echo "没有生成快捷指令元数据" >&2; exit 1; }
else
    echo "警告：找不到 appintentsmetadataprocessor（需要安装 Xcode），「快捷指令」里不会出现汐见音羽的动作。" >&2
fi
if [[ "$SIGN_IDENTITY" != - ]]; then
    echo "签名证书：$SIGN_IDENTITY"
    # One identity for everything: Sparkle's helpers are re-signed inside out, keeping their own identifiers, entitlements and flags.
    sparkle="$CONTENTS/Frameworks/Sparkle.framework/Versions/B"
    for code in "$sparkle/XPCServices/Installer.xpc" "$sparkle/XPCServices/Downloader.xpc" "$sparkle/Autoupdate" "$sparkle/Updater.app" "$sparkle"; do
        codesign --force --sign "$SIGN_IDENTITY" --preserve-metadata=identifier,entitlements,flags "$code"
    done
fi
codesign --force --sign "$SIGN_IDENTITY" "$CONTENTS/MacOS/import-fbx"
codesign --force --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
