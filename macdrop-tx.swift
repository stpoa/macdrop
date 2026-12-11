import Foundation
import CoreBluetooth
import AppKit

let defaultServiceUUID = "7E570001-0000-1000-8000-00805F9B34FB"
let defaultDataUUID    = "7E570002-0000-1000-8000-00805F9B34FB"
let defaultCtrlUUID    = "7E570003-0000-1000-8000-00805F9B34FB"

enum InputSource {
    case clipboard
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
    var timeoutSeconds: TimeInterval = 15
    var verbose: Bool = false
    var serviceUUID = CBUUID(string: defaultServiceUUID)
    var dataUUID = CBUUID(string: defaultDataUUID)
    var ctrlUUID = CBUUID(string: defaultCtrlUUID)
}

func printUsage() {
    print("""
    Usage: macdrop-tx [options]

    Sends clipboard text, an interactive screenshot, a file, or stdin over Bluetooth
    Low Energy (BLE) to a running macdrop-rx instance.

    Modes (default: send current clipboard text):
      -s, --screenshot       Capture an interactive screenshot and send as JPEG
      -t, --text <text>      Send text passed directly on the command line
      -f, --file <path>      Send a file (image or UTF-8 text)
      -,  --stdin            Read payload from standard input

    Options:
      --name <name>          Connect only to receiver advertising this BLE name
      --max-width <px>       Max screenshot dimension in pixels (default: 1280)
      --quality <1-100>      JPEG quality for screenshots (default: 70)
      --timeout <seconds>    Inactivity/discovery timeout in seconds (default: 15)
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
    // Check JPEG/PNG magic bytes
    if data.starts(with: [0xFF, 0xD8, 0xFF]) || data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
        return true
    }
    return false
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

        let sips = Process()
        sips.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
        sips.arguments = [
            "-Z", String(config.maxWidth),
            "-s", "formatOptions", String(config.quality),
            tmp.path
        ]
        sips.standardOutput = FileHandle.nullDevice
        sips.standardError = FileHandle.nullDevice
        do {
            try sips.run()
            sips.waitUntilExit()
        } catch {
            fputs("Failed to resize screenshot with sips: \(error.localizedDescription)\n", stderr)
            exit(1)
        }

        guard let data = try? Data(contentsOf: tmp), !data.isEmpty else {
            fputs("Captured screenshot file is empty.\n", stderr)
            exit(1)
        }
        return ("IMG", data)

    case .clipboard:
        if let str = NSPasteboard.general.string(forType: .string), !str.isEmpty {
            return ("TXT", Data(str.utf8))
        }
        fputs("Clipboard has no text.\n", stderr)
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
        let mode = isImageFile(path: url.path, data: data) ? "IMG" : "TXT"
        return (mode, data)

    case .stdin:
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard !data.isEmpty else {
            fputs("Standard input is empty.\n", stderr)
            exit(1)
        }
        let mode = isImageFile(path: "", data: data) ? "IMG" : "TXT"
        return (mode, data)
    }
}

final class Sender: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let config: TxConfig
    private let mode: String
    private let payload: Data
    private var cm: CBCentralManager!
    private var target: CBPeripheral?
    private var dataChar: CBCharacteristic?
    private var ctrlChar: CBCharacteristic?
    private var offset = 0
    private var sentEOF = false
    private var timeoutWorkItem: DispatchWorkItem?

    init(config: TxConfig, mode: String, payload: Data) {
        self.config = config
        self.mode = mode
        self.payload = payload
        super.init()
        resetTimeout(reason: "Timeout — no receiver found")
        self.cm = CBCentralManager(delegate: self, queue: nil)
    }

    private func debug(_ msg: String) {
        if config.verbose {
            fputs("[macdrop-tx] \(msg)\n", stderr)
        }
    }

    private func resetTimeout(reason: String) {
        timeoutWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            fputs("\(reason)\n", stderr)
            if let target = self?.target {
                self?.cm.cancelPeripheralConnection(target)
            }
            exit(1)
        }
        timeoutWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + config.timeoutSeconds, execute: item)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            debug("Bluetooth powered on, scanning for \(config.serviceUUID.uuidString)...")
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
        resetTimeout(reason: "Timeout — failed to connect or complete transfer")
        cm.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        debug("Connected, discovering services...")
        resetTimeout(reason: "Timeout — service discovery stalled")
        peripheral.discoverServices([config.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        fputs("Failed to connect: \(error?.localizedDescription ?? "unknown error")\n", stderr)
        exit(1)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if !sentEOF {
            fputs("Disconnected unexpectedly before transfer finished: \(error?.localizedDescription ?? "no error")\n", stderr)
            exit(1)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error = error {
            fputs("Service discovery error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        guard let svc = peripheral.services?.first(where: { $0.uuid == config.serviceUUID }) else {
            fputs("MacDrop BLE service not found on peripheral.\n", stderr)
            exit(1)
        }
        peripheral.discoverCharacteristics([config.dataUUID, config.ctrlUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error = error {
            fputs("Characteristic discovery error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        for c in service.characteristics ?? [] {
            if c.uuid == config.dataUUID { dataChar = c }
            if c.uuid == config.ctrlUUID { ctrlChar = c }
        }
        guard let ctrl = ctrlChar, dataChar != nil else {
            fputs("Required BLE characteristics not found.\n", stderr)
            exit(1)
        }
        debug("Sending mode header: \(mode) (\(payload.count) B)")
        resetTimeout(reason: "Timeout — control write stalled")
        peripheral.writeValue(Data(mode.utf8), for: ctrl, type: .withResponse)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error = error {
            fputs("BLE write error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        if !sentEOF {
            pumpChunks()
        } else {
            timeoutWorkItem?.cancel()
            print("Sent \(payload.count) B (\(mode))")
            cm.cancelPeripheralConnection(peripheral)
            exit(0)
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        pumpChunks()
    }

    private func pumpChunks() {
        guard let p = target, let dc = dataChar, let cc = ctrlChar else { return }
        let mtu = max(20, p.maximumWriteValueLength(for: .withoutResponse))
        var wroteAny = false

        while offset < payload.count && p.canSendWriteWithoutResponse {
            let end = min(offset + mtu, payload.count)
            p.writeValue(payload.subdata(in: offset..<end), for: dc, type: .withoutResponse)
            offset = end
            wroteAny = true
        }

        if wroteAny {
            debug("Progress: \(offset)/\(payload.count) B")
            resetTimeout(reason: "Timeout — BLE data transfer stalled")
        }

        if offset >= payload.count && !sentEOF {
            sentEOF = true
            debug("Sending EOF...")
            resetTimeout(reason: "Timeout — EOF acknowledgment stalled")
            p.writeValue(Data("EOF".utf8), for: cc, type: .withResponse)
        }
    }
}

let config = parseArgs()
let (mode, data) = loadPayload(config: config)
let tx = Sender(config: config, mode: mode, payload: data)
withExtendedLifetime(tx) {
    RunLoop.main.run()
}
