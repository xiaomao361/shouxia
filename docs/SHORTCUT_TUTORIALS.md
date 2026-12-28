# 自动收码离线教程

在 iOS 27 上，从首页「自动收码」或「设置 → 导入设置」进入对应设置页。视频在设备本地播放，短信模板默认通过 iCloud 添加。视频只在系统主版本为 27 时显示，其他系统保留相应的文字步骤。

| 入口 | 内容 | 文件名 | 时长 |
| --- | --- | --- | --- |
| 短信自动收码 → 第 1 步旁的「视频演示」 | 从 iCloud 添加多关键词模板，分别开启「取件」和「包裹」 | `sms-keywords-ios27.mp4` | 30 秒 |
| 通知自动收码 → 添加快捷指令旁的「视频演示」 | 自定义名称，添加第一个 App，编辑同一条指令，点 App 名旁的「＋」增加来源 | `notification-apps-ios27.mp4` | 36 秒 |
| 短信自动收码 → 手动创建快捷指令 → 看完整创建演示 | 手动创建并连接文本参数 | `manual-creation-ios27.mp4` | 约 28 秒 |
| 短信自动收码 → 手动创建快捷指令 → 再添加短信条件 → 看操作演示 | 手动添加「信息包含取件」条件 | `sms-trigger-ios27.mp4` | 约 10 秒 |

两条新版操作示意动画都演示了点蓝色圆圈箭头、打开自动化、按需关闭运行前确认，以及从编辑器底部的 ⓘ 进入隐私设置，允许锁屏运行。动画中的 App 仅用于举例，取件码均为虚构数据。通知视频在约 12 秒处开始演示增加来源，在约 18 秒处转入启用条件。详见[使用帮助](app-store/SUPPORT_ZH_HANS.md)。

## 播放行为

`AutomationTutorialView.swift` 按需加载本地视频，支持暂停、定位、重播和明暗外观。进入后台或关闭播放器时暂停。每条教程在当前设置页内独立保留进度，关闭设置页或重启应用后不保证续播。播放器关闭画中画与外部播放，不修改系统音频会话。文件缺失或解码失败时可重试或返回查看文字步骤。

播放视频不会标记自动化已配置，也不会隐藏首页入口。真机验收时检查两处入口、字体放大后的布局、离线播放、切换到快捷指令后暂停、返回续播、拖动和重播。收码须另用实际短信和两个不同来源的通知验证。

## 重建新版动画

在工程根目录用 macOS、Swift 和带 libx264 的 FFmpeg 执行下列命令。脚本用 AppKit 在内存中绘制示意界面、指示圈和字幕，只读取项目图标。先写入临时目录，逐段检查后再替换主应用 `Shouxia/Resources/Tutorials/` 中对应的 MP4。手动教程沿用原视频和同名 JPG 封面，两个「视频演示」按钮使用系统播放图标。

```sh
set -eo pipefail
out="$(mktemp -d)"
swiftc -O scripts/render_shortcut_tutorials.swift -o "$out/render"
render_tutorial() {
    "$out/render" "$1" | ffmpeg -v error -f rawvideo -pix_fmt bgra -s 720x1280 -r 25 -i - \
        -an -vf "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p" \
        -colorspace bt709 -color_primaries bt709 -color_trc bt709 \
        -c:v libx264 -preset slow -crf 21 -g 100 -movflags +faststart "$out/$2.mp4"
    ffmpeg -v error -xerror -i "$out/$2.mp4" -f null -
}
render_tutorial sms sms-keywords-ios27
render_tutorial notice notification-apps-ios27
echo "$out"
```

打包后检查主应用 `Tutorials/` 目录和源文件逐字节一致，扩展和 Watch 应用不重复打包。四个文件统一为 9:16 竖屏、H.264、720 × 1280、25 fps、无音轨。私人录屏和通知原文不进入仓库。
