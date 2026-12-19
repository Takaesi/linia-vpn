package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/wailsapp/wails/v2/pkg/runtime"
	"linia.dev/windows/internal/engine"
	"linia.dev/windows/internal/model"
	"linia.dev/windows/internal/system"
)

type library struct {
	Profiles     []model.Profile   `json:"profiles"`
	Active       string            `json:"active"`
	Selections   map[string]string `json:"selections"`
	Rules        []model.Rule      `json:"rules"`
	RoutesPaused bool              `json:"routesPaused"`
}

type profileRow struct {
	ID       string     `json:"id"`
	Kind     string     `json:"kind"`
	Title    string     `json:"title"`
	Count    int        `json:"count"`
	Protocol string     `json:"protocol,omitempty"`
	Remote   bool       `json:"remote"`
	Info     model.Info `json:"info"`
}

type Snapshot struct {
	Profiles  []profileRow   `json:"profiles"`
	Active    string         `json:"active"`
	Servers   []model.Server `json:"servers"`
	Selected  string         `json:"selected"`
	Rules     []model.Rule   `json:"rules"`
	Connected bool           `json:"connected"`
	Global    bool           `json:"global"`
}

type App struct {
	ctx                      context.Context
	cancel                   context.CancelFunc
	dir, program             string
	initial                  sync.Once
	loadError                error
	command                  sync.Mutex
	mu                       sync.Mutex
	data                     library
	session                  model.Start
	checkCancel, speedCancel context.CancelFunc
	checkToken, speedToken   string
	probeMu                  sync.Mutex
	probe                    *probeEntry
}

type probeEntry struct {
	core    *engine.Engine
	servers []model.Server
	content []byte
	leases  int
}

func newApp() (*App, error) {
	base, err := os.UserConfigDir()
	if err != nil {
		return nil, err
	}
	exe, err := os.Executable()
	if err != nil {
		return nil, err
	}
	dir := filepath.Join(base, "Linia VPN")
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	return &App{dir: dir, program: filepath.Join(filepath.Dir(exe), "mihomo.exe")}, nil
}

func (a *App) startup(ctx context.Context) {
	a.ctx, a.cancel = context.WithCancel(ctx)
	go a.watch()
}

func (a *App) shutdown(context.Context) {
	if a.cancel != nil {
		a.cancel()
	}
	a.mu.Lock()
	session := a.session.ID
	a.mu.Unlock()
	if session != "" {
		ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
		_, _ = system.Call(ctx, model.Request{Action: "stop", ID: session})
		cancel()
	}
	a.probeMu.Lock()
	defer a.probeMu.Unlock()
	if a.probe != nil {
		a.probe.core.Close()
		a.probe = nil
	}
}

func (a *App) Load() (Snapshot, error) {
	a.initial.Do(func() {
		file := filepath.Join(a.dir, "profiles.json")
		data, err := os.ReadFile(file)
		var saved library
		if err == nil && json.Unmarshal(data, &saved) != nil {
			a.loadError = errors.New("Не удалось прочитать сохранённые профили.")
		} else if err != nil && !errors.Is(err, os.ErrNotExist) {
			a.loadError = errors.New("Не удалось открыть сохранённые профили.")
		}
		if saved.Selections == nil {
			saved.Selections = map[string]string{}
		}
		a.mu.Lock()
		a.data = saved
		a.mu.Unlock()
	})
	return a.snapshot(), a.loadError
}

func (a *App) snapshot() Snapshot {
	a.mu.Lock()
	defer a.mu.Unlock()
	result := Snapshot{
		Active: a.data.Active, Connected: a.session.ID != "", Global: a.session.Global,
		Profiles: make([]profileRow, 0, len(a.data.Profiles)), Servers: []model.Server{}, Rules: append([]model.Rule{}, a.data.Rules...),
	}
	for _, profile := range a.data.Profiles {
		row := profileRow{ID: profile.ID, Kind: profile.Kind, Title: profile.Title, Count: len(profile.Servers), Remote: profile.Source != "", Info: profile.Info}
		if len(profile.Servers) > 0 && profile.Kind == "proxy" {
			row.Protocol = profile.Servers[0].Type
		}
		result.Profiles = append(result.Profiles, row)
		if profile.ID == a.data.Active {
			result.Servers = append(result.Servers, profile.Servers...)
		}
	}
	result.Selected = chosen(result.Servers, a.data.Selections[a.data.Active])
	return result
}

