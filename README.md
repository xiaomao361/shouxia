# 收下 · Shouxia

收下是一款在本机整理取件码的 iOS 应用。它从短信、App 通知、粘贴的文字和截图中提取取件码与地点，提供大字查看、取件完成和代取信息交接。1.3.5 起可在已配对的 Apple Watch 上查看待取和标记已取。

[App Store](https://apps.apple.com/cn/app/id6795735956) · [产品主页](https://xiaomao361.github.io/shouxia/) · [使用帮助](docs/app-store/SUPPORT_ZH_HANS.md) · [隐私政策](https://xiaomao361.github.io/shouxia/privacy/)

## 功能

- **导入取件信息**：主动粘贴文字、一次识别最多 5 张截图，或从其他应用的系统分享菜单导入。
- **自动收码**。按系统版本配置短信快捷指令。iOS 27 起可试用通知自动收码，在系统快捷指令里选择来源 App。
- **本机识别与核对**。对带 SIM 和 SubId 尾注的转发短信优先使用 0.2.1，普通短信和截图使用 0.2.0，结合规则过滤无关数字。疑似截断或地点冲突的候选需手动勾选，确认无误后即可保存。iPhone 可显示快递公司、驿站、格口、时段及通知件数。
- **现场取件**：放大查看或集中出示同组取件码，支持更正取件码与地点。iPhone 版 1.3.6 起可在首页右滑全部取到，或只勾选拿到的包裹。
- **记录管理**：滑动标记完成、短时撤销、查看历史、恢复待取和确认删除；历史不会自动清理。
- **代取交接**：复制按地点分组的普通文字，或发送可供收下导入的 `.shouxia` 交接包。
- **系统展示**：桌面和锁屏小组件，以及由用户开启的锁屏与灵动岛实时活动。
- **Apple Watch**：抬腕看待取列表、取件地点和大字取件码，手表上标记已取后同步到 iPhone。支持在表盘和智能叠放中查看待取信息。断连时可查看已同步的待取记录，已取操作会在重新连接后补同步。

## 本地处理与隐私

文字解析、Apple Vision 图片识别和记录存储均在设备上完成。应用不包含账号、广告、第三方统计或云同步，不读取短信历史。图片导入只保存必要的取件字段，不保存原图或 OCR 全文。

剪贴板自动识别与实时活动默认关闭。短信和通知自动收码需要用户在系统“快捷指令”中配置；应用无法创建或查询个人自动化。配对的 Apple Watch 通过 Apple WatchConnectivity 接收待取快照。用户主动复制或分享时，取件信息可交给选定的应用。详见[数据处理说明](docs/app-store/PRIVACY_POLICY_ZH_HANS.md)。

## 系统要求

| 功能 | 要求 |
| --- | --- |
| 主应用、分享扩展、基础小组件 | iOS 16.0 及以上 |
| 实时活动 | iOS 16.1 及以上 |
| 桌面小组件地点筛选与隐藏码 | iOS 17 及以上 |
| 灵动岛 | 支持该功能的 iPhone |
| 通知自动收码（测试中）、短信和通知设置视频 | iOS 27 起，较早系统提供短信设置文字说明 |
| Apple Watch App | 收下 1.3.5 起，已配对的 iPhone（iOS 16 及以上）与 Apple Watch（watchOS 9 及以上） |

最低部署版本表示工程兼容目标，各系统的实机覆盖情况应随版本验证。

## 构建与开发

公开开发基线为 `main`。[1.4.2 Apple Watch 适配与联调清单](docs/WATCH_1.4.2.md)列出了 iPhone 新字段的同步范围和配对验证步骤。贡献代码请从最新的 `main` 创建分支，各版本的更新与发布状态见[版本变更](CHANGELOG.md)。

工程使用 Swift、SwiftUI、App Intents、Vision、WidgetKit、ActivityKit 和 WatchConnectivity。用 Xcode 打开 `Shouxia.xcodeproj`，选择 `Shouxia` 构建含手表 App 的 iPhone 包，或选择 `ShouxiaWatch` 在手表上运行。真机需要开发签名，iPhone App 与扩展需配置 App Group。

运行不启动模拟器的本机逻辑测试和识别回归：

```sh
bash scripts/check_recognition.sh /tmp/shouxia-recognition-check
```

环境要求、命令和测试范围见[开发指南](docs/DEVELOPMENT.md)。

## 文档与贡献

- [文档索引](docs/README.md)
- [功能与数据约定](docs/PRODUCT.md)
- [识别机制](docs/RECOGNITION.md)与[研究样本](docs/research/2026-10-15-pickup-parsing/README.md)
- [小组件、实时活动与 Apple Watch](docs/SYSTEM_SURFACES.md)
- [版本变更](CHANGELOG.md)与[发布流程](docs/app-store/RELEASE_CHECKLIST.md)
- [贡献指南](CONTRIBUTING.md)

问题反馈可通过 [GitHub Issues](https://github.com/xiaomao361/shouxia/issues) 或 [支持邮箱](mailto:zhouwei@linux.com) 提交。请提供应用版本、iOS 版本、复现步骤及预期结果。手表问题请附上 watchOS 版本和连接状态。请勿公开真实短信、通知或截图。识别问题可用虚构内容保留原有格式和换行，附上预期结果。只有明确获准的改写示例才会用于模型训练和识别测试。

## 致谢

感谢 [meowhuan](https://github.com/meowhuan)（[meowhuan@meowra.cn](mailto:meowhuan@meowra.cn)）为收下开发 Apple Watch 版。
