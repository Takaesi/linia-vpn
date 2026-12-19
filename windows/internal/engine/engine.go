package engine

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"sync"
	"time"

	"linia.dev/windows/internal/model"
)

const (
	providerName = "subscription"
	tunAddress   = "198.18.0.1"
)

type Engine struct {
	folder, program, address, secret string
	client                           *http.Client
	process                          *exec.Cmd
	done                             chan struct{}
	cleanup                          func()
	closeOnce                        sync.Once
}

func Open(ctx context.Context, program, runtimeRoot string, start model.Start) (*Engine, []model.Server, error) {
	folder, err := os.MkdirTemp(runtimeRoot, "mihomo-")
	if err != nil {
		return nil, nil, errors.New("Не удалось создать рабочую папку движка.")
	}
	e := &Engine{folder: folder, program: program, secret: model.NewID() + model.NewID()}
	ready := false
	defer func() {
		if !ready {
			e.Close()
		}
	}()
	if err := e.setup(ctx); err != nil {
		return nil, nil, err
	}
	if err := os.WriteFile(filepath.Join(folder, model.ProviderFile(providerName)), start.Content, 0600); err != nil {
		return nil, nil, errors.New("Не удалось подготовить профиль.")
	}
	for _, proxy := range start.Proxies {
		if err := os.WriteFile(filepath.Join(folder, model.ProviderFile(proxy.ID)), proxy.Content, 0600); err != nil {
			return nil, nil, errors.New("Не удалось подготовить прокси.")
		}
	}
	if err := e.configure(start, false); err != nil {
		return nil, nil, err
	}
	if err := e.launch(); err != nil {
		return nil, nil, err
	}
	servers, err := e.waitProvider(ctx, providerName, "")
	if err != nil {
		return nil, nil, err
	}
	ready = true
	return e, servers, nil
}

func (e *Engine) setup(ctx context.Context) error {
	listener, err := (&net.ListenConfig{}).Listen(ctx, "tcp4", "127.0.0.1:0")
	if err != nil {
		return errors.New("Не удалось зарезервировать локальный порт движка.")
	}
	e.address = listener.Addr().String()
	listener.Close()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return errors.New("Не удалось защитить канал управления движком.")
	}
	certificate := &x509.Certificate{
		SerialNumber: big.NewInt(1), NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().AddDate(2, 0, 0),
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IPAddresses: []net.IP{net.IPv4(127, 0, 0, 1)},
	}
	encoded, err := x509.CreateCertificate(rand.Reader, certificate, certificate, &key.PublicKey, key)
	if err != nil {
		return errors.New("Не удалось создать сертификат движка.")
	}
	privateKey, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return errors.New("Не удалось создать ключ движка.")
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: encoded})
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: privateKey})
	for file, data := range map[string][]byte{"controller.crt": certPEM, "controller.key": keyPEM} {
		if err := os.WriteFile(filepath.Join(e.folder, file), data, 0600); err != nil {
			return errors.New("Не удалось сохранить сертификат движка.")
		}
	}
	roots := x509.NewCertPool()
	roots.AppendCertsFromPEM(certPEM)
	e.client = &http.Client{Transport: &http.Transport{
		TLSClientConfig:     &tls.Config{RootCAs: roots, MinVersion: tls.VersionTLS12},
		DialContext:         (&net.Dialer{Timeout: time.Second}).DialContext,
		TLSHandshakeTimeout: time.Second, MaxIdleConnsPerHost: 64, IdleConnTimeout: 45 * time.Second,
	}}
	return nil
}

