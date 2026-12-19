<p align="center">
  <img src="linia-icon.png" alt="Иконка Линии VPN" width="112" />
</p>

<h1 align="center">Линия VPN</h1>

<p align="center">Клиент для macOS и Windows с поддержкой подписок, прокси и маршрутов для приложений.</p>

<p align="center">
  <a href="https://github.com/Takaesi/linia-vpn/releases"><b>Релизы</b></a> · <a href="#сборка-из-исходников"><b>Сборка из исходников</b></a>
</p>

## Поддерживаемые платформы

| Платформа | Требования | Версия | Исходники |
| --- | --- | --- | --- |
| **macOS** | macOS 14 или новее, Apple silicon | 0.3.0 | [`macos/`](macos/) · Swift и SwiftUI |
| **Windows** | Windows 11 x64, Microsoft WebView2 Runtime | 0.1.0 | [`windows/`](windows/) · Go и Wails |

## Возможности

- Добавляйте подписки по HTTPS и импортируйте совместимые профили Mihomo и Clash.
- Подключайте отдельные HTTP, HTTPS и SOCKS5-прокси.
- Сравнивайте задержку серверов в разделе «Страны».
- Настраивайте прямое подключение или отдельный маршрут через VPN либо прокси для выбранного приложения.

## Установка

**macOS.** Откройте `.dmg` и перетащите «Линию VPN» в «Программы». При первом подключении приложение попросит разрешение администратора для установки службы.

**Windows.** Запустите `.exe`, подтвердите запрос UAC и дождитесь завершения установки. Откройте «Линию VPN» из меню «Пуск». Установщик регистрирует службу VPN.

Для macOS используется локальная подпись ad hoc без нотариального заверения Apple. Установщик Windows выпущен без подписи Authenticode.

В «Подписках» добавьте ссылку от вашего провайдера или импортируйте профиль. Для отдельного сервера используйте раздел «Прокси».

## Сборка из исходников

```bash
git clone https://github.com/Takaesi/linia-vpn.git
cd linia-vpn
```

### macOS

На Mac с Apple silicon установите Swift 5.10 или новее и инструменты командной строки Xcode. Скрипт создаёт DMG и ZIP в `macos/build/`.

```bash
cd macos
swift run LiniaCheck
bash scripts/build-app.sh
```

[Документация для macOS](macos/README.md).

### Windows

В среде с Bash установите Go 1.24 или новее, NSIS (`makensis`), `curl`, `unzip` и `shasum`. Скрипт кросс-компилирует приложение и службу для Windows x64 и создаёт установщик в `windows/build/`.

```bash
cd windows
go test ./internal/model ./internal/engine
bash scripts/package.sh
```

[Документация для Windows](windows/README.md).

## Компоненты

Для подключения используется Mihomo 1.19.33. Сборка для Windows также включает Wintun 0.14.1. Скрипты сборки загружают эти компоненты, проверяют их по SHA-256 и включают лицензии в установочные пакеты. [Mihomo](https://github.com/MetaCubeX/mihomo/tree/v1.19.33) · [Wintun](https://www.wintun.net/).
