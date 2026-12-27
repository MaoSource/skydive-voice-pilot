import AppIntents
import OSLog
import UIKit

/// For a shortcut that turns cellular data off, runs this, then turns it back on.
/// It returns once the phone is connected; the session goes on when the internet is
/// back. Never throw: that would end the shortcut with cellular data still off.
struct ConnectPhoneIntent: AppIntent {
    static let title: LocalizedStringResource = "Connect iPhone for CarPlay"
    static let description = IntentDescription("Start Skydive on CarPlay and wait until it controls this iPhone. Turn cellular data off before this action and on after it. The session then shares your CarPlay screen and microphone with OpenAI using your sharing preferences.")
    static var supportedModes: IntentModes { [.background,.foreground(.dynamic)] }
    // The session's own checks apply. On a locked iPhone, only Skydive already open on CarPlay can start.
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @MainActor func perform() async throws -> some IntentResult {
        let session = SkydiveSession.shared
        let car = CellularShortcut.arrived()
        let log = Logger(subsystem:"com.skydive.carplay",category:"shortcut")
        log.notice("Arrived: starting \(session.starting), live \(session.live.active), car in front \(session.carInFront)")
        if session.starting || session.live.active {
            // A second run joins the first.
        } else if session.carInFront {
            session.startFromCar()
        } else {
            // Shortcuts may have opened Skydive already, and then this can fail. The
            // request only counts once Skydive is open, and expires after 10 seconds.
            do { try await continueInForeground(alwaysConfirm:false) }
            catch { log.notice("Not opened: \(error.localizedDescription,privacy:.public)") }
            // Leaving Skydive for Shortcuts ends an iPhone start, so begin the same one again.
            SkydiveLaunch.shared.request(car:car)
        }
        await session.waitForLink()
        log.notice("Done: linked \(session.linked), live \(session.live.active)")
        return .result()
    }
}

/// For an automation that runs in the background when Skydive opens, also on a locked
/// iPhone. It waits for a start that iOS refuses over cellular. Only then does the
/// automation turn cellular data off, run `WaitForPhoneIntent` and turn it on again.
struct NeedsCellularOffIntent: AppIntent {
    static let title: LocalizedStringResource = "Check if Cellular Must Be Off"
    static let description = IntentDescription("Waits up to 25 seconds for you to start a session. The result is true if cellular data must be turned off for Skydive to connect.")
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        .result(value:await CellularShortcut.waitUntilNeeded())
    }
}

/// Never throws and never starts anything, so cellular data always comes back on.
struct WaitForPhoneIntent: AppIntent {
    static let title: LocalizedStringResource = "Wait Until iPhone Is Connected"
    static let description = IntentDescription("Waits up to 25 seconds until Skydive controls this iPhone. Turn cellular data on after this action.")
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @MainActor func perform() async throws -> some IntentResult {
        await SkydiveSession.shared.waitForLink()
        return .result()
    }
}

/// Apps can't switch cellular data, but a shortcut can. A start that iOS refuses over
/// cellular runs the user's shortcut, which turns it off, connects, and turns it on.
/// iOS only opens Shortcuts while Skydive is on the iPhone's screen.
@MainActor enum CellularShortcut {
    private static let key = "skydive.cellularShortcut"
    /// An app can only run a shortcut by name, so the guide asks for this one.
    static var name: String { String(localized:"Connect iPhone") }
    /// The shortcut reached Skydive the last time it ran. A renamed or deleted one
    /// doesn't, and the next start asks for the change by hand again.
    static var ready: Bool { UserDefaults.standard.bool(forKey:key) }
    private static var car = true
    private static var last: ContinuousClock.Instant?
    /// It switches cellular data by itself, so nobody has to be asked. This also keeps
    /// the start that it continues from running it again.
    static var running: Bool { last.map { ContinuousClock.now - $0 < .seconds(15) } ?? false }

    /// An automation is waiting, which needs neither the iPhone's screen nor a tap.
    private(set) static var waiting = 0

    fileprivate static func waitUntilNeeded() async -> Bool {
        let session = SkydiveSession.shared
        waiting += 1
        defer { waiting -= 1 }
        // iOS ends a background intent after about 30 seconds.
        let deadline = ContinuousClock.now.advanced(by:.seconds(25))
        while ContinuousClock.now < deadline, !session.live.active {
            // Opening Skydive twice runs two automations. Only one may switch.
            if session.blocked && !running {
                last = .now
                StartLog.shared.shortcut("automation")
                return true
            }
            do { try await Task.sleep(for:.milliseconds(100)) } catch { return false }
        }
        return false
    }

    static func run(car: Bool) async -> Bool {
        var link = URLComponents(string:"shortcuts://run-shortcut")!
        link.queryItems = [.init(name:"name",value:name)]
        guard let url = link.url else { return false }
        self.car = car
        UserDefaults.standard.set(false,forKey:key)
        last = .now
        let opened = await UIApplication.shared.open(url,options:[:])
        StartLog.shared.shortcut(opened ? "opened" : "refused")
        if !opened { UserDefaults.standard.set(true,forKey:key); self.car = true; last = nil }
        return opened
    }

    /// Whether the start to continue is for CarPlay, as it is when the user runs it.
    fileprivate static func arrived() -> Bool {
        UserDefaults.standard.set(true,forKey:key)
        last = .now
        defer { car = true }
        return car
    }
}
