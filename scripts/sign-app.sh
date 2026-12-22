# 本地安装、调试、正式版共用同一个 Developer ID。由构建脚本 source。
TEAM_ID="${TABFLICK_TEAM_ID:-8KAH2JNPQ2}"
IDENTITIES="$(security find-identity -v -p codesigning)"
SIGN_ID="$(awk -v team="($TEAM_ID)" '/"Developer ID Application: / && index($0,team) {print $2; exit}' <<< "$IDENTITIES")"
if [ -z "$SIGN_ID" ]; then
    echo "未找到团队 ${TEAM_ID} 的 Developer ID Application 证书" >&2
    exit 1
fi

sign_app() {
    local app="$1" timestamp="--timestamp=none" info
    if [ "$2" = release ]; then timestamp="--timestamp"; fi
    codesign --force --options runtime "$timestamp" --entitlements packaging/TabFlick.entitlements --sign "$SIGN_ID" "$app"
    codesign --verify --strict "$app"
    info="$(codesign -dvv "$app" 2>&1)"
    grep -Fqx "TeamIdentifier=$TEAM_ID" <<< "$info"
    grep -q '^Authority=Developer ID Application:' <<< "$info"
    grep -q '^CodeDirectory .*runtime' <<< "$info"
}
