#if DEBUG
import SwiftUI

/// Debug only: draws proposed design tiers beside what the app uses today,
/// one section per launch (`-MomentsDesignSpecimen <section>`), so the owner
/// can judge them from real screenshots taken on a hosted Mac.
enum DesignSpecimen {
    static var requestedSection: String? {
        let arguments: [String] = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-MomentsDesignSpecimen"), index + 1 < arguments.count else {
            return nil
        }
        return arguments[index + 1]
    }
}

/// Values under discussion; nothing in the app uses them yet.
private enum Proposed {
    static let alert: Color = Color(red: 0.663, green: 0.173, blue: 0.153)
    static let hero: Font = .system(size: 30, weight: .medium, design: .serif)
    static let title: Font = .system(size: 21, weight: .medium, design: .serif)
    static let heading: Font = .system(size: 17, weight: .medium, design: .serif)
}

struct DesignSpecimenView: View {
    let section: String

    var body: some View {
        content
            .padding(28)
            .frame(width: 940, alignment: .topLeading)
            .frame(minHeight: 640, alignment: .topLeading)
            .background(Paper.canvas)
            .foregroundStyle(Paper.ink)
            .tint(Paper.accent)
            .preferredColorScheme(.light)
            .accessibilityIdentifier("specimen")
    }

    @ViewBuilder private var content: some View {
        switch section {
        case "titles": TitlesSpecimen()
        case "text": SmallTextSpecimen()
        case "status": StatusSpecimen()
        case "radius": RadiusSpecimen()
        case "banner": BannerSpecimen()
        case "empty": EmptySpecimen()
        case "sheet": SheetSpecimen()
        default: Text(verbatim: "unknown section \(section)")
        }
    }
}

// MARK: - Shared pieces

private struct SpecimenHeader: View {
    let title: String
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Paper.ink)
            Text(verbatim: note)
                .font(.callout)
                .foregroundStyle(Paper.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 14)
    }
}

private struct ColumnHead: View {
    let text: String
    var highlighted: Bool = false

    var body: some View {
        Text(verbatim: text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(highlighted ? Paper.accent : Paper.muted)
            .textCase(.uppercase)
    }
}

// MARK: - Titles

private struct TitleSample {
    let place: String
    let sample: String
    let english: String
    let before: Font
    let beforeLabel: String
    let after: Font
    let afterLabel: String
}

private struct TitlesSpecimen: View {
    private let rows: [TitleSample] = [
        TitleSample(place: "首次打开的欢迎语", sample: "把照片带进 Moments", english: "Bring your photos into Moments",
                    before: .system(size: 30, weight: .medium, design: .serif), beforeLabel: "30",
                    after: Proposed.hero, afterLabel: "30 大标题"),
        TitleSample(place: "篇章卡、长住卡的标题", sample: "京都 · 秋天的五天", english: "Five days in Kyoto",
                    before: .system(size: 22, weight: .medium, design: .serif), beforeLabel: "22",
                    after: Proposed.title, afterLabel: "21 标题"),
        TitleSample(place: "统一外壳弹窗的标题", sample: "导出全部回忆", english: "Export All Memories",
                    before: .system(size: 21, weight: .semibold, design: .serif), beforeLabel: "21 加粗",
                    after: Proposed.title, afterLabel: "21 标题"),
        TitleSample(place: "新建篇章、地点弹窗的标题", sample: "新建篇章", english: "New chapter",
                    before: .system(size: 20, weight: .medium, design: .serif), beforeLabel: "20",
                    after: Proposed.title, afterLabel: "21 标题"),
        TitleSample(place: "「这是什么篇章」弹窗的标题", sample: "在大阪的这几天是？", english: "What were these days in Osaka?",
                    before: .title3.weight(.semibold), beforeLabel: "15 无衬线",
                    after: Proposed.title, afterLabel: "21 标题"),
        TitleSample(place: "照片信息栏里的日期", sample: "2024年10月3日 星期四", english: "Thursday, 3 October 2024",
                    before: .system(size: 20, weight: .medium, design: .serif), beforeLabel: "20",
                    after: Proposed.title, afterLabel: "21 标题"),
        TitleSample(place: "篇章里每一天的标题", sample: "第 2 天", english: "Day 2",
                    before: .system(size: 21, weight: .medium, design: .serif), beforeLabel: "21",
                    after: Proposed.title, afterLabel: "21 标题"),
        TitleSample(place: "点人物、地点后图库顶上的名字", sample: "小雨", english: "Alex",
                    before: .system(size: 19, weight: .medium, design: .serif), beforeLabel: "19",
                    after: Proposed.title, afterLabel: "21 标题"),
        TitleSample(place: "篇章里「旅行前后」", sample: "旅行前后", english: "Around this trip",
                    before: .system(size: 17, weight: .medium, design: .serif), beforeLabel: "17",
                    after: Proposed.heading, afterLabel: "17 小标题"),
        TitleSample(place: "地图里「到访国家」列表", sample: "到访国家", english: "Visited countries",
                    before: .system(.title3, design: .serif).weight(.medium), beforeLabel: "15",
                    after: Proposed.heading, afterLabel: "17 小标题"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SpecimenHeader(title: "标题字号：现在 8 种 → 3 档",
                           note: "左边是 App 现在各处的写法，右边是统一后。衬线标题只留 30 / 21 / 17 三档，全部同一粗细。")
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 12) {
                GridRow {
                    ColumnHead(text: "用在哪")
                    ColumnHead(text: "现在")
                    ColumnHead(text: "统一后", highlighted: true)
                }
                ForEach(rows.indices, id: \.self) { (index: Int) in
                    let row: TitleSample = rows[index]
                    GridRow {
                        Text(verbatim: row.place)
                            .font(.callout)
                            .foregroundStyle(Paper.muted)
                            .frame(width: 190, alignment: .leading)
                        titleCell(row.sample, row.english, font: row.before, label: row.beforeLabel)
                        titleCell(row.sample, row.english, font: row.after, label: row.afterLabel)
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                }
            }
        }
    }

