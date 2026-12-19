package system

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
	"unsafe"

	"github.com/Microsoft/go-winio"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
	"linia.dev/windows/internal/engine"
	"linia.dev/windows/internal/model"
)

const (
	ServiceName = "LiniaVPN"
	pipeName    = "\\\\.\\pipe\\LiniaVPN-service-v1"
	pipeAccess  = windows.FILE_READ_DATA | windows.FILE_WRITE_DATA | windows.FILE_READ_ATTRIBUTES | windows.SYNCHRONIZE
)

func Install() error {
	program, folder, err := installedPaths()
	if err != nil {
		return err
	}
	sid, err := desktopUser()
	if err != nil {
		return err
	}
	if err := secureDirectory(filepath.Join(folder, "Runtime")); err != nil {
		return err
	}
	manager, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer manager.Disconnect()
	service, err := manager.CreateService(ServiceName, program, mgr.Config{
		DisplayName: "Линия VPN", StartType: mgr.StartAutomatic, ServiceStartName: "LocalSystem",
		Description: "Управление сетевым туннелем Линии VPN",
	}, "--service", sid)
	if err != nil {
		return err
	}
	defer service.Close()
	if err := service.Start(); err != nil {
		_ = service.Delete()
		return err
	}
	if err := awaitState(service, svc.Running); err != nil {
		_, _ = service.Control(svc.Stop)
		_ = service.Delete()
		return err
	}
	return nil
}

func Remove() error {
	manager, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer manager.Disconnect()
	service, err := manager.OpenService(ServiceName)
	if errors.Is(err, windows.ERROR_SERVICE_DOES_NOT_EXIST) {
		return nil
	}
	if err != nil {
		return err
	}
	defer service.Close()
	config, err := service.Config()
	if err != nil {
		return err
	}
	program, _, err := installedPaths()
	if err != nil {
		return err
	}
	if !strings.HasPrefix(strings.ToLower(config.BinaryPathName), strings.ToLower(windows.EscapeArg(program)+" --service ")) {
		return errors.New("Имя службы занято другой программой.")
	}
	status, err := service.Query()
	if err != nil {
		return err
	}
	if status.State != svc.Stopped {
		if status.State != svc.StopPending {
			if _, err := service.Control(svc.Stop); err != nil && !errors.Is(err, windows.ERROR_SERVICE_NOT_ACTIVE) {
				return err
			}
		}
		if err := awaitState(service, svc.Stopped); err != nil {
			return err
		}
	}
	return service.Delete()
}

func installedPaths() (string, string, error) {
	program, err := os.Executable()
	if err != nil {
		return "", "", err
	}
	folder := filepath.Dir(program)
	programFiles, err := windows.KnownFolderPath(windows.FOLDERID_ProgramFilesX64, 0)
	if err != nil {
		return "", "", err
	}
	if !strings.EqualFold(folder, filepath.Join(programFiles, "Linia VPN")) {
		return "", "", errors.New("Службу можно установить только из папки Program Files\\Linia VPN.")
	}
	folderName, err := windows.UTF16PtrFromString(folder)
	if err != nil {
		return "", "", err
	}
	attributes, err := windows.GetFileAttributes(folderName)
	if err != nil {
		return "", "", err
	}
	if attributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		return "", "", errors.New("Папка приложения должна находиться непосредственно в Program Files.")
	}
	return program, folder, nil
}

func awaitState(service *mgr.Service, desired svc.State) error {
	deadline := time.Now().Add(14 * time.Second)
	for time.Now().Before(deadline) {
		status, err := service.Query()
		if err != nil {
			return err
		}
		if status.State == desired {
			return nil
		}
		if status.State == svc.Stopped {
			return errors.New("Windows остановила службу при запуске.")
		}
		time.Sleep(100 * time.Millisecond)
	}
	return errors.New("Служба VPN не завершила операцию вовремя.")
}

