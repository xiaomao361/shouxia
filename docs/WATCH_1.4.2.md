# 收下 1.4.2 · Apple Watch 适配与联调

**现有 Watch 功能可以沿用，暂无必须修改的代码。** iPhone 负责识别和核对，手表继续接收待取快照、显示取件码、提交已取操作。此次未修改 Watch App、同步协议或 iPhone 的快照映射，手表无需打包模型。

## 同步基线

在工作区干净的情况下，从 GitHub 最新的 `main` 开始联调。已有开发分支可以先用 `git diff origin/main...HEAD` 检查自己的改动。`watch-alpha` 是早期分支，当前基线已经包含手表功能。

```sh
git fetch origin
git switch -c watch/verify-1.4.2 origin/main
```

[版本变更](../CHANGELOG.md)区分了已上传的 1.4.2（44）和之后的核对修复。测试直接勾选时请使用包含该修复的源码构建。只看版本号无法区分两者。

## 手机新增的数据如何影响手表

| iPhone 上的情况 | Watch 预期 |
| --- | --- |
| 识别出快递公司与驿站或柜机服务 | 沿用一个主品牌，`platform` 对应 `platformKey` 和 `brandLabel`。不要求同时展示两个品牌。 |
| 有格口、取件时段或截止时间、通知总件数 | 这些补充字段保存在手机的 `PickupRecord.details`，不进入快照。待取件数取待取记录数。同一通知提到两件但只保存一个码时，手表应显示一件。 |
| 地点冲突，用户确认码无误后直接勾选 | 地点留空。手表显示“地点待确认”或“同批导入 · 地点待确认”，`locationKey` 为空字符串，`usesCommonLocation` 为 false。 |
| 未选中的候选、仍在分享队列中等待导入的内容 | 在手机实际保存前，手表不新增待取。原文、图片和完整识别文本均不进入快照。 |

[手机记录](../Shouxia/Models/PickupRecord.swift)经 [PhoneWatchSyncCoordinator](../Shouxia/Services/PhoneWatchSyncCoordinator.swift) 的 `toWatchPickupItem()` 生成 [WatchPickupItem](../Shared/WatchSync/WatchSyncModels.swift)。`WatchSyncSnapshot.statusCounts` 只统计已取、已交接和已归档。`recordVersion` 由记录标识、码、地点、平台、状态和时间生成，不含 `details`。

如后续决定在手表上增加格口、时段或第二个品牌，需要另行评估可选字段、旧快照解码、记录与快照版本计算，以及仅补充信息发生变化时的刷新。当前版本无需扩展协议。

## 配对真机待验证

- [ ] 从已有版本升级，核对旧记录、首次同步、待取数量与按地点排序。检查同码不同地点的两条记录都能显示。
- [ ] 手机设置常用地点后导入有地点冲突的截图。直接勾选一条，取消另一条，确认只同步所选记录且地点待确认。手机补全地点后检查手表更新。
- [ ] 从系统分享导入，回到手机 App 完成入库后检查手表。分别用短信和 iOS 27 的 App 通知收码，检查重复触发、无效通知、多码及件数。
- [ ] 手表离线标记已取，重连后确认手机只完成一次。再检查手机更正取件码、批量取到及撤销后的列表，确认旧操作不会误完成新码。

反馈请附两端系统和构建版本、连接状态、操作顺序及实际结果。复现示例仅使用虚构数据。

## 本地验证

```sh
bash scripts/test_surface_core.sh
xcodebuild -project Shouxia.xcodeproj -scheme ShouxiaWatch -configuration Debug \
  -destination 'generic/platform=watchOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

本次主机回归通过 238 项测试，其中 [WatchSyncTests](../ShouxiaTests/WatchSyncTests.swift) 21 项。新增的 `testReviewedConflictAndPhoneOnlyDetailsKeepWatchSnapshotCompatible` 从手机导入到快照映射，检查冲突地点与手机专有字段。Watch 模拟器通用目标编译通过。主机测试使用替代传输，配对设备的后台投递、界面和断连恢复仍需按上方清单验证。
