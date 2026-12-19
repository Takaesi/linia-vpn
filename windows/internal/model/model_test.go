package model

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"sync/atomic"
	"testing"
	"time"
)

func TestRoutingValidationAndProxyPort(t *testing.T) {
	proxy := ManualProxy{Name: "Нидерланды", Protocol: "socks5", Host: "192.0.2.1", Port: " \u200b10000\r\n"}
	if _, err := proxy.Configuration(); err != nil {
		t.Fatal(err)
	}
	proxy.Port = "100000"
	if _, err := proxy.Configuration(); err == nil {
		t.Fatal("invalid port accepted")
	}
	rule := Rule{Kind: "application", Target: "C:\\Program Files\\Example\\tool.exe", Mode: "vpn"}
	if result, err := rule.Command(); err != nil || result != "PROCESS-PATH,C:\\Program Files\\Example\\tool.exe,LINIA" {
		t.Fatalf("unexpected process rule %q: %v", result, err)
	}
	rule.Target = "C:\\Program Files\\Example\\tool.exe,REJECT"
	if _, err := rule.Command(); err == nil {
		t.Fatal("unvalidated rule accepted")
	}
}

func TestSubscriptionMetadata(t *testing.T) {
	headers := http.Header{}
	headers.Set("Subscription-Userinfo", "upload=20; download=80; total=1000; expire=1800000000")
	info, title := SubscriptionInfo(headers, []byte("# profile-title: Подписка\n# announce: ⚡ Обновление\n"))
	if title != "Подписка" || info.Notice != "⚡ Обновление" || info.Remaining == nil || *info.Remaining != 900 || info.Expires.Unix() != 1_800_000_000 {
		t.Fatalf("unexpected subscription metadata: %s %v", title, info)
	}
}

func TestParallelCountrySweepRetriesOnlyAfterNoResponse(t *testing.T) {
	targets := make([]Target, ParallelChecks)
	for index := range targets {
		targets[index] = Target{Region: fmt.Sprint(index), Primary: fmt.Sprint(index)}
	}
	targets[0].Primary, targets[0].Fallback = "offline", "backup"
	targets[1].Primary, targets[1].Fallback = "interrupted", "must-not-run"
	var peak, active atomic.Int32
	var intermediate, finished int
	var backup, interrupted bool
	start := time.Now()
	CheckLatency(context.Background(), targets, func(_ context.Context, name string) (int, error) {
		number := active.Add(1)
		for maximum := peak.Load(); number > maximum && !peak.CompareAndSwap(maximum, number); maximum = peak.Load() {
		}
		time.Sleep(40 * time.Millisecond)
		active.Add(-1)
		switch name {
		case "offline":
			return 0, nil
		case "interrupted":
			return 0, errors.New("fixture interruption")
		case "must-not-run":
			t.Error("an interruption incorrectly retried")
		}
		return 40, nil
	}, func(batch []Sample) {
		for _, sample := range batch {
			if sample.Finished {
				finished++
			} else {
				intermediate++
			}
			if sample.Server == "backup" {
				backup = sample.Verified && sample.Latency > 0
			}
			if sample.Server == "interrupted" {
				interrupted = sample.Finished && !sample.Verified
			}
		}
	})
	if peak.Load() != ParallelChecks || finished != len(targets) || intermediate != 1 || !backup || !interrupted {
		t.Fatalf("peak=%d finished=%d retries=%d backup=%t interrupted=%t", peak.Load(), finished, intermediate, backup, interrupted)
	}
	t.Logf("%d countries and one fallback in %s", finished, time.Since(start))
}
