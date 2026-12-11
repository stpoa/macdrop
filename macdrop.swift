import Foundation
import CoreBluetooth
import AppKit
import ImageIO
import UniformTypeIdentifiers

let defaultServiceUUID = "7E570001-0000-1000-8000-00805F9B34FB"
let defaultDataUUID    = "7E570002-0000-1000-8000-00805F9B34FB"
let defaultCtrlUUID    = "7E570003-0000-1000-8000-00805F9B34FB"

enum CommandMode {
    case listen
    case send
}

enum InputSource {
    case clipboard
    case clipboardImage
    case screenshot
    case text(String)
    case file(String)
    case stdin
}

struct MacDropConfig {
    var command: CommandMode = .listen
    var localName: String = "MacDrop"
    var targetName: String? = nil
    var savePath: String? = "/tmp/macdrop_last.jpg"
    var beep: Bool = true
    var interactive: Bool = true
    var source: InputSource = .clipboard
    var maxWidth: Int = 2048
    var quality: Int = 90
    var rawImage: Bool = false
    var timeoutSeconds: TimeInterval = 15
    var chunkSize: Int = 512
    var fastMode: Bool = false
    var verbose: Bool = false
    var serviceUUID = CBUUID(string: defaultServiceUUID)
    var dataUUID = CBUUID(string: defaultDataUUID)
    var ctrlUUID = CBUUID(string: defaultCtrlUUID)
}

func printUsage() {
    print("""
    Usage:
      macdrop [listen] [options]   Start 2-way BLE peer (receives + interactive send on Enter)
      macdrop send [options]       Send once from clipboard/file/text/screenshot and exit
      macdrop-rx [options]         Alias for 'macdrop listen --no-interactive'
      macdrop-tx [options]         Alias for 'macdrop send'

    2-way peer options (listen):
      --name <name>          BLE advertised name for this Mac (default: MacDrop)
      --to <name>            Only send to a peer advertising this BLE name
      --out <path>           Save latest received image to path (default: /tmp/macdrop_last.jpg)
      --no-save              Do not write received images to disk
      --no-beep              Disable system beep after receiving payload
      --no-interactive       Disable keyboard input in listen mode

    Send options (macdrop send / macdrop-tx, or pass directly to macdrop):
      -i, --image            Send image from the clipboard (e.g. after Cmd+Ctrl+Shift+4)
      -s, --screenshot       Capture an interactive screenshot and send as JPEG
      -t, --text <text>      Send text passed directly on the command line
      -f, --file <path>      Send a file (image or UTF-8 text)
      -,  --stdin            Read payload from standard input
      --max-width <px>       Max image dimension in pixels (default: 2048)
      --quality <1-100>      JPEG quality for images (default: 90)
      --raw                  Send image without resizing or JPEG re-encoding
      --chunk-size <bytes>   Max BLE chunk size in bytes (default: 512)
      --fast                 Use paced writeWithoutResponse instead of acknowledged writes
      --timeout <seconds>    Discovery/inactivity timeout in seconds (default: 15)

    Common options:
      --uuid <uuid>          Override primary BLE service UUID
      -v, --verbose          Print diagnostic logs
      -h, --help             Show this help message
    """)
}

