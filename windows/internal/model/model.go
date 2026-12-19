package model

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode"
)

const (
	MaxSubscription = 5 * 1024 * 1024
	MaxRequest      = 32 * 1024 * 1024
	Adapter         = "Linia VPN"
	MainGroup       = "LINIA"
)

type Server struct {
	Name string `json:"name"`
	Type string `json:"type"`
}

func (s Server) Valid() bool {
	if !ValidName(s.Name) {
		return false
	}
	switch strings.ToLower(s.Type) {
	case "direct", "reject", "rejectdrop", "pass", "compatible", "relay", "urltest", "selector", "loadbalance", "fallback", "dns":
		return false
	}
	switch strings.ToUpper(s.Name) {
	case "DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE", "GLOBAL", MainGroup:
		return false
	}
	return true
}

func ValidName(name string) bool {
	return name != "" && len(name) <= 2048 && !strings.ContainsFunc(name, unicode.IsControl)
}

type Info struct {
	Used      *uint64    `json:"used,omitempty"`
	Remaining *uint64    `json:"remaining,omitempty"`
	Limit     *uint64    `json:"limit,omitempty"`
	Expires   *time.Time `json:"expires,omitempty"`
	Notice    string     `json:"notice,omitempty"`
}

type Profile struct {
	ID      string   `json:"id"`
	Kind    string   `json:"kind"`
	Title   string   `json:"title"`
	Source  string   `json:"source,omitempty"`
	Content []byte   `json:"content"`
	Servers []Server `json:"servers"`
	Info    Info     `json:"info"`
}

type Rule struct {
	Kind    string `json:"kind"`
	Target  string `json:"target"`
	Mode    string `json:"mode"`
	ProxyID string `json:"proxyID,omitempty"`
}

var (
	validID         = regexp.MustCompile("^[0-9a-f]{32}$")
	driveExecutable = regexp.MustCompile(`(?i)^[a-z]:\\[^<>:"|?*]+\.exe$`)
	domainLabel     = regexp.MustCompile("^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")
)

func (r Rule) Command() (string, error) {
	if len(r.Target) > 1024 || strings.ContainsAny(r.Target, ",\r\n") || strings.ContainsFunc(r.Target, unicode.IsControl) {
		return "", errors.New("Недопустимый адрес или путь в маршруте.")
	}
	var matcher string
	switch r.Kind {
	case "domain":
		labels := strings.Split(r.Target, ".")
		if len(labels) < 2 || !slices.ContainsFunc(labels, func(label string) bool {
			return strings.ContainsAny(label, "abcdefghijklmnopqrstuvwxyz")
		}) || slices.ContainsFunc(labels, func(label string) bool { return !domainLabel.MatchString(label) }) {
			return "", errors.New("Введите домен, например example.com.")
		}
		matcher = "DOMAIN-SUFFIX,"
		if r.Mode != "direct" {
			return "", errors.New("Для домена доступен прямой маршрут.")
		}
	case "application":
		if !driveExecutable.MatchString(r.Target) {
			return "", errors.New("Выберите локальный файл приложения .exe.")
		}
		matcher = "PROCESS-PATH,"
	default:
		return "", errors.New("Неизвестный тип маршрута.")
	}
	group := "DIRECT"
	switch r.Mode {
	case "direct":
	case "vpn":
		group = MainGroup
	case "proxy":
		if !validID.MatchString(r.ProxyID) {
			return "", errors.New("Выберите сохранённый прокси.")
		}
		group = ProxyGroup(r.ProxyID)
	default:
		return "", errors.New("Неизвестный режим маршрута.")
	}
	return matcher + r.Target + "," + group, nil
}

type Provider struct {
	ID      string `json:"id"`
	Server  string `json:"server"`
	Content []byte `json:"content"`
}

type Start struct {
	ID      string     `json:"id"`
	Content []byte     `json:"content"`
	Server  string     `json:"server"`
	Global  bool       `json:"global"`
	Rules   []Rule     `json:"rules"`
	Proxies []Provider `json:"proxies"`
}

