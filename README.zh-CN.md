# LRExportHEIC

[English](README.md) · [简体中文](README.zh-CN.md)

_（派生自 [milch/LRExportHEIC](https://github.com/milch/LRExportHEIC)。）_

这是一个让 Lightroom Classic 能够导出 HEIC / HEIF 文件的插件。

![导出窗口示例](docs/assets/export-window.zh-CN.png)

### 为什么选择 HEIC/HEIF，而不是 JPEG？

HEIC（高效率图像容器，High-Efficiency Image Container）是一种基于 HEIF
和 HEVC 编解码器的现代图像格式，能以更小的文件保留更高的图像质量。Apple
于 2017 年将其引入并设为 iPhone 的默认图像格式；如今，各大平台以及 Sony
A7 IV、Canon R5 等较新的相机都已支持这种格式。

HEIC/HEIF 主要有两项优势：

- 更高效的压缩算法：在感知质量相同的情况下，文件通常可缩小约 50%[^1]；
  或者在文件大小相同时获得更高的图像质量[^2]。
- 支持 10 位编码，相比 8 位 JPEG 可容纳更宽的动态范围，也为后续编辑提供
  更大的调整空间。

## 安装

- 从[最新版本](https://github.com/YoungCatChen/LRExportHEIC/releases/latest)
  下载 ZIP 文件。
  - 也可以从 [Adobe Exchange](https://exchange.adobe.com/apps/cc/108244/export-heic-heif)
    下载。
- 解压后会得到 `ExportHEIC.lrplugin` 文件。请将它放在不会被误删的位置。
- 打开 Lightroom Classic，从“文件”菜单进入“增效工具管理器”。
- 点击“添加”，选择刚才保存的插件，并确认插件已启用。

## 使用方法

- 选好照片，像平时一样导出（比如右键选“导出”）。
- 在导出窗口最上面，把“导出到”改成“导出 HEIC”。
- 这时“文件设置”面板会消失，底部多出一个“HEIC 设置”面板。在这里选质量
  或者文件大小上限，再选位深和色彩空间。
- HDR 照片可以勾上“HDR 输出”。可以存成带 HDR 增益图的 SDR 图（推荐），
  也可以只存 HDR 图。

![图像质量设置示例](docs/assets/by-quality.zh-CN.png)

![文件大小设置示例](docs/assets/by-filesize.zh-CN.png)

- 点“导出”，就会在你选的位置得到 `.heic` 文件。

需要注意的几点：

- 窗口里的文件名示例会以 `.tif` 结尾，这是正常的：Lightroom 先渲染一份
  TIFF，插件再把它转成 HEIC，最后得到的文件是 `.heic`。
- “导出位置”“文件命名”“现有文件”和“添加到此目录”（包括堆叠）都照常
  工作，作用在 `.heic` 文件上。
- 元数据也会带过去：按你在“元数据”里的设置，Lightroom 会写进去的 EXIF、
  XMP 和 IPTC 都会保留在 HEIC 文件里。
- 不要同时插入“导出 HEIC”后期处理动作，否则 Lightroom 会把“导出”按钮
  变灰，去掉它就好了。

从 v2.2 或更早版本升级？后期处理动作还能继续用在导出到“硬盘”的预设里，
不过这样导出的文件虽然是 HEIC 内容，扩展名还是 Lightroom 给的（一般是
`.jpg`）。如果旧预设既把“导出到”设成了“导出 HEIC”，又插了后期处理动作，
把后期处理动作去掉就行。

## 兼容性

仅支持 macOS；兼容 Apple M1–M5 芯片和 Intel 芯片。

由于命令行组件使用 macOS API 创建 HEIC/HEIF 文件，因此仅支持 macOS。
理论上没有什么会阻碍 SDR 导出在更早的系统版本上运行，但目前仅在 macOS
Monterey（版本 12 及以上）上进行过测试。HDR HEIC 导出需要 macOS 15 或更高
版本。本插件无法在 Windows 上运行。

本插件已在 Lightroom Classic 11 及更高版本上测试通过。

## 开发

请参阅 [`DEVELOP.md`](DEVELOP.md)。

[^1]: JPEG 与 HEIC 对比：哪一种更好？
https://cloudinary.com/guides/image-formats/jpeg-vs-heic

[^2]: JPEG、JPEG 2000、JPEG XR 与 HEIF 对比。
https://commons.wikimedia.org/wiki/File:Comparison_between_JPEG,_JPEG_2000,_JPEG_XR_and_HEIF.png
