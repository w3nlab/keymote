import Charts
import SwiftUI

struct OverviewView: View {
    @ObservedObject var metrics: VoiceMetrics
    let chinese: Bool
    let enabled: Bool
    let learned: Int
    let openVoice: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var period = 7
    @State private var measure = 0
    @State private var speedSettings = false
    @State private var today = VoiceUsage.day(Date())
    private func l(_ zh: String, _ en: String) -> String { chinese ? zh : en }
    private var days: [Int: VoiceUsage] { metrics.days }
    private var first: Int { days.keys.min() ?? today }
    private var start: Int { period == 0 ? first : today - period + 1 }
    private var speed: Int { metrics.typingSpeed }
    private var intervals: [(Int,String)] {
        [(1,l("今日","Today")), (7,l("7 天","7 days")), (30,l("30 天","30 days")), (0,l("全部","All"))]
    }
    private func date(_ day: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: day - today, to: Date()) ?? Date()
    }
    private func duration(_ seconds: Int) -> String {
        let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
        if h > 0 { return l("\(h) 小时 \(m) 分","\(h)h \(m)m") }
        if m > 0 { return l("\(m) 分 \(s) 秒","\(m)m \(s)s") }
        return l("\(s) 秒","\(s)s")
    }
    private func rate(_ n: Int, _ total: Int) -> String {
        total == 0 ? "—" : (Double(n)/Double(total)).formatted(.percent.precision(.fractionLength(1)))
    }

    var body: some View {
        let all = days.values.reduce(into: VoiceUsage()) { $0.merge($1) }
        let usage = days.filter { $0.key >= start && $0.key <= today }.values.reduce(into: VoiceUsage()) { $0.merge($1) }
        let daily = days[today] ?? VoiceUsage()
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(l("数据总览","Overview")).font(KMTheme.title).foregroundStyle(KMTheme.brand)
                    Spacer()
                    Button { speedSettings.toggle() } label: {
                        Label(l("打字速度","Typing speed"), systemImage: "keyboard")
                    }
                    .buttonStyle(SettingsAction(kind: .text))
                    .popover(isPresented: $speedSettings) { speedPanel }
                    Button(action: openVoice) { Label(l("语音输入","Voice"), systemImage: "waveform") }
                        .buttonStyle(SettingsAction())
                }
                if !enabled {
                    Text(l("统计已暂停。可在语音输入的高级设置中开启。","Tracking paused. Enable local metrics in advanced voice settings."))
                        .notice(tone: .info)
                }
                hero(daily, all: all)
                HStack(spacing: 14) {
                    tile("mic", l("累计使用","Total sessions"), all.count.calls.formatted(),
                         "+\(daily.count.calls.formatted())")
                    tile("text.alignleft", l("累计字符","Total characters"), all.count.characters.formatted(),
                         "+\(daily.count.characters.formatted())")
                    tile("clock", l("累计录音","Total recording"), duration(all.count.ms / 1000),
                         "+" + duration(daily.count.ms / 1000))
                }
                HStack {
                    Text(l("使用分析","Usage insights")).font(KMTheme.heading)
                    Spacer()
                    SettingsTabs(title: l("时间范围","Period"), selection: $period, options: intervals)
                        .frame(width: 320)
                }.padding(.top, 4)
                trend(usage)
                HStack(alignment: .top, spacing: 14) {
                    quality(usage)
                    distribution(usage)
                }
                efficiency(usage)
                performance(usage)
                activity
                if !days.isEmpty {
                    Text(l("本机统计始于 ","Local tracking since ") + date(first).formatted(date: .abbreviated, time: .omitted))
                        .settingsNote()
                }
            }
            .foregroundStyle(KMTheme.ink)
            .frame(maxWidth: 1000)
            .padding(36)
            .frame(maxWidth: .infinity)
        }
        .settingsControls()
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = VoiceUsage.day(Date()) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in today = VoiceUsage.day(Date()) }
    }

    private var speedPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Stepper(l("每分钟 \(speed) 字","\(speed) characters/min"), value: $metrics.typingSpeed, in: 10...600, step: 5)
            Text(l("仅估算听写。用输出字符数换算打字时间，扣除录音和处理时间。调整速度会重新估算历史数据。",
                   "Dictation only. Estimated typing time minus recording and processing. Changing speed recalculates past estimates."))
                .settingsNote().fixedSize(horizontal: false, vertical: true)
            Divider()
            TypingCalibration(chinese: chinese, speed: $metrics.typingSpeed)
        }.padding(20).frame(width: 350)
    }

    private func number(_ value: String, size: CGFloat) -> some View {
        Text(value).font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.6)
            .contentTransition(reduced ? .identity : .numericText())
            .animation(reduced ? nil : .smooth(duration: 0.38), value: value)
    }

    private func hero(_ daily: VoiceUsage, all: VoiceUsage) -> some View {
        let delta = daily.count.calls - (days[today-1]?.count.calls ?? 0)
        return HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 7) {
                Label(l("今日语音输入","Sessions today"), systemImage: "waveform").font(KMTheme.button)
                number(daily.count.calls.formatted(), size: 42)
                Text(days[today-1] == nil ? l("听写 · 翻译 · 编辑","Dictation · Translation · Editing") :
                        l("较昨日 ","vs yesterday  ") + (delta > 0 ? "+" : "") + String(delta))
                    .font(KMTheme.note).foregroundStyle(KMTheme.colors.heroDetail)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 7) {
                Label(l("今日预计节省","Est. saved today"), systemImage: "hourglass").font(KMTheme.button)
                number(duration(daily.savedSeconds(speed: speed)), size: 33).frame(height: 50)
                Text(l("累计 ","Lifetime  ") + duration(all.savedSeconds(speed: speed)))
                    .font(KMTheme.note).foregroundStyle(KMTheme.colors.heroDetail)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 9) {
                let peak = max(1, daily.hours.values.map(\.calls).max() ?? 0)
                HStack(spacing: 3) {
                    ForEach(0..<24, id: \.self) { hour in
                        let n = daily.hours[hour]?.calls ?? 0
                        Capsule().fill(n == 0 ? KMTheme.colors.heroDetail.opacity(0.35) : KMTheme.colors.signal)
                            .frame(height: 4 + 54 * CGFloat(n) / CGFloat(peak))
                            .help("\(hour):00 · \(n)")
                            .animation(reduced ? nil : .smooth(duration: 0.32), value: n)
                    }
                }.frame(height: 58)
                Text(l("今日每小时输入","Sessions by hour")).font(KMTheme.note).foregroundStyle(KMTheme.colors.heroDetail)
            }.frame(maxWidth: 190)
        }
        .foregroundStyle(.white).padding(24)
        .background(LinearGradient(colors: [KMTheme.colors.heroStart, KMTheme.colors.heroEnd], startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func tile(_ symbol: String, _ title: String, _ value: String, _ today: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: symbol).foregroundStyle(KMTheme.body).font(KMTheme.control)
            number(value, size: 25)
            Text(l("今日 ","Today  ") + today).font(KMTheme.note).foregroundStyle(KMTheme.success)
        }.settingsCard()
    }

    private func trend(_ usage: VoiceUsage) -> some View {
        let hourly = period == 1
        let count = hourly ? 24 : max(1, today - start + 1)
        let values = (0..<count).map { i -> Int in
            let item = (hourly ? usage.hours[i] : days[start+i]?.count) ?? UsageCount()
            return measure == 0 ? item.calls : measure == 1 ? item.characters : item.ms / 1000
        }
        let labels = (0..<count).map { i in
            hourly ? "\(i):00" : date(start+i).formatted(.dateTime.month(.twoDigits).day(.twoDigits))
        }
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                number((measure == 2 ? usage.count.ms / 1000 : values.reduce(0,+)).formatted(), size: 22)
                Text([l("次","sessions"), l("字符","characters"), l("秒","seconds")][measure]).settingsNote()
                Spacer()
                Picker(l("趋势","Trend"), selection: $measure) {
                    Text(l("次数","Sessions")).tag(0)
                    Text(l("字符","Characters")).tag(1)
                    Text(l("录音秒数","Seconds")).tag(2)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 260)
            }
            if usage.count.calls == 0 {
                Label(enabled ? l("此时段暂无输入，完成语音输入后会在这里显示趋势。","No sessions in this period. Use voice input to see your trend.")
                              : l("此时段暂无数据","No data for this period"), systemImage: "waveform")
                    .font(KMTheme.control).foregroundStyle(KMTheme.body).frame(maxWidth: .infinity, minHeight: 84)
            } else {
                UsageChart(values: values, labels: labels).frame(height: 150)
            }
        }.settingsCard()
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(KMTheme.body)
            Spacer()
            Text(value).monospacedDigit().fontWeight(.medium)
        }.font(KMTheme.text)
    }

    // All bars in a comparison share the same zero and upper bound.
    private func bar(_ amount: Int, of limit: Int, tint: Color, height: CGFloat = 7) -> some View {
        let fraction = limit > 0 ? min(1, max(0, CGFloat(amount) / CGFloat(limit))) : 0
        return GeometryReader { geometry in
            Capsule().fill(KMTheme.line.opacity(0.62))
                .overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: geometry.size.width * fraction)
                        .animation(reduced ? nil : .smooth(duration: 0.32), value: fraction)
                }
        }.frame(height: height).accessibilityHidden(true)
    }

    private func proportion(_ title: String, _ n: Int, _ total: Int) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(title).font(KMTheme.control)
                Spacer()
                if total > 0 {
                    Text("\(n.formatted()) / \(total.formatted())").settingsNote()
                }
                Text(rate(n,total)).font(KMTheme.button).frame(minWidth: 52, alignment: .trailing)
            }.monospacedDigit()
            bar(n, of: total, tint: KMTheme.focus)
        }.accessibilityElement(children: .combine)
    }

    private func quality(_ value: VoiceUsage) -> some View {
        let q = value.quality
        return VStack(alignment: .leading, spacing: 13) {
            Text(l("输入质量","Input quality")).font(KMTheme.heading)
            proportion(l("手动纠正率","Manual corrections"), q.corrected, q.observed)
            proportion(l("观察覆盖率","Observation coverage"), q.observed, value.eligible)
            proportion(l("已验证写入率","Verified insertions"), q.verified, q.attempted)
            proportion(l("重试率","Retried sessions"), value.retries, q.calls)
            proportion(l("AI 整理改动率","Polish changes"), value.changed, value.polished)
            Divider()
            HStack(spacing: 18) {
                row(l("仅发出粘贴","Paste sent only"), value.sent.formatted())
                row(l("词典替换次数","Substitutions"), value.substitutions.formatted())
            }
            Text(l("仅观察已验证写入的听写。检测到纠正或满 30 秒未改动才计入样本，中断不计。写入率以有目标的写入结果为分母。",
                   "Corrections cover verified dictation with a detected correction or 30 seconds unchanged. Interrupted observations are excluded. Verification covers targeted deliveries."))
                .settingsNote().fixedSize(horizontal: false, vertical: true)
        }.frame(maxHeight: .infinity, alignment: .top).settingsCard()
    }

    private struct ModeSlice: Identifiable {
        let id: String
        let title: String
        let color: Color
        let count: Int
    }

    private func distribution(_ value: VoiceUsage) -> some View {
        let top = value.apps.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(4)
        let total = value.apps.values.reduce(0,+)
        let modes = [
            ModeSlice(id: "dictate", title: l("听写","Dictation"), color: KMTheme.focus, count: value.modes["dictate"] ?? 0),
            ModeSlice(id: "translate", title: l("翻译","Translation"), color: .teal, count: value.modes["translate"] ?? 0),
            ModeSlice(id: "code", title: l("代码输入","Code input"), color: .orange, count: value.modes["code"] ?? 0),
            ModeSlice(id: "edit", title: l("编辑","Editing"), color: .purple, count: value.modes["edit"] ?? 0)
        ]
        return VStack(alignment: .leading, spacing: 14) {
            Text(l("使用分布","Distribution")).font(KMTheme.heading)
            HStack(spacing: 16) {
                modeRing(modes, total: value.count.calls)
                VStack(spacing: 11) {
                    ForEach(modes) { item in
                        HStack(spacing: 5) {
                            Circle().fill(item.color).frame(width: 8, height: 8)
                            Text(item.title)
                            Spacer(minLength: 2)
                            Text(item.count.formatted()).foregroundStyle(KMTheme.body)
                            Text(rate(item.count,value.count.calls)).fontWeight(.medium)
                                .frame(minWidth: 50, alignment: .trailing)
                        }
                        .font(KMTheme.note).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            Divider()
            HStack {
                Text(l("常用应用","Top apps")).font(KMTheme.button)
                Spacer()
                Text(l("已记录 \(total) 次","\(total) tracked")).settingsNote()
            }
            if top.isEmpty {
                Text(l("开启历史记录后统计有应用信息的输入。","App counts require history and an identifiable target.")).settingsNote()
            }
            ForEach(top, id: \.key) { app, n in
                HStack(spacing: 8) {
                    Text(app.components(separatedBy: ".").last ?? app).lineLimit(1).truncationMode(.middle)
                        .frame(width: 82, alignment: .leading)
                    bar(n, of: total, tint: KMTheme.success, height: 9)
                    Text(n.formatted()).foregroundStyle(KMTheme.body).frame(minWidth: 30, alignment: .trailing)
                    Text(rate(n,total)).frame(width: 54, alignment: .trailing)
                }.font(KMTheme.text).monospacedDigit().help(app).accessibilityElement(children: .combine)
            }
        }.frame(maxHeight: .infinity, alignment: .top).settingsCard()
    }

    private func modeRing(_ modes: [ModeSlice], total: Int) -> some View {
        let slices = modes.filter { $0.count > 0 }
        return ZStack {
            if slices.isEmpty {
                Circle().strokeBorder(KMTheme.line.opacity(0.65), lineWidth: 14)
            } else {
                Chart(slices) { item in
                    SectorMark(angle: .value(item.title, item.count), innerRadius: .ratio(0.71),
                               angularInset: slices.count > 1 ? 1 : 0)
                        .cornerRadius(slices.count > 1 ? 2 : 0)
                        .foregroundStyle(item.color)
                }
                .animation(reduced ? nil : .smooth(duration: 0.35), value: modes.map(\.count))
            }
            VStack(spacing: 1) {
                number(total.formatted(), size: 21)
                Text(l("总次数","Sessions")).font(.caption).foregroundStyle(KMTheme.body)
            }.frame(width: 64)
        }.frame(width: 108, height: 108).accessibilityElement(children: .ignore)
            .accessibilityLabel(l("共 \(total) 次","\(total) sessions"))
    }

    private func efficiency(_ usage: VoiceUsage) -> some View {
        let count = usage.count
        let spoken = usage.dictationMS
        let elapsed = spoken + usage.dictationWait
        let characters = usage.dictationCharacters
        let effective = elapsed > 0 ? Double(characters) * 60000 / Double(elapsed) : 0
        let raw = spoken > 0 ? characters * 60000 / spoken : 0
        let limit = max(speed, raw, Int(effective))
        let length = count.calls > 0 ? (count.characters/count.calls).formatted() : "—"
        let average = count.calls > 0 ? String(format: "%.1f s", Double(count.ms)/Double(count.calls)/1000) : "—"
        let daysInRange = max(1, today - max(first,start) + 1)
        return VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(l("输入效率","Efficiency")).font(KMTheme.heading)
                Text(l("字符 / 分钟","Characters/min")).settingsNote()
                Spacer()
                if elapsed > 0 {
                    Text(l("含等待速度 / 打字速度","Effective speed vs typing")).settingsNote()
                    number(String(format: "%.1f×", effective/Double(speed)), size: 20).foregroundStyle(KMTheme.brand)
                }
            }
            speedBar(l("听写","Dictation"), spoken > 0 ? raw : nil, limit, KMTheme.focus)
            speedBar(l("含处理等待","With processing"), elapsed > 0 ? Int(effective) : nil, limit, KMTheme.success)
            speedBar(l("打字基准","Typing baseline"), speed, limit, KMTheme.outline)
            Divider()
            HStack(spacing: 28) {
                row(l("日均次数","Daily average"), String(format: "%.1f", Double(count.calls)/Double(daysInRange)))
                row(l("单次平均字符","Chars/session"), length)
                row(l("单次平均录音","Avg. recording"), average)
            }
        }.settingsCard()
    }

    private func speedBar(_ label: String, _ amount: Int?, _ limit: Int, _ color: Color) -> some View {
        HStack(spacing: 14) {
            Text(label).frame(width: 115, alignment: .leading)
            bar(amount ?? 0, of: limit, tint: color, height: 12)
            Text(amount?.formatted() ?? "—").monospacedDigit().frame(minWidth: 58, alignment: .trailing)
        }.font(KMTheme.control).accessibilityElement(children: .combine)
    }

    private func latency(_ item: Latency) -> String {
        [0.5, 0.95].map { p in
            guard let ms = item.percentile(p) else { return "—" }
            return ms == 120000 ? "120+" : String(format: "%.2f", Double(ms)/1000)
        }.joined(separator: " / ")
    }

    private func performance(_ value: VoiceUsage) -> some View {
        let models = value.models.sorted { $0.key < $1.key }
        let local = models.filter { $0.key.hasPrefix("Local/") }.reduce(0) { $0 + $1.value.calls }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(l("处理性能","Performance")).font(KMTheme.heading)
                Spacer()
                Text(l("本地识别 ","Local ASR  ") + rate(local,value.count.calls)).settingsNote()
            }
            let limit = [value.quality.latency, value.ai, value.write, value.total]
                .compactMap { $0.percentile(0.95) }.max() ?? 0
            HStack(spacing: 6) {
                Spacer()
                Circle().fill(KMTheme.focus).frame(width: 8, height: 8)
                Text(l("中位数","Median"))
                Circle().strokeBorder(KMTheme.warning, lineWidth: 2).frame(width: 11, height: 11).padding(.leading, 8)
                Text("P95")
            }.font(KMTheme.note)
            timing(l("识别","Recognition"), value.quality.latency, limit)
            timing(l("AI 处理","AI processing"), value.ai, limit)
            timing(l("写入","Insertion"), value.write, limit)
            timing(l("总耗时","Total"), value.total, limit)
            Text(l("中位数 / P95，单位为秒，按 50 毫秒分组。总耗时包括等待目标应用返回的时间。",
                   "Median / P95 in seconds, grouped in 50 ms bins. Total includes waiting for the destination app.")).settingsNote()
            if !models.isEmpty {
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        Text(l("识别模型","ASR model")).frame(maxWidth: .infinity, alignment: .leading)
                        Text(l("次数","Sessions"))
                        Text("P50 / P95")
                        Text(l("手动纠正率","Corrections"))
                        Text(l("观察覆盖","Coverage"))
                        Text(l("已验证写入","Verified"))
                    }.foregroundStyle(KMTheme.body)
                    ForEach(models, id: \.key) { name, model in
                        GridRow {
                            Text(name).lineLimit(1).truncationMode(.middle).help(name)
                            Text(model.calls.formatted())
                            Text(latency(model.latency))
                            Text(rate(model.corrected,model.observed))
                            Text("\(model.observed)/\(model.eligible)")
                            Text(rate(model.verified,model.attempted))
                        }
                    }
                }.font(KMTheme.note).monospacedDigit()
            }
        }.settingsCard()
    }

    private func timing(_ title: String, _ value: Latency, _ limit: Int) -> some View {
        HStack(spacing: 14) {
            Text(title).frame(width: 115, alignment: .leading)
            GeometryReader { geometry in
                let width = max(0, geometry.size.width - 14)
                ZStack(alignment: .leading) {
                    Capsule().fill(KMTheme.line.opacity(0.65)).frame(height: 2)
                    if let median = value.percentile(0.5), let p95 = value.percentile(0.95), limit > 0 {
                        let left = width * CGFloat(median) / CGFloat(limit)
                        let right = width * CGFloat(p95) / CGFloat(limit)
                        Capsule().fill(KMTheme.focus.opacity(0.55)).frame(width: right - left, height: 4)
                            .offset(x: left + 7)
                        Circle().fill(KMTheme.card).frame(width: 14, height: 14)
                            .overlay(Circle().strokeBorder(KMTheme.warning, lineWidth: 2))
                            .offset(x: right)
                        Circle().fill(KMTheme.focus).frame(width: 8, height: 8).offset(x: left + 3)
                    }
                }
                .frame(height: 17)
                .animation(reduced ? nil : .smooth(duration: 0.32), value: value.bins)
            }.frame(height: 17).accessibilityHidden(true)
            Text(latency(value)).monospacedDigit().frame(minWidth: 110, alignment: .trailing)
        }.font(KMTheme.control).accessibilityElement(children: .combine)
    }

    private var activity: some View {
        let peak = max(1, (0..<84).map { days[today-$0]?.count.calls ?? 0 }.max() ?? 0)
        let streak = (0..<days.count).prefix { days[today-$0] != nil }.count
        return HStack(spacing: 28) {
            VStack(alignment: .leading, spacing: 12) {
                Text(l("最近 12 周","Last 12 weeks")).font(KMTheme.heading)
                HStack(spacing: 5) {
                    ForEach(0..<12, id: \.self) { week in
                        VStack(spacing: 5) {
                            ForEach(0..<7, id: \.self) { index in
                                cell(today-83+week*7+index, peak: peak)
                            }
                        }
                    }
                }
            }
            VStack(spacing: 14) {
                row(l("连续使用天数","Current streak (days)"), streak.formatted())
                row(l("累计活跃天数","Active days"), days.count.formatted())
                row(l("单日最高次数","Best day"), (days.values.map(\.count.calls).max() ?? 0).formatted())
                row(l("已学习词条","Learned terms"), learned.formatted())
                row(l("累计纠正建议采纳率","Lifetime suggestions accepted"), rate(metrics.approved,metrics.reviewed))
            }
        }.settingsCard()
    }

    private func cell(_ day: Int, peak: Int) -> some View {
        let n = days[day]?.count.calls ?? 0
        let title = date(day).formatted(date: .abbreviated, time: .omitted) + " · \(n)"
        return RoundedRectangle(cornerRadius: 3)
            .fill(n == 0 ? KMTheme.line : KMTheme.focus.opacity(0.25 + 0.75 * Double(n) / Double(peak)))
            .frame(width: 14, height: 14).help(title).accessibilityLabel(title)
    }
}

