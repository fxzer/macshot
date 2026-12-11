# macshot

<p align="center">
  <img src="assets/logo.svg" alt="macshot logo" width="180"/>
</p>

<p align="center">
  <b>简洁、极速的原生 macOS 截图与标注工具</b><br/>
  纯 Swift + AppKit + Metal 构建 · 无 Electron · 无冗余功能
</p>

<p align="center">
  <b>简体中文</b> · <a href="README_EN.md">English</a>
</p>

<p align="center">
  <a href="https://github.com/fxzer/macshot/releases/latest">下载最新版</a> ·
  <a href="https://github.com/fxzer/macshot/blob/main/CHANGELOG.md">更新日志</a> ·
  <a href="https://github.com/fxzer/macshot/blob/main/PRIVACY.md">隐私政策</a>
</p>

> 本仓库 Fork 自 [sw33tLie/macshot](https://github.com/sw33tLie/macshot) 并持续深度迭代。我们剥离了录屏、内置翻译与多语冗余，将全部精力聚焦于**「截得准、标得顺、美化高级、画质无损、响应极快」**的纯截图体验。

<p align="center">
  <img src="assets/preview.png" alt="macshot 预览" width="700"/>
</p>
<p align="center">
  <img src="assets/setting.png" alt="macshot 设置" width="700"/>
</p>

---

## 基于上游的核心演进

### 1. Metal OKLab 美化引擎：广色域、零断层、像素级锐利
- **手写 Metal OKLab 着色器**：在 Display P3 → OKLab 感知均匀空间内以 5 光斑高斯场 + 双八度域扭曲渲染背景，叠加 IGN 三角抖动与微颗粒滑块（`0–35`），消除跨色相灰暗断层（8-bit 最大同色阶梯由 `38 px` 降至 `5 px`）。
- **30 套外沿锚定预设**：光斑布局避开画布中心以防被截图遮挡；首排专设 6 款「清淡浅彩边界」预设，为纯白文档与信息流提供克制的视觉分割框。
- **物理悬浮质感**：窗口与圆角模式升级为「接触阴影 + 广域环境阴影」双层渲染，并按背景明暗自适应 `0.5 / 1.0 pt` 玻璃高光描边。
- **设备像素对齐（Pixel-Snapping）**：实时预览与最终导出统一对齐设备整数像素，杜绝亚像素重采样造成的文字发糊。

### 2. Snipaste 级交互巧思：选区与标注一气呵成
- **Option 键局部区域识别**：框选阶段按住 `Option` 即时切换为区域检测，自动识别多色封面、媒体大图、`1 px` 细边框卡片以及带标题分隔线的分段面板，点按即精准选中。
- **无打扰原态截屏**：对齐系统原生 `Cmd+Shift+4` 时序，捕获前不弹窗、不抢焦点，完整保留目标应用的 Hover 悬停态、下拉菜单与系统弹窗。
- **比例锁定与整数吸附**：数字键 `0`–`9` 一键锁定预设或自定义比例（支持小数），`R` 键即时反转比例；支持独立宽高输入与 `50 / 100 px` 整数倍吸附。
- **零摩擦标注流**：框选后移入选区直接拖拽定位；滚轮实时调节选中标注尺寸（`Cmd+滚轮` 缩放画布）；右键唤出快捷色盘；智能文本框 6 手柄控宽与等比缩放，全程不裁字、不跳动；编辑器裁剪框默认覆全图，保存或复制时自动应用。

### 3. 重叠像素级滚动截图：少重复、不卡顿、超长图低内存
- **重叠像素对齐拼接**：以 Vision 位移作候选、真实像素重叠为裁决，优先从重叠区中段无缝拼接原始像素，显著减少固定页眉、页脚与悬浮按钮反复入图。
- **分轨预览与超长图控制**：抓帧与预览解耦至独立队列；停稳检测采用 `8×8` 原生像素分块哈希（5K 比对 `3.22 → 0.13 ms`）；超出 128 MiB 预算自动转存无损 LZ4 临时像素块，收尾时一次零重采样拼接。

### 4. 系统级无缝工作流与无损输出
- **历史面板「回车即粘贴」与一键编辑**：`Cmd+Shift+H` 呼出历史面板，方向键切换、`Enter` 原子拷贝并自动粘贴到前台光标处；悬停卡片右上角可直接进入独立编辑器。
- **Finder 原生右键服务**：内置系统级 `NSServices`，在 Finder 右键任意图片即可「在 MacShot 编辑器中打开」进行标注。
- **143× 提速中英文 OCR + 静默 OCR**：限定 `[简体中文, 繁体中文, 英文]` 模型，4800×2800 大图冷启动从 `66.2 s` 缩至 `0.46 s`；新增静默 OCR（识别即复制，不弹结果窗）。
- **全链路真 Retina DPI & Raycast 友好**：保存、复制、上传与历史重载统一写入捕获倍率 DPI（2× → `144 dpi`），粘贴到笔记/聊天软件不再发糊；剪贴板仅写无损 PNG，完美兼容 Raycast 缩略图与 Electron/Web 客户端。

### 5. 做减法与实测级性能打磨
- **专注纯截图**：彻底移除录屏（精简 17 个文件、4,660+ 行代码）与内置翻译，仅保留中英文界面，权限更克制（无需麦克风/摄像头权限）。
- **关键热路径实测收益**：
  - 底图与暗化遮罩交由 Core Animation 合成 + 后台并行预取：1080p 主屏首帧 P50 `33.3 → 21.2 ms`；
  - 无标注全图输出零拷贝复用原生帧：1080p `1.96 → 0.019 ms`；
  - 历史记录后台预生成缩略图 + 字节预算管控：冷读 12 张 5K 预览中位数 `723.6 → 53.9 ms`（约 13.4×）。

---

## 安装

前往 [Releases](https://github.com/fxzer/macshot/releases) 下载最新 `.zip`，解压后将 `MacShot.app` 拖入 `/Applications`。

> 未经 Apple 公证的构建首次打开时，请在 Finder 中右键点击 `MacShot.app` 选择「打开」。

## 快速开始

1. 启动后应用常驻顶部菜单栏
2. 按 `Cmd+Shift+X` 开始区域截图（按住 `Option` 切换局部区域识别，`Tab` 切换窗口吸附，`F` 截取全屏）
3. 使用工具栏标注，按 `Cmd+C` 复制或 `Enter` 执行默认保存/复制动作
4. 按 `Esc` 取消

## Raycast / Alfred / URL Scheme

macshot 注册了 `macshot://` URL Scheme，可直接接入 **Raycast Quicklinks**、**Alfred** 或 **快捷指令**：

- `macshot://capture-area` — 截取区域
- `macshot://capture-fullscreen` — 截取全屏
- `macshot://quick-capture` — 快速截图
- `macshot://ocr` — OCR 文字识别
- `macshot://scroll-capture` — 滚动截图
- `macshot://history` — 打开历史记录面板
- `macshot://settings` — 打开偏好设置
- `macshot://open?file=/absolute/path/to/image.png` — 在编辑器中打开指定图片

---

<details>
<summary><b>完整功能一览</b></summary>

### 截图模式
- **区域 / 全屏 / 延迟截图**：支持 3/5/10/30 秒倒计时、记住上次选区、跨多显示器按需拼接
- **窗口吸附 & 局部区域识别**：`Tab` 切换窗口吸附，`Option` 识别网页卡片、封面图与嵌套面板
- **滚动截图**：手动 / 自动纵向滚动，支持实时预览与高度上限控制
- **快速截图 & 快速 OCR**：`Cmd+Shift+S` 即时保存/复制；`Cmd+Shift+T` 即时识别文字；菜单栏支持静默 OCR

### 标注与编辑
- **基础标注**：5 种箭头（右键加锚点绘曲线）、矩形/椭圆（描边/填充/圆角/随机渐变）、自由画笔（压感与平滑）、智能荧光笔（OCR 吸附文字行）、编号标记、印章与分类 Emoji 面板
- **打码与脱敏**：像素化、高斯模糊、实心填充、智能擦除；支持 PII / 人脸 / 仅文字自动打码（历史默认仅保留成品）
- **实用工具**：像素测量尺（`1`/`2` 自动测距）、2× 指向放大镜、取色器（捕获态按 `C` 复制、`Shift` 切换 HEX/RGB）、二维码与条形码识别、吸附对齐线
- **独立编辑器**：支持追加多张截图拼合、裁剪、水平/垂直翻转、0.1×–8× 平滑缩放、非破坏性图像调色预设、反色与 Apple Vision 背景移除（macOS 14+）

### 输出与图床
- **格式**：PNG、JPEG、HEIC、WebP（可选质量、1× Retina 缩小、sRGB 色彩配置、自定义文件名模板）
- **图床上传**：Google Drive、S3 兼容存储（R2 / AWS / MinIO / B2 等）、CloudFlare ImgBed、imgbb（支持上传前确认）
- **桌面联动**：贴图置顶（Pin）、自动消失浮动缩略图、可编辑标注的截图历史（支持拖拽与 Quick Look）

</details>

<details>
<summary><b>常用快捷键</b></summary>

**全局热键**（可在偏好设置中自定义）

| 快捷键 | 操作 |
| :--- | :--- |
| `Cmd+Shift+X` | 区域截图 |
| `Cmd+Shift+F` | 全屏截图 |
| `Cmd+Shift+S` | 快速截图 |
| `Cmd+Shift+T` | OCR 文字识别 |
| `Cmd+Shift+H` | 显示历史记录面板 |

**截图与标注**

| 快捷键 | 操作 |
| :--- | :--- |
| `Tab` / `Option`（按住） | 切换窗口吸附 / 局部区域识别 |
| `F` | 吸附模式下截取全屏 |
| `0`–`9` / `R` | 锁定选区比例（0=自由）/ 反转比例 |
| `C` / `Shift` | 捕获阶段取色复制 / 切换 HEX & RGB |
| `滚轮` / `Cmd+滚轮` | 调节选中标注大小 / 缩放画布 |
| `Space`（绘制中） | 拖动当前形状位置而不改变尺寸 |
| `Enter` / `Cmd+C` / `Cmd+S` | 确认默认动作 / 复制 / 保存 |
| `Cmd+Z` / `Cmd+Shift+Z` | 撤销 / 重做 |
| `a` `l` `p` `m` `r` `o` `t` `n` `b` `i` `g` `s` `e` | 箭头 / 直线 / 画笔 / 标记 / 矩形 / 椭圆 / 文字 / 编号 / 打码 / 取色 / 印章 / 选择 / 在编辑器中打开 |

</details>

---

## 权限与系统要求

- **系统要求**：macOS 13.0 (Ventura) 或更高版本
- **必需权限**：**屏幕录制**（首次截图时系统自动提示）
- **可选权限**：**辅助功能**（仅用于历史面板回车自动粘贴到前台应用）

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=fxzer/macshot&type=Date)](https://star-history.com/#fxzer/macshot&Date)

## 致谢与许可证

本项目基于 [sw33tLie/macshot](https://github.com/sw33tLie/macshot) 二次开发，遵循 [GPLv3](LICENSE) 开源协议。