    private func titleCell(_ sample: String, _ english: String, font: Font, label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: sample)
                .font(font)
                .lineLimit(1)
                .fixedSize()
            Text(verbatim: english)
                .font(font)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(Paper.ink.opacity(0.55))
            Spacer(minLength: 4)
            Text(verbatim: label)
                .font(.caption.monospacedDigit())
                .foregroundStyle(Paper.muted)
        }
        .frame(width: 330, alignment: .leading)
        .clipped()
    }
}

// MARK: - Small text

private struct SmallTextSpecimen: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SpecimenHeader(title: "正文和小字：7 种 → 4 档（跟着系统字号设置走）",
                           note: "Mac 上 footnote 和 caption 本来就一样大（10），合并后看不出变化；只有篇章卡上的城市那行从 11 变成 12。")
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 10) {
                    ColumnHead(text: "现在 · 篇章卡")
                    card(title: .system(size: 22, weight: .medium, design: .serif),
                         cities: .subheadline, counts: .footnote.monospacedDigit(),
                         memory: .system(.footnote, design: .serif).italic())
                }
                VStack(alignment: .leading, spacing: 10) {
                    ColumnHead(text: "统一后 · 篇章卡", highlighted: true)
                    card(title: Proposed.title,
                         cities: .callout, counts: .caption.monospacedDigit(),
                         memory: .system(.caption, design: .serif).italic())
                }
            }
            .padding(.bottom, 22)
            ColumnHead(text: "统一后的四档无衬线字 + 两档衬线正文", highlighted: true)
                .padding(.bottom, 8)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 10) {
                tier("控件、按钮、正文", "body 13", "导入文件夹… · 新建篇章", .body)
                tier("说明文字", "callout 12", "是的话，这几周算日常，不会算成一次长途旅行。", .callout)
                tier("日期、张数等小字", "caption 10", "2024年10月3日 · 214 张 · 5 天", .caption.monospacedDigit())
                tier("面板里的小标题", "headline 13 粗", "评论 · 到访城市", .headline)
                tier("照片下的回忆（衬线）", "body 13 衬线", "那天下午的光特别好，我们在河边坐了很久。", .system(.body, design: .serif))
                tier("评论（衬线）", "callout 12 衬线", "下次还要去这家店！", .system(.callout, design: .serif))
            }
        }
    }

    private func card(title: Font, cities: Font, counts: Font, memory: Font) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(LinearGradient(colors: [Paper.well, Paper.rule], startPoint: .top, endPoint: .bottom))
                .frame(height: 120)
                .padding(.bottom, 8)
            Text(verbatim: "京都 · 秋天的五天").font(title).foregroundStyle(Paper.ink)
            Text(verbatim: "京都 → 奈良 → 大阪").font(cities).foregroundStyle(Paper.muted)
            Text(verbatim: "10月3日–7日 · 5 天 · 214 张").font(counts).foregroundStyle(Paper.muted)
            Text(verbatim: "“那天下午的光特别好。”").font(memory).foregroundStyle(Paper.ink).padding(.top, 4)
        }
        .padding(14)
        .frame(width: 400, alignment: .leading)
        .background(Paper.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: Paper.shadow.opacity(0.05), radius: 1, y: 1)
        .shadow(color: Paper.shadow.opacity(0.04), radius: 8, y: 3)
    }

    private func tier(_ place: String, _ name: String, _ sample: String, _ font: Font) -> some View {
        GridRow {
            Text(verbatim: place).font(.callout).foregroundStyle(Paper.muted).frame(width: 170, alignment: .leading)
            Text(verbatim: name).font(.caption.monospacedDigit()).foregroundStyle(Paper.muted).frame(width: 110, alignment: .leading)
            Text(verbatim: sample).font(font).foregroundStyle(Paper.ink)
        }
    }
}

