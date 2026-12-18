<p align="center">
  <img src="linia-icon.png" alt="Иконка Линии VPN" width="112" />
</p>

<h1 align="center">Линия VPN</h1>

<p align="center">Клиент для macOS и Windows с поддержкой подписок, прокси и маршрутов для приложений.</p>

<p align="center">
  <a href="https://github.com/Takaesi/linia-vpn/releases/tag/desktop-preview-1"><b>Скачать из GitHub Releases</b></a>
</p>

## Скачать

| Платформа | Требования | Версия | Установщик |
| --- | --- | --- | --- |
| **macOS** | macOS 14 или новее, Apple silicon | 0.3.0 | [Скачать `.dmg`](https://github.com/Takaesi/linia-vpn/releases/download/desktop-preview-1/Linia-VPN-0.3.0.dmg) |
| **Windows** | Windows 11 x64, Microsoft WebView2 Runtime | 0.1.0 | [Скачать `.exe`](https://github.com/Takaesi/linia-vpn/releases/download/desktop-preview-1/Linia-VPN-0.1.0-Windows-11-x64-Setup.exe) |

[Контрольные суммы SHA-256](https://github.com/Takaesi/linia-vpn/releases/download/desktop-preview-1/SHA256SUMS.txt)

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

## Компоненты

Для подключения используется [Mihomo](https://github.com/MetaCubeX/mihomo/tree/v1.19.33). Сборка для Windows также включает [Wintun](https://www.wintun.net/). Лицензии входят в установочные пакеты.
