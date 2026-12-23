import CarPlay
import UIKit

/// Skydive's own CarPlay app: one voice screen that starts, pauses and stops the
/// shared session. The session keeps running when another app is opened.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var controller: CPInterfaceController?
    private var template: CPVoiceControlTemplate?
    private var shown: CarPlayScreen?
    private var updates: Task<Void,Never>?
    private var session: SkydiveSession { .shared }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect controller: CPInterfaceController) {
        self.controller = controller
        show(session.carScreen)
        updates = Task { [weak self] in
            for await screen in Observations({ SkydiveSession.shared.carScreen }) {
                self?.show(screen)
                // CarPlay ignores changes that come too quickly. Wait, then make
                // sure the last one was shown.
                do { try await Task.sleep(for:.milliseconds(700)) } catch { return }
                self?.show(SkydiveSession.shared.carScreen)
            }
        }
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController controller: CPInterfaceController) {
        updates?.cancel(); updates = nil
        self.controller = nil; template = nil; shown = nil
        session.carChanged(inFront:false)
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        session.carChanged(inFront:true)
        show(session.carScreen)
    }

    func sceneDidEnterBackground(_ scene: UIScene) { session.carChanged(inFront:false) }

    private func show(_ screen: CarPlayScreen) {
        guard let controller else { return }
        // A template's titles can't change, so a new problem needs a new one.
        if let template, let shown, screen.stage != .attention || screen == shown {
            if template.activeStateIdentifier != screen.stage.rawValue {
                template.activateVoiceControlState(withIdentifier:screen.stage.rawValue)
            }
        } else {
            // The first state is the one shown.
            let stages = [screen.stage] + CarPlayScreen.Stage.allCases.filter { $0 != screen.stage }
            let next = CPVoiceControlTemplate(voiceControlStates:stages.map { state($0,screen) })
            template = next
            controller.setRootTemplate(next,animated:false,completion:nil)
        }
        shown = screen
    }

    private func state(_ stage: CarPlayScreen.Stage, _ screen: CarPlayScreen) -> CPVoiceControlState {
        let current = stage == screen.stage
        let titles: [String], symbol: String
        switch stage {
        case .ready: titles = [String(localized:"Ready to dive?")]; symbol = "mic.fill"
        case .connecting: titles = [String(localized:"Connecting…")]; symbol = "ellipsis"
        case .listening: titles = [String(localized:"Listening")]; symbol = "waveform"
        case .working: titles = [String(localized:"Working")]; symbol = "hand.tap.fill"
        case .attention:
            titles = [current ? screen.detail : "",String(localized:"Check Skydive on your iPhone")].filter { !$0.isEmpty }
            symbol = "exclamationmark.circle"
        }
        let state = CPVoiceControlState(identifier:stage.rawValue,titleVariants:titles,image:UIImage(systemName:symbol),repeats:false)
        state.actionButtons = (current ? screen.actions : CarPlayScreen.actions(for:stage)).map(button)
        return state
    }

    private func button(_ action: CarPlayScreen.Action) -> CPButton {
        let title: String, symbol: String
        switch action {
        case .start: title = String(localized:"Start session"); symbol = "play.fill"
        case .stop: title = String(localized:"Stop session"); symbol = "stop.fill"
        case .pause: title = String(localized:"Pause"); symbol = "pause.fill"
        case .resume: title = String(localized:"Resume"); symbol = "play.fill"
        }
        // CarPlay calls this off the main thread.
        let button = CPButton(image:UIImage(systemName:symbol) ?? UIImage()) { @Sendable _ in
            Task { @MainActor in SkydiveSession.shared.perform(action) }
        }
        button.title = title
        return button
    }
}