// MARK: - Status colours

private struct StatusSpecimen: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SpecimenHeader(title: "出错和成功的颜色：现在三种写法 → 统一",
                           note: "现在出错有的用系统红、有的用强调色、有的只是灰字；成功用系统绿。成功统一成色板里的鼠尾草绿（已在共享设置里用）。出错二选一：")
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 22, verticalSpacing: 16) {
                GridRow {
                    ColumnHead(text: "用在哪")
                    ColumnHead(text: "现在")
                    ColumnHead(text: "A · 强调色 + 警示图标（推荐）", highlighted: true)
                    ColumnHead(text: "B · 另加一个砖红色", highlighted: true)
                }
                GridRow {
                    place("导入失败")
                    Text(verbatim: "有 3 个文件读不出来").foregroundStyle(Color.red)
                    problem("有 3 个文件读不出来", tint: Paper.accent, text: Paper.ink)
                    problem("有 3 个文件读不出来", tint: Proposed.alert, text: Proposed.alert)
                }
                GridRow {
                    place("AI 连接失败")
                    Text(verbatim: "连不上：密钥不对").foregroundStyle(Paper.muted)
                    problem("连不上：密钥不对", tint: Paper.accent, text: Paper.ink)
                    problem("连不上：密钥不对", tint: Proposed.alert, text: Proposed.alert)
                }
                GridRow {
                    place("AI 连接成功")
                    Label { Text(verbatim: "连接成功。") } icon: { Image(systemName: "checkmark.circle.fill") }
                        .foregroundStyle(Color.green)
                    success()
                    success()
                }
                GridRow {
                    place("同步状态")
                    VStack(alignment: .leading, spacing: 6) {
                        dot("已同步", Paper.positive)
                        dot("同步出了问题", Paper.accent)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        dot("已同步", Paper.positive)
                        dot("同步出了问题", Paper.accent)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        dot("已同步", Paper.positive)
                        dot("同步出了问题", Proposed.alert)
                    }
                }
                GridRow {
                    place("对方的头像")
                    avatar()
                    avatar()
                    avatar()
                }
            }
            .font(.callout)
            HStack(spacing: 14) {
                swatch("强调色", Paper.accent)
                swatch("砖红（B）", Proposed.alert)
                swatch("鼠尾草绿", Paper.positive)
                swatch("对方的紫", Paper.partner)
            }
            .padding(.top, 26)
        }
    }

    private func place(_ text: String) -> some View {
        Text(verbatim: text).foregroundStyle(Paper.muted).frame(width: 110, alignment: .leading)
    }

    private func problem(_ text: String, tint: Color, text color: Color) -> some View {
        Label {
            Text(verbatim: text).foregroundStyle(color)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(tint)
        }
    }

    private func success() -> some View {
        Label { Text(verbatim: "连接成功。") } icon: { Image(systemName: "checkmark.circle.fill") }
            .foregroundStyle(Paper.positive)
    }

    private func dot(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(verbatim: text)
        }
    }

    private func avatar() -> some View {
        Text(verbatim: "雨")
            .font(.callout.weight(.medium))
            .foregroundStyle(Color.white)
            .frame(width: 28, height: 28)
            .background(Circle().fill(Paper.partner))
    }

    private func swatch(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(color).frame(width: 34, height: 22)
            Text(verbatim: name).font(.caption).foregroundStyle(Paper.muted)
        }
    }
}

