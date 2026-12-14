#!/bin/bash
# Creates a long-lived self-signed code signing certificate in the login keychain, for OTOHA_SIGN_IDENTITY.
# Usage: make-signing-cert.sh ["Misaka Self Signed"]
# The default keeps the name of the certificate releases are already signed with: a new one would cost users their permissions.
# A fixed certificate keeps the app's code identity the same across versions, so macOS privacy grants (Calendar) survive updates.
# It does not replace Developer ID: Gatekeeper still treats the app as from an unidentified developer.
# Back up the exported .p12 this prints: a new certificate is a new identity, and privacy grants would have to be given again.
set -euo pipefail
name="${1:-Misaka Self Signed}"
keychain="$HOME/Library/Keychains/login.keychain-db"
openssl=/usr/bin/openssl   # LibreSSL: its .p12 files import into the keychain without extra flags.
if security find-certificate -c "$name" "$keychain" >/dev/null 2>&1; then
    echo "登录钥匙串里已有证书「$name」，不再重复创建。" >&2
    security find-identity -p codesigning "$keychain" | grep -F "\"$name\"" || true
    exit 0
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/otoha-cert.XXXXXX")
trap 'rm -rf "$work"' EXIT
cat > "$work/cert.cnf" <<EOF
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = $name
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF
# Twenty years: signatures carry no timestamp, so the certificate must outlive every release signed with it.
"$openssl" req -x509 -newkey rsa:2048 -sha256 -days 7300 -nodes -config "$work/cert.cnf" \
    -keyout "$work/key.pem" -out "$work/cert.pem"
pass=$(uuidgen)
"$openssl" pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$name" -out "$work/cert.p12" -passout "pass:$pass"
# -T lets codesign use the key without asking each time.
security import "$work/cert.p12" -k "$keychain" -f pkcs12 -P "$pass" -T /usr/bin/codesign -T /usr/bin/security
# Check that codesign can sign with it.
cp /usr/bin/true "$work/probe"
if codesign --force --sign "$name" "$work/probe" 2>"$work/sign.log"; then
    echo "已创建代码签名证书「$name」。构建时使用：OTOHA_SIGN_IDENTITY=\"$name\" ./Tools/build.sh"
    codesign -d -r- "$work/probe" 2>/dev/null | sed -n 's/^designated => /固定的代码身份：/p'
else
    cat "$work/sign.log" >&2
    echo "证书已导入，但 codesign 暂时不能用它签名。请在「钥匙串访问」里打开证书「$name」，把「信任 → 代码签名」设为「始终信任」后重试。" >&2
fi
echo "请备份证书和私钥：在「钥匙串访问」里右键证书「$name」→ 导出为 .p12，存到安全的位置。"