func chosen(servers []model.Server, selection string) string {
	for _, server := range servers {
		if selection == server.Name {
			return selection
		}
	}
	if len(servers) == 0 {
		return ""
	}
	return servers[0].Name
}

func (a *App) current() (library, model.Start) {
	a.mu.Lock()
	defer a.mu.Unlock()
	data := a.data
	data.Profiles = slices.Clone(data.Profiles)
	data.Rules = slices.Clone(data.Rules)
	data.Selections = make(map[string]string, len(a.data.Selections))
	for id, name := range a.data.Selections {
		data.Selections[id] = name
	}
	return data, a.session
}

func find(profiles []model.Profile, id string) (model.Profile, bool) {
	for _, profile := range profiles {
		if profile.ID == id {
			return profile, true
		}
	}
	return model.Profile{}, false
}

func (a *App) save(data library) error {
	content, err := json.Marshal(data)
	if err != nil {
		return err
	}
	temporary, err := os.CreateTemp(a.dir, "profiles-*.tmp")
	if err != nil {
		return errors.New("Не удалось сохранить профили.")
	}
	defer os.Remove(temporary.Name())
	_, writeError := temporary.Write(content)
	closeError := temporary.Close()
	if writeError != nil || closeError != nil || os.Rename(temporary.Name(), filepath.Join(a.dir, "profiles.json")) != nil {
		return errors.New("Не удалось сохранить профили.")
	}
	a.mu.Lock()
	a.data = data
	a.mu.Unlock()
	return nil
}

func (a *App) Import(value, kind string) (Snapshot, error) {
	a.command.Lock()
	defer a.command.Unlock()
	if _, err := a.Load(); err != nil {
		return Snapshot{}, err
	}
	profile, err := model.ParseProfile(a.ctx, value, kind)
	if err != nil {
		return Snapshot{}, err
	}
	return a.addProfile(profile, "")
}

func (a *App) Paste(kind string) (Snapshot, error) {
	text, err := runtime.ClipboardGetText(a.ctx)
	if err != nil || strings.TrimSpace(text) == "" {
		return Snapshot{}, errors.New("В буфере обмена нет текста.")
	}
	return a.Import(text, kind)
}

func (a *App) AddProxy(input model.ManualProxy) (Snapshot, error) {
	a.command.Lock()
	defer a.command.Unlock()
	if _, err := a.Load(); err != nil {
		return Snapshot{}, err
	}
	content, err := input.Configuration()
	if err != nil {
		return Snapshot{}, err
	}
	return a.addProfile(model.Profile{ID: model.NewID(), Kind: "proxy", Title: model.DisplayText(input.Name, 100), Content: content}, "")
}

func (a *App) Refresh(id, value string) (Snapshot, error) {
	a.command.Lock()
	defer a.command.Unlock()
	data, _ := a.current()
	old, present := find(data.Profiles, id)
	if !present || old.Kind != "subscription" {
		return Snapshot{}, errors.New("Подписка отсутствует.")
	}
	source := old.Source
	if strings.TrimSpace(value) != "" {
		source = strings.TrimSpace(value)
	}
	link, err := url.Parse(strings.Replace(source, "https\\:", "https:", 1))
	if err != nil {
		return Snapshot{}, errors.New("Укажите HTTPS-ссылку на подписку.")
	}
	profile, err := model.FetchProfile(a.ctx, link)
	if err != nil {
		return Snapshot{}, err
	}
	return a.addProfile(profile, id)
}