func parseArgs() -> MacDropConfig {
    var cfg = MacDropConfig()
    let prog = URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent
    var args = Array(CommandLine.arguments.dropFirst())
    var explicitCommand = false

    if prog == "macdrop-tx" {
        cfg.command = .send
        explicitCommand = true
    } else if prog == "macdrop-rx" {
        cfg.command = .listen
        cfg.interactive = false
        explicitCommand = true
    }

    if let first = args.first {
        if first == "send" {
            cfg.command = .send
            explicitCommand = true
            args.removeFirst()
        } else if first == "listen" {
            cfg.command = .listen
            explicitCommand = true
            args.removeFirst()
        }
    }

    var nameArg: String? = nil
    var i = 0
    while i < args.count {
        switch args[i] {
        case "-i", "--image":
            cfg.source = .clipboardImage
            if !explicitCommand { cfg.command = .send }
        case "-s", "--screenshot":
            cfg.source = .screenshot
            if !explicitCommand { cfg.command = .send }
        case "-t", "--text":
            i += 1
            guard i < args.count else { fputs("Missing value for --text\n", stderr); exit(2) }
            cfg.source = .text(args[i])
            if !explicitCommand { cfg.command = .send }
        case "-f", "--file":
            i += 1
            guard i < args.count else { fputs("Missing value for --file\n", stderr); exit(2) }
            cfg.source = .file(args[i])
            if !explicitCommand { cfg.command = .send }
        case "-", "--stdin":
            cfg.source = .stdin
            if !explicitCommand { cfg.command = .send }
        case "--raw":
            cfg.rawImage = true
            if !explicitCommand { cfg.command = .send }
        case "--name":
            i += 1
            guard i < args.count else { fputs("Missing value for --name\n", stderr); exit(2) }
            nameArg = args[i]
        case "--to":
            i += 1
            guard i < args.count else { fputs("Missing value for --to\n", stderr); exit(2) }
            cfg.targetName = args[i]
        case "--out":
            i += 1
            guard i < args.count else { fputs("Missing value for --out\n", stderr); exit(2) }
            cfg.savePath = args[i]
        case "--no-save":
            cfg.savePath = nil
        case "--no-beep":
            cfg.beep = false
        case "--no-interactive":
            cfg.interactive = false
        case "--max-width":
            i += 1
            guard i < args.count, let w = Int(args[i]), w > 0 else {
                fputs("Invalid value for --max-width\n", stderr); exit(2)
            }
            cfg.maxWidth = w
        case "--quality":
            i += 1
            guard i < args.count, let q = Int(args[i]), (1...100).contains(q) else {
                fputs("Invalid value for --quality (expected 1-100)\n", stderr); exit(2)
            }
            cfg.quality = q
        case "--chunk-size":
            i += 1
            guard i < args.count, let c = Int(args[i]), c >= 20 else {
                fputs("Invalid value for --chunk-size (expected >= 20)\n", stderr); exit(2)
            }
            cfg.chunkSize = c
        case "--fast":
            cfg.fastMode = true
        case "--timeout":
            i += 1
            guard i < args.count, let t = Double(args[i]), t > 0 else {
                fputs("Invalid value for --timeout\n", stderr); exit(2)
            }
            cfg.timeoutSeconds = t
        case "--uuid":
            i += 1
            guard i < args.count else { fputs("Missing value for --uuid\n", stderr); exit(2) }
            cfg.serviceUUID = CBUUID(string: args[i])
        case "-v", "--verbose":
            cfg.verbose = true
        case "-h", "--help":
            printUsage()
            exit(0)
        default:
            fputs("Unknown option: \(args[i])\n", stderr)
            printUsage()
            exit(2)
        }
        i += 1
    }

    if let n = nameArg {
        if cfg.command == .send {
            // Preserve backwards compatibility with `macdrop-tx --name <target>`.
            if cfg.targetName == nil {
                cfg.targetName = n
            }
        } else {
            cfg.localName = n
        }
    }

    return cfg
}

func stateLabel(_ state: CBManagerState) -> String {
    switch state {
    case .unknown: return "unknown"
    case .resetting: return "resetting"
    case .unsupported: return "unsupported"
    case .unauthorized: return "unauthorized"
    case .poweredOff: return "poweredOff"
    case .poweredOn: return "poweredOn"
    @unknown default: return "unknown(\(state.rawValue))"
    }
}

func authLabel(_ auth: CBManagerAuthorization) -> String {
    switch auth {
    case .notDetermined: return "notDetermined"
    case .restricted: return "restricted"
    case .denied: return "denied"
    case .allowedAlways: return "allowedAlways"
    @unknown default: return "unknown(\(auth.rawValue))"
    }
}

func formatBytes(_ bytes: Int) -> String {
    if bytes < 1024 {
        return "\(bytes) B"
    } else if bytes < 1024 * 1024 {
        return String(format: "%.1f KB", Double(bytes) / 1024.0)
    } else {
        return String(format: "%.2f MB", Double(bytes) / (1024.0 * 1024.0))
    }
}

func renderProgressBar(label: String, current: Int, total: Int?, startTime: Date?) -> String {
    let speedStr: String
    if let start = startTime {
        let elapsed = Date().timeIntervalSince(start)
        if elapsed >= 0.2 && current > 0 {
            speedStr = "  \(formatBytes(Int(Double(current) / elapsed)))/s"
        } else {
            speedStr = ""
        }
    } else {
        speedStr = ""
    }

    if let total = total, total > 0 {
        let ratio = min(1.0, max(0.0, Double(current) / Double(total)))
        let width = 20
        let filled = Int((ratio * Double(width)).rounded(.down))
        let bar = String(repeating: "█", count: filled) + String(repeating: "░", count: width - filled)
        let pct = Int((ratio * 100.0).rounded())
        return String(format: "%@ [%@] %3d%%  %@ / %@%@", label, bar, pct, formatBytes(current), formatBytes(total), speedStr)
    } else {
        return "\(label)  \(formatBytes(current))\(speedStr)"
    }
}

