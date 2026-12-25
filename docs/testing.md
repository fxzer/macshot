# MacShot 回归测试

在仓库根目录用 `bash tests/test-名称.sh` 运行对应脚本。按实际影响选取，跨模块改动取并集。脚本分别编译部分源文件，有些使用测试替身。完整应用的编译、实机交互需要另外验证。

## 发布工作流运行的测试

| 涉及的改动 | 命令 | 主要检查项 |
| --- | --- | --- |
| 图像复用、绘制、渐变 | `bash tests/test-capture-hot-paths.sh` | 1× 与 2×、sRGB 与 P3、笔迹、渐变持久化、局部性能 |
| 保存、历史、分享、OCR、滚动拼接 | `bash tests/test-capture-output.sh` | 并发保存、历史回滚与预览、脱敏原图留存、取消与超时、滚动停稳和对齐 |
| 马赛克、模糊、实色遮盖 | `bash tests/test-censor-baking.sh` | 像素固化、越界和跨屏遮盖。涉及历史时同时跑输出测试 |
| 编辑器变换与撤销 | `bash tests/test-editor-image-transform.sh` | 底图、画布、旋转角、贴图与尺寸恢复 |
| 底图与遮罩 | `bash tests/test-overlay-backdrop.sh` | 图像方向、色域、倍率、选区挖空与滚动透明度 |
| 浮层显示与输入接管 | `bash tests/test-overlay-presentation.sh` | 倒计时、占位、就绪、另存为、关闭后的事件路由 |
| 区域吸附 | `bash tests/test-region-snap.sh` | 分段、留白、细边框与窗口裁剪 |
| 文字编辑 | `bash tests/test-text-interaction.sh` | 选字、缩放、拖动、调整大小与工具栏事件优先级 |
| 窗口吸附 | `bash tests/test-window-snap.sh` | 窗口识别和悬停查询状态 |

[发布工作流](../.github/workflows/build-release.yml) 的 `Run regression tests` 步骤定义实际名单。滚动对齐用例已由输出脚本编译执行。输出脚本显式关闭可编辑打码历史，还要按任务检查开启后的行为。

## 本机专项测试

以下两个脚本会读取真实屏幕，需要图形会话和屏幕录制权限。用不含敏感信息的测试画面，权限不足时报告缺口。

| 涉及的改动 | 命令 | 主要检查项 |
| --- | --- | --- |
| 截图请求和主线程 | `bash tests/test-capture-latency.sh` | 看门狗超时、取消、替换、后台截图及主线程响应。不能据此推断端到端延迟 |
| 窗口快照内存 | `bash tests/test-window-snapshot-memory.sh` | 两种路径共抓取 8 张快照，使用 `leaks` 检查泄漏。峰值内存另测 |

## 验收记录

1. 修复前记录可复现的输入、预期和实际表现。修复后复跑原步骤，再检查相邻路径。没有覆盖的行为按需补回归用例。
2. UI 改动使用内置 Computer Use 验证实际应用。按改动检查[坐标](coordinates.md)、[焦点](focus-management.md)或工具栏明暗外观。肉眼可见的闪烁、跳动要检查动作过程，单张结束截图无法证明过程稳定。
3. 性能改动固定输入、分辨率、构建配置和起止点，区分冷启动与预热。报告样本数、前后数据、画质或内存代价。样本足够时给出 P50 和 P95。
4. 列出执行命令、结果和未覆盖项。分开报告脚本、Release 构建和实机验证。仅修改文档时检查路径、命令和内容一致性即可。