func (a *App) addProfile(profile model.Profile, replacing string) (Snapshot, error) {
	data, session := a.current()
	index := slices.IndexFunc(data.Profiles, func(old model.Profile) bool {
		if replacing != "" {
			return old.ID == replacing
		}
		return old.Kind == profile.Kind && ((profile.Source != "" && old.Source == profile.Source) || bytes.Equal(old.Content, profile.Content))
	})
	if index >= 0 {
		profile.ID = data.Profiles[index].ID
	}
	if index >= 0 && session.ID != "" && data.Active == profile.ID {
		old := data.Profiles[index]
		profile.Content, profile.Servers = old.Content, old.Servers
	} else {
		ctx, cancel := context.WithTimeout(a.ctx, 12*time.Second)
		defer cancel()
		probe, err := a.holdProbe(ctx, profile.Content)
		if err != nil {
			return Snapshot{}, err
		}
		profile.Servers = probe.servers
		a.releaseProbe(probe)
	}
	if profile.Kind == "proxy" && len(profile.Servers) != 1 {
		return Snapshot{}, errors.New("В разделе «Прокси» можно добавить один сервер за раз.")
	}
	if profile.Title == "" || profile.Kind == "proxy" && profile.Title == "Прокси" {
		profile.Title = profile.Servers[0].Name
	}
	if index >= 0 {
		data.Profiles[index] = profile
	} else {
		if len(data.Profiles) >= 32 {
			return Snapshot{}, errors.New("В библиотеке уже 32 профиля.")
		}
		data.Profiles = append(data.Profiles, profile)
	}
	if data.Active == "" {
		data.Active = profile.ID
	}
	if err := a.save(data); err != nil {
		return Snapshot{}, err
	}
	return a.snapshot(), nil
}

func (a *App) UseProfile(id string) (Snapshot, error) {
	a.command.Lock()
	defer a.command.Unlock()
	data, session := a.current()
	if session.ID != "" {
		return Snapshot{}, errors.New("Для смены профиля отключите VPN.")
	}
	if _, ok := find(data.Profiles, id); !ok {
		return Snapshot{}, errors.New("Профиль отсутствует.")
	}
	a.CancelPing()
	data.Active = id
	if err := a.save(data); err != nil {
		return Snapshot{}, err
	}
	return a.snapshot(), nil
}

func (a *App) RemoveProfile(id string) (Snapshot, error) {
	a.command.Lock()
	defer a.command.Unlock()
	data, session := a.current()
	if session.ID != "" && id == data.Active {
		return Snapshot{}, errors.New("Отключите VPN перед удалением активного профиля.")
	}
	for _, rule := range data.Rules {
		if rule.ProxyID == id {
			return Snapshot{}, errors.New("Сначала удалите маршрут, который использует этот прокси.")
		}
	}
	data.Profiles = slices.DeleteFunc(data.Profiles, func(profile model.Profile) bool { return profile.ID == id })
	delete(data.Selections, id)
	if data.Active == id {
		a.CancelPing()
		data.Active = ""
		if len(data.Profiles) > 0 {
			data.Active = data.Profiles[0].ID
		}
	}
	if err := a.save(data); err != nil {
		return Snapshot{}, err
	}
	return a.snapshot(), nil
}

func (a *App) CopyProfile(id string) error {
	data, _ := a.current()
	profile, ok := find(data.Profiles, id)
	if !ok {
		return errors.New("Профиль отсутствует.")
	}
	// The profile interchange format uses seconds since 1 January 2001 for dates.
	var metadata struct {
		Notice  string   `json:"notice,omitempty"`
		Used    *uint64  `json:"used,omitempty"`
		Limit   *uint64  `json:"limit,omitempty"`
		Expires *float64 `json:"expires,omitempty"`
	}
	metadata.Notice, metadata.Used, metadata.Limit = profile.Info.Notice, profile.Info.Used, profile.Info.Limit
	if profile.Info.Expires != nil {
		expires := float64(profile.Info.Expires.Unix() - 978307200)
		metadata.Expires = &expires
	}
	info, err := json.Marshal(metadata)
	if err != nil {
		return err
	}
	out, err := json.MarshalIndent(model.Export{Format: "linia-profile-v1", Name: profile.Title, Kind: profile.Kind, Config: profile.Content, Info: info}, "", "  ")
	if err != nil {
		return err
	}
	return runtime.ClipboardSetText(a.ctx, string(out))
}