func desktopUser() (string, error) {
	// With over-the-shoulder UAC the elevated installer can have a different account.
	user32 := windows.NewLazySystemDLL("user32.dll")
	window, _, _ := user32.NewProc("GetShellWindow").Call()
	if window != 0 {
		var pid uint32
		_, _, _ = user32.NewProc("GetWindowThreadProcessId").Call(window, uintptr(unsafe.Pointer(&pid)))
		if pid != 0 {
			handle, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
			if err == nil {
				defer windows.CloseHandle(handle)
				var token windows.Token
				if err := windows.OpenProcessToken(handle, windows.TOKEN_QUERY, &token); err == nil {
					defer token.Close()
					if user, err := token.GetTokenUser(); err == nil {
						return user.User.Sid.String(), nil
					}
				}
			}
		}
	}
	token, err := windows.OpenCurrentProcessToken()
	if err != nil {
		return "", err
	}
	defer token.Close()
	user, err := token.GetTokenUser()
	if err != nil {
		return "", err
	}
	return user.User.Sid.String(), nil
}

func secureDirectory(folder string) error {
	sd, err := windows.SecurityDescriptorFromString("D:P(A;OICI;GA;;;SY)(A;OICI;GA;;;BA)")
	if err != nil {
		return err
	}
	attributes := &windows.SecurityAttributes{Length: uint32(unsafe.Sizeof(windows.SecurityAttributes{})), SecurityDescriptor: sd}
	name, err := windows.UTF16PtrFromString(folder)
	if err != nil {
		return err
	}
	if err := windows.CreateDirectory(name, attributes); err != nil && !errors.Is(err, windows.ERROR_ALREADY_EXISTS) {
		return err
	}
	info, err := windows.GetFileAttributes(name)
	if err != nil {
		return err
	}
	if info&windows.FILE_ATTRIBUTE_DIRECTORY == 0 || info&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		return errors.New("Рабочая папка службы недоступна.")
	}
	dacl, _, err := sd.DACL()
	if err != nil {
		return err
	}
	return windows.SetNamedSecurityInfo(folder, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION|windows.PROTECTED_DACL_SECURITY_INFORMATION, nil, nil, dacl, nil)
}

func Run(sid string) error {
	if parsed, err := windows.StringToSid(sid); err != nil || parsed.String() != sid {
		return errors.New("Недопустимый идентификатор пользователя.")
	}
	_, folder, err := installedPaths()
	if err != nil {
		return err
	}
	kernel := windows.NewLazySystemDLL("kernel32.dll")
	_, _, _ = kernel.NewProc("AllocConsole").Call()
	defer kernel.NewProc("FreeConsole").Call()
	return svc.Run(ServiceName, &daemon{sid: sid, folder: folder})
}

type daemon struct {
	sid, folder string
	mu          sync.Mutex
	core        *engine.Engine
	current     model.Start
	servers     map[string]bool
	renewed     time.Time
}

func (d *daemon) Execute(_ []string, changes <-chan svc.ChangeRequest, statuses chan<- svc.Status) (bool, uint32) {
	statuses <- svc.Status{State: svc.StartPending}
	runtimeRoot := filepath.Join(d.folder, "Runtime")
	if err := secureDirectory(runtimeRoot); err != nil {
		return true, 1
	}
	// Allow the approved user to exchange data without granting creation of pipe instances.
	descriptor := fmt.Sprintf("D:P(A;;GA;;;SY)(A;;0x%x;;;%s)", pipeAccess, d.sid)
	pipe, err := winio.ListenPipe(pipeName, &winio.PipeConfig{SecurityDescriptor: descriptor, InputBufferSize: 64 * 1024, OutputBufferSize: 64 * 1024})
	if err != nil {
		return true, 2
	}
	server := &http.Server{Handler: http.HandlerFunc(d.handle), ReadTimeout: 8 * time.Second, WriteTimeout: 45 * time.Second, MaxHeaderBytes: 8192}
	ended := make(chan struct{})
	go func() { _ = server.Serve(pipe); close(ended) }()
	defer func() {
		_ = server.Close()
		d.mu.Lock()
		defer d.mu.Unlock()
		d.stop()
	}()
	status := svc.Status{State: svc.Running, Accepts: svc.AcceptStop | svc.AcceptShutdown}
	statuses <- status
	tick := time.NewTicker(4 * time.Second)
	defer tick.Stop()
	for {
		select {
		case change, open := <-changes:
			if !open || change.Cmd == svc.Stop || change.Cmd == svc.Shutdown {
				statuses <- svc.Status{State: svc.StopPending, WaitHint: 4000}
				return false, 0
			}
			if change.Cmd == svc.Interrogate {
				statuses <- status
			}
		case <-tick.C:
			d.mu.Lock()
			if d.core != nil && (!d.core.Running() || time.Since(d.renewed) > 40*time.Second) {
				d.stop()
			}
			d.mu.Unlock()
		case <-ended:
			return true, 3
		}
	}
}