func isImageFile(path: String, data: Data) -> Bool {
    let ext = (path as NSString).pathExtension.lowercased()
    if ["jpg", "jpeg", "png", "gif", "webp", "heic", "tiff", "tif", "bmp"].contains(ext) {
        return true
    }
    if data.starts(with: [0xFF, 0xD8, 0xFF]) || data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
        return true
    }
    return false
}

func compressToJPEG(_ data: Data, maxWidth: Int, quality: Int) -> Data? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
          let fullImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        return nil
    }

    let cgImage: CGImage
    if max(fullImage.width, fullImage.height) > maxWidth {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxWidth,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        cgImage = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) ?? fullImage
    } else {
        cgImage = fullImage
    }

    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
        return nil
    }
    let destOpts: [CFString: Any] = [
        kCGImageDestinationLossyCompressionQuality: Double(quality) / 100.0
    ]
    CGImageDestinationAddImage(dest, cgImage, destOpts as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return out as Data
}

func prepareImageData(_ data: Data, config: MacDropConfig) -> Data {
    if config.rawImage {
        return data
    }
    if let compressed = compressToJPEG(data, maxWidth: config.maxWidth, quality: config.quality), !compressed.isEmpty {
        if config.verbose {
            fputs("[macdrop] Compressed image: \(data.count) B -> \(compressed.count) B JPEG\n", stderr)
        }
        return compressed
    }
    return data
}

func readClipboardImageData(_ pb: NSPasteboard) -> Data? {
    if let png = pb.data(forType: .png), !png.isEmpty {
        return png
    }
    if let tiff = pb.data(forType: .tiff), !tiff.isEmpty {
        return tiff
    }
    if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
        for url in urls {
            if let data = try? Data(contentsOf: url), !data.isEmpty, isImageFile(path: url.path, data: data) {
                return data
            }
        }
    }
    if let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation, !tiff.isEmpty {
        return tiff
    }
    return nil
}

func loadPayload(source: InputSource, config: MacDropConfig) -> Result<(mode: String, data: Data), Error> {
    struct PayloadError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    switch source {
    case .screenshot:
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("macdrop_cap_\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let cap = Process()
        cap.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        cap.arguments = ["-i", "-t", "jpg", tmp.path]
        do {
            try cap.run()
            cap.waitUntilExit()
        } catch {
            return .failure(PayloadError(message: "Failed to launch screencapture: \(error.localizedDescription)"))
        }
        guard cap.terminationStatus == 0, FileManager.default.fileExists(atPath: tmp.path) else {
            return .failure(PayloadError(message: "Screenshot cancelled or Screen Recording permission denied."))
        }

        guard let raw = try? Data(contentsOf: tmp), !raw.isEmpty else {
            return .failure(PayloadError(message: "Captured screenshot file is empty."))
        }
        return .success(("IMG", prepareImageData(raw, config: config)))

    case .clipboardImage:
        let pb = NSPasteboard.general
        guard let imgData = readClipboardImageData(pb) else {
            return .failure(PayloadError(message: "Clipboard has no image."))
        }
        return .success(("IMG", prepareImageData(imgData, config: config)))

    case .clipboard:
        let pb = NSPasteboard.general
        let text = pb.string(forType: .string)

        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in urls {
                if let data = try? Data(contentsOf: url), !data.isEmpty, isImageFile(path: url.path, data: data) {
                    return .success(("IMG", prepareImageData(data, config: config)))
                }
            }
        }

        if (text ?? "").isEmpty, let imgData = readClipboardImageData(pb) {
            return .success(("IMG", prepareImageData(imgData, config: config)))
        }

        if let str = text, !str.isEmpty {
            return .success(("TXT", Data(str.utf8)))
        }

        if let imgData = readClipboardImageData(pb) {
            return .success(("IMG", prepareImageData(imgData, config: config)))
        }

        return .failure(PayloadError(message: "Clipboard has no text or image."))

    case .text(let str):
        guard !str.isEmpty else {
            return .failure(PayloadError(message: "Provided text is empty."))
        }
        return .success(("TXT", Data(str.utf8)))

    case .file(let path):
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return .failure(PayloadError(message: "Failed to read file or file is empty: \(path)"))
        }
        if isImageFile(path: url.path, data: data) {
            return .success(("IMG", prepareImageData(data, config: config)))
        }
        return .success(("TXT", data))

    case .stdin:
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard !data.isEmpty else {
            return .failure(PayloadError(message: "Standard input is empty."))
        }
        if isImageFile(path: "", data: data) {
            return .success(("IMG", prepareImageData(data, config: config)))
        }
        return .success(("TXT", data))
    }
}

