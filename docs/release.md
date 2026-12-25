# MacShot 构建与发布

## 本机验证

本机安装或更新只能在仓库根目录运行 `./build.sh`。脚本默认构建 Release，会停止旧版、构建、自签名并保留 entitlements，安装到 `/Applications/MacShot.app`，清理多余的 LaunchServices 注册后启动。不要手工拷贝应用或用其他构建目录安装。

仅验证编译时，在仓库根目录直接运行以下命令。用进程退出码判断结果，保留错误上下文。不得安装或启动这份验证产物。

```bash
xcodebuild -project macshot.xcodeproj -scheme macshot -configuration Release \
  -derivedDataPath /Users/fxj/m/macshot/DerivedData \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

## 发布前

1. 核对目标提交、版本与[更新日志](../CHANGELOG.md)。标签用 `vX.Y.Z` 或 `vX.Y.Z-beta.N`，日志标题形如 `## [X.Y.Z] - YYYY-MM-DD`，包含相应的预发布后缀。工作流据此提取说明。
2. 跑[相关回归测试](testing.md)，通过 Release 编译验证。Debug 成功不能替代 Release 验证。
3. 发布操作按用户授权范围执行。确认远端目标提交和标签，单独推送本次版本标签，避免连带发布其他本地标签。

## 触发方式

| 触发事件 | [工作流](../.github/workflows/build-release.yml)的结果 |
| --- | --- |
| 推送到 `dev` | 更新滚动预发布 `dev-latest` |
| 推送正式版标签 | 生成该版本 GitHub Release |
| 推送带 `-beta.N` 的标签 | 标记为预发布 |
| 手动触发 | 指定远端已有标签时按该标签发布，留空时按所选分支生成滚动预发布 |

标签已存在且自动触发失败时，先检查运行记录。需要补发且已获授权时，用实际标签替换下面的示例。不要反复删除和重建标签。工作流会尝试删除并重建同名 Release，重跑前先核对现有附件。

```bash
rtk gh workflow run build-release.yml --ref main -f tag=vX.Y.Z-beta.N
```

CI 会覆盖工程中的 `MARKETING_VERSION` 和构建号，产物为未经签名和公证的 `MacShot-版本.zip`。发布后核对目标提交、工作流结果、版本说明、预发布标记和 ZIP 附件。