func (d *daemon) handle(writer http.ResponseWriter, request *http.Request) {
	if request.Method != http.MethodPost || request.URL.Path != "/control" {
		http.NotFound(writer, request)
		return
	}
	body := http.MaxBytesReader(writer, request.Body, model.MaxRequest)
	var command model.Request
	if err := json.NewDecoder(body).Decode(&command); err != nil {
		http.Error(writer, "Некорректный запрос.", http.StatusBadRequest)
		return
	}
	reply := d.apply(request.Context(), command)
	writer.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(writer).Encode(reply)
}

func errorReply(err error) model.Reply {
	if err == nil {
		return model.Reply{}
	}
	return model.Reply{Error: err.Error()}
}

func (d *daemon) apply(ctx context.Context, request model.Request) model.Reply {
	d.mu.Lock()
	if request.Action == "ping" {
		core := d.core
		valid := core != nil && request.ID == d.current.ID && d.servers[request.Server]
		d.mu.Unlock()
		if !valid {
			return model.Reply{Error: "Сеанс VPN завершён."}
		}
		delay, err := core.Ping(ctx, request.Server)
		if err != nil {
			return errorReply(err)
		}
		return model.Reply{Latency: delay}
	}
	defer d.mu.Unlock()
	if request.Action == "start" {
		if request.Start == nil || request.Start.ID != request.ID {
			return model.Reply{Error: "Не удалось прочитать параметры VPN."}
		}
		return errorReply(d.start(ctx, *request.Start))
	}
	if d.core == nil || request.ID != d.current.ID {
		if request.Action == "stop" {
			return model.Reply{}
		}
		return model.Reply{Error: "Сеанс VPN завершён."}
	}
	d.renewed = time.Now()
	switch request.Action {
	case "status":
		if !d.core.Running() || !engine.InterfaceRunning() {
			d.stop()
			return model.Reply{Error: "Сетевой адаптер Линии остановился."}
		}
		return model.Reply{}
	case "stop":
		d.stop()
		return model.Reply{}
	case "select":
		if !d.servers[request.Server] {
			return model.Reply{Error: "Сервер отсутствует в профиле."}
		}
		if err := d.core.Select(ctx, request.Server); err != nil {
			rollback, cancel := context.WithTimeout(context.Background(), 4*time.Second)
			defer cancel()
			if d.core.Select(rollback, d.current.Server) != nil {
				d.stop()
			}
			return errorReply(err)
		}
		d.current.Server = request.Server
		return model.Reply{}
	case "update":
		if request.Start == nil || !sameProviders(d.current, *request.Start) {
			return model.Reply{Error: "Переподключите VPN после смены профилей."}
		}
		updated := *request.Start
		if err := updated.Validate(); err != nil {
			return errorReply(err)
		}
		if err := d.core.Activate(ctx, updated); err != nil {
			rollback, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			defer cancel()
			if d.core.Activate(rollback, d.current) != nil {
				d.stop()
			}
			return errorReply(err)
		}
		d.current = updated
		return model.Reply{}
	default:
		return model.Reply{Error: "Неизвестная команда службы."}
	}
}

