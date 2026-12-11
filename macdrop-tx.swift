import Foundation
import CoreBluetooth
import AppKit
import ImageIO
import UniformTypeIdentifiers

let defaultServiceUUID = "7E570001-0000-1000-8000-00805F9B34FB"
let defaultDataUUID    = "7E570002-0000-1000-8000-00805F9B34FB"
let defaultCtrlUUID    = "7E570003-0000-1000-8000-00805F9B34FB"

enum InputSource {
    case clipboard
    case clipboardImage
    case screenshot
    case text(String)
    case file(String)
    case stdin
}

struct TxConfig {
    var source: InputSource = .clipboard
    var targetName: String? = nil
    var maxWidth: Int = 1280
    var quality: Int = 70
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
    Usage: macdrop-tx [options]

    Sends clipboard content (text or image), an interactive screenshot, a file, or stdin
    over Bluetooth Low Energy (BLE) to a running macdrop-rx instance.

    Modes (default: auto-detect clipboard text or image):
      -i, --image            Send image from the clipboard (e.g. after Cmd+Ctrl+Shift+4)
      -s, --screenshot       Capture an interactive screenshot and send as JPEG
      -t, --text <text>      Send text passed directly on the command line
      -f, --file <path>      Send a file (image or UTF-8 text)
      -,  --stdin            Read payload from standard input

