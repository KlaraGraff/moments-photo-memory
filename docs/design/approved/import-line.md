# 导入中再选一个文件夹：排到后面，不打断前一个

整体审查第 2 条（报告 https://claude.ai/artifact/HYPvwQAnGHQL2f4So4cbo9 ）。maple 2026-12-05 23:19 定了按推荐做；样稿是报告里这一条的改后图（右边两张），做进 #342。12-06 01:17 他点了「都按推荐」：完成那行用规范的绿字，改后图没画到的提示（其他阶段、没数出张数就停、失败、没有新照片、按钮说明）照 #342 写的用。

<!-- approved: macos/Sources/Moments/Import/FolderImportStatusRows.swift macos/Sources/Moments/Import/ImportController.swift -->

| 编号 | 页面 · 状态 | 样稿上有的 | 定稿 | 样稿 | 巡检站 | 测试 |
|---|---|---|---|---|---|---|
| import-line.waiting | 时刻 · 导入中又选了一个文件夹 | 再选的文件夹排到后面，前一个照常导；顶上一行进度：进度条、「正在读取「相机 2024」的日期和地点 1,564/6,000 · 还有 1 个文件夹排着」和「取消」 | 2026-12-05 | /mnt/project-files/review-2026-12-05/images/02-second-import.png | — 巡检不跑导入 | `MomentsUITests/MomentsImportUITests/testAFolderPickedDuringAnImportWaitsItsTurn` |
| import-line.done | 时刻 · 排着的都导完 | 一行小结：勾、「导入了 6,500 张：「相机 2024」6,000 张，「周末」500 张」和「查看」；成功的样子按 #330：鼠尾草绿的勾和绿字（改后图画的是墨色字，12-06 他定用规范的绿字）；几秒后自己收起 | 2026-12-05 | /mnt/project-files/review-2026-12-05/images/02-second-import.png | — 巡检不跑导入 | `MomentsUITests/MomentsImportUITests/testAFolderPickedDuringAnImportWaitsItsTurn` |
| import-line.stopped | 时刻 · 手动停掉一个 | 只有被人停掉的那个显示「继续」：「「相机 2024」停在 1,564/6,000，还没放进来 · 继续」；「继续」接着导被停的那个，不是后来选的 | 2026-12-05 | /mnt/project-files/review-2026-12-05/images/02-second-import.png（右下说明） | — 巡检不跑导入 | `MomentsTests/FolderImportLineTests/testCancelStopsOnlyTheRunningFolderAndResumeGoesOnWithIt` |
