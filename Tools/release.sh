#!/bin/bash
# Release Shiomi Otoha: bump the version, build for release, test, package, then publish on GitHub after confirmation.
# Usage: release.sh <version> <release notes file>
# Pin the release identity. Nothing is committed for you: the script stops and
# prints the commit to make, and runs `gh release create` only after you type yes.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=Conlin-Git/Misaka
feed="https://github.com/$repo/releases/latest/download/appcast.xml"
if [[ $# -ne 2 ]]; then echo "用法：Tools/release.sh <版本号> <发版说明文件>" >&2; exit 1; fi
version=$1
notes=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
[[ -f "$notes" ]] || { echo "找不到发版说明文件：$2" >&2; exit 1; }
[[ "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]] || { echo "版本号格式不对：$version" >&2; exit 1; }
current=$(plutil -extract CFBundleShortVersionString raw Info.plist)
build=$(plutil -extract CFBundleVersion raw Info.plist)
if [[ "$version" != "$current" ]]; then
    if [[ $(printf '%s\n%s\n' "$current" "$version" | sort -V | tail -1) != "$version" ]]; then
        echo "新版本 $version 必须高于当前的 ${current}，否则已安装的用户收不到更新。" >&2; exit 1
    fi
    build=$((build+1))
    plutil -replace CFBundleShortVersionString -string "$version" Info.plist
    plutil -replace CFBundleVersion -string "$build" Info.plist
    echo "==> Info.plist：$current → ${version}，build $build"
else
    echo "==> Info.plist 已是 ${version}（build ${build}），不再改动"
fi
out="$PWD/Build/Release-$version"

echo "==> 发布构建"
export OTOHA_SIGN_IDENTITY=B64BFF4C4552F5323B04A80F26CB9406399DF8CF
OTOHA_RELEASE=1 ./Tools/build.sh
echo "==> 测试"
Tests/run.sh --tools-live "$PWD/Build/release-$version-qa"
Tests/run.sh /private/tmp/deskmate-fbx-test /private/tmp/deskmate-alt /private/tmp/deskmate-static "$PWD/Build/release-$version-qa"
echo "==> 打包"
./Tools/package.sh "$PWD/Build/ShiomiOtoha.app" "$out" "$notes"
assets=()
while IFS= read -r line; do [[ -n "$line" ]] && assets+=("$line"); done < "$out/release-assets.txt"

# The release must point at a pushed commit that contains this version.
while true; do
    sha=$(git rev-parse HEAD)
    problems=()
    [[ -z "$(git status --porcelain)" ]] || problems+=("仍有未提交的修改")
    [[ $(git show HEAD:Info.plist | plutil -extract CFBundleShortVersionString raw -o - - 2>/dev/null) == "$version" ]] || problems+=("HEAD 里的 Info.plist 不是 $version")
    [[ "$(git ls-remote origin refs/heads/main | cut -f1)" == "$sha" ]] || problems+=("HEAD（${sha}）还没推送到远端")
    (( ${#problems[@]} == 0 )) && break
    printf '  - %s\n' "${problems[@]}"
    echo "请自行提交并推送，例如："
    echo "  git add Info.plist && git commit -m \"【Chore】发布汐见音羽 $version\" && git push"
    read -r -p "完成后按回车重新检查，输入 q 退出：" answer
    [[ "$answer" == q ]] && exit 1
done

cmd=(gh release create "v$version" "${assets[@]}" --repo "$repo" --target "$sha" --title "Shiomi Otoha $version" --notes-file "$notes")
echo "==> 将要执行："
printf ' %q' "${cmd[@]}"; echo
read -r -p "输入 yes 发布，其他任意输入取消：" answer
if [[ "$answer" != yes ]]; then echo "已取消，未发布。"; exit 1; fi
"${cmd[@]}"

echo "==> 核对线上 appcast：$feed"
remote=$(mktemp "${TMPDIR:-/tmp}/otoha-appcast.XXXXXX")
trap 'rm -f "$remote"' EXIT
for attempt in 1 2 3 4 5 6; do
    if curl -fsSL "$feed" -o "$remote" && python3 - "$remote" "$out/appcast.xml" <<'PY'
import sys,xml.etree.ElementTree as X
ns='{http://www.andymatuschak.org/xml-namespaces/sparkle}'
def read(path):
    item=X.parse(path).getroot().find('channel/item')
    enclosures=[item.find('enclosure')]+item.findall(ns+'deltas/enclosure')
    fields=[('version',item.findtext(ns+'version')),('shortVersionString',item.findtext(ns+'shortVersionString'))]
    fields+=[(e.get('url'),e.get('length'),e.get(ns+'edSignature'),e.get(ns+'deltaFrom')) for e in enclosures]
    return fields
remote,local=read(sys.argv[1]),read(sys.argv[2])
for r,l in zip(remote,local): print(('一致 ' if r==l else '不一致 ')+' '.join(map(str,r)))
sys.exit(0 if remote==local else 1)
PY
    then
        echo "线上 appcast 与本地一致：版本号、length、edSignature 都已核对。"
        echo "记得确认 dSYM 已留在 ${out}。"
        exit 0
    fi
    echo "线上 appcast 还不是新版本，10 秒后重试（$attempt/6）"
    sleep 10
done
echo "线上 appcast 与本地不一致，请到 https://github.com/$repo/releases 检查。" >&2
exit 1