private struct UsageChart: View {
    let values: [Int]
    let labels: [String]
    @State private var hover: Int?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Chart {
            ForEach(values.indices, id: \.self) { i in
                AreaMark(x: .value("Date", i), y: .value("Total", values[i]))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(LinearGradient(colors: [KMTheme.focus.opacity(0.24), KMTheme.focus.opacity(0.01)],
                                                     startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Date", i), y: .value("Total", values[i]))
                    .interpolationMethod(.monotone).foregroundStyle(KMTheme.focus).lineStyle(.init(lineWidth: 2.5))
                    .accessibilityLabel(labels[i])
                if values.count <= 7 || hover == i {
                    PointMark(x: .value("Date", i), y: .value("Total", values[i])).foregroundStyle(KMTheme.focus)
                }
            }
            if let hover, values.indices.contains(hover) {
                RuleMark(x: .value("Date", hover)).foregroundStyle(KMTheme.outline)
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Text(labels[hover] + " · " + values[hover].formatted())
                            .font(KMTheme.badge).padding(6).background(KMTheme.raised, in: KMTheme.fieldShape)
                    }
            }
        }
        .chartXScale(range: .plotDimension(startPadding: 22, endPadding: 22))
        .chartXAxis {
            AxisMarks(values: Array(stride(from: 0, to: labels.count, by: max(1, (labels.count+6)/7)))) { mark in
                if let i = mark.as(Int.self), labels.indices.contains(i) { AxisValueLabel(centered: false, anchor: .top) { Text(labels[i]) } }
            }
        }
        .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
        .chartXSelection(value: $hover)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                    if case .active(let point) = phase, let frame = proxy.plotFrame, geometry[frame].contains(point),
                       let x: Double = proxy.value(atX: point.x - geometry[frame].minX) {
                        hover = Int(x.rounded())
                    } else { hover = nil }
                }
            }
        }
        .onChange(of: labels) { hover = nil }
        .animation(reduced ? nil : .smooth(duration: 0.32), value: values)
    }
}