final class Receiver: NSObject, CBPeripheralManagerDelegate, @unchecked Sendable {
    private let config: MacDropConfig
    private var pm: CBPeripheralManager!
    private var buffer = Data()
    private var mode = "TXT"
    private var expectedBytes: Int?
    private var transferStart: Date?
    private var lastProgressDraw = Date.distantPast
    private var hasActiveProgressLine = false
    private var ready = false
    private let onReady: (() -> Void)?
    private let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    init(config: MacDropConfig, onReady: (() -> Void)? = nil) {
        self.config = config
        self.onReady = onReady
        super.init()
        log("Starting MacDrop receiver (Bluetooth auth: \(authLabel(CBManager.authorization)))...")
        self.pm = CBPeripheralManager(delegate: self, queue: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            guard let self = self, !self.ready else { return }
            self.log("Still waiting for Bluetooth peripheral (state: \(stateLabel(self.pm.state)), auth: \(authLabel(CBManager.authorization))).")
            self.log("If this does not start, enable Bluetooth access for your Terminal app in System Settings -> Privacy & Security -> Bluetooth.")
        }
    }

    private func clearProgressLine() {
        if hasActiveProgressLine {
            fputs("\r\u{001B}[K", stdout)
            fflush(stdout)
            hasActiveProgressLine = false
        }
    }

