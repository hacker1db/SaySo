import CSaysoCore
import Foundation

/// Low-level Swift <-> Rust FFI helpers. Keeps ownership and UTF-8 / slice borrowing in one place.
enum RustCore {
    static var abiVersion: UInt32 { sayso_abi_version() }

    private static let logLock = NSLock()
    private static var loggedFailures: Set<String> = []

    /// Checks a Rust FFI status code. On error (including a caught panic `SAYSO_ERR_PANIC`), logs once
    /// per entry point and returns `false` so callers fall back safely without crashing the app.
    @inline(__always)
    @discardableResult
    static func ok(_ rc: Int32, _ fn: String) -> Bool {
        if rc == SAYSO_OK.rawValue { return true }
        logLock.lock()
        let first = loggedFailures.insert(fn).inserted
        logLock.unlock()
        if first {
            fputs("sayso_core: \(fn) failed with status \(rc); falling back safely\n", stderr)
        }
        return false
    }

    /// Borrows a Swift String's UTF-8 storage (zero-copy for native Swift strings) for the duration of `body`.
    @inline(__always)
    static func withUTF8<R>(_ string: String, _ body: (UnsafePointer<UInt8>?, Int) -> R) -> R {
        var copy = string
        return copy.withUTF8 { buf in
            body(buf.baseAddress, buf.count)
        }
    }

    /// Packs an array of Swift Strings iteratively into one contiguous UTF-8 buffer and passes
    /// `SaysoStrView` descriptors to `body` (no recursion, safe for large part counts on small thread stacks).
    static func withUTF8Views<R>(_ strings: [String], _ body: (UnsafePointer<SaysoStrView>?, Int) -> R) -> R {
        if strings.isEmpty { return body(nil, 0) }
        var total = 0
        for s in strings { total += s.utf8.count }
        var storage: [UInt8] = []
        storage.reserveCapacity(total)
        var offsets: [Int] = []
        offsets.reserveCapacity(strings.count)
        for s in strings {
            offsets.append(storage.count)
            storage.append(contentsOf: s.utf8)
        }
        return storage.withUnsafeBufferPointer { buf in
            let base = buf.baseAddress
            var views: [SaysoStrView] = []
            views.reserveCapacity(strings.count)
            for i in 0..<strings.count {
                let len = strings[i].utf8.count
                let ptr = len > 0 ? base?.advanced(by: offsets[i]) : nil
                views.append(SaysoStrView(ptr: ptr, len: len))
            }
            return views.withUnsafeBufferPointer { vb in
                body(vb.baseAddress, vb.count)
            }
        }
    }

    /// Copies a Rust-owned `SaysoBuf` into a Swift `String` and frees the Rust buffer.
    @inline(__always)
    static func takeString(_ buf: SaysoBuf) -> String {
        defer { sayso_buf_free(buf) }
        guard let ptr = buf.ptr, buf.len > 0 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: ptr, count: buf.len), as: UTF8.self)
    }

    /// Copies a Rust-owned `SaysoBuf` into Swift `Data` and frees the Rust buffer.
    @inline(__always)
    static func takeData(_ buf: SaysoBuf) -> Data {
        defer { sayso_buf_free(buf) }
        guard let ptr = buf.ptr, buf.len > 0 else { return Data() }
        return Data(bytes: ptr, count: buf.len)
    }

    /// Copies a Rust-owned `SaysoF32Buf` into `[Float]` and frees the Rust buffer.
    @inline(__always)
    static func takeFloats(_ buf: SaysoF32Buf) -> [Float] {
        defer { sayso_f32_buf_free(buf) }
        guard let ptr = buf.ptr, buf.len > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: ptr, count: buf.len))
    }

    /// Copies a Rust-owned `SaysoStrList` into `[String]` and frees the Rust list and its buffers.
    @inline(__always)
    static func takeStringList(_ list: SaysoStrList) -> [String] {
        defer { sayso_str_list_free(list) }
        guard let items = list.items, list.len > 0 else { return [] }
        var out: [String] = []
        out.reserveCapacity(list.len)
        for i in 0..<list.len {
            let b = items[i]
            if let ptr = b.ptr, b.len > 0 {
                out.append(String(decoding: UnsafeBufferPointer(start: ptr, count: b.len), as: UTF8.self))
            } else {
                out.append("")
            }
        }
        return out
    }
}
