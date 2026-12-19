package engine

import (
	"context"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"
	"time"

	"linia.dev/windows/internal/model"
)

func TestProviderThroughAuthenticatedController(t *testing.T) {
	program := os.Getenv("LINIA_TEST_ENGINE")
	if program == "" {
		t.Skip("LINIA_TEST_ENGINE was not set")
	}
	proxy := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.Method == http.MethodConnect {
			if request.Host != "cp.cloudflare.com:80" {
				http.Error(writer, "fixture only", 400)
				return
			}
			conn, stream, err := writer.(http.Hijacker).Hijack()
			if err != nil {
				t.Error(err)
				return
			}
			defer conn.Close()
			if _, err := stream.WriteString("HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
				return
			}
			if err := stream.Flush(); err != nil {
				return
			}
			if _, err := http.ReadRequest(stream.Reader); err != nil {
				return
			}
			time.Sleep(22 * time.Millisecond)
			_, _ = stream.WriteString("HTTP/1.1 204 No Content\r\nConnection: close\r\nContent-Length: 0\r\n\r\n")
			_ = stream.Flush()
			return
		}
		if request.URL.Hostname() != "cp.cloudflare.com" && request.Host != "cp.cloudflare.com" {
			http.Error(writer, "fixture only", 400)
			return
		}
		time.Sleep(22 * time.Millisecond)
		writer.WriteHeader(http.StatusNoContent)
	}))
	defer proxy.Close()
	host, port, err := net.SplitHostPort(proxy.Listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	content := []byte(fmt.Sprintf("proxies:\n  - {name: \"🇩🇪 Frankfurt / #1\", type: http, server: %s, port: %s}\n", host, port))
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	probe, servers, err := Open(ctx, program, t.TempDir(), model.Start{Content: content})
	if err != nil {
		t.Fatal(err)
	}
	defer probe.Close()
	if len(servers) != 1 || servers[0].Name != "🇩🇪 Frankfurt / #1" {
		t.Fatalf("unexpected servers: %v", servers)
	}
	delay, err := probe.Ping(ctx, servers[0].Name)
	if err != nil || delay < 15 || delay > 500 {
		t.Fatalf("local proxy check returned %d ms, %v", delay, err)
	}
}
