package main

import (
	"embed"
	"io/fs"
	"os"
	"path/filepath"

	"github.com/wailsapp/wails/v2"
	"github.com/wailsapp/wails/v2/pkg/options"
	"github.com/wailsapp/wails/v2/pkg/options/assetserver"
	"github.com/wailsapp/wails/v2/pkg/options/windows"
)

//go:embed ui/*
var content embed.FS

func main() {
	app, err := newApp()
	if err != nil {
		os.Exit(1)
	}
	assets, err := fs.Sub(content, "ui")
	if err != nil {
		os.Exit(1)
	}
	if err := wails.Run(&options.App{
		Title: "Линия VPN", Width: 965, Height: 660, MinWidth: 740, MinHeight: 535,
		BackgroundColour: options.NewRGB(29, 30, 29),
		AssetServer:      &assetserver.Options{Assets: assets},
		OnStartup:        app.startup, OnShutdown: app.shutdown, Bind: []any{app},
		Windows:            &windows.Options{WebviewUserDataPath: filepath.Join(app.dir, "WebView"), Theme: windows.SystemDefault, DisablePinchZoom: true},
		SingleInstanceLock: &options.SingleInstanceLock{UniqueId: "d1238119-5e8a-4f34-8198-e30c6a4269a1"},
	}); err != nil {
		os.Exit(1)
	}
}
