import Foundation

enum DebugLog {
    private static let directory = (NSHomeDirectory() as NSString)
        .appendingPathComponent("Library/Application Support/LumaRow")
    private static let path = (directory as NSString).appendingPathComponent("lumarow-debug.log")
    private static let queue = DispatchQueue(label: "io.lumarow.mac.log")

    static func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(message)\n"
        queue.async {
            let fileManager = FileManager.default
            try? fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true)
            let url = URL(fileURLWithPath: path)
            let data = Data(line.utf8)
            if fileManager.fileExists(atPath: path) {
                if let handle = try? FileHandle(forWritingTo: url) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                }
            } else {
                try? data.write(to: url)
            }
            fputs(line, stderr)
        }
    }
}
