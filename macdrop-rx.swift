import Foundation
import CoreBluetooth
import AppKit

let defaultServiceUUID = "7E570001-0000-1000-8000-00805F9B34FB"
let defaultDataUUID    = "7E570002-0000-1000-8000-00805F9B34FB"
let defaultCtrlUUID    = "7E570003-0000-1000-8000-00805F9B34FB"

struct RxConfig {
    var localName = "MacDrop"
    var savePath: String? = "/tmp/macdrop_last.jpg"
    var beep = true
    var verbose = false
    var serviceUUID = CBUUID(string: defaultServiceUUID)
    var dataUUID = CBUUID(string: defaultDataUUID)
    var ctrlUUID = CBUUID(string: defaultCtrlUUID)
}

func printUsage() {
    print("""
    Usage: macdrop-rx [options]

    Listens over Bluetooth Low Energy (BLE) for text and screenshots sent by macdrop-tx
    and places them into the macOS clipboard.

    Options:
      --name <name>      BLE advertised local name (default: MacDrop)
      --out <path>       Path to save the latest received image (default: /tmp/macdrop_last.jpg)
      --no-save          Do not write received images to disk
      --no-beep          Disable system beep after receiving payload
      --uuid <uuid>      Override primary BLE service UUID
      -v, --verbose      Print diagnostic logs
      -h, --help         Show this help message
    """)
}

func parseArgs() -> RxConfig {
    var cfg = RxConfig()
    var i = 1
    let args = CommandLine.arguments
    while i < args.count {
        switch args[i] {
        case "--name":
            i += 1
            guard i < args.count else { fputs("Missing value for --name\n", stderr); exit(2) }
            cfg.localName = args[i]
        case "--out":
            i += 1
            guard i < args.count else { fputs("Missing value for --out\n", stderr); exit(2) }
            cfg.savePath = args[i]
        case "--no-save":
            cfg.savePath = nil
        case "--no-beep":
            cfg.beep = false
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

final class Receiver: NSObject, CBPeripheralManagerDelegate, @unchecked Sendable {
    private let config: RxConfig
    private var pm: CBPeripheralManager!
    private var buffer = Data()
    private var mode = "TXT"
    private var ready = false
    private let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    init(config: RxConfig) {
        self.config = config
        super.init()
        log("Starting MacDrop receiver (Bluetooth auth: \(authLabel(CBManager.authorization)))...")
        self.pm = CBPeripheralManager(delegate: self, queue: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            guard let self = self, !self.ready else { return }
            self.log("Still waiting for Bluetooth peripheral (state: \(stateLabel(self.pm.state)), auth: \(authLabel(CBManager.authorization))).")
            self.log("If this does not start, enable Bluetooth access for your Terminal app in System Settings -> Privacy & Security -> Bluetooth.")
        }
    }

    private func log(_ msg: String) {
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
        log("Listening on BLE as \"\(config.localName)\" (text + screenshots)...")
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        var finishedPayload: (mode: String, data: Data)?

        for req in requests {
            if req.characteristic.uuid == config.ctrlUUID {
                guard let val = req.value, let cmd = String(data: val, encoding: .utf8) else {
                    continue
                }
                if cmd == "TXT" || cmd == "IMG" {
                    buffer.removeAll(keepingCapacity: true)
                    mode = cmd
                    debug("Transfer started (\(cmd))")
                } else if cmd == "EOF" {
                    finishedPayload = (mode, buffer)
                    buffer.removeAll(keepingCapacity: false)
                }
            } else if req.characteristic.uuid == config.dataUUID, let val = req.value {
                buffer.append(val)
                debug("Chunk +\(val.count) B (total \(buffer.count) B)")
            }
        }

        if let first = requests.first {
            peripheral.respond(to: first, withResult: .success)
        }

        if let payload = finishedPayload {
            handleEOF(mode: payload.mode, data: payload.data)
        }
    }

    private func handleEOF(mode: String, data: Data) {
        guard !data.isEmpty else {
            log("Ignored empty \(mode) payload.")
            return
        }

        let pb = NSPasteboard.general
        pb.clearContents()

        if mode == "TXT" {
            if let str = String(data: data, encoding: .utf8) {
                pb.setString(str, forType: .string)
                log("Received text (\(data.count) B) -> copied to clipboard")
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
                        log("Received image (\(data.count) B) -> clipboard (Cmd+V) & \(savePath)")
                    } catch {
                        log("Received image (\(data.count) B) -> clipboard (failed to write \(savePath): \(error.localizedDescription))")
                    }
                } else {
                    log("Received image (\(data.count) B) -> clipboard (Cmd+V)")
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

let config = parseArgs()
let rx = Receiver(config: config)
withExtendedLifetime(rx) {
    RunLoop.main.run()
}