// MARK: - Corner radius

private struct RadiusSpecimen: View {
    private let tiers: [(Double, String)] = [
        (4, "小标记"), (6, "缩略图"), (8, "输入框、按钮、小块"), (10, "成组的行"), (12, "卡片、提示条"), (14, "地图上的浮动面板"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SpecimenHeader(title: "圆角：现在 11 种 → 6 档 + 胶囊",
                           note: "7、9 并到 8，3、5 并到 4，2 和 0 按用途归档；转角一律用苹果那种更圆润的连续曲线（现在有 20 处没用）。差别只有 1 点，肉眼基本看不出。")
            HStack(alignment: .top, spacing: 16) {
                ForEach(tiers.indices, id: \.self) { (index: Int) in
                    let tier: (Double, String) = tiers[index]
                    VStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: tier.0, style: .continuous)
                            .fill(Paper.raised)
                            .frame(width: 104, height: 70)
                            .shadow(color: Paper.shadow.opacity(0.08), radius: 1, y: 1)
                            .shadow(color: Paper.shadow.opacity(0.06), radius: 8, y: 3)
                        Text(verbatim: "\(Int(tier.0))").font(.headline.monospacedDigit())
                        Text(verbatim: tier.1).font(.caption).foregroundStyle(Paper.muted)
                            .multilineTextAlignment(.center).frame(width: 104)
                    }
                }
                VStack(spacing: 8) {
                    Capsule().fill(Paper.well).frame(width: 104, height: 30).padding(.vertical, 20)
                    Text(verbatim: "胶囊").font(.headline)
                    Text(verbatim: "小标签、筛选").font(.caption).foregroundStyle(Paper.muted)
                }
            }
            .padding(.bottom, 26)
            HStack(alignment: .top, spacing: 40) {
                VStack(alignment: .leading, spacing: 10) {
                    ColumnHead(text: "现在 · 输入框 7")
                    field(radius: 7)
                }
                VStack(alignment: .leading, spacing: 10) {
                    ColumnHead(text: "统一后 · 输入框 8", highlighted: true)
                    field(radius: 8)
                }
            }
        }
    }

    private func field(radius: Double) -> some View {
        Text(verbatim: "留空就按地点自动起名")
            .foregroundStyle(Paper.muted)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(width: 280, alignment: .leading)
            .background(Paper.well, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Paper.ink.opacity(0.06), lineWidth: 1))
    }
}

// MARK: - Banners

private struct BannerSpecimen: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SpecimenHeader(title: "页面顶上的提示条：现在 3 份各写一遍 → 一个共用件",
                           note: "现在是浅底 + 一圈细线。色板的原则是「靠深浅和柔和阴影分层，不靠线」，统一后去掉细线，换成和卡片一样的柔和阴影。")
            VStack(alignment: .leading, spacing: 10) {
                ColumnHead(text: "现在（细线边）")
                banner(line: true)
                ColumnHead(text: "统一后（柔和阴影，无线）", highlighted: true)
                    .padding(.top, 18)
                banner(line: false)
            }
            .padding(18)
            .background(Paper.canvas)
        }
    }

    private func banner(line: Bool) -> some View {
        let shape: RoundedRectangle = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(spacing: 12) {
            Image(systemName: "mappin.and.ellipse").foregroundStyle(Paper.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "你最近 6 周都在杭州，这是新的工作地吗？").foregroundStyle(Paper.ink)
                Text(verbatim: "是的话，这几周算日常，不会算成一次长途旅行。").font(.callout).foregroundStyle(Paper.muted)
            }
            Spacer(minLength: 8)
            Button(action: {}) { Text(verbatim: "工作地") }.buttonStyle(.borderedProminent)
            Button(action: {}) { Text(verbatim: "是旅行") }
            Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(Paper.muted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: 840)
        .background(Paper.raised, in: shape)
        .overlay(shape.strokeBorder(line ? Paper.line : Color.clear))
        .shadow(color: Paper.shadow.opacity(line ? 0 : 0.05), radius: 1, y: 1)
        .shadow(color: Paper.shadow.opacity(line ? 0 : 0.06), radius: 8, y: 3)
    }
}

// MARK: - Empty states