func (e *Engine) configure(start model.Start, tun bool) error {
	selector := func(group, provider string) map[string]any {
		return map[string]any{"name": group, "type": "select", "use": []string{provider}, "proxies": []string{"REJECT"}}
	}
	providers := map[string]any{providerName: map[string]string{"type": "file", "path": "./" + model.ProviderFile(providerName)}}
	groups := []map[string]any{selector(model.MainGroup, providerName)}
	for _, proxy := range start.Proxies {
		providers[proxy.ID] = map[string]string{"type": "file", "path": "./" + model.ProviderFile(proxy.ID)}
		groups = append(groups, selector(model.ProxyGroup(proxy.ID), proxy.ID))
	}
	rules := make([]string, 0, len(start.Rules)+1)
	for _, direct := range []bool{false, true} {
		for _, rule := range start.Rules {
			if (rule.Mode == "direct") != direct {
				continue
			}
			command, err := rule.Command()
			if err != nil {
				return err
			}
			rules = append(rules, command)
		}
	}
	route := "DIRECT"
	if start.Global {
		route = model.MainGroup
	}
	rules = append(rules, "MATCH,"+route)
	config := map[string]any{
		"log-level": "info", "allow-lan": false, "mode": "rule", "ipv6": true,
		"find-process-mode": "strict", "external-controller-tls": e.address, "secret": e.secret,
		"tls": map[string]string{
			"certificate": filepath.Join(e.folder, "controller.crt"), "private-key": filepath.Join(e.folder, "controller.key"),
		},
		"proxy-providers": providers, "proxy-groups": groups, "rules": rules,
		"profile": map[string]bool{"store-selected": false, "store-fake-ip": false},
	}
	if tun {
		config["tun"] = map[string]any{
			"enable": true, "device": model.Adapter, "stack": "mixed", "mtu": 1500,
			"auto-route": true, "auto-detect-interface": true, "strict-route": true,
			"dns-mode": "hijack", "dns-hijack": []string{"any:53", "tcp://any:53"},
			"inet4-address": []string{tunAddress + "/30"}, "inet6-address": []string{"fdfe:dcba:9876::1/126"},
		}
		config["dns"] = map[string]any{
			"enable": true, "ipv6": true, "enhanced-mode": "fake-ip", "fake-ip-range": "198.18.0.1/16",
			"fake-ip-filter": []string{"+.local", "+.lan", "localhost"}, "default-nameserver": []string{"1.1.1.1", "9.9.9.9"},
			"proxy-server-nameserver": []string{"https://1.1.1.1/dns-query"},
			"nameserver":              []string{"https://1.1.1.1/dns-query", "https://dns.quad9.net/dns-query"},
		}
	}
	data, err := json.Marshal(config)
	if err != nil {
		return err
	}
	return os.WriteFile(e.configPath(), data, 0600)
}

func (e *Engine) configPath() string { return filepath.Join(e.folder, "config.json") }

func (e *Engine) launch() error {
	cmd := exec.Command(e.program, "-d", e.folder, "-f", e.configPath())
	cmd.Dir = filepath.Dir(e.program)
	configureProcess(cmd)
	if err := cmd.Start(); err != nil {
		return errors.New("Не удалось запустить Mihomo.")
	}
	e.process = cmd
	e.done = make(chan struct{})
	go func() { _ = cmd.Wait(); close(e.done) }()
	cleanup, err := guardProcess(cmd.Process.Pid)
	if err != nil {
		return errors.New("Не удалось настроить завершение процесса Mihomo.")
	}
	e.cleanup = cleanup
	return nil
}

func (e *Engine) Running() bool {
	if e.done == nil {
		return false
	}
	select {
	case <-e.done:
		return false
	default:
		return true
	}
}

func (e *Engine) Close() {
	e.closeOnce.Do(func() {
		if e.Running() {
			signalProcess(e.process.Process)
			select {
			case <-e.done:
			case <-time.After(800 * time.Millisecond):
				_ = e.process.Process.Kill()
				<-e.done
			}
		}
		if e.cleanup != nil {
			e.cleanup()
		}
		if e.client != nil {
			e.client.CloseIdleConnections()
		}
		_ = os.RemoveAll(e.folder)
	})
}

func (e *Engine) Activate(ctx context.Context, start model.Start) error {
	if err := e.configure(start, true); err != nil {
		return err
	}
	if _, err := e.call(ctx, http.MethodPut, "/configs?force=true", map[string]string{"path": e.configPath()}, nil); err != nil {
		return errors.New("Движок не принял настройки туннеля.")
	}
	for _, proxy := range start.Proxies {
		if _, err := e.waitProvider(ctx, proxy.ID, proxy.Server); err != nil {
			return errors.New("Не удалось загрузить прокси для маршрута.")
		}
		if err := e.assign(ctx, model.ProxyGroup(proxy.ID), proxy.Server); err != nil {
			return err
		}
	}
	if _, err := e.waitProvider(ctx, providerName, start.Server); err != nil {
		return err
	}
	if err := e.Select(ctx, start.Server); err != nil {
		return err
	}
	timeout, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	ticker := time.NewTicker(60 * time.Millisecond)
	defer ticker.Stop()
	for {
		if InterfaceRunning() {
			return nil
		}
		select {
		case <-ticker.C:
		case <-timeout.Done():
			return errors.New("Mihomo не создал сетевой адаптер Линии. Проверьте, завершены ли другие VPN-сеансы.")
		}
	}
}

