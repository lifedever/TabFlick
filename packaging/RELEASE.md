# TabFlick 正式版发布

从 0.32.0 起，正式版和本机安装、调试使用同一张 Developer ID Application 证书。正式版的两份 App 和两份 DMG 都提交 Apple 公证。证书或公证配置不可用时停止发布。

1. 确认钥匙串中有 Developer ID Application 证书和 notarytool 配置。团队用 `TABFLICK_TEAM_ID` 指定，公证配置用 `TABFLICK_NOTARY_PROFILE` 指定，默认配置名为 `AppStoreConnect`。
2. 运行 `python3 scripts/plugins/build-index.py --check` 和 `python3 scripts/l10n/build.py --strict`，确认插件目录签名、翻译和版本号。提交代码。
3. 运行 `./scripts/build-app.sh 0.32.0`，版本号换成要发布的版本。按架构独立编译，给 App 签名、提交公证并装订票据，再对含票据的 DMG 签名、公证、装订。检查日志中每个产物都有 `Accepted` 和 `source=Notarized Developer ID`。失败时不能使用上一次留在 build 的产物。
4. 只读挂载两个 DMG，检查应用名、架构和版本，执行 `codesign --verify --strict` 和 `xcrun stapler validate`。确认扩展 zip 与 App 中的版本一致。推送 main 和版本标签，发布双语说明、两个 DMG 和 TabFlick-Extension.zip。

本地安装用 `./scripts/build-app.sh 0.32.0 --install`，版本号取最新已发布版本。调试用 `./scripts/dev-run.sh`。这两个入口仅在本机签名，不上传 Apple。首次从自签版本迁移时，macOS 可能要求重新授权辅助功能。
