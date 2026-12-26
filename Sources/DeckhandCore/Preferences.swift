import Foundation
import Combine
import CryptoKit

/// App preferences. Security gates live here (UserDefaults), not in config.json, so editing
/// the button config can never switch them on.
@MainActor
public final class Preferences: ObservableObject {
    private let d = UserDefaults.standard

    @Published public var port: Int { didSet { d.set(port, forKey: "port") } }
    @Published public var allowShell: Bool { didSet { d.set(allowShell, forKey: "allowShell") } }
    @Published public var allowAgent: Bool { didSet { d.set(allowAgent, forKey: "allowAgent") } }
    /// Run `adb reverse` for Android phones plugged in over USB (D13). On by default.
    @Published public var androidUSB: Bool { didSet { d.set(androidUSB, forKey: "androidUSB") } }
    /// After the reverse is up, open the deck on the phone. Off by default.
    @Published public var androidOpenOnPlug: Bool { didSet { d.set(androidOpenOnPlug, forKey: "androidOpenOnPlug") } }
    /// More Mac ports to forward to every USB phone alongside the deck's, e.g. 37582 for the
    /// Claude usage page. No UI: `defaults write ai.digitalboutique.deckhand androidExtraPorts -array 37582`.
    @Published public var androidExtraPorts: [Int] { didSet { d.set(androidExtraPorts, forKey: "androidExtraPorts") } }
    /// Shell commands the user approved on the Mac, keyed "buttonId:sha256(command)".
    @Published public private(set) var approvedShell: Set<String> {
        didSet { d.set(Array(approvedShell).sorted(), forKey: "approvedShell") }
    }

    public init() {
        port = d.object(forKey: "port") as? Int ?? 7799
        allowShell = d.bool(forKey: "allowShell")
        allowAgent = d.bool(forKey: "allowAgent")
        androidUSB = d.object(forKey: "androidUSB") as? Bool ?? true
        androidOpenOnPlug = d.bool(forKey: "androidOpenOnPlug")
        androidExtraPorts = (d.array(forKey: "androidExtraPorts") ?? []).compactMap { Int("\($0)") }.filter { (1024...65535).contains($0) }
        approvedShell = Set(d.stringArray(forKey: "approvedShell") ?? [])
    }

    public var gates: Gates { Gates(shell: allowShell, agent: allowAgent) }

    public static func approvalKey(buttonId: String, command: String) -> String {
        let h = SHA256.hash(data: Data(command.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(buttonId):\(h)"
    }

    public func isApproved(buttonId: String, command: String) -> Bool {
        approvedShell.contains(Self.approvalKey(buttonId: buttonId, command: command))
    }

    public func approve(buttonId: String, command: String) {
        approvedShell.insert(Self.approvalKey(buttonId: buttonId, command: command))
    }

    public func clearApprovals() { approvedShell = [] }
}