func InterfaceRunning() bool {
	adapter, err := net.InterfaceByName(model.Adapter)
	if err != nil || adapter.Flags&net.FlagUp == 0 {
		return false
	}
	addresses, err := adapter.Addrs()
	if err != nil {
		return false
	}
	for _, address := range addresses {
		ip, _, _ := net.ParseCIDR(address.String())
		if ip.Equal(net.ParseIP(tunAddress)) {
			return true
		}
	}
	return false
}

func (e *Engine) Select(ctx context.Context, server string) error {
	if err := e.assign(ctx, model.MainGroup, server); err != nil {
		return err
	}
	_, err := e.call(ctx, http.MethodDelete, "/connections", nil, nil)
	return err
}

func (e *Engine) assign(ctx context.Context, group, server string) error {
	_, err := e.call(ctx, http.MethodPut, "/proxies/"+url.PathEscape(group), map[string]string{"name": server}, nil)
	return err
}

func (e *Engine) waitProvider(ctx context.Context, id, desired string) ([]model.Server, error) {
	timeout, cancel := context.WithTimeout(ctx, 7*time.Second)
	defer cancel()
	ticker := time.NewTicker(45 * time.Millisecond)
	defer ticker.Stop()
	for e.Running() {
		var reply struct{ Proxies []model.Server }
		request, finish := context.WithTimeout(timeout, 700*time.Millisecond)
		_, err := e.call(request, http.MethodGet, "/providers/proxies/"+id, nil, &reply)
		finish()
		if err == nil {
			seen := map[string]bool{}
			var servers []model.Server
			for _, proxy := range reply.Proxies {
				if proxy.Valid() && !seen[proxy.Name] {
					seen[proxy.Name] = true
					servers = append(servers, proxy)
				}
			}
			if len(servers) > 0 && (desired == "" || seen[desired]) {
				return servers, nil
			}
		}
		select {
		case <-ticker.C:
		case <-timeout.Done():
			return nil, errors.New("В профиле нет доступного списка серверов.")
		}
	}
	return nil, errors.New("Движок завершился до загрузки профиля.")
}

func (e *Engine) Ping(ctx context.Context, server string) (int, error) {
	if !model.ValidName(server) {
		return 0, errors.New("Недопустимое имя сервера.")
	}
	request, cancel := context.WithTimeout(ctx, 3300*time.Millisecond)
	defer cancel()
	query := url.Values{"timeout": {"2000"}, "url": {"http://cp.cloudflare.com/generate_204"}, "expected": {"204"}}
	var result struct{ Delay int }
	path := "/providers/proxies/" + providerName + "/" + url.PathEscape(server) + "/healthcheck?" + query.Encode()
	status, err := e.call(request, http.MethodGet, path, nil, &result)
	if status == http.StatusGatewayTimeout || status == http.StatusServiceUnavailable {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	return result.Delay, nil
}

func (e *Engine) call(ctx context.Context, method, path string, body, result any) (int, error) {
	var content io.Reader
	if body != nil {
		encoded, err := json.Marshal(body)
		if err != nil {
			return 0, err
		}
		content = bytes.NewReader(encoded)
	}
	request, err := http.NewRequestWithContext(ctx, method, "https://"+e.address+path, content)
	if err != nil {
		return 0, err
	}
	request.Header.Set("Authorization", "Bearer "+e.secret)
	if content != nil {
		request.Header.Set("Content-Type", "application/json")
	}
	response, err := e.client.Do(request)
	if err != nil {
		return 0, errors.New("Движок не ответил.")
	}
	defer response.Body.Close()
	if response.StatusCode/100 != 2 {
		return response.StatusCode, fmt.Errorf("Движок вернул код %s.", strconv.Itoa(response.StatusCode))
	}
	if result == nil {
		return response.StatusCode, nil
	}
	return response.StatusCode, json.NewDecoder(io.LimitReader(response.Body, 16*1024*1024)).Decode(result)
}
