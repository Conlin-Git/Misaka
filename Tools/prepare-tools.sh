#!/bin/bash
# Build signed first-use archives from the sibling projects without touching release outputs.
set -euo pipefail
cd "$(dirname "$0")/.."
build="${OTOHA_BUILD_DIR:-$PWD/Build}"
mkdir -p "$build"
stage="$(mktemp -d "$build/ToolBuild.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/archives"
patches="$PWD/Tools/Hosted"
if (( $# == 0 )); then set -- SnipGo BarFold MarkPeak; fi
for tool in "$@"; do
    case "$tool" in SnipGo|BarFold|MarkPeak) ;; *) echo "未知工具 $tool" >&2; exit 1;; esac
    src="${OTOHA_PROJECTS:-$PWD/..}/$tool"
    work="$stage/$tool"
    mkdir "$work"
    for part in Sources Tests Resources Package.swift scripts Vendor Tools Info.plist; do
        if [[ -e "$src/$part" ]]; then ditto "$src/$part" "$work/$part"; fi
    done
    (
        cd "$work"
        # Apply only to the disposable source copy, never to the standalone repositories.
        /usr/bin/patch -p1 -F 0 -f < "$patches/$tool.patch"
        target=Sources
        if [[ -d "Sources/$tool" ]]; then target="Sources/$tool"; fi
        cp "$patches/OtohaSettings.swift" "$target/"
        source scripts/release.conf
        "${build_command[@]}"
        codesign --verify --strict --deep "-R=identifier \"$bundle_id\" and certificate leaf = H\"$identity\"" "$app"
        [[ "$(plutil -extract OtohaHostProtocol raw "$app/Contents/Info.plist")" == 2 ]]
        if [[ "$tool" == BarFold ]]; then
            [[ "$(plutil -extract OtohaNativeStatusItem raw "$app/Contents/Info.plist")" == true ]]
        fi
        version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
        ditto -c -k --keepParent "$app" "$stage/archives/$tool-$version.zip"
    )
done
mkdir -p "$build/ToolArchives"
for archive in "$stage/archives/"*.zip; do
    mv -f "$archive" "$build/ToolArchives/"
done
