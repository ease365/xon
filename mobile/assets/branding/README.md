# Xon App 图标

`xon-voice-avatar-v1.png` 用于 0.4.15+68 的全屏语音中心和最小化语音条：黑色圆底、白色 Xn 与五段声纹。用户要求接入模拟器查看效果，使用内置 image_gen 参考黑色 Xn 图标生成；原始设计与提示词在本机 `ui-gallery/designs/xon-voice-avatar-2026-10-31/`。这是独立的语音头像，不替换桌面图标。

`xon-icon-ink-v2.png` 是用户于 2026-10-31 选定用于小尺寸图标的黑色 Xn 连字设计（1254 × 1254），使用内置 image_gen 基于原金属版编辑生成。近纯黑主体、少量深灰折面、白色背景，减少缩小后银色高光造成的笔画缺失感。0.4.14+67 的桌面图标和欢迎页共用此图；工程资源仅做缩放和平台安全留白，不重新绘制标志。

此前的浅色金属折带原图（1254 × 1254）保存在本机设计归档 `ui-gallery/designs/xon-icon-2026-10-31/axon-icon-light-v1.png`，也可从 Git 历史中的 `xon-icon-light.png` 取回。

原始设计预览及提示词保存在同一归档，黑色版在其 `ink-v2/` 子目录。源码中的 `xon-icon-ink-v2.png` 可用于重新生成各平台桌面图标。欢迎页限制解码宽度以控制小图显示时的内存占用。

在独立 Python 环境安装 `Pillow==11.3.0` 后，从项目根运行：

```sh
python3 scripts/generate-app-icons.py
```

- Android 24–25：5 个密度的 `mipmap-*/ic_launcher.png`。
- Android 26+：`mipmap-anydpi-v26/ic_launcher.xml` 使用白底及 108dp 前景层；黑色原图放在居中的 84dp 区域，标志位于中央 66dp 安全区内。不在图片上预先裁圆角，交给系统遮罩。
- iOS 预留工程：按既有 `AppIcon.appiconset/Contents.json` 生成所有尺寸，RGB 不透明 PNG；仅生成资源，不代表已进行 iOS 构建或设备验证。

Android 自适应图标尺寸与资源规则参见 [官方文档](https://developer.android.com/develop/ui/compose/system/icon_design_adaptive)。
