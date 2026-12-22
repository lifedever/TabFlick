#!/bin/bash
# 调试包和安装版共用 bundle id、签名及 SDK，通过 Launch Services 启动。
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(git describe --tags --abbrev=0 | sed 's/^v//')"
exec ./scripts/build-app.sh "$version" --debug "$@"
