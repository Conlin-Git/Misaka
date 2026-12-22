#!/bin/bash
# Build signed packages from the sibling projects, without touching their own build folders or releases.
# Each tool carries its adapter and settings file itself; scripts/hosted.sh there does the packaging.
set -euo pipefail
cd "$(dirname "$0")/.."
build="${OTOHA_BUILD_DIR:-$PWD/Build}"
mkdir -p "$build/ToolArchives"
build=$(cd "$build" && pwd)
work="$(mktemp -d "$build/ToolBuild.XXXXXX")"
trap 'rm -rf "$work"' EXIT
stage="$work/apps.noindex"
mkdir "$stage"
if (( $# == 0 )); then set -- SnipGo BarFold MarkPeak; fi
for tool in "$@"; do
    case "$tool" in SnipGo|BarFold|MarkPeak) ;; *) echo "未知工具 $tool" >&2; exit 1;; esac
    src="${OTOHA_PROJECTS:-$PWD/..}/$tool"
    mkdir "$stage/$tool"
    for part in Sources Tests Resources Package.swift scripts Vendor Tools Info.plist; do
        if [[ -e "$src/$part" ]]; then ditto "$src/$part" "$stage/$tool/$part"; fi
    done
    bash "$stage/$tool/scripts/hosted.sh" "$build/ToolArchives"
done
