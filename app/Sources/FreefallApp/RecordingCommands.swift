import Foundation
import FreefallClient

extension AppState {
    func handleRecordingCommand(_ text: String) -> Bool {
        let scope = captureMode == .app ? "private app" : "whole display"
        return recordings.command(text, connected: status == .connected && disclosureAccepted,
                                  current: current?.id, scope: scope,
                                  indicator: { [weak self] in self?.recordingNotice = $0 }) { [weak self] message in
            self?.overlay.model.say(message)
        }
    }
}