private struct EmptySpecimen: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SpecimenHeader(title: "空页面：现在用系统默认样式 → 换成暖纸样式",
                           note: "现在 6 处空页面用的是系统自带的样子（粗黑体标题、灰色大图标），只有首次打开的欢迎页是衬线标题。统一后都用衬线标题 + 淡棕图标，按钮照旧。")
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    ColumnHead(text: "现在")
                    ContentUnavailableView {
                        Label { Text(verbatim: "还没有篇章") } icon: { Image(systemName: "book.pages") }
                    } description: {
                        Text(verbatim: "导入照片后，旅行会自动出现在这里。点 + 可以新建活动、纪念日或任意一段时光。")
                    }
                    .frame(width: 420, height: 300)
                    .background(Paper.canvas)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Paper.line))
                }
                VStack(alignment: .leading, spacing: 10) {
                    ColumnHead(text: "统一后", highlighted: true)
                    VStack(spacing: 10) {
                        Image(systemName: "book.pages")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(Paper.muted.opacity(0.75))
                            .padding(.bottom, 4)
                        Text(verbatim: "还没有篇章")
                            .font(Proposed.title)
                            .foregroundStyle(Paper.ink)
                        Text(verbatim: "导入照片后，旅行会自动出现在这里。点 + 可以新建活动、纪念日或任意一段时光。")
                            .font(.callout)
                            .foregroundStyle(Paper.muted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320)
                    }
                    .frame(width: 420, height: 300)
                    .background(Paper.canvas)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Paper.line))
                }
            }
        }
    }
}

// MARK: - Sheets

private struct SheetSpecimen: View {
    @State private var name: String = ""
    @State private var start: Date = Date(timeIntervalSince1970: 1_727_913_600)
    @State private var kind: Int = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SpecimenHeader(title: "弹窗：7 个没用统一外壳 → 都用统一外壳",
                           note: "统一外壳（已有 8 个弹窗在用）：衬线标题、四周同样的边距、底部浅色按钮条、暖色输入框。以「新建篇章」为例。")
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    ColumnHead(text: "现在")
                    before
                        .frame(width: 430, height: 330, alignment: .topLeading)
                        .background(Paper.canvas)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: Paper.shadow.opacity(0.16), radius: 12, y: 4)
                }
                VStack(alignment: .leading, spacing: 10) {
                    ColumnHead(text: "统一后", highlighted: true)
                    after
                        .frame(width: 430, height: 330, alignment: .topLeading)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: Paper.shadow.opacity(0.16), radius: 12, y: 4)
                }
            }
        }
    }

    private var kindPicker: some View {
        Picker(selection: $kind) {
            Text(verbatim: "旅行").tag(0)
            Text(verbatim: "活动").tag(1)
            Text(verbatim: "纪念日").tag(2)
            Text(verbatim: "一段时光").tag(3)
        } label: {
            EmptyView()
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var before: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: "新建篇章")
                .font(.system(size: 20, weight: .medium, design: .serif))
            kindPicker
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    PaperFormLabel("名字")
                    TextField(text: $name, prompt: Text(verbatim: "留空就按地点自动起名")) { EmptyView() }
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    PaperFormLabel("开始")
                    DatePicker(selection: $start, displayedComponents: .date) { EmptyView() }.labelsHidden()
                }
            }
            Text(verbatim: "会加入 42 张 · 会移出 0 张").font(.callout.monospacedDigit())
            HStack {
                Spacer()
                Button(action: {}) { Text(verbatim: "取消") }
                Button(action: {}) { Text(verbatim: "创建") }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(PaperMetrics.sheetInset)
    }

    private var after: some View {
        PaperSheet("新建篇章") {
            VStack(alignment: .leading, spacing: 16) {
                kindPicker
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        PaperFormLabel("名字")
                        TextField(text: $name, prompt: Text(verbatim: "留空就按地点自动起名")) { EmptyView() }
                            .textFieldStyle(.paper)
                    }
                    GridRow {
                        PaperFormLabel("开始")
                        DatePicker(selection: $start, displayedComponents: .date) { EmptyView() }.labelsHidden()
                    }
                }
                Text(verbatim: "会加入 42 张 · 会移出 0 张").font(.callout.monospacedDigit())
            }
        } footer: {
            Button(action: {}) { Text(verbatim: "取消") }
            Button(action: {}) { Text(verbatim: "创建") }.keyboardShortcut(.defaultAction)
        }
    }
}
#endif