func (a *App) Select(name string) (Snapshot, error) {
	a.command.Lock()
	defer a.command.Unlock()
	data, session := a.current()
	profile, ok := find(data.Profiles, data.Active)
	if !ok || !slices.ContainsFunc(profile.Servers, func(server model.Server) bool { return server.Name == name }) {
		return Snapshot{}, errors.New("Сервер отсутствует в профиле.")
	}
	if session.ID != "" {
		a.CancelSpeed()
		ctx, cancel := context.WithTimeout(a.ctx, 5*time.Second)
		defer cancel()
		if _, err := system.Call(ctx, model.Request{Action: "select", ID: session.ID, Server: name}); err != nil {
			return Snapshot{}, err
		}
		a.mu.Lock()
		if a.session.ID == session.ID {
			a.session.Server = name
		}
		a.mu.Unlock()
	}
	data.Selections[data.Active] = name
	if err := a.save(data); err != nil {
		return Snapshot{}, err
	}
	return a.snapshot(), nil
}

func (a *App) ToggleVPN() (Snapshot, error) {
	a.command.Lock()
	defer a.command.Unlock()
	data, session := a.current()
	if session.ID != "" && session.Global && !protected(data.Rules) {
		if err := a.stop(session.ID); err != nil {
			return Snapshot{}, err
		}
	} else {
		if err := a.route(data, session, !session.Global); err != nil {
			return Snapshot{}, err
		}
		data.RoutesPaused = false
		if err := a.save(data); err != nil {
			return Snapshot{}, err
		}
	}
	return a.snapshot(), nil
}

func protected(rules []model.Rule) bool {
	return slices.ContainsFunc(rules, func(rule model.Rule) bool { return rule.Mode != "direct" })
}

func (a *App) ResumeRoutes() (Snapshot, error) {
	a.command.Lock()
	defer a.command.Unlock()
	data, session := a.current()
	if session.ID == "" && protected(data.Rules) && !data.RoutesPaused {
		if err := a.route(data, session, false); err != nil {
			return Snapshot{}, err
		}
	}
	return a.snapshot(), nil
}

func (a *App) EnableRoutes() (Snapshot, error) {
	a.command.Lock()
	defer a.command.Unlock()
	data, session := a.current()
	if !protected(data.Rules) {
		return Snapshot{}, errors.New("Добавьте маршрут через VPN или прокси.")
	}
	if err := a.route(data, session, session.Global); err != nil {
		return Snapshot{}, err
	}
	data.RoutesPaused = false
	if err := a.save(data); err != nil {
		return Snapshot{}, err
	}
	return a.snapshot(), nil
}

func (a *App) StopRoutes() (Snapshot, error) {
	a.command.Lock()
	defer a.command.Unlock()
	data, session := a.current()
	if err := a.stop(session.ID); err != nil {
		return Snapshot{}, err
	}
	data.RoutesPaused = true
	if err := a.save(data); err != nil {
		return Snapshot{}, err
	}
	return a.snapshot(), nil
}

func (a *App) route(data library, session model.Start, global bool) error {
	a.CancelPing()
	a.CancelSpeed()
	profile, ok := find(data.Profiles, data.Active)
	if !ok || len(profile.Servers) == 0 {
		return errors.New("Добавьте подписку или прокси.")
	}
	ctx, cancel := context.WithTimeout(a.ctx, 29*time.Second)
	defer cancel()
	action := "update"
	if session.ID == "" {
		action = "start"
		session = model.Start{
			ID: model.NewID(), Content: profile.Content, Server: chosen(profile.Servers, data.Selections[profile.ID]),
		}
		for _, proxy := range data.Profiles {
			if proxy.Kind == "proxy" && len(proxy.Servers) == 1 {
				session.Proxies = append(session.Proxies, model.Provider{ID: proxy.ID, Server: proxy.Servers[0].Name, Content: proxy.Content})
			}
		}
	}
	session.Global = global
	session.Rules = data.Rules
	if err := session.Validate(); err != nil {
		return err
	}
	if _, err := system.Call(ctx, model.Request{ID: session.ID, Action: action, Start: &session}); err != nil {
		return err
	}
	a.mu.Lock()
	a.session = session
	a.mu.Unlock()
	return nil
}