private struct TypingCalibration: View {
    let chinese: Bool
    @Binding var speed: Int
    @State private var input = ""
    @State private var started: ContinuousClock.Instant?
    @State private var result: Int?
    @State private var invalid = false
    @FocusState private var focused: Bool
    private var sample: String {
        chinese ? "今天的会议已经结束，请把讨论结果整理成一份简短的工作计划。" :
            "The meeting is over. Please turn the notes into a short plan for next week."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if invalid {
                Text(chinese ? "超出每分钟 10–600 字范围，请重新测速。" : "Outside 10–600 characters/min. Try again.").settingsNote()
            }
            if let result {
                Text(chinese ? "测速结果：每分钟 \(result) 字" : "Result: \(result) characters/min")
                Button(chinese ? "应用结果" : "Use result") {
                    speed = result
                    self.result = nil
                }
            } else if started != nil {
                Text(sample).fixedSize(horizontal: false, vertical: true)
                TextField(chinese ? "照上方文字输入" : "Type the text above", text: $input, axis: .vertical)
                    .focused($focused).lineLimit(2...4)
                    .onChange(of: input) { _, value in
                        guard value == sample, let started else { return }
                        let seconds = (ContinuousClock.now - started) / .seconds(1)
                        let measured = Int(Double(sample.count) * 60 / max(0.1, seconds))
                        if (10...600).contains(measured) { result = measured } else { invalid = true }
                        self.started = nil
                    }
            }
            Button(started == nil ? (chinese ? "开始打字测速" : "Start typing test") : (chinese ? "重新计时" : "Restart")) {
                invalid = false
                input = ""
                result = nil
                started = .now
                focused = true
            }
        }
    }
}
