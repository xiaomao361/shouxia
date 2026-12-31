# App Review Notes

Review text for the functionality in this repository. Confirm the submitted build and current distribution status separately before using these notes in App Store Connect.

## English

Shouxia (“收下”) is an on-device pickup-code inbox. No account or demo login is required. Text parsing, Apple Vision OCR, duplicate protection and record storage run locally. There is no advertising, analytics SDK or backend.

The iPhone app and share extension use a bundled offline model. No model download or account is required.

### Import paths

1. **Paste**: copy pickup text and use the system Paste button. Optional foreground clipboard recognition is off by default. When enabled, it checks changed clipboard content once after foreground activation; it does not read the clipboard in the background.
2. **Messages automation**: the user imports or creates a Messages shortcut, converts Shortcut Input to text, and connects it to the “短信内容” parameter of “保存取件短信”. iOS 27 uses a Message trigger within the shortcut; iOS 17, 18 and 26 use a separate personal automation. iOS 16 requires confirmation when triggered. The app cannot create or inspect these automations or read message history.
3. **Photo picker**: select up to five screenshots for local OCR. Simple, clearly labelled results may be added directly; other candidates are reviewed and can be corrected. Images and unrelated OCR text are not stored.
4. **Share extension**: share text or up to five images from an app that supports system sharing. Selected minimum fields are queued in the local App Group and imported when the main app next becomes active. Widget refresh follows main-app import and system scheduling.

