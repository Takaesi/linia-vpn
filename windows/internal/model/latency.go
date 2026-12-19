package model

import (
	"context"
	"time"
)

const ParallelChecks = 56

type Target struct {
	Region   string `json:"region"`
	Primary  string `json:"primary"`
	Fallback string `json:"fallback,omitempty"`
}

type Sample struct {
	Region   string `json:"region"`
	Server   string `json:"server"`
	Latency  int    `json:"latency"`
	Verified bool   `json:"verified"`
	Finished bool   `json:"finished"`
}

func CheckLatency(ctx context.Context, targets []Target, measure func(context.Context, string) (int, error), report func([]Sample)) {
	limit := min(ParallelChecks, len(targets))
	if limit == 0 {
		return
	}
	samples := make(chan Sample, limit)
	next := append([]Target(nil), targets...)
	active := 0
	start := func(target Target) {
		active++
		go func() {
			latency, err := measure(ctx, target.Primary)
			sample := Sample{Region: target.Region, Server: target.Primary, Latency: latency, Verified: err == nil, Finished: true}
			select {
			case samples <- sample:
			case <-ctx.Done():
			}
		}()
	}
	fallbacks := make(map[string]string, len(targets))
	for _, target := range targets {
		fallbacks[target.Primary] = target.Fallback
	}
	for active < limit {
		start(next[0])
		next = next[1:]
	}
	ticker := time.NewTicker(60 * time.Millisecond)
	defer ticker.Stop()
	var batch []Sample
	for active > 0 {
		select {
		case <-ctx.Done():
			return
		case sample := <-samples:
			active--
			if backup := fallbacks[sample.Server]; sample.Verified && sample.Latency == 0 && backup != "" {
				delete(fallbacks, sample.Server)
				sample.Finished = false
				next = append(next, Target{Region: sample.Region, Primary: backup})
			}
			batch = append(batch, sample)
			if len(next) > 0 {
				start(next[0])
				next = next[1:]
			}
			if len(batch) == 1 && active == limit-1 {
				report(batch)
				batch = nil
			}
		case <-ticker.C:
			if len(batch) != 0 {
				report(batch)
				batch = nil
			}
		}
	}
	if len(batch) != 0 {
		report(batch)
	}
}
