#!/bin/bash
# Package a built application and write the signed appcast for the selected release.
# Usage: package.sh [app] [output folder] <release notes file, or the notes as text>
# A delta from the previous release (the newest Build/Release-*/ShiomiOtoha-*.zip, or a Misaka-*.zip from before the rename, older than this version) is added when one exists;
# OTOHA_DELTA_FROM=<zip> picks another base, OTOHA_DELTA_FROM= (empty) turns deltas off.
# The files to upload are listed one per line in <output folder>/release-assets.txt.
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:-$PWD/Build/ShiomiOtoha.app}"
out="${2:-$PWD/Build/Release}"
notes_arg="${3:-}"
if [[ -f "$notes_arg" ]]; then notes=$(cat "$notes_arg"); else notes="$notes_arg"; fi
if [[ -z "${notes//[[:space:]]/}" ]]; then
    echo "缺少发版说明：package.sh <app> <输出目录> <说明文件或文字>" >&2
    exit 1
fi
# Sparkle's sign_update: $SPARKLE_SIGN_UPDATE, then PATH, then the fixed tools folder.
signer="${SPARKLE_SIGN_UPDATE:-}"
if [[ -z "$signer" ]]; then
    for candidate in "$(command -v sign_update || true)" "$HOME/Library/Developer/Sparkle/bin/sign_update"; do
        if [[ -n "$candidate" && -x "$candidate" ]]; then signer="$candidate"; break; fi
    done
fi
if [[ -z "$signer" || ! -x "$signer" ]]; then
    echo "找不到 Sparkle 的 sign_update。请把 Sparkle 2.7.1 发布包（https://github.com/sparkle-project/Sparkle/releases/tag/2.7.1）里的 bin 目录放到 ~/Library/Developer/Sparkle/bin，或用 SPARKLE_SIGN_UPDATE 指定路径。" >&2
    exit 1
fi
# BinaryDelta: $SPARKLE_BINARY_DELTA, then next to sign_update, then PATH.
delta_tool="${SPARKLE_BINARY_DELTA:-}"
if [[ -z "$delta_tool" ]]; then
    for candidate in "$(dirname "$signer")/BinaryDelta" "$(command -v BinaryDelta || true)"; do
        if [[ -n "$candidate" && -x "$candidate" ]]; then delta_tool="$candidate"; break; fi
    done
fi
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
build=$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
codesign --verify --deep --strict '-R=identifier "local.misaka.desktop-pet" and certificate leaf = H"B64BFF4C4552F5323B04A80F26CB9406399DF8CF"' "$app"
for key in CFBundleIdentifier CFBundleVersion CFBundleShortVersionString SUPublicEDKey SUFeedURL; do
    [[ "$(plutil -extract "$key" raw "$app/Contents/Info.plist")" == "$(plutil -extract "$key" raw Info.plist)" ]] || exit 1
done
[[ "$("$(dirname "$signer")/generate_keys" --account Conlin-DeskMate -p)" == "$(plutil -extract SUPublicEDKey raw Info.plist)" ]] || exit 1
name="ShiomiOtoha-${version}.zip"
base="${OTOHA_ASSET_BASE:-https://github.com/Conlin-Git/Misaka/releases/download/v$version}"
mkdir -p "$out"
ditto -c -k --sequesterRsrc --keepParent "$app" "$out/$name"
sig=$("$signer" --account Conlin-DeskMate -p "$out/$name")
"$signer" --account Conlin-DeskMate --verify "$out/$name" "$sig"
printf '%s\n' "$out/$name" "$out/appcast.xml" > "$out/release-assets.txt"

# Delta from the previous release.
if [[ -n "${OTOHA_DELTA_FROM+set}" ]]; then
    previous="$OTOHA_DELTA_FROM"