    Options:
      --name <name>          Connect only to receiver advertising this BLE name
      --max-width <px>       Max image dimension in pixels (default: 1280)
      --quality <1-100>      JPEG quality for images (default: 70)
      --raw                  Send image file/clipboard data without resizing or re-encoding
      --chunk-size <bytes>   Max BLE chunk size in bytes (default: 512)
      --fast                 Use paced writeWithoutResponse instead of acknowledged writes
      --timeout <seconds>    Discovery/inactivity timeout in seconds (default: 15)
      --uuid <uuid>          Override primary BLE service UUID
      -v, --verbose          Print diagnostic logs
      -h, --help             Show this help message
    """)
}

func parseArgs() -> TxConfig {
    var cfg = TxConfig()
    var i = 1
    let args = CommandLine.arguments
    while i < args.count {
        switch args[i] {
        case "-i", "--image":
            cfg.source = .clipboardImage
        case "-s", "--screenshot":
            cfg.source = .screenshot
        case "-t", "--text":
            i += 1
            guard i < args.count else { fputs("Missing value for --text\n", stderr); exit(2) }
            cfg.source = .text(args[i])
        case "-f", "--file":
            i += 1
            guard i < args.count else { fputs("Missing value for --file\n", stderr); exit(2) }
            cfg.source = .file(args[i])
        case "-", "--stdin":
            cfg.source = .stdin
        case "--name":
            i += 1
            guard i < args.count else { fputs("Missing value for --name\n", stderr); exit(2) }
            cfg.targetName = args[i]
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
        case "--raw":
            cfg.rawImage = true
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
    return cfg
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

func prepareImageData(_ data: Data, config: TxConfig) -> Data {
    if config.rawImage {
        return data
    }
    if let compressed = compressToJPEG(data, maxWidth: config.maxWidth, quality: config.quality), !compressed.isEmpty {
        if config.verbose {
            fputs("[macdrop-tx] Compressed image: \(data.count) B -> \(compressed.count) B JPEG\n", stderr)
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

func loadPayload(config: TxConfig) -> (mode: String, data: Data) {
    switch config.source {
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
            fputs("Failed to launch screencapture: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        guard cap.terminationStatus == 0, FileManager.default.fileExists(atPath: tmp.path) else {
            exit(1)
        }

        guard let raw = try? Data(contentsOf: tmp), !raw.isEmpty else {
            fputs("Captured screenshot file is empty.\n", stderr)
            exit(1)
        }
        return ("IMG", prepareImageData(raw, config: config))

    case .clipboardImage:
        let pb = NSPasteboard.general
        guard let imgData = readClipboardImageData(pb) else {
            fputs("Clipboard has no image.\n", stderr)
            exit(1)
        }
        return ("IMG", prepareImageData(imgData, config: config))

    case .clipboard:
        let pb = NSPasteboard.general
        let text = pb.string(forType: .string)

        // If clipboard has an image file URL (e.g. Cmd+C on an image in Finder), prefer the image.
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in urls {
                if let data = try? Data(contentsOf: url), !data.isEmpty, isImageFile(path: url.path, data: data) {
                    return ("IMG", prepareImageData(data, config: config))
                }
            }
        }

        // If clipboard has image data (e.g. Cmd+Ctrl+Shift+4) and no plain text, send image.
        if (text ?? "").isEmpty, let imgData = readClipboardImageData(pb) {
            return ("IMG", prepareImageData(imgData, config: config))
        }

        if let str = text, !str.isEmpty {
            return ("TXT", Data(str.utf8))
        }

        if let imgData = readClipboardImageData(pb) {
            return ("IMG", prepareImageData(imgData, config: config))
        }

        fputs("Clipboard has no text or image.\n", stderr)
        exit(1)

    case .text(let str):
        guard !str.isEmpty else {
            fputs("Provided text is empty.\n", stderr)
            exit(1)
        }
        return ("TXT", Data(str.utf8))

    case .file(let path):
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            fputs("Failed to read file or file is empty: \(path)\n", stderr)
            exit(1)
        }
        if isImageFile(path: url.path, data: data) {
            return ("IMG", prepareImageData(data, config: config))
        }
        return ("TXT", data)

    case .stdin:
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard !data.isEmpty else {
            fputs("Standard input is empty.\n", stderr)
            exit(1)
        }
        if isImageFile(path: "", data: data) {
            return ("IMG", prepareImageData(data, config: config))
        }
        return ("TXT", data)
    }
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

final class Sender: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    private let config: TxConfig
    private let mode: String
    private let payload: Data
    private var cm: CBCentralManager!
    private var target: CBPeripheral?
    private var dataChar: CBCharacteristic?
    private var ctrlChar: CBCharacteristic?
    private var offset = 0
    private var sentEOF = false
    private var finishing = false
    private var useWithResponse = true
    private var retriesLeft = 2
    private var stage = "waiting for Bluetooth"
    private var timeoutWorkItem: DispatchWorkItem?

    init(config: TxConfig, mode: String, payload: Data) {
        self.config = config
        self.mode = mode
        self.payload = payload
        super.init()
        resetTimeout(stage: "waiting for Bluetooth")
        self.cm = CBCentralManager(delegate: self, queue: nil)
    }

    private func debug(_ msg: String) {
        if config.verbose {
            fputs("[macdrop-tx] \(msg)\n", stderr)
        }
    }

    private func resetTimeout(stage: String) {
        self.stage = stage
        timeoutWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let st = stateLabel(self.cm.state)
            fputs("Timeout while \(self.stage) (Bluetooth state: \(st)).\n", stderr)
            if self.cm.state == .unknown || self.cm.state == .unauthorized {
                fputs("Check System Settings -> Privacy & Security -> Bluetooth for your Terminal/Shortcuts app.\n", stderr)
            }
            if let target = self.target {
                self.cm.cancelPeripheralConnection(target)
            }
            exit(1)
        }
        timeoutWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + config.timeoutSeconds, execute: item)
    }

    private func retryOrFail(reason: String) {
        if retriesLeft > 0 && !finishing {
            retriesLeft -= 1
            debug("\(reason). Retrying (\(retriesLeft) left)...")
            target = nil
            dataChar = nil
            ctrlChar = nil
            offset = 0
            sentEOF = false
            resetTimeout(stage: "retrying connection")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self = self, self.cm.state == .poweredOn else { return }
                self.resetTimeout(stage: "scanning for receiver")
                self.cm.scanForPeripherals(withServices: [self.config.serviceUUID], options: nil)
            }
        } else {
            fputs("\(reason)\n", stderr)
            exit(1)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        debug("Bluetooth state changed: \(stateLabel(central.state))")
        switch central.state {
        case .poweredOn:
            resetTimeout(stage: "scanning for receiver")
            debug("Scanning for \(config.serviceUUID.uuidString)...")
            cm.scanForPeripherals(withServices: [config.serviceUUID], options: nil)
        case .poweredOff:
            fputs("Bluetooth is powered off.\n", stderr)
            exit(1)
        case .unauthorized:
            fputs("Bluetooth permission denied. Grant access in System Settings -> Privacy & Security -> Bluetooth.\n", stderr)
            exit(1)
        case .unsupported:
            fputs("Bluetooth Low Energy is not supported on this Mac.\n", stderr)
            exit(1)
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
        debug("Connected, discovering services...")
        resetTimeout(stage: "discovering BLE services")
        peripheral.discoverServices([config.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if let nsErr = error as NSError?,
           nsErr.domain == CBErrorDomain,
           nsErr.code == CBError.Code.peerRemovedPairingInformation.rawValue {
            timeoutWorkItem?.cancel()
            fputs("""
            Failed to connect: Peer removed pairing information (CBError 14).
            macOS has stale Bluetooth pairing/bonding keys for the other Mac.
            Fix:
              1. On BOTH Macs, open System Settings -> Bluetooth.
              2. If the other Mac (or "MacDrop") is listed, click (i) -> "Forget This Device".
              3. Toggle Bluetooth Off and back On on both Macs (or run: sudo pkill bluetoothd).
            \n
            """, stderr)
            exit(1)
        }
        retryOrFail(reason: "Failed to connect: \(error?.localizedDescription ?? "unknown error")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if finishing {
            timeoutWorkItem?.cancel()
            exit(0)
        }
        retryOrFail(reason: "Disconnected before transfer finished: \(error?.localizedDescription ?? "connection dropped")")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error = error {
            retryOrFail(reason: "Service discovery error: \(error.localizedDescription)")
            return
        }
        guard let svc = peripheral.services?.first(where: { $0.uuid == config.serviceUUID }) else {
            fputs("MacDrop BLE service not found on peripheral.\n", stderr)
            exit(1)
        }
        resetTimeout(stage: "discovering BLE characteristics")
        peripheral.discoverCharacteristics([config.dataUUID, config.ctrlUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error = error {
            retryOrFail(reason: "Characteristic discovery error: \(error.localizedDescription)")
            return
        }
        for c in service.characteristics ?? [] {
            if c.uuid == config.dataUUID { dataChar = c }
            if c.uuid == config.ctrlUUID { ctrlChar = c }
        }
        guard let ctrl = ctrlChar, let data = dataChar else {
            fputs("Required BLE characteristics not found.\n", stderr)
            exit(1)
        }

        useWithResponse = !config.fastMode && data.properties.contains(.write)
        debug("Transfer mode: \(useWithResponse ? "acknowledged (.withResponse)" : "paced (.withoutResponse)")")
        debug("Sending mode header: \(mode) (\(payload.count) B)")
        resetTimeout(stage: "sending mode header")
        peripheral.writeValue(Data(mode.utf8), for: ctrl, type: .withResponse)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error = error {
            retryOrFail(reason: "BLE write error: \(error.localizedDescription)")
            return
        }

        if sentEOF {
            timeoutWorkItem?.cancel()
            finishing = true
            print("Sent \(payload.count) B (\(mode))")
            cm.cancelPeripheralConnection(peripheral)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                exit(0)
            }
            return
        }

        if useWithResponse {
            sendNextAckedChunk()
        } else {
            pumpFastChunks()
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if !useWithResponse && !sentEOF {
            pumpFastChunks()
        }
    }

    private func sendNextAckedChunk() {
        guard let p = target, let dc = dataChar, let cc = ctrlChar else { return }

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
        guard let p = target, let dc = dataChar, ctrlChar != nil else { return }
        let mtu = min(max(20, p.maximumWriteValueLength(for: .withoutResponse)), config.chunkSize)

        // Pace bursts to avoid saturating macOS bluetoothd TX buffers / dropping other BT devices.
        var burst = 0
        while offset < payload.count && p.canSendWriteWithoutResponse && burst < 2 {
            let end = min(offset + mtu, payload.count)
            p.writeValue(payload.subdata(in: offset..<end), for: dc, type: .withoutResponse)
            offset = end
            burst += 1
        }

        if burst > 0 {
            debug("Progress: \(offset)/\(payload.count) B")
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
                guard let self = self, !self.sentEOF,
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

let config = parseArgs()
let (mode, data) = loadPayload(config: config)
let tx = Sender(config: config, mode: mode, payload: data)
withExtendedLifetime(tx) {
    RunLoop.main.run()
}
