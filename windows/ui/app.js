"use strict";
(() => {

const main = document.querySelector("#main");
const nav = document.querySelector("#nav");
const connectionDot = document.querySelector("#connectionDot");
const pages = [
  ["home", "Подключение", "\uE768"], ["countries", "Страны", "\uE774"], ["speed", "Скорость", "\uEC4A"],
  ["routes", "Маршруты", "\uE8B1"], ["subscription", "Подписки", "\uE71B"], ["proxy", "Прокси", "\uE950"],
];
let state = { profiles: [], rules: [], servers: [], active: "", selected: "" };
let page = "home", error = "", busy = false, editor = null;
let check = null, speedID = "", speedStatus = "", speedResult = null;
let listing = null, statusText = "", scanTime = 0, hiddenOpen = false;
let lastHome = new Map(), expanded = new Set(), search = "";
let cache = { delays: {}, missed: {}, unavailable: {} };
let grouped = read("grouped", false), flatSort = read("flatSort", "provider"), groupedSort = read("groupedSort", "delay");
let indexed = [], regions = [], displayByName = new Map();
let api, events;

function read(key, fallback) {
  try { return JSON.parse(localStorage.getItem("linia:" + key)) ?? fallback; }
  catch { return fallback; }
}
function write(key, value) {
  try { localStorage.setItem("linia:" + key, JSON.stringify(value)); } catch {}
}
function node(tag, props = {}, ...children) {
  const element = document.createElement(tag);
  for (const [key, value] of Object.entries(props)) {
    if (key in element) element[key] = value;
    else element.setAttribute(key, value);
  }
  for (const child of children.flat(Infinity)) {
    if (child !== null && child !== undefined && child !== false) element.append(child);
  }
  return element;
}
const icon = value => node("span", { className: "icon", "aria-hidden": "true" }, value);
const button = (label, action, settings = {}) => node("button", { type: "button", onclick: action, ...settings }, label);
const select = (options, value, props = {}) => {
  const picker = node("select", props, options.map(([key, title]) => node("option", { value: key }, title)));
  picker.value = value;
  return picker;
};
const field = (label, input) => node("label", { className: "field" }, node("small", {}, label), input);
const active = () => state.profiles.find(item => item.id === state.active);
const storageKey = () => "latency:" + state.active;
const count = number => new Intl.NumberFormat("ru").format(number);
const chosen = () => displayByName.get(state.selected);
const notice = () => node("p", { id: "error", className: "error", role: "alert" }, error);

function showError(message) {
  error = message ? String(message?.message || message) : "";
  const target = document.querySelector("#error");
  if (target) target.textContent = error;
}
function go(destination) {
  page = destination;
  error = "";
  editor = null;
  render();
  main.scrollTop = 0;
  if (page === "countries" && state.servers.length && !check?.sweep && Date.now() - scanTime >= 120_000) {
    if (check) stopPing();
    startSweep();
  }
  if (page === "home") homePing();
}
function update(snapshot) {
  const changed = state.active !== snapshot.active;
  const serversChanged = changed || snapshot.servers.length !== state.servers.length ||
    snapshot.servers.some((server, index) => server.name !== state.servers[index]?.name || server.type !== state.servers[index]?.type);
  state = snapshot;
  if (changed) {
    const saved = read(storageKey(), {});
    cache = Object.fromEntries(["delays", "missed", "unavailable"].map(key => [key, Object.assign(Object.create(null), saved[key])]));
    expanded.clear();
    scanTime = 0;
    statusText = "";
    hiddenOpen = false;
    lastHome.clear();
  }
  if (serversChanged) indexServers();
}
async function operation(run, success) {
  if (busy) return;
  busy = true;
  showError("");
  try {
    const snapshot = await run();
    if (snapshot?.profiles) update(snapshot);
    if (success) success();
    else render();
  } catch (problem) { showError(problem); }
  finally { busy = false; }
}
function render() {
  listing = null;
  nav.replaceChildren(...pages.map(([id, title, glyph]) => {
    const child = button([icon(glyph), title], () => go(id), { className: "nav-item" });
    if (page === id) child.setAttribute("aria-current", "page");
    return child;
  }));
  connectionDot.classList.toggle("active", state.connected);
  connectionDot.replaceChildren(node("span"), state.global ? "VPN подключён" : state.connected ? "Маршруты активны" : "VPN выключен");
  main.setAttribute("aria-busy", "false");
  const view = { home: homePage, countries: countryPage, speed: speedPage, routes: routesPage, subscription: profilesPage, proxy: profilesPage }[page]();
  main.replaceChildren(view);
  if (listing) paintList();
}

function homePage() {
  const server = chosen();
  const action = state.global ? "Отключить VPN" : "Подключить VPN";
  const label = !active() ? "Добавьте подписку" : state.global ? "VPN подключён" : "Подключитесь к VPN";
  const detail = server ? server.country + " · " + server.label : "Импортируйте ссылку или добавьте отдельный прокси.";
  const hero = node("section", { className: "card hero" },
    node("div", { className: "orbit", "aria-hidden": "true" }, node("i"), node("i"), node("i"), node("b", {}, icon("\uE8D7"))),
    node("div", { className: state.connected ? "pill active" : "pill" }, node("span"), state.connected ? (state.global ? "Туннель активен" : "Только маршруты приложений") : "VPN выключен"),
    node("h2", {}, label), node("p", { className: "muted" }, detail),
    node("div", { className: "inline" },
      button(active() ? action : "Импортировать подписку", async () => {
        if (!active()) { go("subscription"); return; }
        const status = document.querySelector("#homeStatus");
        if (status) status.textContent = "Переключаем соединение…";
        await operation(() => api.ToggleVPN(), () => { render(); homePing(true); });
        if (status?.isConnected) status.textContent = "";
      }, { className: "primary" }),
      server ? button(homeLatencyLabel(), () => homePing(true), { id: "homeLatency", title: "Измерить пинг выбранного сервера" }) : null,
    ),
  );
  const link = (label, detail, destination) => button([node("strong", {}, label), node("small", {}, detail)], () => go(destination));
  return node("section", { className: "page" }, node("h1", {}, "Подключение"), hero,
    node("p", { id: "homeStatus", className: "state-message", role: "status" }), notice(),
    node("div", { className: "cards" },
      link("Страны", server?.country || "Выбрать сервер", "countries"),
      link("Проверить скорость", "Загрузка, отдача и задержка", "speed"),
      link("Маршруты", "VPN, прокси или напрямую", "routes")));
}
function homeLatencyLabel() {
  const value = cache.delays[state.selected];
  if (value) return count(value) + " мс";
  if (cache.unavailable[state.selected]) return "Нет ответа";
  return "Измерить пинг";
}
function homePing(force = false) {
  const server = chosen();
  if (!server || check?.sweep || !force && Date.now() - (lastHome.get(server.name) || 0) < 30_000) return;
  if (check) {
    if (!force) return;
    stopPing();
  }
  startPing([{ region: server.region, primary: server.name }], false);
}
function indexServers() {
  const names = new Intl.DisplayNames("ru", { type: "region", fallback: "none" });
  const english = new Intl.DisplayNames("en", { type: "region", fallback: "none" });
  const chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
  const terms = [["амстердам", "NL"], ["берлин", "DE"], ["франкфурт", "DE"], ["москва", "RU"], ["хельсинки", "FI"], ["стокгольм", "SE"], ["лондон", "GB"], ["сша", "US"], ["оаэ", "AE"]];
  for (const first of chars) for (const second of chars) {
    const id = first + second;
    for (const word of [names.of(id), english.of(id)]) {
      if (word?.length >= 4 && word.toUpperCase() !== id) terms.push([word.toLowerCase(), id]);
    }
  }
  terms.sort((a, b) => b[0].length - a[0].length);
  const groups = new Map();
  indexed = state.servers.map(server => {
    const mark = server.name.match(/[\u{1F1E6}-\u{1F1FF}]{2}/u)?.[0];
    let region = mark && [...mark].map(char => String.fromCharCode(char.codePointAt(0) - 0x1F1E6 + 65)).join("");
    if (!region || !names.of(region)) region = terms.find(([word]) => server.name.toLowerCase().includes(word))?.[1] || "";
    const country = region ? names.of(region) || region : "Другие локации";
    const flag = region ? String.fromCodePoint(...[...region].map(char => char.charCodeAt(0) - 65 + 0x1F1E6)) : "◇";
    const label = mark ? server.name.replace(mark, "").trim() || server.name : server.name;
    const item = { ...server, region, country, flag, label };
    if (!groups.has(region)) groups.set(region, { region, country, flag, servers: [] });
    groups.get(region).servers.push(item);
    return item;
  });
  regions = [...groups.values()];
  displayByName = new Map(indexed.map(server => [server.name, server]));
}
function countryPage() {
  if (!active()) {
    return node("section", { className: "page" }, node("h1", {}, "Страны"),
      node("div", { className: "card" }, node("p", {}, "Список появится после импорта профиля."), node("br"), button("Импортировать подписку", () => go("subscription"))), notice());
  }
  const order = select(sortOptions(), grouped ? groupedSort : flatSort, { "aria-label": "Сортировка", id: "sortMode" });
  order.onchange = () => {
    if (grouped) { groupedSort = order.value; write("groupedSort", groupedSort); }
    else { flatSort = order.value; write("flatSort", flatSort); }
    scroll.scrollTop = 0;
    buildRows();
  };
  const input = node("input", { type: "search", placeholder: "Страна или сервер", value: search, "aria-label": "Страна или сервер" });
  input.oninput = () => { search = input.value; scroll.scrollTop = 0; buildRows(); };
  const checkButton = button(check ? "Отменить" : "Проверить все страны", () => { if (check?.sweep) stopPing(); else { if (check) stopPing(); startSweep(); } }, { id: "countryCheck" });
  const groupToggle = node("input", { type: "checkbox", checked: grouped });
  groupToggle.onchange = () => {
    grouped = groupToggle.checked;
    write("grouped", grouped);
    order.replaceChildren(...sortOptions().map(([value, name]) => node("option", { value }, name)));
    order.value = grouped ? groupedSort : flatSort;
    scroll.scrollTop = 0;
    buildRows();
  };
  const scroll = node("div", { className: "country-scroll", id: "countryList", role: "list", "aria-label": "Страны и серверы", tabIndex: 0 });
  let scheduled = false;
  scroll.onscroll = () => {
    if (scheduled) return;
    scheduled = true;
    requestAnimationFrame(() => { scheduled = false; if (listing?.scroll === scroll) paintList(); });
  };
  listing = { scroll, rows: [] };
  buildRows(false);
  return node("section", { className: "page country-page" }, node("h1", {}, "Страны"),
    node("div", { className: "country-controls" },
      node("div", { className: "inline" }, input, checkButton),
      node("div", { className: "title-row" }, node("label", { className: "inline" }, groupToggle, "Группировать по странам"), order)),
    node("div", {}, node("p", { id: "pingStatus", className: "state-message", role: "status" }, statusText), notice()), scroll);
}
function sortOptions() {
  const choices = [["provider", "Порядок подписки"], ["delay", "По задержке"], ["name", "По названию"]];
  if (grouped) choices.push(["count", "По числу серверов"]);
  return choices;
}
function best(region) {
  if (cache.missed[region.region]) return Infinity;
  let delay = Infinity;
  for (const server of region.servers) delay = Math.min(delay, cache.delays[server.name] || Infinity);
  return delay;
}
function sortServers(servers, mode) {
  if (mode === "delay") return [...servers].sort((a, b) => (cache.delays[a.name] || Infinity) - (cache.delays[b.name] || Infinity));
  if (mode === "name") return [...servers].sort((a, b) => a.label.localeCompare(b.label, "ru"));
  return servers;
}
function buildRows(paint = true) {
  if (!listing) return;
  const term = search.trim().toLowerCase();
  const hidden = new Set(regions.filter(region => cache.missed[region.region] >= 5).map(region => region.region));
  const matches = server => !term || server.name.toLowerCase().includes(term) || server.country.toLowerCase().includes(term);
  let rows;
  if (grouped) {
    const groups = regions.map(region => ({ ...region, servers: region.servers.filter(matches) })).filter(region => region.servers.length);
    if (groupedSort === "delay") groups.sort((a, b) => best(a) - best(b));
    if (groupedSort === "name") groups.sort((a, b) => a.country.localeCompare(b.country, "ru"));
    if (groupedSort === "count") groups.sort((a, b) => b.servers.length - a.servers.length);
    rows = groups.flatMap(region => [
      { type: "group", region: region.region, item: region },
      ...(expanded.has(region.region) || term ? sortServers(region.servers, groupedSort).map(item => ({ type: "child", region: item.region, item })) : []),
    ]);
  } else {
    rows = sortServers(indexed.filter(matches), flatSort).map(item => ({ type: "server", region: item.region, item }));
  }
  const show = rows.filter(row => !hidden.has(row.region));
  const hide = rows.filter(row => hidden.has(row.region));
  if (hide.length) {
    show.push({ type: "hidden", count: new Set(hide.map(row => row.region)).size });
    if (hiddenOpen || term) show.push(...hide);
  }
  listing.rows = show;
  if (paint) paintList();
}
function paintList() {
  if (!listing) return;
  const { scroll, rows } = listing;
  const first = Math.max(0, Math.min(rows.length, Math.floor(scroll.scrollTop / 61) - 5));
  const last = Math.min(rows.length, first + Math.ceil(scroll.clientHeight / 61) + 13);
  const gap = height => node("div", { style: "height:" + height + "px", "aria-hidden": "true" });
  if (!rows.length) {
    scroll.replaceChildren(node("div", { className: "card muted" }, "Страны и серверы не найдены."));
    return;
  }
  scroll.replaceChildren(gap(first * 61), ...rows.slice(first, last).map(makeCountryRow), gap((rows.length - last) * 61));
}
function makeCountryRow(row) {
  if (row.type === "hidden") return node("div", { className: "country-row", role: "listitem" },
    button("Страны без ответа · " + row.count + (hiddenOpen ? "  ▴" : "  ▾"), () => { hiddenOpen = !hiddenOpen; buildRows(); }, { className: "grow" }));
  const item = row.item;
  const group = row.type === "group";
  const selected = group ? chosen()?.region === row.region : state.selected === item.name;
  const delay = group ? best(item) : cache.delays[item.name];
  const good = Number.isFinite(delay) && delay > 0;
  const timeout = group ? !!cache.missed[item.region] : cache.unavailable[item.name];
  const label = group ? item.country : item.label;
  const subtitle = group ? count(item.servers.length) + " серверов" : item.type;
  const click = group ? () => {
    if (expanded.has(item.region)) expanded.delete(item.region);
    else expanded.add(item.region);
    buildRows();
  } : () => operation(() => api.Select(item.name), () => { buildRows(); });
  return node("div", { className: "country-row " + row.type + (selected ? " selected" : ""), role: "listitem" },
    button([row.type !== "child" ? node("span", { className: "flag", "aria-hidden": "true" }, item.flag) : null,
      node("span", { className: "grow" }, node("strong", {}, label), node("small", {}, subtitle))], click, { className: "server grow", title: label }),
    node("small", { className: "delay" + (good ? " good" : "") }, good ? count(delay) + " мс" : timeout ? "Нет ответа" : "—"),
    group ? node("small", { "aria-hidden": "true" }, expanded.has(item.region) ? "▴" : "▾") :
      button(icon("\uE9D9"), () => { if (!check) startPing([{ region: item.region, primary: item.name }], false); },
        { title: "Измерить пинг сервера", "aria-label": "Измерить пинг сервера", disabled: !!check }));
}
function startSweep() {
  const targets = regions.flatMap(region => {
    if (!region.servers.length) return [];
    const misses = cache.missed[region.region] || 0;
    const offset = (misses * 2) % region.servers.length;
    const trail = [...region.servers.slice(offset), ...region.servers.slice(0, offset)];
    const primary = !misses && chosen()?.region === region.region ? chosen() :
      misses ? trail[0] : sortServers(trail, "delay")[0];
    return [{ region: region.region, primary: primary.name, fallback: trail.find(server => server.name !== primary.name)?.name || "" }];
  });
  startPing(targets, true);
}
function setPingStatus(text) {
  statusText = text;
  const output = document.querySelector("#pingStatus");
  if (output) output.textContent = text;
}
function updatePingButtons() {
  const control = document.querySelector("#countryCheck");
  if (control) control.textContent = check?.sweep ? "Отменить" : "Проверить все страны";
  const home = document.querySelector("#homeLatency");
  if (home) home.textContent = homeLatencyLabel();
  paintList();
}
async function startPing(targets, sweep) {
  if (!targets.length || check) return;
  const token = requestID();
  const current = { token, sweep, total: targets.length, done: 0, verified: 0, outcomes: {} };
  check = current;
  setPingStatus(sweep ? "Измеряем задержку по странам…" : "Измеряем задержку…");
  updatePingButtons();
  try {
    await api.Ping(token, targets);
    if (check !== current) return;
    if (sweep) {
      for (const [region, replied] of Object.entries(current.outcomes)) {
        if (!region) continue;
        if (replied) delete cache.missed[region];
        else cache.missed[region] = Math.min(100_000, (cache.missed[region] || 0) + 1);
      }
      if (current.verified > 0) scanTime = Date.now();
    } else if (current.verified) lastHome.set(targets[0].primary, Date.now());
    write(storageKey(), cache);
    if (!current.verified) setPingStatus("Замер задержки прервался.");
    else setPingStatus(sweep ? "Проверено стран " + current.verified + " из " + current.total : "");
  } catch (problem) {
    if (check === current) setPingStatus(String(problem?.message || problem));
  } finally {
    if (check === current) { check = null; updatePingButtons(); buildRows(); }
  }
}
function receivePings(token, batch) {
  if (check?.token !== token) return;
  for (const sample of batch) {
    if (sample.verified) {
      if (sample.latency) { cache.delays[sample.server] = sample.latency; delete cache.unavailable[sample.server]; }
      else { delete cache.delays[sample.server]; cache.unavailable[sample.server] = true; }
      if (sample.finished) { check.verified++; check.outcomes[sample.region] = sample.latency > 0; }
    }
    if (sample.finished) check.done++;
  }
  if (check.sweep) setPingStatus("Проверено " + check.done + " из " + check.total);
  updatePingButtons();
}
function stopPing() {
  if (!check) return;
  check = null;
  void api.CancelPing();
  setPingStatus("");
  updatePingButtons();
}

function profilesPage() {
  const proxy = page === "proxy";
  const profiles = state.profiles.filter(item => item.kind === page);
  const kind = page;
  const modes = proxy ? [["manual", "Прокси вручную"], ["configuration", "Ссылка сервера или JSON"], ["paste", "Вставить из буфера обмена"]]
    : [["link", "URL подписки"], ["configuration", "Конфигурация или JSON"], ["paste", "Вставить из буфера обмена"]];
  const options = select([["", "Добавить"], ...modes], "", { "aria-label": "Добавить профиль" });
  options.onchange = () => {
    if (options.value === "paste") { options.value = ""; operation(() => api.Paste(kind), () => { editor = null; render(); }); }
    else if (options.value) { editor = { form: options.value, id: "" }; render(); }
  };
  const form = editor || (!proxy && !profiles.length ? { form: "link", id: "" } : null);
  return node("section", { className: "page" },
    node("div", { className: "title-row" }, node("h1", {}, proxy ? "Прокси" : "Подписки"), options), notice(),
    form ? profileForm(form, kind) : null,
    !form && !profiles.length ? node("div", { className: "card" }, node("h2", {}, "Прокси пока нет"),
      node("br"), button("Добавить прокси вручную", () => { editor = { form: "manual", id: "" }; render(); })) : null,
    node("div", {}, profiles.map(profileCard)));
}
function profileForm(form, kind) {
  let fields, send, firstInput;
  if (form.form === "manual") {
    const protocol = select([["socks5", "SOCKS5"], ["http", "HTTP"], ["https", "HTTPS"]], "socks5");
    const name = node("input", { placeholder: "Например, Нидерланды" });
    const host = node("input", { required: true, spellcheck: false, placeholder: "Хост или IP" });
    const port = node("input", { required: true, inputMode: "numeric", placeholder: "1080" });
    const user = node("input", { spellcheck: false, autocomplete: "off" });
    const password = node("input", { type: "password", autocomplete: "new-password" });
    fields = [field("Протокол", protocol), field("Название", name),
      node("div", { className: "form-grid" }, field("Хост", host), field("Порт", port)),
      node("div", { className: "form-grid" }, field("Логин", user), field("Пароль", password))];
    send = () => api.AddProxy({ name: name.value, host: host.value, port: port.value, protocol: protocol.value, user: user.value, password: password.value });
    firstInput = host;
  } else {
    const link = form.form === "link";
    const input = link ? node("input", { type: "password", placeholder: "https://auth…", required: true, autocomplete: "off", spellcheck: false })
      : node("textarea", { required: true, spellcheck: false, placeholder: "Вставьте конфигурацию" });
    fields = [field(link ? (form.id ? "Ссылка для обновления" : "URL подписки") : "Конфигурация профиля", input)];
    send = () => form.id ? api.Refresh(form.id, input.value) : api.Import(input.value, kind);
    firstInput = input;
  }
  const progress = node("small", { role: "status" });
  const submit = node("button", { type: "submit", className: "primary" }, form.form === "manual" ? "Добавить прокси" : "Импортировать");
  const action = async event => {
    event.preventDefault();
    if (busy) return;
    submit.disabled = true;
    progress.textContent = "Проверяем профиль…";
    await operation(send, () => { editor = null; render(); });
    if (submit.isConnected) { submit.disabled = false; progress.textContent = ""; }
  };
  if (editor) requestAnimationFrame(() => firstInput.focus());
  return node("form", { className: "card", onsubmit: action }, node("div", { className: "fields" }, fields),
    node("div", { className: "actions" }, progress, editor ? button("Отмена", () => { editor = null; render(); }) : null, submit));
}
function profileCard(item) {
  const selected = item.id === state.active;
  const legend = item.kind === "proxy" ? item.protocol || "Прокси" : "Серверов " + count(item.count);
  const tools = select([["", "Действия"], ...(item.kind === "subscription" ? [...(item.remote ? [["refresh", "Обновить подписку"]] : []), ["link", "Указать ссылку"]] : []),
    ["copy", "Копировать JSON"], ["remove", "Удалить"]], "", { "aria-label": "Действия с профилем" });
  tools.onchange = () => {
    const command = tools.value;
    tools.value = "";
    if (command === "link") { editor = { form: "link", id: item.id }; render(); }
    if (command === "refresh") operation(() => api.Refresh(item.id, ""));
    if (command === "remove" && window.confirm("Удалить профиль «" + item.title + "»?")) operation(() => api.RemoveProfile(item.id));
    if (command === "copy") api.CopyProfile(item.id).then(() => feedback.textContent = "JSON скопирован").catch(showError);
  };
  const feedback = node("small", { role: "status" });
  const info = item.info || {};
  const usage = info.remaining !== undefined || info.used !== undefined || info.expires ?
    node("div", { className: "meta" },
      node("div", { className: "inline" }, info.remaining !== undefined ? node("b", {}, volume(info.remaining) + " осталось") :
        info.used !== undefined ? node("b", {}, volume(info.used) + " использовано") : null,
      info.expires ? node("span", {}, "До " + new Intl.DateTimeFormat("ru", { dateStyle: "medium" }).format(new Date(info.expires))) : null),
      info.limit > 0 && info.used !== undefined ?
        [node("progress", { value: Math.min(info.limit, info.used), max: info.limit, "aria-label": "Использовано трафика" }),
          node("small", {}, volume(info.used) + " из " + volume(info.limit))] : null) : null;
  return node("article", { className: "card" },
    node("div", { className: "profile-head" }, icon(item.kind === "proxy" ? "\uE950" : "\uE71B"),
      node("div", { className: "grow" }, node("strong", {}, item.title), node("br"), node("small", {}, legend)),
      selected ? node("small", {}, "Выбрано") : button("Использовать", () => operation(() => api.UseProfile(item.id), () => go("home")), { disabled: state.connected, title: state.connected ? "Сначала отключите туннель" : "" }), tools),
    feedback, usage, info.notice ? node("details", {}, node("summary", {}, "Сообщение провайдера"), node("p", { className: "muted" }, info.notice)) : null);
}
function volume(bytes) { return new Intl.NumberFormat("ru", { maximumFractionDigits: 2 }).format(bytes / 1e9) + " ГБ"; }

function routesPage() {
  const proxyItems = state.profiles.filter(item => item.kind === "proxy");
  const kind = select([["application", "Приложение Windows"], ["domain", "Домен"]], "application");
  const modes = [["direct", "Напрямую"], ["vpn", "Всегда через VPN"], ["proxy", "Всегда через прокси"]];
  const mode = select(modes, "direct");
  const proxy = select([["", "Выберите прокси"], ...proxyItems.map(item => [item.id, item.title])], "");
  const target = node("input", { required: true, placeholder: "Путь к приложению .exe", spellcheck: false });
  const browse = button("Выбрать…", async () => {
    try { const file = await api.PickApp(); if (file) target.value = file; } catch (problem) { showError(problem); }
  });
  const proxyField = field("Прокси", proxy);
  proxyField.hidden = true;
  const updateForm = () => {
    const domain = kind.value === "domain";
    browse.hidden = domain;
    mode.disabled = domain;
    if (domain) mode.value = "direct";
    target.placeholder = domain ? "example.com" : "Путь к приложению .exe";
    proxyField.hidden = mode.value !== "proxy";
    proxy.required = mode.value === "proxy";
  };
  kind.onchange = () => { target.value = ""; updateForm(); };
  mode.onchange = updateForm;
  const form = node("form", { className: "card", onsubmit: event => {
    event.preventDefault();
    operation(() => api.AddRule({ kind: kind.value, mode: mode.value, target: target.value, proxyID: mode.value === "proxy" ? proxy.value : "" }));
  }}, node("h2", {}, "Добавить маршрут"), node("div", { className: "fields" },
    node("div", { className: "form-grid" }, field("Объект", kind), field("Трафик", mode)),
    node("div", { className: "inline" }, target, browse), proxyField),
    node("div", { className: "actions" }, node("button", { type: "submit", className: "primary" }, "Сохранить маршрут")));
  const rules = state.rules.map((rule, index) => {
    const heading = rule.kind === "application" ? rule.target.split("\\").at(-1) : rule.target;
    const via = rule.mode === "proxy" ? proxyItems.find(profile => profile.id === rule.proxyID)?.title : null;
    return node("article", { className: "card profile-head" }, node("div", { className: "grow rule-target" },
      node("strong", {}, heading), node("br"),
      node("small", {}, modes.find(([mode]) => mode === rule.mode)?.[1] + (via ? " · " + via : ""))),
      button("Удалить", () => operation(() => api.RemoveRule(index))));
  });
  const protectedApps = state.rules.some(rule => rule.mode !== "direct");
  return node("section", { className: "page" }, node("h1", {}, "Маршруты"),
    node("p", { className: "muted" }, "Приложения с постоянным маршрутом могут использовать VPN или прокси, пока общий VPN выключен."),
    notice(), form, node("div", {}, rules),
    state.connected ? button("Остановить все маршруты", () => operation(() => api.StopRoutes())) :
      protectedApps ? button("Включить маршруты приложений", () => operation(() => api.EnableRoutes())) : null);
}
function speedPage() {
  const metric = (name, value, unit) => node("article", { className: "card metric" }, node("small", {}, name),
    node("output", {}, value ? new Intl.NumberFormat("ru", { maximumFractionDigits: 1 }).format(value) : "—"), node("small", {}, unit));
  return node("section", { className: "page" }, node("h1", {}, "Тест скорости"),
    node("p", { className: "muted" }, state.global ? "VPN подключён" : state.connected ? "Работают маршруты приложений" : "VPN выключен"),
    node("div", { className: "speed-grid" },
      metric("Загрузка", speedResult?.download, "Мбит/с"), metric("Отдача", speedResult?.upload, "Мбит/с"), metric("Задержка", speedResult?.latency, "мс")),
    node("div", { className: "title-row" }, node("div", {}, node("p", { id: "speedStatus", role: "status" }, speedStatus),
      node("small", {}, "Cloudflare · около 13 МБ за тест")),
      speedID ? button("Отменить", () => { speedID = ""; speedStatus = ""; void api.CancelSpeed(); render(); }) :
        button(speedResult ? "Повторить тест" : "Запустить тест", runSpeed, { className: "primary" })), notice());
}
async function runSpeed() {
  if (speedID) return;
  const id = requestID();
  speedID = id;
  speedStatus = "Готовим измерение…";
  speedResult = null;
  showError("");
  render();
  try {
    const result = await api.Speed(id);
    if (speedID !== id) return;
    speedResult = result;
    speedStatus = "Измерение завершено";
  } catch (problem) {
    if (speedID === id) { showError(problem); speedStatus = ""; }
  } finally {
    if (speedID === id) { speedID = ""; if (page === "speed") render(); }
  }
}
document.addEventListener("DOMContentLoaded", async () => {
  api = window.go?.main?.App;
  events = window.runtime;
  if (!api || !events) {
    main.removeAttribute("aria-busy");
    main.replaceChildren(node("p", { className: "error", role: "alert" }, "Не удалось запустить интерфейс приложения."));
    return;
  }
  events.EventsOn("ping:sample", receivePings);
  events.EventsOn("speed:status", (token, text) => {
    if (token !== speedID) return;
    speedStatus = text;
    const output = document.querySelector("#speedStatus");
    if (output) output.textContent = text;
  });
  events.EventsOn("vpn:connection", snapshot => { update(snapshot); if (!editor) render(); });
  try {
    update(await api.Load());
    render();
    update(await api.ResumeRoutes());
    if (!editor) render();
    if (page === "home") homePing();
  } catch (problem) { render(); showError(problem); }
});

function requestID() {
  return Array.from(crypto.getRandomValues(new Uint8Array(16)), value => value.toString(16).padStart(2, "0")).join("");
}
})();