else
    previous=""
    for zip in "$PWD"/Build/Release-*/ShiomiOtoha-*.zip "$PWD"/Build/Release-*/Misaka-*.zip; do
        [[ -f "$zip" ]] || continue
        v=$(basename "$zip" .zip); v=${v#*-}
        [[ "$v" != "$version" && $(printf '%s\n%s\n' "$v" "$version" | sort -V | head -1) == "$v" ]] || continue
        if [[ -z "$previous" ]]; then previous="$zip"; continue; fi
        p=$(basename "$previous" .zip); p=${p#*-}
        [[ $(printf '%s\n%s\n' "$p" "$v" | sort -V | tail -1) == "$v" ]] && previous="$zip"
    done
fi
# Paths, permissions, symlink targets and file contents of a bundle, as one hash.
tree_digest() {
    (cd "$1" && { find . -print0 | sort -z | xargs -0 stat -f '%N %Lp %HT %Y'
                  find . -type f -print0 | sort -z | xargs -0 shasum -a 256; } | shasum -a 256)
}
delta="" delta_sig="" old_build="" old_version="" sparkle_size="" sparkle_locales=""
if [[ -z "$previous" ]]; then
    echo "没有上一个版本的完整包，只出完整包。"
elif [[ -z "$delta_tool" ]]; then
    echo "找不到 Sparkle 的 BinaryDelta，只出完整包。" >&2
else
    work=$(mktemp -d "${TMPDIR:-/tmp}/otoha-delta.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    # Both sides come from the archives, exactly as users install them.
    ditto -x -k "$previous" "$work/old"
    ditto -x -k "$out/$name" "$work/new"
    # Releases before the rename hold Misaka.app; take the one app bundle in the archive.
    old_app=$(find "$work/old" -maxdepth 1 -name '*.app' -print -quit)
    new_app=$(find "$work/new" -maxdepth 1 -name '*.app' -print -quit)
    old_build=$(plutil -extract CFBundleVersion raw "$old_app/Contents/Info.plist")
    old_version=$(plutil -extract CFBundleShortVersionString raw "$old_app/Contents/Info.plist")
    delta="ShiomiOtoha-${version}-from-${old_version}.delta"
    rm -f "$out/$delta"
    "$delta_tool" create "$old_app" "$new_app" "$out/$delta"
    # Prove the delta rebuilds the new app from the old one before publishing it.
    "$delta_tool" apply "$old_app" "$work/applied.app" "$out/$delta"
    [[ $(tree_digest "$new_app") == $(tree_digest "$work/applied.app") ]] || { echo "增量包还原出的 app 与新版本不一致" >&2; exit 1; }
    codesign --verify --deep --strict "$work/applied.app"
    delta_sig=$("$signer" --account Conlin-DeskMate -p "$out/$delta")
    "$signer" --account Conlin-DeskMate --verify "$out/$delta" "$delta_sig"
    # Sparkle skips the delta when the installed Sparkle framework differs from the one it was made against.
    sparkle="$old_app/Contents/Frameworks/Sparkle.framework"
    sparkle_size=$(stat -f %z "$sparkle/Versions/Current/Sparkle")
    sparkle_locales=$(cd "$sparkle/Versions/Current/Resources" && ls -d *.lproj 2>/dev/null | sed 's/\.lproj$//' | grep -vx -e en -e Base | head -7 | paste -sd, - || true)
    echo "增量包 ${delta}：$(stat -f %z "$out/$delta") 字节（完整包 $(stat -f %z "$out/$name") 字节），从 ${old_version}（build ${old_build}）升级"
    echo "$out/$delta" >> "$out/release-assets.txt"
fi

python3 - "$out" "$name" "$base" "$build" "$version" "$sig" "$notes" "$delta" "$delta_sig" "$old_build" "$sparkle_size" "$sparkle_locales" <<'PY'
import sys,pathlib,xml.etree.ElementTree as X
out,name,base,build,version,signature,notes,delta,delta_sig,old_build,sparkle_size,sparkle_locales=sys.argv[1:]
out=pathlib.Path(out)
ns='http://www.andymatuschak.org/xml-namespaces/sparkle'
X.register_namespace('sparkle',ns)
rss=X.Element('rss',version='2.0');channel=X.SubElement(rss,'channel')
X.SubElement(channel,'title').text='Shiomi Otoha';item=X.SubElement(channel,'item')
X.SubElement(item,'title').text='Shiomi Otoha '+version
X.SubElement(item,'description',{'{'+ns+'}format':'plain-text'}).text=notes.strip()
for key,value in [('version',build),('shortVersionString',version),('minimumSystemVersion','13.0')]:
    X.SubElement(item,'{'+ns+'}'+key).text=value
X.SubElement(item,'enclosure',{'url':base+'/'+name,'type':'application/octet-stream','length':str((out/name).stat().st_size),'{'+ns+'}edSignature':signature})
if delta:
    attributes={'url':base+'/'+delta,'{'+ns+'}deltaFrom':old_build,'length':str((out/delta).stat().st_size),
                'type':'application/octet-stream','{'+ns+'}edSignature':delta_sig}
    if sparkle_size: attributes['{'+ns+'}deltaFromSparkleExecutableSize']=sparkle_size
    if sparkle_locales: attributes['{'+ns+'}deltaFromSparkleLocales']=sparkle_locales
    X.SubElement(X.SubElement(item,'{'+ns+'}deltas'),'enclosure',attributes)
X.indent(rss)
X.ElementTree(rss).write(out/'appcast.xml',encoding='utf-8',xml_declaration=True)
PY
