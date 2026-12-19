package model

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"math"
	"mime"
	"net/http"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

type Export struct {
	Format string          `json:"format"`
	Name   string          `json:"name"`
	Kind   string          `json:"kind"`
	Config []byte          `json:"configuration"`
	Info   json.RawMessage `json:"info,omitempty"`
}

func ParseProfile(ctx context.Context, input, kind string) (Profile, error) {
	value := strings.TrimSpace(input)
	if value == "" {
		return Profile{}, errors.New("Вставьте ссылку или конфигурацию.")
	}
	if len(value) > 2*MaxSubscription {
		return Profile{}, errors.New("Конфигурация слишком большая.")
	}
	if kind != "proxy" && kind != "subscription" {
		return Profile{}, errors.New("Выберите раздел для импорта.")
	}
	input = strings.Replace(value, "https\\:", "https:", 1)
	var exported Export
	if json.Unmarshal([]byte(input), &exported) == nil && exported.Format == "linia-profile-v1" {
		if exported.Kind != kind {
			return Profile{}, errors.New("Откройте раздел, указанный в экспортированном профиле.")
		}
		if !ValidContent(exported.Config) {
			return Profile{}, errors.New("Конфигурация пуста или превышает 5 МБ.")
		}
		info := parseExportInfo(exported.Info)
		return Profile{ID: NewID(), Kind: kind, Title: DisplayText(exported.Name, 100), Content: exported.Config, Info: info}, nil
	}
	link, err := url.Parse(input)
	if err == nil && link.Hostname() != "" && !strings.ContainsAny(input, "\n\r") {
		switch link.Scheme {
		case "http", "socks5", "https":
			if kind == "proxy" {
				if (link.Path != "" && link.Path != "/") || link.RawQuery != "" {
					return Profile{}, errors.New("Для прокси укажите хост и порт.")
				}
				if link.Port() == "" {
					return Profile{}, errors.New("В ссылке прокси нужен порт.")
				}
				proxy := ManualProxy{Name: link.Fragment, Host: link.Hostname(), Protocol: link.Scheme, Port: link.Port()}
				if link.User != nil {
					proxy.User = link.User.Username()
					proxy.Password, _ = link.User.Password()
				}
				content, err := proxy.Configuration()
				if err != nil {
					return Profile{}, err
				}
				name := proxy.Name
				if strings.TrimSpace(name) == "" {
					name = link.Hostname()
				}
				return Profile{ID: NewID(), Kind: kind, Title: name, Content: content}, nil
			}
			if link.Scheme != "https" {
				return Profile{}, errors.New("Вставьте HTTPS-ссылку на подписку.")
			}
			return FetchProfile(ctx, link)
		}
	}
	content := []byte(input)
	if !ValidContent(content) {
		return Profile{}, errors.New("Конфигурация превышает 5 МБ.")
	}
	name := "Импорт конфигурации"
	if kind == "proxy" {
		name = "Прокси"
	}
	info, title := SubscriptionInfo(nil, content)
	if title != "" {
		name = title
	}
	return Profile{ID: NewID(), Kind: kind, Title: name, Content: content, Info: info}, nil
}

func FetchProfile(ctx context.Context, link *url.URL) (Profile, error) {
	if link.Scheme != "https" || link.Hostname() == "" || link.User != nil {
		return Profile{}, errors.New("Вставьте полную HTTPS-ссылку на подписку.")
	}
	client := &http.Client{Timeout: 28 * time.Second, CheckRedirect: func(request *http.Request, prior []*http.Request) error {
		if len(prior) >= 5 || request.URL.Scheme != "https" || request.URL.User != nil {
			return http.ErrUseLastResponse
		}
		return nil
	}}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, link.String(), nil)
	if err != nil {
		return Profile{}, errors.New("Ссылка подписки некорректна.")
	}
	request.Header.Set("Accept", "application/yaml, text/yaml, text/plain, */*")
	request.Header.Set("User-Agent", "clash-verge/v2.5.10")
	response, err := client.Do(request)
	if err != nil {
		return Profile{}, errors.New("Не удалось загрузить подписку. Проверьте ссылку и подключение.")
	}
	defer response.Body.Close()
	if response.StatusCode/100 != 2 {
		return Profile{}, errors.New("Провайдер не отдал подписку. Проверьте ссылку.")
	}
	media, _, _ := mime.ParseMediaType(response.Header.Get("Content-Type"))
	if media == "text/html" {
		return Profile{}, errors.New("По ссылке открывается страница. Нужна ссылка импорта для Mihomo или Clash.")
	}
	if response.ContentLength > MaxSubscription {
		return Profile{}, errors.New("Подписка превышает 5 МБ.")
	}
	content, err := io.ReadAll(io.LimitReader(response.Body, MaxSubscription+1))
	if err != nil || len(content) == 0 {
		return Profile{}, errors.New("Подписка пуста или загрузка прервалась.")
	}
	if !ValidContent(content) {
		return Profile{}, errors.New("Подписка превышает 5 МБ.")
	}
	info, title := SubscriptionInfo(response.Header, content)
	if title == "" {
		title = link.Hostname()
	}
	return Profile{ID: NewID(), Kind: "subscription", Title: title, Source: link.String(), Content: content, Info: info}, nil
}

