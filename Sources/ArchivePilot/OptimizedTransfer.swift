import Foundation
import CryptoKit
import Darwin

enum OptimizedTransfer {
    struct Result {
        let digest: String
        let metrics: CopyMetrics
    }

    // One read of the source: hash the same buffers that are sent to the destination.
    // The OS write cache overlaps buffered writes with subsequent reads. No sleeps,
    // bandwidth cap or per-buffer journal/UI updates are performed.
    static func copyAndHash(from source: URL, to destination: URL, size: Int64,
                            sample: @Sendable (CopySample) -> Void) throws -> Result {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let descriptor = destination.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR) }
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: destination.path]) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? output.close() }
        var hash = SHA256()
        var copied: Int64 = 0
        var peak: Int64 = 0
        let start = ProcessInfo.processInfo.systemUptime
        var lastTime = start
        var lastBytes: Int64 = 0
        while try autoreleasepool(invoking: {
            guard let data = try input.read(upToCount: 8 * 1024 * 1024), !data.isEmpty else { return false }
            hash.update(data: data)
            try output.write(contentsOf: data)
            copied += Int64(data.count)
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastTime >= 0.5 {
                let speed = Int64(Double(copied - lastBytes) / max(0.001, now - lastTime))
                peak = max(peak, speed)
                sample(CopySample(bytes: copied, total: size, seconds: now - start, bytesPerSecond: speed))
                lastBytes = copied; lastTime = now
            }
            return true
        }) {}
        try output.synchronize()
        try output.close()
        let seconds = max(0.000_001, ProcessInfo.processInfo.systemUptime - start)
        let average = Int64(Double(copied) / seconds)
        peak = max(peak, average)
        sample(CopySample(bytes: copied, total: size, seconds: seconds, bytesPerSecond: average))
        guard copied == size else { throw ArchiveError.sourceChanged }
        let result = source.path.withCString { src in
            destination.path.withCString { dst in
                Darwin.copyfile(src, dst, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW))
            }
        }
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: destination.path]) }
        return Result(digest: hash.finalize().map { String(format: "%02x", $0) }.joined(),
                      metrics: CopyMetrics(bytes: copied, seconds: seconds, peakBytesPerSecond: peak))
    }
}
