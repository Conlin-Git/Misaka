#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
QA=$(mktemp -d "${TMPDIR:-/tmp}/OtohaQA.XXXXXX")
trap 'rm -rf "$QA"' EXIT
APP="$QA/OtohaValidation.app"
BUILD="${OTOHA_BUILD_DIR:-$PWD/Build}"
ditto "$BUILD/ShiomiOtoha.app" "$APP"
plutil -replace CFBundleIdentifier -string local.shiomi-otoha.validation "$APP/Contents/Info.plist"
# Compiled incrementally into its own object folder, at lower priority and with capped parallelism.
renice -n 10 $$ >/dev/null 2>&1 || true
JOBS="${OTOHA_JOBS:-$(( $(sysctl -n hw.ncpu) / 2 ))}"
(( JOBS >= 1 )) || JOBS=1
OBJ="$BUILD/cache/obj/Validation"
mkdir -p "$OBJ"
sources=()
sources+=("$PWD/Tests/YogaChecks.swift")
sources+=("$PWD/Sources/YogaPose.swift")
sources+=("$PWD/Sources/CodexFeed.swift" "$PWD/Sources/CodexCompanion.swift" "$PWD/Sources/CodexViews.swift" "$PWD/Sources/CodexOverlay.swift")
for f in Sources/{AnyPeakMove,ToolPackages,ToolCenter,ToolPanel,LifeSystem,LifeScene,WeatherEffects,TextScore,Dialogue,Bubble,Face,Companion,Speech,Appearance,ClipCodec,Interaction,SystemWatch,Atmosphere,Accessories,MusicSync,MusicEffect,Character,FlickEffect,PetView,PhotoStudio,ImportedModel,Storage,Reminders,Settings,Wardrobe,WardrobeView,BuiltinClothing,BodyMaster,SkirtClearance,ModularWardrobe,DenimArms,DenimFeet,WaistFit,WardrobePose,DenimPose,Garment,Spring,HotKeyShortcut,ActionThumbnails,Diagnostics}.swift Tests/ToolChecks.swift Tests/LifeChecks.swift Tests/CompanionChecks.swift Tests/WardrobeChecks.swift Tests/MasterChecks.swift Tests/ArmPoseChecks.swift Tests/GarmentChecks.swift Tests/SpringChecks.swift Tests/FeatureChecks.swift Tests/main.swift; do sources+=("$PWD/$f"); done
{
    printf '{"":{"swift-dependencies":"%s/module.swiftdeps"}' "$OBJ"
    for f in "${sources[@]}"; do
        n=$(basename "$(dirname "$f")")-$(basename "$f" .swift)
        printf ',"%s":{"object":"%s/%s.o","swift-dependencies":"%s/%s.swiftdeps"}' "$f" "$OBJ" "$n" "$OBJ" "$n"
    done
    printf '}\n'
} > "$OBJ/output-file-map.json"
swiftc -O -incremental -j "$JOBS" -output-file-map "$OBJ/output-file-map.json" -target arm64-apple-macos13.0 -module-cache-path "$BUILD/swift-cache" -lsqlite3 "${sources[@]}" -o "$APP/Contents/MacOS/ShiomiOtoha"
# Rebuild authoring sources from the uncorrected bindings so a second bake
# cannot apply the same joint correction twice.
if [[ ${1:-} == "--master-source" && -f "$APP/Contents/Resources/Clothing/body-master.bin" ]]; then
    mv "$APP/Contents/Resources/Clothing/body-master.bin" "$QA/previous-master.bin"
fi
codesign --force --sign - "$APP"
if [[ $# == 2 && "$1" == "--yoga-motion" ]]; then
    workers="${YOGA_JOBS:-$JOBS}"
    (( workers <= 4 )) || workers=4
    (( workers >= 1 )) || workers=1
    mkdir -p "$2"
    pids=()
    for ((i=0; i<workers; ++i)); do
        "$APP/Contents/MacOS/ShiomiOtoha" "$1" "$2" "$i" "$workers" &
        pids+=("$!")
    done
    status=0
    for pid in "${pids[@]}"; do wait "$pid" || status=1; done
    (( status == 0 )) || exit "$status"
    "$APP/Contents/MacOS/ShiomiOtoha" --yoga-report "$2" "$workers"
    exit 0
fi
if [[ $# == 1 && ( "$1" == "--outfit-frames" || "$1" == "--skirt-frames" ) ]]; then
    # Each process owns its SceneKit scene on its main thread. Split by sock/shoe pair.
    status=0
    for ((i=0; i<6; i+=JOBS)); do
        pids=()
        for ((j=i; j<6 && j<i+JOBS; ++j)); do
            "$APP/Contents/MacOS/ShiomiOtoha" "$1" "$j" &
            pids+=("$!")
        done
        for pid in "${pids[@]}"; do wait "$pid" || status=1; done
    done
    exit "$status"
fi
"$APP/Contents/MacOS/ShiomiOtoha" "$@"