    private func drawProgress(force: Bool = false) {
        guard !config.verbose, isatty(STDOUT_FILENO) != 0 else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastProgressDraw) < 0.08 {
            return
        }
        lastProgressDraw = now
        let ts = timeFormatter.string(from: now)
        let line = renderProgressBar(
            label: "[\(ts)] Receiving \(mode)",
            current: buffer.count,
            total: expectedBytes,
            startTime: transferStart
        )
        fputs("\r\u{001B}[K\(line)", stdout)
        fflush(stdout)
        hasActiveProgressLine = true
    }

    func log(_ msg: String) {
        clearProgressLine()
        let ts = timeFormatter.string(from: Date())
        print("[\(ts)] \(msg)")
        fflush(stdout)
    }

    private func debug(_ msg: String) {
        if config.verbose {
            log("[debug] \(msg)")
        }
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        debug("Bluetooth peripheral state: \(stateLabel(peripheral.state)) (auth: \(authLabel(CBManager.authorization)))")
        switch peripheral.state {
        case .poweredOn:
            let dataChar = CBMutableCharacteristic(
                type: config.dataUUID,
                properties: [.write, .writeWithoutResponse],
                value: nil,
                permissions: [.writeable]
            )
            let ctrlChar = CBMutableCharacteristic(
                type: config.ctrlUUID,
                properties: [.write],
                value: nil,
                permissions: [.writeable]
            )
            let svc = CBMutableService(type: config.serviceUUID, primary: true)
            svc.characteristics = [dataChar, ctrlChar]
            pm.removeAllServices()
            pm.add(svc)
        case .poweredOff:
            log("Bluetooth is powered off. Waiting for Bluetooth to turn on...")
        case .unauthorized:
            fputs("Bluetooth permission denied. Grant access in System Settings -> Privacy & Security -> Bluetooth.\n", stderr)
        case .unsupported:
            fputs("Bluetooth Low Energy peripheral mode is not supported on this Mac.\n", stderr)
            exit(1)
        case .resetting:
            log("Bluetooth is resetting...")
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error = error {
            fputs("Failed to add BLE service: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        pm.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [config.serviceUUID],
            CBAdvertisementDataLocalNameKey: config.localName
        ])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error = error {
            fputs("Failed to start BLE advertising: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        ready = true
        log("Listening on BLE as \"\(config.localName)\" (text + images)...")
        onReady?()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        var finishedPayload: (mode: String, data: Data, elapsed: TimeInterval?)?
        var receivedData = false

        for req in requests {
            if req.characteristic.uuid == config.ctrlUUID {
                guard let val = req.value, let cmd = String(data: val, encoding: .utf8) else {
                    continue
                }
                if cmd == "TXT" || cmd == "IMG" {
                    clearProgressLine()
                    buffer.removeAll(keepingCapacity: true)
                    mode = cmd
                    expectedBytes = nil
                    transferStart = Date()
                    debug("Transfer started (\(cmd))")
                } else if cmd.hasPrefix("LEN:"), let len = Int(cmd.dropFirst(4)), len > 0 {
                    expectedBytes = len
                    if transferStart == nil { transferStart = Date() }
                    debug("Expected payload size: \(len) B")
                    drawProgress(force: true)
                } else if cmd == "EOF" {
                    let elapsed = transferStart.map { Date().timeIntervalSince($0) }
                    finishedPayload = (mode, buffer, elapsed)
                    buffer.removeAll(keepingCapacity: false)
                    expectedBytes = nil
                    transferStart = nil
                }
            } else if req.characteristic.uuid == config.dataUUID, let val = req.value {
                if transferStart == nil { transferStart = Date() }
                buffer.append(val)
                receivedData = true
                debug("Chunk +\(val.count) B (total \(buffer.count) B)")
            }
        }

        if let first = requests.first {
            peripheral.respond(to: first, withResult: .success)
        }

        if receivedData && finishedPayload == nil {
            let isDone = expectedBytes.map { buffer.count >= $0 } ?? false
            if isDone || buffer.count >= 512 {
                drawProgress(force: isDone)
            }
        }

        if let payload = finishedPayload {
            clearProgressLine()
            handleEOF(mode: payload.mode, data: payload.data, elapsed: payload.elapsed)
        }
    }

    private func handleEOF(mode: String, data: Data, elapsed: TimeInterval?) {
        guard !data.isEmpty else {
            log("Ignored empty \(mode) payload.")
            return
        }

        let pb = NSPasteboard.general
        pb.clearContents()

        let stats: String
        if let elapsed = elapsed, elapsed >= 0.2 {
            let speed = Int(Double(data.count) / elapsed)
            stats = "\(formatBytes(data.count)) in \(String(format: "%.1fs", elapsed)), \(formatBytes(speed))/s"
        } else {
            stats = "\(data.count) B"
        }

        if mode == "TXT" {
            if let str = String(data: data, encoding: .utf8) {
                pb.setString(str, forType: .string)
                log("Received text (\(stats)) -> copied to clipboard")
            } else {
                fputs("Failed to decode UTF-8 text payload (\(data.count) B)\n", stderr)
                return
            }
        } else if mode == "IMG" {
            if let img = NSImage(data: data) {
                pb.writeObjects([img])
                if let savePath = config.savePath {
                    do {
                        try data.write(to: URL(fileURLWithPath: savePath))
                        log("Received image (\(stats)) -> clipboard (Cmd+V) & \(savePath)")
                    } catch {
                        log("Received image (\(stats)) -> clipboard (failed to write \(savePath): \(error.localizedDescription))")
                    }
                } else {
                    log("Received image (\(stats)) -> clipboard (Cmd+V)")
                }
            } else {
                fputs("Failed to decode image payload (\(data.count) B)\n", stderr)
                return
            }
        }

        if config.beep {
            NSSound.beep()
        }
    }
}

final class Sender: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    private let config: MacDropConfig
    private let mode: String
    private let payload: Data
    private let onSuccess: (Int, String, TimeInterval?) -> Void
    private let onFailure: (String) -> Void
    private var cm: CBCentralManager!
    private var target: CBPeripheral?
    private var dataChar: CBCharacteristic?
    private var ctrlChar: CBCharacteristic?
    private var offset = 0
    private var confirmedOffset = 0
    private var sentLen = false
    private var sentEOF = false
    private var finishing = false
    private var finished = false
    private var useWithResponse = true
    private var retriesLeft = 2
    private var stage = "waiting for Bluetooth"
    private var transferStart: Date?
    private var lastProgressDraw = Date.distantPast
    private var hasActiveProgressLine = false
    private var timeoutWorkItem: DispatchWorkItem?

    init(
        config: MacDropConfig,
        mode: String,
        payload: Data,
        onSuccess: @escaping (Int, String, TimeInterval?) -> Void,
        onFailure: @escaping (String) -> Void
    ) {
        self.config = config
        self.mode = mode
        self.payload = payload
        self.onSuccess = onSuccess
        self.onFailure = onFailure
        super.init()
        resetTimeout(stage: "waiting for Bluetooth")
        self.cm = CBCentralManager(delegate: self, queue: nil)
    }

    private func debug(_ msg: String) {
        if config.verbose {
            fputs("[macdrop-tx] \(msg)\n", stderr)
        }
    }

    private func clearProgressLine() {
        if hasActiveProgressLine {
            fputs("\r\u{001B}[K", stderr)
            fflush(stderr)
            hasActiveProgressLine = false
        }
    }

    private func drawProgress(_ bytesSent: Int, force: Bool = false) {
        guard !config.verbose, isatty(STDERR_FILENO) != 0 else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastProgressDraw) < 0.08 {
            return
        }
        lastProgressDraw = now
        let line = renderProgressBar(
            label: "Sending \(mode)",
            current: bytesSent,
            total: payload.count,
            startTime: transferStart
        )
        fputs("\r\u{001B}[K\(line)", stderr)
        fflush(stderr)
        hasActiveProgressLine = true
    }

    private func finishSuccess() {
        guard !finished else { return }
        finished = true
        timeoutWorkItem?.cancel()
        cm.stopScan()
        clearProgressLine()
        let elapsed = transferStart.map { Date().timeIntervalSince($0) }
        onSuccess(payload.count, mode, elapsed)
    }

    private func finishFailure(_ message: String) {
        guard !finished else { return }
        finished = true
        timeoutWorkItem?.cancel()
        cm.stopScan()
        clearProgressLine()
        if let target = target {
            cm.cancelPeripheralConnection(target)
        }
        onFailure(message)
    }

    private func resetTimeout(stage: String) {
        guard !finished else { return }
        self.stage = stage
        timeoutWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, !self.finished else { return }
            let st = stateLabel(self.cm.state)
            var msg = "Timeout while \(self.stage) (Bluetooth state: \(st))."
            if self.cm.state == .unknown || self.cm.state == .unauthorized {
                msg += "\nCheck System Settings -> Privacy & Security -> Bluetooth for your Terminal/Shortcuts app."
            }
            self.finishFailure(msg)
        }
        timeoutWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + config.timeoutSeconds, execute: item)
    }

    private func retryOrFail(reason: String) {
        guard !finished else { return }
        if retriesLeft > 0 && !finishing {
            retriesLeft -= 1
            clearProgressLine()
            debug("\(reason). Retrying (\(retriesLeft) left)...")
            target = nil
            dataChar = nil
            ctrlChar = nil
            offset = 0
            confirmedOffset = 0
            sentLen = false
            sentEOF = false
            transferStart = nil
            resetTimeout(stage: "retrying connection")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self = self, !self.finished, self.cm.state == .poweredOn else { return }
                self.resetTimeout(stage: "scanning for receiver")
                self.cm.scanForPeripherals(withServices: [self.config.serviceUUID], options: nil)
            }
        } else {
            finishFailure(reason)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard !finished else { return }
        debug("Bluetooth state changed: \(stateLabel(central.state))")
        switch central.state {
        case .poweredOn:
            resetTimeout(stage: "scanning for receiver")
            debug("Scanning for \(config.serviceUUID.uuidString)...")
            cm.scanForPeripherals(withServices: [config.serviceUUID], options: nil)
        case .poweredOff:
            finishFailure("Bluetooth is powered off.")
        case .unauthorized:
            finishFailure("Bluetooth permission denied. Grant access in System Settings -> Privacy & Security -> Bluetooth.")
        case .unsupported:
            finishFailure("Bluetooth Low Energy is not supported on this Mac.")
        case .resetting, .unknown:
            break
        @unknown default:
            break
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard !finished else { return }
        let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        if let expectedName = config.targetName, advName != expectedName {
            debug("Skipping peripheral \"\(advName ?? "unknown")\" (looking for \"\(expectedName)\")")
            return
        }

        debug("Discovered receiver \"\(advName ?? "unknown")\" (RSSI \(RSSI)), connecting...")
        cm.stopScan()
        target = peripheral
        peripheral.delegate = self
        resetTimeout(stage: "connecting to receiver")
        cm.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard !finished else { return }
        debug("Connected, discovering services...")
        resetTimeout(stage: "discovering BLE services")
        peripheral.discoverServices([config.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard !finished else { return }
        if let nsErr = error as NSError?,
           nsErr.domain == CBErrorDomain,
           nsErr.code == CBError.Code.peerRemovedPairingInformation.rawValue {
            finishFailure("""
            Failed to connect: Peer removed pairing information (CBError 14).
            macOS has stale Bluetooth pairing/bonding keys for the other Mac.
            Fix:
              1. On BOTH Macs, open System Settings -> Bluetooth.
              2. If the other Mac (or "MacDrop") is listed, click (i) -> "Forget This Device".
              3. Toggle Bluetooth Off and back On on both Macs (or run: sudo pkill bluetoothd).
            """)
            return
        }
        retryOrFail(reason: "Failed to connect: \(error?.localizedDescription ?? "unknown error")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard !finished else { return }
        if finishing {
            finishSuccess()
            return
        }
        retryOrFail(reason: "Disconnected before transfer finished: \(error?.localizedDescription ?? "connection dropped")")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard !finished else { return }
        if let error = error {
            retryOrFail(reason: "Service discovery error: \(error.localizedDescription)")
            return
        }
        guard let svc = peripheral.services?.first(where: { $0.uuid == config.serviceUUID }) else {
            finishFailure("MacDrop BLE service not found on peripheral.")
            return
        }
        resetTimeout(stage: "discovering BLE characteristics")
        peripheral.discoverCharacteristics([config.dataUUID, config.ctrlUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard !finished else { return }
        if let error = error {
            retryOrFail(reason: "Characteristic discovery error: \(error.localizedDescription)")
            return
        }
        for c in service.characteristics ?? [] {
            if c.uuid == config.dataUUID { dataChar = c }
            if c.uuid == config.ctrlUUID { ctrlChar = c }
        }
        guard let ctrl = ctrlChar, let data = dataChar else {
            finishFailure("Required BLE characteristics not found.")
            return
        }

        useWithResponse = !config.fastMode && data.properties.contains(.write)
        debug("Transfer mode: \(useWithResponse ? "acknowledged (.withResponse)" : "paced (.withoutResponse)")")
        debug("Sending mode header: \(mode) (\(payload.count) B)")
        resetTimeout(stage: "sending mode header")
        peripheral.writeValue(Data(mode.utf8), for: ctrl, type: .withResponse)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard !finished else { return }
        if let error = error {
            retryOrFail(reason: "BLE write error: \(error.localizedDescription)")
            return
        }

        if sentEOF {
            drawProgress(payload.count, force: true)
            timeoutWorkItem?.cancel()
            finishing = true
            cm.cancelPeripheralConnection(peripheral)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.finishSuccess()
            }
            return
        }

        if !sentLen {
            sentLen = true
            if let ctrl = ctrlChar, payload.count >= 512 {
                debug("Sending payload size: \(payload.count) B")
                resetTimeout(stage: "sending payload size")
                peripheral.writeValue(Data("LEN:\(payload.count)".utf8), for: ctrl, type: .withResponse)
                return
            }
        }

        if transferStart == nil {
            transferStart = Date()
            drawProgress(0, force: true)
        } else if useWithResponse {
            confirmedOffset = offset
            drawProgress(confirmedOffset, force: confirmedOffset >= payload.count)
        }

        if useWithResponse {
            sendNextAckedChunk()
        } else {
            pumpFastChunks()
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if !finished && !useWithResponse && !sentEOF {
            pumpFastChunks()
        }
    }

    private func sendNextAckedChunk() {
        guard !finished, let p = target, let dc = dataChar, let cc = ctrlChar else { return }

        if offset >= payload.count {
            sendEOF(peripheral: p, ctrlChar: cc)
            return
        }

        let singlePduLimit = max(20, p.maximumWriteValueLength(for: .withoutResponse))
        let maxWithResp = max(20, p.maximumWriteValueLength(for: .withResponse))
        let mtu = min(singlePduLimit, maxWithResp, config.chunkSize)
        let end = min(offset + mtu, payload.count)
        let chunk = payload.subdata(in: offset..<end)
        offset = end

        debug("Sending chunk -> \(offset)/\(payload.count) B")
        resetTimeout(stage: "sending data (\(offset)/\(payload.count) B)")
        p.writeValue(chunk, for: dc, type: .withResponse)
    }

    private func pumpFastChunks() {
        guard !finished, let p = target, let dc = dataChar, ctrlChar != nil else { return }
        let mtu = min(max(20, p.maximumWriteValueLength(for: .withoutResponse)), config.chunkSize)

        var burst = 0
        while offset < payload.count && p.canSendWriteWithoutResponse && burst < 2 {
            let end = min(offset + mtu, payload.count)
            p.writeValue(payload.subdata(in: offset..<end), for: dc, type: .withoutResponse)
            offset = end
            burst += 1
        }

        if burst > 0 {
            debug("Progress: \(offset)/\(payload.count) B")
            drawProgress(offset, force: offset >= payload.count)
            resetTimeout(stage: "sending data (\(offset)/\(payload.count) B)")
        }

        if offset < payload.count {
            if p.canSendWriteWithoutResponse {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self] in
                    self?.pumpFastChunks()
                }
            }
        } else if !sentEOF {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self = self, !self.finished, !self.sentEOF,
                      let target = self.target, let cc = self.ctrlChar else { return }
                self.sendEOF(peripheral: target, ctrlChar: cc)
            }
        }
    }

    private func sendEOF(peripheral: CBPeripheral, ctrlChar: CBCharacteristic) {
        guard !sentEOF else { return }
        sentEOF = true
        debug("Sending EOF...")
        resetTimeout(stage: "waiting for EOF acknowledgment")
        peripheral.writeValue(Data("EOF".utf8), for: ctrlChar, type: .withResponse)
    }
}

func formatSendSummary(bytes: Int, mode: String, elapsed: TimeInterval?) -> String {
    if let elapsed = elapsed, elapsed >= 0.2 {
        let speed = Int(Double(bytes) / elapsed)
        return "Sent \(formatBytes(bytes)) (\(mode)) in \(String(format: "%.1fs", elapsed)) (\(formatBytes(speed))/s)"
    }
    return "Sent \(bytes) B (\(mode))"
}

final class PeerController: @unchecked Sendable {
    private let config: MacDropConfig
    private var receiver: Receiver!
    private var activeSender: Sender?
    private var stdinSource: DispatchSourceRead?
    private var lineBuffer = Data()
    private var printedHints = false

    init(config: MacDropConfig) {
        self.config = config
        self.receiver = Receiver(config: config) { [weak self] in
            self?.setupInteractiveInputIfNeeded()
        }
    }

    private func setupInteractiveInputIfNeeded() {
        guard config.interactive, isatty(STDIN_FILENO) != 0, !printedHints else { return }
        printedHints = true
        print("""
        2-way interactive mode ready:
          [Enter]     Send current clipboard (text or image)
          <text>      Send typed text directly
          /s          Capture interactive screenshot & send
          /q          Quit
        """)
        fflush(stdout)

        let source = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
        source.setEventHandler { [weak self] in
            self?.handleStdinReadable()
        }
        source.resume()
        stdinSource = source
    }

    private func handleStdinReadable() {
        var chunk = [UInt8](repeating: 0, count: 4096)
        let n = read(STDIN_FILENO, &chunk, chunk.count)
        if n <= 0 {
            stdinSource?.cancel()
            exit(0)
        }
        lineBuffer.append(contentsOf: chunk[0..<n])
        while let newlineIdx = lineBuffer.firstIndex(of: 0x0A) {
            let lineData = lineBuffer.subdata(in: 0..<newlineIdx)
            lineBuffer.removeSubrange(0...newlineIdx)
            let line = (String(data: lineData, encoding: .utf8) ?? "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            handleCommandLine(line)
        }
    }

    private func handleCommandLine(_ line: String) {
        switch line {
        case "/q", "/quit", "/exit":
            exit(0)
        case "/h", "/help":
            receiver.log("Commands: [Enter] = send clipboard, <text> = send text, /s = screenshot, /q = quit")
        case "/s":
            triggerSend(source: .screenshot)
        case "":
            triggerSend(source: .clipboard)
        default:
            triggerSend(source: .text(line))
        }
    }

    private func triggerSend(source: InputSource) {
        guard activeSender == nil else {
            receiver.log("A transfer is already in progress, please wait...")
            return
        }

        switch loadPayload(source: source, config: config) {
        case .failure(let err):
            receiver.log("Cannot send: \(err.localizedDescription)")
        case .success(let payload):
            receiver.log("Sending \(payload.data.count) B (\(payload.mode))...")
            activeSender = Sender(
                config: config,
                mode: payload.mode,
                payload: payload.data,
                onSuccess: { [weak self] bytes, mode, elapsed in
                    self?.receiver.log(formatSendSummary(bytes: bytes, mode: mode, elapsed: elapsed))
                    self?.activeSender = nil
                },
                onFailure: { [weak self] err in
                    self?.receiver.log("Send failed: \(err)")
                    self?.activeSender = nil
                }
            )
        }
    }
}

let config = parseArgs()

switch config.command {
case .listen:
    let peer = PeerController(config: config)
    withExtendedLifetime(peer) {
        RunLoop.main.run()
    }

case .send:
    switch loadPayload(source: config.source, config: config) {
    case .failure(let err):
        fputs("\(err.localizedDescription)\n", stderr)
        exit(1)
    case .success(let payload):
        let sender = Sender(
            config: config,
            mode: payload.mode,
            payload: payload.data,
            onSuccess: { bytes, mode, elapsed in
                print(formatSendSummary(bytes: bytes, mode: mode, elapsed: elapsed))
                exit(0)
            },
            onFailure: { err in
                fputs("\(err)\n", stderr)
                exit(1)
            }
        )
        withExtendedLifetime(sender) {
            RunLoop.main.run()
        }
    }
}
