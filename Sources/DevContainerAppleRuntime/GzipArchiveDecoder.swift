// Copyright 2026 devcontainer project authors. SPDX-License-Identifier: Apache-2.0

import DevContainerModel
import Foundation
import zlib

/// Decode before tar validation so compressed bytes cannot bypass path checks.
enum GzipArchiveDecoder {
    /// Match the gateway's per-request buffered-body limit after decompression.
    static let maximumDecodedBytes = 1_073_741_824

    static func decodeIfNeeded(
        _ archive: Data,
        maximumBytes: Int = maximumDecodedBytes
    ) throws -> Data {
        guard archive.starts(with: [0x1F, 0x8B]) else { return archive }
        guard archive.count <= Int(UInt32.max), maximumBytes >= 0 else {
            throw invalid("gzip build context exceeds the decoder input limit")
        }
        var stream = z_stream()
        guard inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw invalid("cannot initialise gzip build context decoder")
        }
        defer { inflateEnd(&stream) }
        return try archive.withUnsafeBytes { input in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = UInt32(archive.count)
            var decoded = Data()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                try Task.checkCancellation()
                let status = buffer.withUnsafeMutableBufferPointer { output in
                    stream.next_out = output.baseAddress
                    stream.avail_out = UInt32(output.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                guard status == Z_OK || status == Z_STREAM_END else {
                    throw invalid("gzip build context is corrupt or truncated")
                }
                let count = buffer.count - Int(stream.avail_out)
                guard count <= maximumBytes - decoded.count else {
                    throw invalid("gzip build context expands beyond \(maximumBytes) bytes")
                }
                decoded.append(contentsOf: buffer.prefix(count))
                if status == Z_STREAM_END {
                    guard stream.avail_in > 0 else { return decoded }
                    // Gzip permits concatenated members. Reset CRC and size
                    // accounting for each member; reject non-gzip trailing data.
                    guard inflateReset2(&stream, 31) == Z_OK else {
                        throw invalid("cannot reset gzip build context decoder")
                    }
                }
            }
        }
    }

    private static func invalid(_ message: String) -> DevContainerError {
        DevContainerError(.invalidRequest, message: message)
    }
}
