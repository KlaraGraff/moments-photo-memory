# 长住和常去

maple 2026-12-01 01:14 说除了图标都按推荐：长住、常去照样稿做，起名用 A「地点 + 月份」（长住写「· N 个月」）。做进 #240。样稿：/mnt/project-files/archive/handoff/long-stay-frequent-mock-2026-12-01.html，每个状态另截了图。

<!-- approved: macos/Sources/Moments/Timeline/LongStayViews.swift macos/Sources/Moments/Timeline/LongStays.swift -->

| 编号 | 页面 · 状态 | 样稿上有的 | 定稿 | 样稿 | 巡检站 | 测试 |
|---|---|---|---|---|---|---|
| long-stay.card | 篇章页 · 长住卡 | 第一行「⌂ 长住 · 起止日期 · N 天」；名字「地点 · N 个月」；地点、张数；右边每周拍照的柱状图（深色是出去玩）；卡片下面「住在某地期间去了」列出那几次旅行，每行一张小图、名字、日期 · 天数 · 张数和「打开」 | 2026-12-01 | /mnt/project-files/design/approved-mockups/long-stay/01-long-stay-card.png | 06-03 | `MomentsUITests/MomentsLongStayUITests/testChaptersShowALongStayAndAFrequentPlace` |
| long-stay.not-sure | 篇章页 · 拿不准是长住还是长旅行 | 长住卡里问一句「我按「长住」归好了：几乎天天拍、一天十几张，也可能是一次长旅行。对吗？」，两个按钮「对，是长住」「是一次旅行」 | 2026-12-01 | /mnt/project-files/design/approved-mockups/long-stay/02-not-sure-ask.png | — 巡检的虚拟长住拍得不密，不会问 | — 没有界面测试走到这一问 |
| long-stay.frequent | 篇章页 · 常去卡 | 第一行「↻ 常去 · 年份 · 去了 N 次 · 共 N 天」；地点名、「离家约 N 公里」、张数；右边一年里哪几次去的时间轴；下面每次去一行，带「单独成篇」 | 2026-12-01 | /mnt/project-files/design/approved-mockups/long-stay/03-frequent-card.png | 06-01 | `MomentsUITests/MomentsLongStayUITests/testChaptersShowALongStayAndAFrequentPlace` |
| long-stay.frequent-rename | 篇章页 · 常去卡改名 | 「常去」和地点名下面有虚线，点一下能改名（比如改成「外婆家」） | 2026-12-01 | /mnt/project-files/design/approved-mockups/long-stay/03-frequent-card.png | — 巡检不点改名 | — 没有界面测试点改名 |
| long-stay.open | 打开一段长住 | 和打开旅行一样按天往下翻，按月分段（「某月 · N 天有照片 · N 张」）；出去玩的那几天在时间线里是一行（↗ 名字、日期 · 天数 · 张数 · 单独一篇），点它打开那一篇 | 2026-12-01 | /mnt/project-files/design/approved-mockups/long-stay/04-open-long-stay.png | 06-04 | `MomentsUITests/MomentsLongStayUITests/testChaptersShowALongStayAndAFrequentPlace` |
