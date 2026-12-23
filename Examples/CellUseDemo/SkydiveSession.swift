import AVFAudio
import SwiftUI

/// The one session shared by the iPhone and CarPlay screens. CarPlay can open
/// Skydive on a locked iPhone, when the iPhone screen doesn't exist yet.
@MainActor @Observable final class SkydiveSession {
    static let shared = SkydiveSession()
    let model = ProbeModel()
    let account = GlideAccount()
    let live = GlideLive()
    var problem = ""
    /// The iPhone screen shows phone setup when this is set.
    var needsSetup = false
    private(set) var starting = false
    @ObservationIgnored private var startTask: Task<Void,Never>?
    @ObservationIgnored private var startingCar = false
    @ObservationIgnored private var phonePhase = ScenePhase.background
    @ObservationIgnored private var carInFront = false
    @ObservationIgnored private var applied: ScenePhase?

    // MARK: Which screen is in front

    func phoneChanged(_ phase: ScenePhase) {
        phonePhase = phase
        if phase == .active {
            account.restoreIfNeeded()
            // Files can't be saved while the iPhone is locked.
            ReplyInbox.shared.retry()
            live.diagnostics.retry()
        }
        applyPhase()
    }

    func carChanged(inFront: Bool) {
        carInFront = inFront
        applyPhase()
    }

    private func applyPhase() {
        // Skydive on the car screen keeps a CarPlay session in front. It must not
        // affect an iPhone session, which only touches the phone after Skydive leaves it.
        let phase = carInFront && (startingCar || live.car) ? .active : phonePhase
        guard phase != applied else { return }
        applied = phase
        if phase == .background {
            if starting && startingCar { problem = String(localized:"Stay in Skydive while the session connects.") }
            startTask?.cancel()
            live.background(true)
        }
        if phase == .active { live.background(false) }
        model.sceneChanged(isBackground:phase == .background,streamingAudio:live.streaming)
    }

    // MARK: Start and stop

    /// Start from the CarPlay screen. Permissions and setup need the iPhone.
    func startFromCar() {
        guard !starting, !live.active, !account.busy else { return }
        account.restoreIfNeeded()
        let saved = UserDefaults.standard
        guard account.signedIn else {
            problem = UIApplication.shared.isProtectedDataAvailable
                ? String(localized:"Finish setup in Skydive on your iPhone.") : String(localized:"Unlock this iPhone and try again.")
            return
        }
        guard saved.bool(forKey:"glide.connectedOnce"), saved.bool(forKey:"skydive.shareConsent.v2"),
              AVAudioApplication.shared.recordPermission == .granted else {
            problem = String(localized:"Finish setup in Skydive on your iPhone.")
            return
        }
        start(car:true)
    }

    func start(car: Bool) {
        guard !starting, !live.active, account.signedIn else { return }
        ReplyReader.shared.stop()
        problem = ""
        starting = true
        startingCar = car
        applyPhase()
        let tap = ProcessInfo.processInfo.systemUptime
        startTask = Task {
            defer { starting = false; startingCar = false; startTask = nil }
            do {
                guard !Task.isCancelled else { return }
                let meter = Task { await account.usage() }
                do {
                    try await model.restorePhone()
                    if car { try await model.openCarPlay() }
                }
                catch { meter.cancel(); throw error }
                guard !Task.isCancelled, applied == .active, !model.backgrounded, account.signedIn else {
                    meter.cancel()
                    skydive_carplay_select(false)
                    if !model.closing { await model.stop() }
                    return
                }
                // iOS can't show permission prompts on a locked iPhone.
                live.start(model,account,meter:meter,tappedAt:tap,car:car,prompts:phonePhase == .active)
                if !live.active { skydive_carplay_select(false) }
            } catch {
                guard !Task.isCancelled else { return }
                explain(error)
            }
        }
    }

    func cancelStart() { startTask?.cancel() }

    func stop() {
        cancelStart()
        live.stop()
        // After stopping, so that the end of a reply can't resume the session.
        ReplyReader.shared.stop()
    }

    private func explain(_ error: Error) {
        switch error as? GlideReconnectError {
        case .pairing, .choose:
            needsSetup = true
            if startingCar { problem = String(localized:"Finish setup in Skydive on your iPhone.") }
        case .tunnel: problem = String(localized:"Skydive couldn’t start its local VPN. Check for another active VPN and try again.")
        case .network: problem = String(localized:"Check Wi-Fi and Skydive’s Local Network permission, then try again.")
        case .portrait: problem = String(localized:"Hold your iPhone upright and tap Start again.")
        case .carPlay: problem = String(localized:"CarPlay isn’t connected. Connect it and try again, or choose iPhone.")
        case .busy: problem = String(localized:"Phone control is busy. Try again in a moment.")
        default:
            switch model.lastFailure {
            case .needsPairing, .corruptPairingRecord, .peerAuthenticationFailed:
                problem = String(localized:"Skydive couldn’t verify your pairing. Open Settings, then Phone control to pair again.")
            case .developerModeDisabled: problem = String(localized:"Turn on Developer Mode in Settings under Privacy & Security.")
            case .deviceLocked: problem = String(localized:"Unlock this iPhone and try again.")
            default: problem = String(localized:"Skydive couldn’t reach this iPhone. Check Wi-Fi and tap Start to retry.")
            }
        }
    }

    // MARK: CarPlay screen

    var carScreen: CarPlayScreen {
        CarPlayScreen(.init(starting:starting,active:live.active,connected:live.connected,paused:live.paused,
                            audioReady:live.audioReady,issue:live.issue,note:live.note?.kind,
                            problem:problem.isEmpty ? live.message : problem))
    }

    func perform(_ action: CarPlayScreen.Action) {
        switch action {
        case .start: startFromCar()
        case .stop: stop()
        case .pause: ReplyReader.shared.stop(); live.pause()
        case .resume: live.resumeFromButton(model)
        }
    }

    /// Read a reply in the car, or stop if it is being read. A live session pauses so
    /// the assistant doesn't hear its own answer, and listens again afterwards.
    func readAloud(_ reply: SavedReply) {
        let reader = ReplyReader.shared
        let same = reader.reading == reply.id
        // Ending the current reply resumes the session that it paused.
        reader.stop()
        guard !same, !starting, !live.active || live.streaming || live.paused else { return }
        let pausing = live.streaming
        if pausing { live.pause() }
        reader.read(reply) { [self] in
            if pausing && live.paused && live.issue == nil { live.resume(model) }
        }
    }

    func stopReading() { ReplyReader.shared.stop() }
}
