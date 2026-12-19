package model

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"slices"
	"strconv"
	"time"
)

type Speed struct {
	Download float64 `json:"download"`
	Upload   float64 `json:"upload"`
	Latency  float64 `json:"latency"`
}

func MeasureSpeed(ctx context.Context, status func(string)) (Speed, error) {
	const base = "https://speed.cloudflare.com"
	const down, up = 10_000_000, 3_000_000
	client := &http.Client{Timeout: 26 * time.Second, CheckRedirect: func(r *http.Request, prior []*http.Request) error {
		if len(prior) >= 3 || r.URL.Scheme != "https" || r.URL.Hostname() != "speed.cloudflare.com" {
			return http.ErrUseLastResponse
		}
		return nil
	}}
	sample := func(count int, upload []byte) (float64, error) {
		method, target := http.MethodGet, base+"/__down?bytes="+strconv.Itoa(count)
		if upload != nil {
			method, target = http.MethodPost, base+"/__up?sample=1"
		}
		req, err := http.NewRequestWithContext(ctx, method, target+"&cacheBust="+NewID(), bytes.NewReader(upload))
		if err != nil {
			return 0, err
		}
		if upload != nil {
			req.Header.Set("Content-Type", "application/octet-stream")
		}
		start := time.Now()
		res, err := client.Do(req)
		if err != nil {
			return 0, errors.New("Измерение прервалось. Проверьте связь с сервисом теста.")
		}
		defer res.Body.Close()
		got, err := io.Copy(io.Discard, io.LimitReader(res.Body, int64(count)+65536))
		if err != nil || res.StatusCode/100 != 2 || (upload == nil && got != int64(count)) {
			return 0, errors.New("Сервис не завершил передачу данных.")
		}
		return max(.001, time.Since(start).Seconds()), nil
	}
	status("Измеряем задержку…")
	if _, err := sample(0, nil); err != nil {
		return Speed{}, err
	}
	var latency []float64
	for range 3 {
		value, err := sample(0, nil)
		if err != nil {
			return Speed{}, err
		}
		latency = append(latency, value*1000)
	}
	slices.Sort(latency)
	status("Измеряем загрузку…")
	downloadTime, err := sample(down, nil)
	if err != nil {
		return Speed{}, err
	}
	status("Измеряем отдачу…")
	uploadTime, err := sample(0, bytes.Repeat([]byte{0x37}, up))
	if err != nil {
		return Speed{}, err
	}
	return Speed{Download: float64(down) * 8 / downloadTime / 1e6, Upload: float64(up) * 8 / uploadTime / 1e6, Latency: latency[1]}, nil
}
