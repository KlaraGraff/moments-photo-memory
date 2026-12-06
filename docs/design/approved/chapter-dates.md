# 篇章日期（整体审查第 4 条）

maple 2026-12-05 整体审查第 4 条「按推荐」：点篇章卡上的日期，「开始」「结束」打开就是这个篇章现在的日子，不再是今天；什么都没改时「应用」灰着，真改了日期才亮。样稿是审查报告第 4 条的改后图（右边一张是打开时的样子，图下的话写了改了以后）。

<!-- approved: macos/Sources/Moments/Timeline/TripsScreen.swift -->

| 编号 | 页面 · 状态 | 样稿上有的 | 定稿 | 样稿 | 巡检站 | 测试 |
|---|---|---|---|---|---|---|
| chapter-dates.opened | 篇章页 · 点卡片上的日期 | 「开始」「结束」是篇章现在的第一天和最后一天（没存过就用第一张和最后一张照片那天），不是今天；下面「照片不变」；「按照片日期」「取消」「应用」，「应用」灰着 | 2026-12-05 | /mnt/project-files/review-2026-12-05/images/04-date-editor.png | 04-03 | `MomentsUITests/MomentsUITests/testTripDatesOpenOnTheChaptersDaysAndApplyOnlyAChange` |
| chapter-dates.changed | 篇章页 · 改了日期以后 | 只改「开始」，「结束」不跟着动，「应用」亮起来；点「取消」篇章的日子不变 | 2026-12-05 | /mnt/project-files/review-2026-12-05/images/04-date-editor.png （改后图下面那段话） | — 巡检只打开、不改日期 | `MomentsUITests/MomentsUITests/testTripDatesOpenOnTheChaptersDaysAndApplyOnlyAChange` |
