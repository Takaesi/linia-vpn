import Foundation

public enum TunnelLaunch {
    public static let errorPrefix = "LINIA_START_ERROR:"

    public enum Failure: String, LocalizedError {
        case authorization, setup, service, locked, profile, configuration, interface, selection, channel, timeout

        public var errorDescription: String? {
            switch self {
            case .authorization: return "Для установки службы VPN нужно один раз подтвердить запрос администратора macOS."
            case .setup: return "Не удалось подготовить службу VPN. Откройте «Линию VPN» из папки «Программы» и повторите попытку."
            case .service: return "Служба VPN завершила сеанс. Подключитесь снова."
            case .locked: return "Предыдущий туннель Линии ещё завершает работу. Повторите подключение через несколько секунд."
            case .profile: return "Движок не смог загрузить серверы из подписки."
            case .configuration: return "Mihomo не принял настройки туннеля при запуске."
            case .interface: return "Mihomo не создал сетевой интерфейс TUN."
            case .selection: return "Туннель не смог выбрать сервер из подписки. Выберите другой сервер во вкладке «Страны»."
            case .channel: return "Служба VPN недоступна. Проверьте, разрешена ли фоновая работа Линии в системных настройках."
            case .timeout: return "Служба VPN не завершила запуск вовремя."
            }
        }
    }

    public static func reportedFailure(in output: Data) -> Failure {
        for line in String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline) {
            if line.hasPrefix(errorPrefix), let failure = Failure(rawValue: String(line.dropFirst(errorPrefix.count))) {
                return failure
            }
        }
        return .service
    }
}
