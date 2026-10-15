LAYRUNE / 正式矢量品牌资产 / 2026-10-15

名称：Layrune。读音建议 LAY-roon。
英文说明：Design in order. Ready to build.
中文说明：设计归位，开发就绪。

形态
折叠的 L 由左侧立面和底面组成，右上独立页代表独立设计分区。
三块均为可编辑曲线路径。斜缝加宽，避免小尺寸粘连；不是生成图的切片。
标志以 256×256 viewBox 为源。每个平台使用同一组路径。

颜色
主色 #6558E8；辅助色 #A3A1F7；墨色 #242137；纸色 #FAF9F6。
macOS 图标底色 #F4F2FF、边线 #DDD8F4。
16/24/32 px 位图与 SwiftUI Mark 的辅助色为 #8278DE，增强可辨识度。
favicon 使用主色单色。不要使用浅辅助色呈现正文、按钮文字或重要状态。
单色标志用于低分辨率、蚀刻和印刷；深色背景使用反白版。

文件与接入
svg/layrune-mark.svg                  透明彩色主标
svg/layrune-mark-mono.svg             透明墨色单色标
svg/layrune-mark-reverse.svg          透明白色反白标
svg/layrune-mark-small.svg            小尺寸加深辅助色主标
svg/layrune-favicon.svg               透明单色 favicon
svg/layrune-lockup.svg                主标 + 字标（字形已转轮廓，跨设备一致）
svg/layrune-lockup-mono.svg           单色横向组合
svg/layrune-lockup-reverse.svg        反白横向组合
svg/layrune-lockup-editable.svg       文字可编辑横向组合，需要本机字型
svg/layrune-app-icon.svg              macOS 图标母版
png/                                16/24/32/64/128/256/512/1024 px，透明 PNG
Layrune.iconset/                     macOS 标准 1×/2× 图标集
Layrune.icns                        安装包用图标
LayruneBrandMark.swift               原生 SwiftUI View（可复制至项目）
layrune-geometry.json                规范化坐标、路径、颜色
proofs/brand-board.png               主标、图标、单色及小尺寸校样
proofs/lockup-svg-render.png          对实际 SVG 的 macOS 渲染校验

横向组合建议最小宽度 160 px；空间不足时只显示主标。
主标周围留白至少为源坐标 28（图形高度约 12%）；不拉伸、不描额外外框。
macOS 图标包含标准透明外留白，网页按钮只用 mark，不嵌套完整 app icon。

字体
字标采用本机 macOS 字体 Avenir Next Demi Bold（PostScript: AvenirNext-DemiBold）。
来源为 macOS 随附字体，通过 NSFont/CoreText 本机渲染与转轮廓。
不分发字体文件；editable SVG 供本机编辑，正式发布优先使用 outlined SVG。
本资产交付不等同于独立商标检索、名称清权或额外字体许可审查。

重新生成（在本目录执行）
swift -module-cache-path /private/tmp/layrune-module-cache build-brand.swift .
swift -module-cache-path /private/tmp/layrune-module-cache render-svg.swift svg/layrune-lockup.svg proofs/lockup-svg-render.png
python3 build-manifest.py

build-brand.swift 是路径唯一源，生成 SVG、PNG、ICNS、SwiftUI 和 JSON。
如果调整几何，修改该脚本后重新生成，避免各端分叉。
过程没有修改 Figma 文件、用户项目数据、现有 App 或官网目录。