func sameProviders(current, updated model.Start) bool {
	return current.ID == updated.ID && current.Server == updated.Server && bytes.Equal(current.Content, updated.Content) &&
		slices.EqualFunc(current.Proxies, updated.Proxies, func(a, b model.Provider) bool {
			return a.ID == b.ID && a.Server == b.Server && bytes.Equal(a.Content, b.Content)
		})
}

func (d *daemon) start(ctx context.Context, start model.Start) error {
	if d.core != nil {
		if d.current.ID == start.ID {
			return nil
		}
		return errors.New("Другой сеанс Линии уже запущен.")
	}
	if err := start.Validate(); err != nil {
		return err
	}
	core, servers, err := engine.Open(ctx, filepath.Join(d.folder, "mihomo.exe"), filepath.Join(d.folder, "Runtime"), start)
	if err != nil {
		return err
	}
	if err := core.Activate(ctx, start); err != nil {
		core.Close()
		return err
	}
	d.core, d.current, d.renewed = core, start, time.Now()
	d.servers = make(map[string]bool, len(servers))
	for _, server := range servers {
		d.servers[server.Name] = true
	}
	return nil
}

func (d *daemon) stop() {
	if d.core != nil {
		d.core.Close()
	}
	d.core = nil
	d.current = model.Start{}
	d.servers = nil
}

var transport = &http.Transport{
	DialContext: dialService, MaxIdleConnsPerHost: 24, IdleConnTimeout: 10 * time.Second,
}

func Call(ctx context.Context, command model.Request) (model.Reply, error) {
	body, err := json.Marshal(command)
	if err != nil {
		return model.Reply{}, err
	}
	if len(body) > model.MaxRequest {
		return model.Reply{}, errors.New("Профиль слишком большой для службы VPN.")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "http://linia.local/control", bytes.NewReader(body))
	if err != nil {
		return model.Reply{}, err
	}
	req.Header.Set("Content-Type", "application/json")
	res, err := (&http.Client{Transport: transport}).Do(req)
	if err != nil {
		return model.Reply{}, errors.New("Служба VPN недоступна. Проверьте установку Линии.")
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return model.Reply{}, errors.New("Служба отклонила запрос.")
	}
	var reply model.Reply
	if err := json.NewDecoder(http.MaxBytesReader(nil, res.Body, 65536)).Decode(&reply); err != nil {
		return model.Reply{}, err
	}
	if reply.Error != "" {
		return reply, errors.New(reply.Error)
	}
	return reply, nil
}

func dialService(ctx context.Context, _, _ string) (net.Conn, error) {
	conn, err := winio.DialPipeAccess(ctx, pipeName, pipeAccess)
	if err != nil {
		return nil, err
	}
	pipe, ok := conn.(interface{ Fd() uintptr })
	if !ok {
		conn.Close()
		return nil, errors.New("Канал службы не прошёл проверку.")
	}
	var pid uint32
	if err := windows.GetNamedPipeServerProcessId(windows.Handle(pipe.Fd()), &pid); err != nil {
		conn.Close()
		return nil, err
	}
	if pid == 0 || pid != servicePID() {
		conn.Close()
		return nil, errors.New("Канал службы не прошёл проверку.")
	}
	return conn, nil
}

func servicePID() uint32 {
	scm, err := windows.OpenSCManager(nil, nil, windows.SC_MANAGER_CONNECT)
	if err != nil {
		return 0
	}
	defer windows.CloseServiceHandle(scm)
	name, _ := windows.UTF16PtrFromString(ServiceName)
	service, err := windows.OpenService(scm, name, windows.SERVICE_QUERY_STATUS)
	if err != nil {
		return 0
	}
	defer windows.CloseServiceHandle(service)
	var value windows.SERVICE_STATUS_PROCESS
	var needed uint32
	if err := windows.QueryServiceStatusEx(service, windows.SC_STATUS_PROCESS_INFO, (*byte)(unsafe.Pointer(&value)), uint32(unsafe.Sizeof(value)), &needed); err != nil {
		return 0
	}
	return value.ProcessId
}
