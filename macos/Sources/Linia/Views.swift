import AppKit
import LiniaKit
import SwiftUI
import UniformTypeIdentifiers

private let accent = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(srgbRed: 0.69, green: 0.84, blue: 0.72, alpha: 1)
        : NSColor(srgbRed: 0.19, green: 0.35, blue: 0.25, alpha: 1)
})
private let accentInk = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(srgbRed: 0.10, green: 0.18, blue: 0.13, alpha: 1)
        : .white
})

struct RootView: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 198)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    if model.isLoaded {
                        switch model.page {
                        case .connection: ConnectionView(model: model)
                        case .countries: CountriesView(model: model)
                        case .speed: SpeedView(model: model)
                        case .rules: RulesView(model: model)
                        case .profile: ProfileView(model: model, kind: .subscription)
                        case .proxies: ProfileView(model: model, kind: .proxy)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 250)
                    }
                }
                .frame(maxWidth: 850, alignment: .leading)
                .padding(.horizontal, 34)
                .padding(.top, 37)
                .padding(.bottom, 30)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 680, minHeight: 470)
        .tint(accent)
        .alert("Линия VPN", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 9) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accentInk)
                    .frame(width: 29, height: 29)
                    .background(accent, in: RoundedRectangle(cornerRadius: 9))
                Text("Линия VPN").font(.system(size: 15, weight: .semibold))
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 16)

            ForEach([AppModel.Page.connection, .countries, .speed, .rules], id: \.self) { page in
                navigationButton(page)
            }
            Spacer()
            navigationButton(.profile)
            navigationButton(.proxies)
        }
        .padding(.horizontal, 13)
        .padding(.top, 44)
        .padding(.bottom, 13)
        .frame(maxHeight: .infinity)
        .background(.regularMaterial)
    }

    private func navigationButton(_ page: AppModel.Page) -> some View {
        Button {
            model.page = page
        } label: {
            Label {
                Text(page.title).fontWeight(model.page == page ? .semibold : .regular)
            } icon: {
                Image(systemName: page.icon).frame(width: 18)
            }
            .font(.system(size: 13))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .padding(.horizontal, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(model.page == page ? .primary : .secondary)
        .background(.primary.opacity(model.page == page ? 0.085 : 0), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityAddTraits(model.page == page ? .isSelected : [])
    }
}

private struct ScreenTitle: View {
    let title: String
    var description: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 31, weight: .semibold))
                .tracking(-1.25)
                .accessibilityAddTraits(.isHeader)
            if let description { Text(description).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MainButton: View {
    let title: String
    let icon: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .fontWeight(.semibold)
                .foregroundStyle(disabled ? Color.secondary : accentInk)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(accent)
        .disabled(disabled)
    }
}

private struct Surface: ViewModifier {
    var radius: CGFloat = 12

    func body(content: Content) -> some View {
        content
            .background(.primary.opacity(0.027), in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(.primary.opacity(0.09), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

private struct TileIcon: View {
    let icon: String
    var flag = ""

    var body: some View {
        Group {
            if flag.isEmpty {
                Image(systemName: icon).foregroundStyle(accent)
            } else {
                Text(flag).font(.system(size: 21))
            }
        }
        .frame(width: 32, height: 32)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}

private struct ConnectionView: View {
    let model: AppModel

    private var status: String {
        if model.working { return "Переключаем соединение…" }
        if model.routingOnly { return "VPN только для выбранных приложений" }
        return model.globalVPN ? "VPN подключён" : "VPN выключен"
    }

    private var action: String {
        if model.selected == nil { return "Добавить подписку" }
        if model.routingOnly { return "Включить VPN для всех" }
        if model.globalVPN && model.hasProtectedApps { return "Отключить общий VPN" }
        return model.globalVPN ? "Отключить VPN" : "Подключить VPN"
    }

    var body: some View {
        ScreenTitle(title: "Подключение")
            .task(id: model.selected?.id) { model.refreshHomePing() }

        HStack {
            VStack(alignment: .leading, spacing: 8) {
                Label(status, systemImage: "circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(model.active ? accent : .secondary)
                Text(model.routingOnly ? "По правилам" : (model.globalVPN ? model.selected?.country ?? "VPN" : "Подключитесь к VPN"))
                    .font(.system(size: 36, weight: .semibold))
                    .tracking(-1.65)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let selected = model.selected {
                    HStack(spacing: 9) {
                        Text(model.globalVPN ? selected.location : selected.country + " · " + selected.location)
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                        ping(selected)
                    }
                } else {
                    Text("Добавьте подписку или прокси, чтобы выбрать сервер.")
                        .foregroundStyle(.secondary)
                }
                MainButton(title: action, icon: model.selected == nil ? "link" : "power",
                           disabled: model.working || model.importing || model.savingRules) {
                    Task { await model.toggle() }
                }
                .padding(.top, 7)
            }
            .zIndex(1)
            Spacer(minLength: 0)
        }
        .padding(23)
        .frame(minHeight: 194)
        .background(alignment: .trailing) {
            Orbit(connected: model.active)
                .frame(width: 235, height: 198)
                .padding(.trailing, 10)
        }
        .background(accent.opacity(model.active ? 0.16 : 0.085))
        .clipShape(RoundedRectangle(cornerRadius: 16))

        VStack(spacing: 9) {
            shortcut("Выбрать страну", model.selected?.country ?? "Список серверов подписки",
                     page: .countries, icon: "globe", flag: model.selected?.flag ?? "")
            HStack(spacing: 9) {
                shortcut("Проверить скорость", "Загрузка, отдача и задержка", page: .speed, icon: AppModel.Page.speed.icon)
                shortcut("Маршруты приложений", model.rules.isEmpty ? "VPN, прокси или напрямую" : "Правил: \(model.rules.count)",
                         page: .rules, icon: AppModel.Page.rules.icon)
            }
        }
    }

    private func ping(_ server: VPNServer) -> some View {
        let delay = model.delays[server.name]
        return Button {
            model.checkServer(server)
        } label: {
            Label(delay.map { "\($0) мс" } ?? (model.pingRunning ? "Замер…" : (model.unavailable.contains(server.name) ? "Нет ответа" : "Пинг —")), systemImage: "waveform.path")
                .font(.caption.weight(.medium)).monospacedDigit()
                .padding(.horizontal, 7).padding(.vertical, 4)
                .foregroundStyle(delay == nil ? .secondary : accent)
                .background(.primary.opacity(0.06), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(model.pingRunning || model.working)
        .help("Измерить пинг выбранного сервера")
    }

    private func shortcut(_ title: String, _ detail: String, page: AppModel.Page, icon: String, flag: String = "") -> some View {
        Button {
            model.page = page
        } label: {
            HStack(spacing: 10) {
                TileIcon(icon: icon, flag: flag)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).fontWeight(.semibold)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(Surface())
    }
}

private struct Orbit: View {
    let connected: Bool

    var body: some View {
        ZStack {
            ForEach(Array([225.0, 187.0, 148.0, 111.0].enumerated()), id: \.offset) { index, width in
                Ellipse()
                    .stroke(accent.opacity(connected ? 0.45 : 0.25), lineWidth: 1)
                    .frame(width: width, height: width * 0.55 + Double(index) * 2)
                    .rotationEffect(.degrees(-31))
            }
            Circle().fill(accent.opacity(0.7)).frame(width: 7, height: 7).offset(x: 66, y: -42)
            Image(systemName: connected ? "checkmark.shield" : "shield")
                .font(.system(size: 27, weight: .light))
                .foregroundStyle(accent)
                .frame(width: 61, height: 61)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(accent.opacity(0.32), lineWidth: 1) }
                .rotationEffect(.degrees(-8))
        }
        .accessibilityHidden(true)
    }
}

private struct CountriesView: View {
    let model: AppModel
    @AppStorage("groupCountries") private var grouped = false
    @AppStorage("groupedCountrySort") private var groupedSort: DirectorySort = .latency
    @AppStorage("flatServerSort") private var flatSort: DirectorySort = .subscription
    @State private var search = ""
    @State private var expanded: Set<String> = []
    @State private var hiddenExpanded = false

    private enum Row: Identifiable {
        case country(VPNCountry)
        case server(VPNServer)

        var id: String {
            switch self {
            case .country(let country): return "country:" + country.id
            case .server(let server): return "server:" + server.id
            }
        }

        var isServer: Bool {
            if case .server = self { return true }
            return false
        }

        var region: String {
            switch self {
            case .country(let country): return country.id
            case .server(let server): return server.region
            }
        }
    }

    private var currentSort: DirectorySort { grouped ? groupedSort : flatSort }

    var body: some View {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = rows(matching: term)
        let hiddenRegions = model.availability.hiddenRegions
        let visible = rows.filter { !hiddenRegions.contains($0.region) }
        let hidden = rows.filter { hiddenRegions.contains($0.region) }
        let hiddenCount = Set(hidden.map(\.region)).count
        ScreenTitle(title: "Страны")
            .task { model.checkCountriesIfNeeded() }

        if model.profile == nil {
            VStack(alignment: .leading, spacing: 10) {
                Label("Список появится после импорта", systemImage: "globe")
                    .font(.headline)
                Button("Импортировать подписку") { model.page = .profile }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(17)
            .modifier(Surface())
        } else {
            toolbar
            PingStatus(model: model)
            if rows.isEmpty {
                Text("Страны и серверы не найдены.").foregroundStyle(.secondary)
            }
            if !visible.isEmpty { list(visible, searching: !term.isEmpty) }
            if !hidden.isEmpty {
                hiddenSection(hidden, count: hiddenCount, searching: !term.isEmpty)
            }
        }
    }

    private var toolbar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Страна или сервер", text: $search)
                        .textFieldStyle(.plain)
                        .accessibilityLabel("Страна или сервер")
                }
                .padding(9)
                .modifier(Surface(radius: 8))
                Button {
                    if model.pingRunning { model.cancelPings() }
                    else { model.checkCountries() }
                } label: {
                    Label(model.pingRunning ? "Отменить" : "Проверить все страны",
                          systemImage: model.pingRunning ? "xmark" : "waveform.path")
                }
                .controlSize(.large)
                .disabled(model.working || model.countries.isEmpty)
            }
            HStack {
                Toggle("Группировать по странам", isOn: $grouped)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Spacer()
                Menu {
                    let choices: [DirectorySort] = grouped ? [.latency, .name, .serverCount, .subscription] : [.subscription, .latency, .name]
                    ForEach(choices, id: \.self) { order in
                        Button {
                            if grouped { groupedSort = order } else { flatSort = order }
                        } label: {
                            if currentSort == order { Label(order.title, systemImage: "checkmark") }
                            else { Text(order.title) }
                        }
                    }
                } label: {
                    Label(currentSort.title, systemImage: "arrow.up.arrow.down")
                }
                .fixedSize()
                .accessibilityLabel("Сортировка")
                .accessibilityValue(currentSort.title)
            }
        }
    }

    private func rows(matching term: String) -> [Row] {
        let delays = model.sortingDelays
        if grouped {
            let matching = term.isEmpty ? model.countries : model.countries.compactMap { $0.matching(term) }
            return groupedSort.countries(matching, delays: delays, availability: model.availability).flatMap { country in
                var rows: [Row] = [.country(country)]
                if expanded.contains(country.id) || !term.isEmpty {
                    rows += groupedSort.servers(country.servers, delays: delays).map(Row.server)
                }
                return rows
            }
        }

        let all = model.profile?.servers ?? []
        guard !term.isEmpty else { return flatSort.servers(all, delays: delays).map(Row.server) }
        let countryMatches = Set(model.countries.lazy.filter { $0.name.localizedStandardContains(term) }.map(\.id))
        let matching = all.filter { countryMatches.contains($0.region) || $0.name.localizedStandardContains(term) }
        return flatSort.servers(matching, delays: delays).map(Row.server)
    }

    private func list(_ rows: [Row], searching: Bool) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(rows) { row in
                VStack(spacing: 0) {
                    if row.id != rows.first?.id {
                        Divider().padding(.leading, grouped && row.isServer ? 54 : 0)
                    }
                    switch row {
                    case .country(let country): countryRow(country, searching: searching)
                    case .server(let server): serverRow(server, showsFlag: !grouped)
                    }
                }
            }
        }
        .modifier(Surface())
    }

    private func hiddenSection(_ rows: [Row], count: Int, searching: Bool) -> some View {
        let open = hiddenExpanded || searching
        return VStack(alignment: .leading, spacing: 9) {
            Button {
                hiddenExpanded.toggle()
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "wifi.slash")
                    Text("Страны без ответа · \(count)").fontWeight(.semibold)
                    Spacer()
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(searching)
            .accessibilityValue(open ? "Развёрнуто" : "Свёрнуто")
            .help("Страны попадают сюда после пяти проверок подряд без ответа.")
            .modifier(Surface())
            if open { list(rows, searching: searching) }
        }
    }

    private func countryRow(_ country: VPNCountry, searching: Bool) -> some View {
        let chosen = model.selected?.region == country.id
        return Button {
            if expanded.contains(country.id) { expanded.remove(country.id) } else { expanded.insert(country.id) }
        } label: {
            HStack(spacing: 11) {
                TileIcon(icon: "globe", flag: country.flag)
                VStack(alignment: .leading, spacing: 2) {
                    Text(country.name).fontWeight(.semibold)
                    Text("Серверов: \(country.servers.count)" + (chosen ? (model.active ? " · Подключено" : " · Выбрано") : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.availability.misses[country.id, default: 0] > 0 && !model.pingRunning {
                    Text("Нет ответа").font(.caption).foregroundStyle(.secondary)
                } else if let value = country.bestDelay(in: model.delays) {
                    Text("\(value) мс").foregroundStyle(accent).monospacedDigit()
                }
                Image(systemName: expanded.contains(country.id) || searching ? "chevron.up" : "chevron.down")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(11)
            .contentShape(Rectangle())
            .background(accent.opacity(chosen ? 0.09 : 0))
        }
        .buttonStyle(.plain)
    }

    private func serverRow(_ server: VPNServer, showsFlag: Bool) -> some View {
        let name = showsFlag ? server.displayName : server.location
        return HStack(spacing: 10) {
            Button {
                Task { await model.select(server) }
            } label: {
                HStack(spacing: 10) {
                    if showsFlag { TileIcon(icon: "globe", flag: server.flag) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name.isEmpty ? server.name : name)
                            .fontWeight(model.selected == server ? .semibold : .regular)
                            .lineLimit(2)
                        Text(server.type).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.selected == server {
                        Image(systemName: "checkmark").foregroundStyle(accent)
                            .accessibilityLabel("Выбран")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.working || model.savingRules)
            if let delay = model.delays[server.name] {
                Text("\(delay) мс").font(.caption).monospacedDigit().foregroundStyle(accent)
            } else if model.unavailable.contains(server.name) {
                Text("Нет ответа").font(.caption).foregroundStyle(.secondary)
            }
            Button {
                model.checkServer(server)
            } label: { Image(systemName: "waveform.path") }
            .help("Измерить пинг сервера")
            .accessibilityLabel("Измерить пинг сервера")
            .disabled(model.pingRunning || model.working)
        }
        .padding(.leading, showsFlag ? 11 : 54)
        .padding(.trailing, 11)
        .padding(.vertical, 8)
    }
}

private struct PingStatus: View {
    let model: AppModel

    var body: some View {
        if !model.pingStatus.isEmpty {
            Text(model.pingStatus).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private extension DirectorySort {
    var title: String {
        switch self {
        case .subscription: return "Порядок подписки"
        case .latency: return "По задержке"
        case .name: return "По названию"
        case .serverCount: return "По числу серверов"
        }
    }
}

private struct SpeedView: View {
    let model: AppModel

    var body: some View {
        ScreenTitle(title: "Тест скорости")
        Label(model.routingOnly ? "Работают только маршруты приложений" :
                (model.globalVPN ? "VPN включён · " + (model.selected?.country ?? "") : "VPN выключен"),
              systemImage: model.active ? "checkmark.shield" : "network")
            .foregroundStyle(.secondary)
        HStack(spacing: 13) {
            metric("Загрузка", "arrow.down", value: model.speedResult?.download, unit: "Мбит/с")
            Divider().frame(height: 75)
            metric("Отдача", "arrow.up", value: model.speedResult?.upload, unit: "Мбит/с")
            Divider().frame(height: 75)
            metric("Задержка", "waveform.path", value: model.speedResult?.latency, unit: "мс")
        }
        .padding(17)
        .modifier(Surface())
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                if !model.speedStatus.isEmpty {
                    Text(model.speedStatus).fontWeight(.medium)
                }
                Text("Cloudflare · около 13 МБ за тест").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.speedRunning {
                ProgressView().controlSize(.small)
                Button("Отменить") { model.cancelSpeed() }.controlSize(.large)
            } else {
                MainButton(title: model.speedResult == nil ? "Запустить тест" : "Повторить тест", icon: "gauge.with.dots.needle.67percent",
                           disabled: model.working || model.savingRules) {
                    model.testSpeed()
                }
            }
        }
        if let message = model.speedError {
            Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.red)
        }
    }

    private func metric(_ title: String, _ icon: String, value: Double?, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: icon).font(.callout).foregroundStyle(.secondary)
            Text(value.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "—")
                .font(.system(size: 39, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
            Text(unit).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RulesView: View {
    let model: AppModel
    @State private var adding = false
    @State private var editing: RouteRule?
    @State private var kind: RouteRule.Kind = .application
    @State private var mode: RouteRule.Mode = .vpn
    @State private var proxyID: UUID?
    @State private var domain = ""
    @State private var appURL: URL?

    var body: some View {
        HStack(alignment: .top) {
            ScreenTitle(title: "Маршруты", description: "Выберите, как сайты и приложения выходят в интернет.")
            MainButton(title: "Добавить правило", icon: "plus", disabled: adding || model.savingRules || model.working) {
                openEditor(nil)
            }
        }
        if model.hasProtectedApps {
            HStack {
                Label(model.active ? "Правила приложений работают" : "Правила приложений приостановлены",
                      systemImage: model.active ? "checkmark.shield" : "pause.circle")
                Spacer()
                Button(model.active ? "Остановить все маршруты" : "Включить правила") {
                    Task {
                        if model.active { await model.stopAllRoutes() }
                        else { await model.enableRules() }
                    }
                }
                .disabled(model.working || model.savingRules)
            }
            .padding(12)
            .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        }
        if adding { editor }
        if let message = model.rulesError {
            Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.red)
        }
        if model.rules.isEmpty && !adding { Text("Пока нет правил.").foregroundStyle(.secondary) }
        ForEach([RouteRule.Kind.application, .domain], id: \.self) { group in
            let rules = model.rules.filter { $0.kind == group }
            if !rules.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(group == .domain ? "Сайты и поддомены" : "Приложения").font(.headline)
                    VStack(spacing: 0) {
                        ForEach(rules) { rule in
                            HStack {
                                TileIcon(icon: group == .domain ? "globe" : "app")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rule.title).fontWeight(.medium)
                                    Text(routeTitle(rule)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Menu {
                                    Button("Изменить") { openEditor(rule) }
                                    Button("Удалить правило", role: .destructive) { Task { await model.removeRule(rule) } }
                                } label: { Image(systemName: "ellipsis") }
                                .fixedSize()
                                .accessibilityLabel("Управление правилом \(rule.title)")
                                .disabled(model.savingRules || model.working)
                            }
                            .padding(10)
                            if rule != rules.last { Divider() }
                        }
                    }
                    .modifier(Surface())
                }
            }
        }
    }

    private func routeTitle(_ rule: RouteRule) -> String {
        switch rule.mode {
        case .direct: return "Напрямую"
        case .vpn: return "Всегда через VPN"
        case .proxy:
            return "Прокси · " + (model.proxies.first { $0.id == rule.proxyID }?.title ?? "Источник недоступен")
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            if editing == nil {
                Picker("Тип правила", selection: $kind) {
                    Text("Приложение").tag(RouteRule.Kind.application)
                    Text("Сайт").tag(RouteRule.Kind.domain)
                }
                .pickerStyle(.segmented)
            }
            if kind == .application {
                HStack {
                    Text(appURL?.deletingPathExtension().lastPathComponent ?? editing?.title ?? "Приложение Mac")
                    Spacer()
                    if editing == nil { Button("Выбрать приложение…", action: chooseApp) }
                }
                Picker("Маршрут", selection: $mode) {
                    Text("Напрямую").tag(RouteRule.Mode.direct)
                    Text("Всегда через VPN").tag(RouteRule.Mode.vpn)
                    Text("Всегда через прокси").tag(RouteRule.Mode.proxy)
                }
                if mode == .proxy {
                    if model.proxies.isEmpty {
                        Button("Добавить прокси…") { model.page = .proxies }
                    } else {
                        Picker("Прокси", selection: $proxyID) {
                            Text("Выберите прокси").tag(nil as UUID?)
                            ForEach(model.proxies) { proxy in Text(proxy.title).tag(Optional(proxy.id)) }
                        }
                    }
                }
                if mode != .direct {
                    Text("Линия включает маршруты для выбранных приложений, даже когда общий VPN выключен. Для этого Линия должна быть запущена.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                TextField("Домен сайта, например example.ru", text: $domain)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Text("Сайт и его поддомены открываются напрямую. Маршрут приложения с режимом «Всегда через…» имеет приоритет.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Отмена") { adding = false; model.rulesError = nil }.disabled(model.savingRules)
                Button("Сохранить", action: save).keyboardShortcut(.defaultAction)
                    .disabled(model.savingRules || model.working || !canSave)
            }
        }
        .padding(13)
        .modifier(Surface())
    }

    private var canSave: Bool {
        if kind == .domain { return !domain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return (appURL != nil || editing != nil) && (mode != .proxy || proxyID != nil)
    }

    private func openEditor(_ rule: RouteRule?) {
        editing = rule
        kind = rule?.kind ?? .application
        mode = rule?.mode ?? .vpn
        proxyID = rule?.proxyID
        domain = rule?.kind == .domain ? rule?.target ?? "" : ""
        appURL = nil
        model.rulesError = nil
        adding = true
    }

    private func save() {
        guard canSave, !model.working, !model.savingRules else { return }
        do {
            let rule: RouteRule
            let proxy = mode == .proxy ? proxyID : nil
            if kind == .domain { rule = try RouteRule.domain(domain) }
            else if let editing { rule = editing.replacingRoute(mode, proxyID: proxy) }
            else if let appURL { rule = try RouteRule.application(appURL, mode: mode, proxyID: proxy) }
            else { return }
            Task {
                if await model.addRule(rule) {
                    if let editing, editing.id != rule.id { await model.removeRule(editing) }
                    adding = false
                }
            }
        } catch { model.rulesError = error.localizedDescription }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.begin { response in
            if response == .OK { appURL = panel.url }
        }
    }
}

private struct ProfileView: View {
    private enum Form { case link, configuration, manual }
    let model: AppModel
    let kind: Subscription.Kind

    @State private var form: Form? = nil
    @State private var link = ""
    @State private var configuration = ""
    @State private var replacing: UUID?
    @State private var scheme: ManualProxy.Scheme = .socks5
    @State private var host = ""
    @State private var port = ""
    @State private var user = ""
    @State private var password = ""
    @State private var name = ""
    @State private var copied: UUID?
    @State private var removal: Subscription?
    @State private var expandedNotices: Set<UUID> = []
    @FocusState private var focusLink: Bool

    private var isProxy: Bool { kind == .proxy }

    var body: some View {
        let items = isProxy ? model.proxies : model.profiles.filter { $0.kind == .subscription }
        HStack(alignment: .top, spacing: 10) {
            ScreenTitle(title: isProxy ? "Прокси" : "Подписки")
            Menu {
                if isProxy {
                    Button { show(.manual) } label: { Label("Прокси вручную", systemImage: "slider.horizontal.3") }
                } else {
                    Button { show(.link) } label: { Label("URL подписки", systemImage: "link") }
                }
                Button(action: paste) { Label("Вставить из буфера обмена", systemImage: "clipboard") }
                Button { show(.configuration) } label: { Label("Ссылка сервера или JSON", systemImage: "doc.text") }
            } label: { Label("Добавить", systemImage: "plus") }
            .fixedSize()
            .disabled(model.importing)
        }

        if let form = form ?? (items.isEmpty && !isProxy ? .link : nil) { editor(form) }

        if let message = model.importError {
            Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.red)
        }

        if isProxy && items.isEmpty && form == nil {
            VStack(alignment: .leading, spacing: 10) {
                Text("Прокси пока нет").font(.headline)
                Text("Добавьте сервер, чтобы подключить через него VPN или выбрать его в маршруте приложения.")
                    .foregroundStyle(.secondary)
                Button("Добавить прокси вручную") { show(.manual) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .modifier(Surface())
        }
        ForEach(items) { item in card(item) }
    }

    private func card(_ item: Subscription) -> some View {
        let selected = model.profile?.id == item.id
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                TileIcon(icon: item.kind == .subscription ? "square.stack" : "server.rack")
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.title).fontWeight(.semibold).lineLimit(2)
                    Text(item.kind == .subscription ? "Серверов: \(item.servers.count)" : (item.servers.first?.type ?? "Прокси"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selected { Label("Выбрано", systemImage: "checkmark").font(.caption).foregroundStyle(accent) }
                if !selected {
                    Button("Использовать") { model.useProfile(item) }
                        .disabled(model.active || model.importing || model.working)
                        .help(model.active ? "Для смены профиля остановите туннель" : "Выбрать этот профиль для VPN")
                }
                Menu {
                    if item.kind == .subscription {
                        if item.remoteURL != nil {
                            Button("Обновить подписку") { Task { await model.refresh(item) } }
                        }
                        Button(item.remoteURL == nil ? "Указать ссылку" : "Заменить ссылку") {
                            show(.link)
                            replacing = item.id
                        }
                    }
                    Button("Копировать JSON") {
                        if model.copyProfile(item) { copied = item.id }
                    }
                    Button("Удалить", role: .destructive) { removal = item }
                        .disabled((selected && model.active) || model.rules.contains(where: { $0.proxyID == item.id }))
                } label: { Image(systemName: "ellipsis") }
                .fixedSize().accessibilityLabel("Действия с профилем")
                .disabled(model.importing)
            }
            if selected && model.active && model.profiles.count > 1 {
                Button("Остановить туннель для смены профиля") { Task { await model.stopAllRoutes() } }
                    .buttonStyle(.link)
            }
            if copied == item.id { Text("JSON скопирован").font(.caption).foregroundStyle(accent) }
            if let info = item.info { metadata(info, id: item.id) }
        }
        .padding(14)
        .modifier(Surface())
        .confirmationDialog("Удалить профиль «\(item.title)»?", isPresented: Binding(
            get: { removal?.id == item.id }, set: { if !$0 && removal?.id == item.id { removal = nil } }
        )) {
            Button("Удалить профиль", role: .destructive) { model.removeProfile(item); removal = nil }
            Button("Отмена", role: .cancel) { removal = nil }
        }
    }

    @ViewBuilder private func metadata(_ info: SubscriptionInfo, id: UUID) -> some View {
        if info.used != nil || info.remaining != nil || info.expires != nil {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .top) {
                    if let remaining = info.remaining {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(volume(remaining)).font(.title2.weight(.semibold)).monospacedDigit()
                            Text("Осталось трафика").font(.caption).foregroundStyle(.secondary)
                        }
                    } else if let used = info.used {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(volume(used)).font(.title2.weight(.semibold)).monospacedDigit()
                            Text("Использовано").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let expires = info.expires {
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(expires, format: .dateTime.day().month(.abbreviated).year()).fontWeight(.medium)
                            Text("Действует до").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let used = info.used, let limit = info.limit {
                    ProgressView(value: Double(min(used, limit)), total: Double(limit))
                        .accessibilityLabel("Использовано трафика")
                    Text("Использовано \(volume(used)) из \(volume(limit))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(11)
            .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
        }
        if let notice = info.notice {
            DisclosureGroup(isExpanded: Binding(get: { expandedNotices.contains(id) }, set: {
                if $0 { expandedNotices.insert(id) } else { expandedNotices.remove(id) }
            })) {
                Text(verbatim: notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            } label: { Text("Сообщение провайдера").fontWeight(.medium) }
        }
    }

    private func volume(_ bytes: UInt64) -> String {
        if bytes < 1000_000_000 {
            return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .decimal)
        }
        return (Double(bytes) / 1000_000_000).formatted(.number.precision(.fractionLength(0...2))) + " ГБ"
    }

    private func editor(_ form: Form) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch form {
            case .link:
                Text(replacing == nil ? "URL подписки" : "Ссылка для обновления").fontWeight(.semibold)
                SecureField("https://auth…", text: $link)
                    .textFieldStyle(.roundedBorder).controlSize(.large)
                    .accessibilityLabel("Ссылка доступа")
                    .focused($focusLink)
                    .onSubmit(submitLink)
                actions("Импортировать", enabled: !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, submit: submitLink)
            case .configuration:
                TextEditor(text: $configuration)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 85)
                    .accessibilityLabel("Ссылка сервера или JSON")
                    .modifier(Surface(radius: 7))
                actions("Добавить", enabled: !configuration.isEmpty, submit: submitConfiguration)
            case .manual:
                Picker("Протокол", selection: $scheme) {
                    ForEach(ManualProxy.Scheme.allCases, id: \.self) { scheme in
                        Text(scheme.rawValue.uppercased()).tag(scheme)
                    }
                }
                .pickerStyle(.segmented)
                TextField("Название", text: $name)
                HStack {
                    TextField("Хост или IP", text: $host)
                    TextField("Порт", text: $port).frame(width: 75)
                }
                HStack {
                    TextField("Имя пользователя", text: $user)
                    SecureField("Пароль", text: $password)
                }
                if !port.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && proxyPort == nil {
                    Text("Укажите порт от 1 до 65535.").font(.caption).foregroundStyle(.secondary)
                }
                actions("Добавить прокси", enabled: !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && proxyPort != nil,
                        submit: submitProxy)
            }
        }
        .disabled(model.importing)
        .textFieldStyle(.roundedBorder)
        .padding(13)
        .modifier(Surface())
    }

    private func actions(_ title: String, enabled: Bool, submit: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            if model.importing { ProgressView().controlSize(.small) }
            if form != nil { Button("Отмена") { form = nil; clearForm() } }
            MainButton(title: title, icon: "plus", disabled: !enabled || model.importing || model.working, action: submit)
        }
    }

    private func show(_ mode: Form) {
        clearForm()
        form = mode
        model.importError = nil
        if mode == .link { focusLink = true }
    }

    private func clearForm() {
        link = ""
        configuration = ""
        host = ""
        port = ""
        user = ""
        password = ""
        name = ""
        replacing = nil
    }

    private func finish(_ success: Bool) {
        if success { form = nil; clearForm() }
    }

    private func submitLink() {
        guard !link.isEmpty, !model.importing else { return }
        let current = link
        let target = replacing
        Task { finish(await model.importSubscription(current, replacing: target)) }
    }

    private func submitConfiguration() {
        let value = configuration
        Task { finish(await model.pasteProfile(value, as: kind)) }
    }

    private func paste() {
        guard let value = NSPasteboard.general.string(forType: .string) else {
            model.importError = "В буфере обмена нет текста."
            return
        }
        Task { finish(await model.pasteProfile(value, as: kind)) }
    }

    private var proxyPort: Int? { ManualProxy.portNumber(from: port) }

    private func submitProxy() {
        guard let number = proxyPort else { return }
        do {
            let proxy = try ManualProxy(scheme: scheme, host: host, port: number, user: user, password: password, name: name)
            Task { finish(await model.addProxy(proxy)) }
        } catch { model.importError = error.localizedDescription }
    }
}