func (a *App) stop(id string) error {
	if id == "" {
		return nil
	}
	a.CancelPing()
	a.CancelSpeed()
	ctx, cancel := context.WithTimeout(a.ctx, 6*time.Second)
	defer cancel()
	if _, err := system.Call(ctx, model.Request{ID: id, Action: "stop"}); err != nil {
		return err
	}
	a.mu.Lock()
	if a.session.ID == id {
		a.session = model.Start{}
	}
	a.mu.Unlock()
	return nil
}

func (a *App) watch() {
	tick := time.NewTicker(4 * time.Second)
	defer tick.Stop()
	var lastID string
	var misses int
	for {
		select {
		case <-a.ctx.Done():
			return
		case <-tick.C:
			a.mu.Lock()
			id := a.session.ID
			a.mu.Unlock()
			if id == "" || !a.command.TryLock() {
				continue
			}
			if id != lastID {
				lastID, misses = id, 0
			}
			ctx, cancel := context.WithTimeout(a.ctx, 2*time.Second)
			_, err := system.Call(ctx, model.Request{ID: id, Action: "status"})
			cancel()
			if err == nil {
				misses = 0
			} else {
				misses++
			}
			if misses >= 2 {
				a.mu.Lock()
				if a.session.ID == id {
					a.session = model.Start{}
				}
				a.mu.Unlock()
				runtime.EventsEmit(a.ctx, "vpn:connection", a.snapshot())
			}
			a.command.Unlock()
		}
	}
}

func (a *App) PickApp() (string, error) {
	return runtime.OpenFileDialog(a.ctx, runtime.OpenDialogOptions{
		Title:   "Выберите исполняемый файл",
		Filters: []runtime.FileFilter{{DisplayName: "Приложения Windows", Pattern: "*.exe"}},
	})
}

func (a *App) AddRule(rule model.Rule) (Snapshot, error) {
	a.command.Lock()
	defer a.command.Unlock()
	data, session := a.current()
	if rule.Kind == "domain" {
		normalized, err := model.NormalizeDomain(rule.Target)
		if err != nil {
			return Snapshot{}, err
		}
		rule.Target = normalized
	} else {
		rule.Target = model.CleanAppPath(rule.Target)
		if info, err := os.Stat(rule.Target); err != nil || !info.Mode().IsRegular() {
			return Snapshot{}, errors.New("Выберите существующий файл приложения .exe.")
		}
	}
	if _, err := rule.Command(); err != nil {
		return Snapshot{}, err
	}
	if rule.Mode == "proxy" {
		item, ok := find(data.Profiles, rule.ProxyID)
		if !ok || item.Kind != "proxy" {
			return Snapshot{}, errors.New("Выберите сохранённый прокси.")
		}
	} else {
		rule.ProxyID = ""
	}
	updated := data
	updated.Rules = slices.Clone(data.Rules)
	index := slices.IndexFunc(updated.Rules, func(old model.Rule) bool {
		return old.Kind == rule.Kind && strings.EqualFold(old.Target, rule.Target)
	})
	if index >= 0 {
		updated.Rules[index] = rule
	} else {
		updated.Rules = append(updated.Rules, rule)
	}
	if len(updated.Rules) > 100 {
		return Snapshot{}, errors.New("Поддерживается до 100 правил маршрутизации.")
	}
	return a.commitRules(data, updated, session)
}

func (a *App) RemoveRule(index int) (Snapshot, error) {
	a.command.Lock()
	defer a.command.Unlock()
	data, session := a.current()
	if index < 0 || index >= len(data.Rules) {
		return Snapshot{}, errors.New("Маршрут отсутствует.")
	}
	updated := data
	updated.Rules = slices.Delete(slices.Clone(data.Rules), index, index+1)
	return a.commitRules(data, updated, session)
}

func (a *App) commitRules(previous, next library, session model.Start) (Snapshot, error) {
	active := session.ID != ""
	keep := session.Global || protected(next.Rules)
	start := !active && protected(next.Rules) && (!protected(previous.Rules) || !previous.RoutesPaused)
	if active && keep || start {
		if err := a.route(next, session, session.Global); err != nil {
			return Snapshot{}, err
		}
		if start {
			next.RoutesPaused = false
		}
	} else if active {
		if err := a.stop(session.ID); err != nil {
			return Snapshot{}, err
		}
	}
	if err := a.save(next); err != nil {
		_, current := a.current()
		if active {
			_ = a.route(previous, current, session.Global)
		} else if start {
			_ = a.stop(current.ID)
		}
		return Snapshot{}, err
	}
	return a.snapshot(), nil
}