On iOS 27 and later, add the [multi-keyword template](https://www.icloud.com/shortcuts/da183f4b6c9d478fa4523d09412639ed) from iCloud, then enable the desired message triggers. A bundled signed file is available if the link fails. Earlier systems use the [legacy template](https://www.icloud.com/shortcuts/cd785f47a8244d32b1cf3c7c6f4dad8a). Manual setup is also available. Users confirm import and enable their chosen triggers. On iOS 27, bundled offline videos demonstrate trigger setup and manual creation. Watching a video does not mark automation setup complete.

On iOS 27 and later, 设置 → 导入设置 also offers an optional notification template for testing. Users choose one source at import. In Shortcuts, edit that shortcut and tap the blue circled arrow beside the notification trigger to enable Automation. The setup guide also covers Confirm Before Run and Allow Running When Locked. Users manage their shortcuts in Shortcuts. Shortcuts checks notifications from the selected apps. When a keyword matches, the title, subtitle and body are passed to the same “保存取件短信” action for local recognition. The app cannot access Notification Center.

When a code looks incomplete or locations conflict, it starts unchecked. After verifying the code, select it and save without opening the editor. A conflicting location stays blank unless corrected. Automatic imports do not accept these unconfirmed candidates. The watch receives a minimal pending snapshot without the new iPhone-only compartment, time or notification count.

### Sample review flow

Copy this demonstration text and tap Paste:

```text
【菜鸟驿站】您的包裹已到北门驿站，取件码 3-2-4012，请及时领取。
```

The resulting code is `3-2-4012`, with location `北门驿站`. Open the card for large-code mode. Tap the pencil beside the location to edit the pickup location, or use the top pencil to edit the code. Mark the parcel collected and test undo. History supports a recent/all filter, restoration to pending and confirmed permanent deletion.

For batch pickup on iPhone, add a second copy of the sample with the code changed to `3-2-4013`. Drag the arrow at the bottom of the inbox to the right until it shows a checkmark and release. Tap “撤销” to restore both items. Use “选择” to mark a subset collected, or open a card and tap “查看全部” to display grouped codes.

“请人帮取” offers plain-text copy and a `.shouxia` handoff file. Copying text leaves records pending. Successful file sharing marks selected records handed off; cancellation or error leaves them unchanged. There is no shared account or synchronized recipient state.

### Apple Watch (1.3.5 and later)

Install Shouxia on the iPhone and its companion app on a paired Apple Watch running watchOS 9 or later. Open Shouxia on both devices. After adding the sample above, the pending item should appear on the watch. Open it to view the large code, then tap “标记已取” and confirm. The resulting status syncs back to the iPhone.

After an initial sync, the watch can display cached items and queue completion while disconnected. Reconnect the devices to check that the pending status clears. The app uses Apple WatchConnectivity and keeps only the pending snapshot and sync queue on the watch. It does not send message bodies, images or full history to the watch.

In 1.4.3, add the pending parcels widget to a supported watch face or the Smart Stack. Compact styles show the count. The rectangular style can show the first code and location. Tap it to open the item. The watch app shares a local display snapshot with its widget through an App Group.

### System surfaces and privacy

Home Screen and Lock Screen widgets read a minimal on-device snapshot. Live Activities require iOS 16.1+ and explicit opt-in; codes can be visible on the Lock Screen. Dynamic Island requires compatible hardware. Sessions last at most eight hours and use no push backend.

iOS 16 widgets show all pending items. iOS 17+ Home Screen widgets also support location filtering and code hiding; Lock Screen widgets show counts only. The app does not independently read other apps’ notifications.

## 中文

收下无需账号或测试登录，在本机完成文字解析、图片 OCR、去重与存储，不包含广告、第三方统计或服务端。

iPhone 应用和分享扩展内置离线模型，无需下载。

审核时可复制上方演示文本，点击“粘贴”，检查取件码、地点、大字取件、完成、撤销、历史筛选、恢复和确认删除。点大字取件页的地点可直接编辑地点，点右上角铅笔可编辑取件码。相册与系统分享支持最多 5 张图片。从相册选多张截图时，首页按钮会显示当前识别的张数。复杂结果进入核对，原图与无关 OCR 全文不保存。疑似截断或地点冲突的候选默认不选。核对无误后可直接勾选保存，冲突地点留空。自动收码不接收这些未确认项。格口、时段和通知总件数仅在手机上显示。

在 iPhone 上，将上方样例的取件码换成 `3-2-4013` 再添加一件。首页底部向右拖动箭头，出现勾号后松手，再点「撤销」恢复两件。点首页「选择」可只完成其中一件，点开卡片后用「查看全部」可一起出示同组取件码。

短信自动导入依赖用户配置快捷指令，并将输入文本连接到“保存取件短信”的“短信内容”。iOS 27 在快捷指令内设置“信息”触发器；iOS 17、18、26 使用独立个人自动化；iOS 16 需确认运行。应用无法静默创建或查询自动化，不读取短信历史。iOS 27 的短信和通知设置页均有“视频演示”，可离线观看多关键词和多 App 设置步骤。短信模板默认从 iCloud 添加，链接打不开时可用内置签名文件。iOS 27 起可按需开启多个关键词，较早系统使用原始短信模板。各版本均可手动创建。iOS 27 起，设置 → 导入设置另提供通用通知收码测试模板。用户在导入时自选一个来源，之后在系统“快捷指令”中编辑，点通知条件末尾的蓝色圆圈箭头开启自动化。收下也提供运行前确认和锁屏运行的说明。启用后，快捷指令检查所选 App 的通知，命中关键词才将标题、副标题、正文交给“保存取件短信”在本机识别。应用不能主动读取通知中心。

1.3.5 起安装 Apple Watch 伴侣 App 后，打开两端收下并等待同步。可用上方样例核对手表列表、大字取件码和“标记已取”回写 iPhone。先完成一次同步，再断开连接，可尝试离线标记已取并检查重连后的补同步。手表缓存待取快照及同步队列。1.4.3 起可在表盘或智能叠放中添加「待取包裹」。手表通过 App Group 向小组件提供本地展示快照。

普通文字复制不改变待取状态；交接包仅在系统分享成功且无错误后标记为“交给别人”，双方状态不同步。前台剪贴板自动识别和实时活动默认关闭。小组件由系统调度刷新，实时活动需 iOS 16.1 及以上及用户主动开启。
