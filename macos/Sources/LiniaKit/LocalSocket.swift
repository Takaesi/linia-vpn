import Foundation
import Darwin

struct LocalSocket {
    private let descriptor: Int32

    private init(_ descriptor: Int32) { self.descriptor = descriptor }

    private static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw LiniaError("Слишком длинный путь к локальному сокету.")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { storage in
            bytes.withUnsafeBytes { storage.copyBytes(from: $0) }
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let length = socklen_t(address.sun_len)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, length) }
        }
    }

    private static func create() throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LiniaError("Не удалось открыть локальный сокет.") }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
            Darwin.close(fd)
            throw LiniaError("Не удалось настроить локальный сокет.")
        }
        return fd
    }

    private func configureIO(seconds: Int = 10) {
        var reuse: Int32 = 1
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &reuse, socklen_t(MemoryLayout.size(ofValue: reuse)))
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
    }

    static func connect(to path: String, seconds: Int) throws -> Self {
        let fd = try create()
        let client = Self(fd)
        client.configureIO(seconds: seconds)
        do {
            let result = try withAddress(path) { Darwin.connect(fd, $0, $1) }
            guard result == 0 else { throw LiniaError("Служба туннеля недоступна.") }
            return client
        } catch {
            client.close()
            throw error
        }
    }

    func write(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let start = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let count = Darwin.send(descriptor, start.advanced(by: offset), raw.count - offset, 0)
                guard count > 0 else { throw LiniaError("Связь с локальной службой прервалась.") }
                offset += count
            }
        }
    }

    func read(limit: Int) throws -> Data {
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = bytes.withUnsafeMutableBytes { Darwin.recv(descriptor, $0.baseAddress, $0.count, 0) }
            guard count >= 0, data.count + count <= limit else {
                throw LiniaError("Локальная служба не ответила или прислала слишком большой ответ.")
            }
            if count == 0 { break }
            data.append(contentsOf: bytes.prefix(count))
        }
        return data
    }

    func close() { Darwin.close(descriptor) }
}