func (a *App) holdProbe(ctx context.Context, content []byte) (*probeEntry, error) {
	a.probeMu.Lock()
	defer a.probeMu.Unlock()
	if a.probe != nil && a.probe.core.Running() && bytes.Equal(a.probe.content, content) {
		a.probe.leases++
		return a.probe, nil
	}
	core, servers, err := engine.Open(ctx, a.program, a.dir, model.Start{Content: content})
	if err != nil {
		return nil, err
	}
	previous := a.probe
	a.probe = &probeEntry{core: core, servers: servers, content: content, leases: 1}
	if previous != nil && previous.leases == 0 {
		go previous.core.Close()
	}
	return a.probe, nil
}

func (a *App) releaseProbe(probe *probeEntry) {
	a.probeMu.Lock()
	probe.leases--
	unused := probe.leases == 0
	current := a.probe == probe
	a.probeMu.Unlock()
	if !unused {
		return
	}
	if !current {
		probe.core.Close()
		return
	}
	time.AfterFunc(28*time.Second, func() {
		a.probeMu.Lock()
		if a.probe != probe || probe.leases != 0 {
			a.probeMu.Unlock()
			return
		}
		a.probe = nil
		a.probeMu.Unlock()
		probe.core.Close()
	})
}

func (a *App) Ping(token string, targets []model.Target) error {
	data, session := a.current()
	item, ok := find(data.Profiles, data.Active)
	if !ok || len(targets) == 0 || len(targets) > 512 || len(token) > 80 {
		return errors.New("Нет серверов для проверки.")
	}
	names := make(map[string]bool, len(item.Servers))
	for _, server := range item.Servers {
		names[server.Name] = true
	}
	for _, target := range targets {
		if !names[target.Primary] || target.Fallback != "" && (!names[target.Fallback] || target.Fallback == target.Primary) {
			return errors.New("Выбранный сервер отсутствует в профиле.")
		}
	}
	ctx, cancel := context.WithCancel(a.ctx)
	a.mu.Lock()
	if a.checkCancel != nil {
		a.checkCancel()
	}
	a.checkCancel, a.checkToken = cancel, token
	a.mu.Unlock()
	defer cancel()
	defer func() {
		a.mu.Lock()
		if a.checkToken == token {
			a.checkCancel = nil
		}
		a.mu.Unlock()
	}()
	var probe *probeEntry
	if session.ID == "" {
		var err error
		probe, err = a.holdProbe(ctx, item.Content)
		if err != nil {
			return err
		}
		defer a.releaseProbe(probe)
	}
	model.CheckLatency(ctx, targets, func(ctx context.Context, server string) (int, error) {
		if probe != nil {
			return probe.core.Ping(ctx, server)
		}
		deadline, done := context.WithTimeout(ctx, 4200*time.Millisecond)
		defer done()
		reply, err := system.Call(deadline, model.Request{ID: session.ID, Action: "ping", Server: server})
		return reply.Latency, err
	}, func(batch []model.Sample) {
		runtime.EventsEmit(a.ctx, "ping:sample", token, batch)
	})
	return nil
}

func (a *App) CancelPing() {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.checkCancel != nil {
		a.checkCancel()
		a.checkCancel = nil
	}
}

func (a *App) Speed(token string) (model.Speed, error) {
	ctx, cancel := context.WithTimeout(a.ctx, 50*time.Second)
	defer cancel()
	a.mu.Lock()
	if a.speedCancel != nil {
		a.speedCancel()
	}
	a.speedCancel, a.speedToken = cancel, token
	a.mu.Unlock()
	defer func() {
		a.mu.Lock()
		if a.speedToken == token {
			a.speedCancel = nil
		}
		a.mu.Unlock()
	}()
	return model.MeasureSpeed(ctx, func(status string) { runtime.EventsEmit(a.ctx, "speed:status", token, status) })
}

func (a *App) CancelSpeed() {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.speedCancel != nil {
		a.speedCancel()
		a.speedCancel = nil
	}
}