func (s Start) Validate() error {
	if !validID.MatchString(s.ID) || !ValidName(s.Server) || !ValidContent(s.Content) || len(s.Proxies) > 32 {
		return errors.New("Не удалось прочитать профиль VPN.")
	}
	ids := make(map[string]bool)
	size := len(s.Content)
	for _, proxy := range s.Proxies {
		if !validID.MatchString(proxy.ID) || !ValidName(proxy.Server) || !ValidContent(proxy.Content) || ids[proxy.ID] {
			return errors.New("Один из прокси не удалось прочитать.")
		}
		ids[proxy.ID] = true
		size += len(proxy.Content)
	}
	if size > MaxRequest*2/3 {
		return errors.New("Слишком большой набор профилей VPN.")
	}
	if len(s.Rules) > 100 {
		return errors.New("Поддерживается до 100 правил маршрутизации.")
	}
	for _, rule := range s.Rules {
		if _, err := rule.Command(); err != nil {
			return err
		}
		if rule.Mode == "proxy" && !ids[rule.ProxyID] {
			return errors.New("Прокси для маршрута отсутствует.")
		}
	}
	return nil
}

type Request struct {
	Action string `json:"action"`
	ID     string `json:"id"`
	Server string `json:"server,omitempty"`
	Start  *Start `json:"start,omitempty"`
}

type Reply struct {
	Error   string `json:"error,omitempty"`
	Latency int    `json:"latency,omitempty"`
}

func NewID() string {
	var bytes [16]byte
	rand.Read(bytes[:])
	return hex.EncodeToString(bytes[:])
}

func ValidContent(data []byte) bool { return len(data) > 0 && len(data) <= MaxSubscription }
func ProxyGroup(id string) string   { return MainGroup + "-" + id }
func ProviderFile(id string) string { return "proxy-" + id + ".yaml" }

type ManualProxy struct {
	Name     string `json:"name"`
	Protocol string `json:"protocol"`
	Host     string `json:"host"`
	Port     string `json:"port"`
	User     string `json:"user"`
	Password string `json:"password"`
}

func (p ManualProxy) Configuration() ([]byte, error) {
	switch p.Protocol {
	case "http", "https", "socks5":
	default:
		return nil, errors.New("Выберите HTTP, HTTPS или SOCKS5.")
	}
	host := strings.Trim(strings.TrimSpace(p.Host), "[]")
	if host == "" || len(host) > 253 || strings.ContainsAny(host, "/\\,@") || strings.ContainsFunc(host, func(r rune) bool {
		return unicode.IsSpace(r) || unicode.IsControl(r)
	}) {
		return nil, errors.New("Введите имя хоста или IP-адрес.")
	}
	rawPort := strings.TrimFunc(p.Port, func(r rune) bool { return unicode.IsSpace(r) || r == 0x200b || r == 0xfeff })
	port := 0
	for _, digit := range rawPort {
		if digit < '0' || digit > '9' || port > 65535 {
			return nil, errors.New("Укажите порт от 1 до 65535.")
		}
		port = port*10 + int(digit-'0')
	}
	if port == 0 || port > 65535 {
		return nil, errors.New("Укажите порт от 1 до 65535.")
	}
	label := strings.TrimSpace(p.Name)
	if label == "" {
		label = fmt.Sprintf("%s:%d", host, port)
	}
	if !(Server{Name: label, Type: p.Protocol}).Valid() {
		return nil, errors.New("Укажите допустимое имя прокси.")
	}
	kind := strings.ReplaceAll(p.Protocol, "https", "http")
	settings := map[string]any{"name": label, "type": kind, "server": host, "port": port}
	if p.Protocol == "https" {
		settings["tls"] = true
	}
	if p.User != "" || p.Password != "" {
		settings["username"] = p.User
		settings["password"] = p.Password
	}
	if kind == "socks5" {
		settings["udp"] = true
	}
	return json.Marshal(map[string]any{"proxies": []map[string]any{settings}})
}

func CleanAppPath(value string) string {
	value = strings.Trim(strings.TrimSpace(value), "\"")
	return filepath.Clean(strings.ReplaceAll(value, "/", "\\"))
}
