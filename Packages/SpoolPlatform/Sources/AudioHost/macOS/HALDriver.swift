#if os(macOS)
import Foundation

typealias Driver = HALDriver

/// The macOS driver: an AUHAL unit on the chosen devices (a private aggregate when input and output differ), see
/// docs/MACOS.md. A placeholder until then, so the package builds (and `swift test` runs) on the Mac.
@MainActor
final class HALDriver: AudioDriver {
    private let report: (AudioEngine.Status) -> Void

    init(core: any AudioHostCore, report: @escaping (AudioEngine.Status) -> Void) {
        self.report = report
    }

    func start(micGranted: Bool) async {
        report(.failed("Audio on macOS is not built yet."))
    }
}
#endif