func SubscriptionInfo(headers http.Header, body []byte) (Info, string) {
	info := Info{}
	if len(body) > 16384 {
		body = body[:16384]
	}
	if decoded := decodeBase64(string(body)); utf8.ValidString(decoded) && strings.HasPrefix(strings.TrimSpace(decoded), "#") {
		body = []byte(decoded)
	}
	fields := map[string]string{}
	for _, line := range bytes.Split(body, []byte("\n")) {
		line = bytes.TrimSpace(line)
		if len(line) < 2 || line[0] != '#' {
			continue
		}
		key, value, found := strings.Cut(string(line[1:]), ":")
		if found {
			fields[strings.ToLower(strings.TrimSpace(key))] = value
		}
	}
	for _, key := range []string{"profile-title", "announce", "subscription-userinfo"} {
		if value := headers.Get(key); value != "" {
			fields[key] = value
		}
	}
	info.Notice = DisplayText(fields["announce"], 2000)
	if info.Notice == "0" {
		info.Notice = ""
	}
	values := map[string]uint64{}
	for _, field := range strings.Split(fields["subscription-userinfo"], ";") {
		key, value, found := strings.Cut(field, "=")
		if parsed, err := strconv.ParseUint(strings.TrimSpace(value), 10, 64); found && err == nil {
			values[strings.ToLower(strings.TrimSpace(key))] = parsed
		}
	}
	upload, sent := values["upload"]
	download, received := values["download"]
	if sent || received {
		sum := upload + download
		if sum < download {
			sum = math.MaxUint64
		}
		info.Used = &sum
	}
	if total := values["total"]; total > 0 {
		info.Limit = &total
	}
	if expires := values["expire"]; expires > 0 && expires < 253402300800 {
		date := time.Unix(int64(expires), 0)
		info.Expires = &date
	}
	withRemainder(&info)
	return info, DisplayText(fields["profile-title"], 100)
}

func parseExportInfo(raw json.RawMessage) Info {
	var info Info
	if json.Unmarshal(raw, &info) == nil {
		withRemainder(&info)
		return info
	}
	var old struct {
		Notice      string
		Used, Limit *uint64
		Expires     *float64
	}
	if json.Unmarshal(raw, &old) == nil {
		info.Used, info.Limit, info.Notice = old.Used, old.Limit, DisplayText(old.Notice, 2000)
		if old.Expires != nil && *old.Expires > 0 && *old.Expires < 253402300800 {
			date := time.Unix(int64(*old.Expires)+978307200, 0)
			info.Expires = &date
		}
	}
	withRemainder(&info)
	return info
}

func withRemainder(info *Info) {
	if info.Limit == nil || info.Used == nil {
		return
	}
	remaining := *info.Limit - min(*info.Limit, *info.Used)
	info.Remaining = &remaining
}

func DisplayText(value string, maximum int) string {
	value = strings.TrimSpace(value)
	if len(value) >= 7 && strings.EqualFold(value[:7], "base64:") {
		value = decodeBase64(value[7:])
	} else if decoded, err := url.PathUnescape(value); err == nil {
		value = decoded
	}
	value = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) && r != '\n' && r != '\t' {
			return -1
		}
		return r
	}, strings.ReplaceAll(value, "\r\n", "\n"))
	characters := []rune(value)
	return string(characters[:min(maximum, len(characters))])
}

func decodeBase64(value string) string {
	value = strings.Map(func(r rune) rune {
		if unicode.IsSpace(r) {
			return -1
		}
		return r
	}, value)
	for _, encoding := range []*base64.Encoding{base64.StdEncoding, base64.RawStdEncoding, base64.URLEncoding, base64.RawURLEncoding} {
		if decoded, err := encoding.DecodeString(value); err == nil {
			return string(decoded)
		}
	}
	return ""
}

func NormalizeDomain(input string) (string, error) {
	host := strings.ToLower(strings.Trim(strings.TrimSpace(input), "."))
	if strings.Contains(host, "://") {
		if parsed, err := url.Parse(host); err == nil && parsed.User == nil {
			host = parsed.Hostname()
		}
	}
	if _, err := netip.ParseAddr(host); err == nil {
		return "", errors.New("Введите домен, например example.com.")
	}
	_, err := (Rule{Kind: "domain", Mode: "direct", Target: host}).Command()
	return host, err
}
