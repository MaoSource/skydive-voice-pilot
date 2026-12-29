import Foundation
import CellUse

struct GlideCursor {
    let width: Int
    let height: Int
    var x: Double?
    var y: Double?
    private(set) var dragStart: CGPoint?
    var car = false

    // iOS reserves the phone's top and bottom edges. CarPlay puts its own
    // buttons there, including Home.
    private var rows: ClosedRange<Double> { car ? 0.005...0.995 : Self.phoneRows(landscape:width > height) }

    /// Landscape has no status bar, and games put buttons close to the edges.
    static func phoneRows(landscape: Bool) -> ClosedRange<Double> { landscape ? 0.02...0.96 : 0.055...0.95 }

    /// The same view with no pointer position or contact.
    var cleared: Self { Self(width:width,height:height,car:car) }

    init(width: Int, height: Int, car: Bool = false) {
        self.width = width; self.height = height; self.car = car
    }

    /// Image size to share for a captured screen. Video needs even dimensions.
    init(screen: CGSize, car: Bool) {
        let scale = car ? min(1,1280/max(screen.width,screen.height)) : 720/min(screen.width,screen.height)
        self.init(width:2*Int((screen.width*scale/2).rounded()),height:2*Int((screen.height*scale/2).rounded()),car:car)
    }

    // App launches and the Home button act on the phone, not CarPlay.
    static func permitsCarCommand(_ command: [String:Any]) -> Bool {
        if requestsScreenshot(command) || requestsSend(command) || carText(command) != nil { return true }
        switch command["type"] as? String {
        case "computer.move", "computer.click", "computer.drag", "computer.hold", "computer.release",
             "computer.scroll", "computer.inspect", "computer.wait", "computer.sleep": return true
        default: return false
        }
    }

    var isVerticalDrag: Bool {
        guard let start = dragStart, let x, let y else { return false }
        return abs(y - start.y) > abs(x - start.x)
    }

    // The listening surface has no remote tap targets. Only a navigation
    // request may leave it. Keep all text and touch input outside the app.
    static func permitsCommand(_ command: [String:Any], outsideApp: Bool) -> Bool {
        if outsideApp || requestsHome(command) || requestsScreenshot(command) { return true }
        switch command["type"] as? String {
        case "computer.inspect", "computer.wait", "computer.sleep": return true
        default: return false
        }
    }

    /// The assistant marks a long request, such as a game, and nothing is typed.
    static func requestsOngoing(_ command: [String:Any]) -> Bool {
        QuickLaunch.reserved(command) && command["text"] as? String == "[[skydive:ongoing]]" &&
            (command["modifiers"] == nil || (command["modifiers"] as? [Any])?.isEmpty == true)
    }

    /// Handled locally: the current image is saved to Photos and nothing is typed.
    static func requestsScreenshot(_ command: [String:Any]) -> Bool {
        QuickLaunch.reserved(command) && command["text"] as? String == "[[skydive:screenshot]]" &&
            (command["modifiers"] == nil || (command["modifiers"] as? [Any])?.isEmpty == true)
    }

    /// Handled locally: presses the real Return key, which chat apps use to send.
    static func requestsSend(_ command: [String:Any]) -> Bool {
        QuickLaunch.reserved(command) && command["text"] as? String == "[[skydive:send]]" &&
            (command["modifiers"] == nil || (command["modifiers"] as? [Any])?.isEmpty == true)
    }

    static func requestsHome(_ command: [String:Any]) -> Bool {
        guard command["modifiers"] == nil || (command["modifiers"] as? [Any])?.isEmpty == true else { return false }
        switch command["type"] as? String {
        case "computer.press": return (command["key"] as? String)?.lowercased() == "home"
        case "computer.hotkey":
            let keys = command["keys"] as? [String]
            guard keys == nil || keys?.count == 1 else { return false }
            let name = (command["name"] as? String ?? keys?.first ?? "").lowercased()
            return name == "home" || name == "show_desktop"
        default: return false
        }
    }

    // A desktop drag can span several server messages, including a long hold
    // without movement. Keep a physical contact down across those messages.
    mutating func contact(_ command: [String:Any]) throws -> [PhoneInputEvent]? {
        let kind = command["type"] as? String
        let invalid = GlideError("Invalid touch sequence.")
        func point(_ x: Double?, _ y: Double?) throws -> CGPoint {
            guard let x, let y, (0...1).contains(x/Double(width)),
                  rows.contains(y/Double(height)) else { throw invalid }
            return CGPoint(x:x/Double(width),y:y/Double(height))
        }
        if dragStart == nil {
            if kind == "computer.release" { throw invalid }
            guard kind == "computer.drag" || kind == "computer.hold",
                  command["to"] == nil, command["x"] == nil, command["y"] == nil else { return nil }
            _ = try decode(command)
            let p = try point(x,y)
            return [.touch(x:p.x,y:p.y,phase:.began)]
        }
        switch kind {
        case "computer.move":
            let a = try point(x,y)
            _ = try decode(command)
            let b = try point(x,y)
            let count = min(12,max(1,Int(ceil(hypot(b.x-a.x,b.y-a.y)*22))))
            let slowFinish = isVerticalDrag
            return (1...count).map { i in
                let t = Double(i)/Double(count)
                let f = slowFinish ? t * (2 - t) : t
                return .touch(x:a.x+(b.x-a.x)*f,y:a.y+(b.y-a.y)*f,phase:.moved)
            }
        case "computer.release":
            let p = try point(x,y)
            dragStart = nil
            return [.touch(x:p.x,y:p.y,phase:.ended)]
        case "computer.wait","computer.sleep","computer.inspect": return nil
        default: throw invalid
        }
    }

    private func swipe(_ from: CGPoint, _ to: CGPoint) throws -> PhoneAction {
        let action = PhoneAction.swipe(fromX:from.x/Double(width),fromY:from.y/Double(height),
            toX:to.x/Double(width),toY:to.y/Double(height),duration:0.35)
        guard action.inputValidationError == nil,
              rows.contains(min(from.y,to.y)/Double(height)), rows.contains(max(from.y,to.y)/Double(height)) else {
            throw GlideError("Swipe outside app area.")
        }
        return action
    }

    /// Key presses for a CarPlay field, in chunks the typing action accepts.
    /// CarPlay ignores paste, so Chinese goes in as pinyin for its keyboard to
    /// convert. A space picks the first candidate before digits or Latin text.
    static func carText(_ command: [String:Any]) -> [String]? {
        guard !QuickLaunch.reserved(command),
              command["modifiers"] == nil || (command["modifiers"] as? [Any])?.isEmpty == true else { return nil }
        let raw: String
        switch command["type"] as? String {
        case "computer.text": raw = command["text"] as? String ?? ""
        case "computer.press":
            guard command["key"] == nil, let key = command["character"] as? String, key.count == 1 else { return nil }
            raw = key
        default: return nil
        }
        guard !raw.isEmpty, raw.count <= 40 else { return nil }
        let isHan = { (c:Character) in c.unicodeScalars.allSatisfy { $0.properties.isIdeographic } }
        var keys = "", composing = false
        for run in raw.reduce(into:[String](),{ runs, c in
            if let last = runs.last?.last, isHan(last) == isHan(c) { runs[runs.count-1].append(c) } else { runs.append(String(c)) }
        }) {
            if isHan(run.first!) {
                guard let pinyin = pinyin(run) else { return nil }
                keys += pinyin
                composing = true
            } else {
                if composing && !run.hasPrefix(" ") { keys += " " }
                keys += run
                composing = false
            }
        }
        guard keys.count <= 96, keys.unicodeScalars.allSatisfy({ (32...126).contains($0.value) }) else { return nil }
        let all = Array(keys)
        return stride(from:0,to:all.count,by:32).map { String(all[$0..<min($0+32,all.count)]) }
    }

    /// Uses the system's word readings, so 重庆 is chongqing and 银行 is yinhang.
    private static func pinyin(_ text: String) -> String? {
        let source = text as CFString
        let tokens = CFStringTokenizerCreate(nil,source,CFRangeMake(0,CFStringGetLength(source)),
            kCFStringTokenizerUnitWordBoundary,Locale(identifier:"zh-Hans") as CFLocale)
        var result = ""
        while !CFStringTokenizerAdvanceToNextToken(tokens).isEmpty {
            guard let word = CFStringTokenizerCopyCurrentTokenAttribute(tokens,kCFStringTokenizerAttributeLatinTranscription) as? String else { return nil }
            // Tone marks go; the tokenizer already writes ü as v, as keyboards do.
            result += String(String.UnicodeScalarView(word.decomposedStringWithCanonicalMapping.unicodeScalars.filter(\.isASCII)))
                .lowercased().filter(\.isLetter)
        }
        return result.isEmpty ? nil : result
    }

    static let maxPastedCharacters = 4000

    /// Text to paste instead of typing key by key. Single characters, digits
    /// and symbols stay on the keys, which calculators and code fields expect.
    static func pastes(_ command: [String:Any]) -> String? {
        if let breaks = lineBreaks(command) { return String(repeating:"\n",count:breaks) }
        guard command["type"] as? String == "computer.text", !QuickLaunch.reserved(command),
              command["modifiers"] == nil || (command["modifiers"] as? [Any])?.isEmpty == true,
              let raw = command["text"] as? String else { return nil }
        let text = raw.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
        guard !text.isEmpty, text.count <= maxPastedCharacters, text.utf8.count <= 16_000,
              text.unicodeScalars.allSatisfy({ $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }) else { return nil }
        if PhoneAction.typeText(text).inputValidationError == nil,
           text.count == 1 || !text.contains(where:\.isLetter) { return nil }
        return text
    }

    /// A Return key sends the message in some chat apps. Insert a line break
    /// instead, so a request for a new line can never submit anything.
    private static func lineBreaks(_ command: [String:Any]) -> Int? {
        let names: Set = ["return","enter"]
        var modifiers = (command["modifiers"] as? [String] ?? []).map { $0.lowercased() }
        if command["modifiers"] != nil, command["modifiers"] as? [String] == nil { return nil }
        switch command["type"] as? String {
        case "computer.press":
            let key = (command["key"] as? String)?.lowercased()
            let character = command["character"] as? String
            guard key.map(names.contains) ?? (character == "\n" || character == "\r") else { return nil }
        case "computer.hotkey":
            guard command["name"] == nil, var keys = (command["keys"] as? [String])?.map({ $0.lowercased() }),
                  let last = keys.popLast(), names.contains(last) else { return nil }
            modifiers += keys
        default: return nil
        }
        let count = command["count"] as? Int ?? 1
        guard modifiers.allSatisfy({ $0 == "shift" }), (1...5).contains(count) else { return nil }
        return count
    }

    mutating func decode(_ command: [String:Any]) throws -> PhoneAction? {
        let invalid = GlideError("Unsupported control request")
        func axis(_ value: Any?, _ previous: Double?, _ limit: Int) throws -> Double? {
            guard let value else { return previous }
            let axis = value as? [String:Any]
            var n = value as? Double ?? axis?["absolute"] as? Double
            if let delta = axis?["relative"] as? Double, let previous { n = previous + delta }
            guard let n, n.isFinite, n >= 0, n < Double(limit) else { throw invalid }
            return n
        }
        guard (command["modifiers"] as? [Any] ?? []).isEmpty else { throw invalid }
        switch command["type"] as? String {
        case "computer.move","computer.click":
            let a = try axis(command["x"],x,width)
            let b = try axis(command["y"],y,height)
            x = a; y = b
            if command["type"] as? String == "computer.move" { return nil }
            guard let a, let b, (command["button"] as? String ?? "left") == "left",
                  ((command["count"] ?? command["clicks"]) as? Int ?? 1) == 1,
                  rows.contains(b/Double(height)) else { throw invalid }
            return .tap(x:a/Double(width),y:b/Double(height))
        case "computer.drag","computer.hold":
            let button = (command["button"] ?? command["key"]) as? String
            guard button == "left" || (button == nil && command["type"] as? String == "computer.drag") else { throw invalid }
            let from = command["from"] as? [String:Any]
            guard let a = try axis(from?["x"],x,width), let b = try axis(from?["y"],y,height) else { throw invalid }
            let start = CGPoint(x:a,y:b)
            let end = command["to"] as? [String:Any] ?? command
            if end["x"] == nil && end["y"] == nil {
                dragStart = start; x = a; y = b
                return nil
            }
            dragStart = nil
            guard let c = try axis(end["x"],a,width), let d = try axis(end["y"],b,height) else { throw invalid }
            let action = try swipe(start,CGPoint(x:c,y:d))
            x = c; y = d
            return action
        case "computer.scroll":
            let dx = (command["dx"] ?? command["delta_x"]) as? Double ?? 0
            let vertical = (command["dy"] ?? command["delta_y"] ?? command["y"]) as? Double ?? 0
            guard dx.isFinite, vertical.isFinite else { throw invalid }
            if abs(dx) > abs(vertical) {
                let start = dx < 0 ? 0.8 : 0.2
                return .swipe(fromX:start,fromY:0.5,toX:1-start,toY:0.5,duration:0.35)
            }
            let dy = vertical
            // One bounded gesture per fresh screen. The list's content
            // displacement can differ from finger travel on iOS.
            guard dy != 0 else { throw invalid }
            let distance: Double
            switch abs(dy) {
            case ...3: distance = 0.08
            case ...12: distance = 0.25
            default: distance = 0.64
            }
            let start = 0.5 + (dy < 0 ? distance : -distance) / 2
            return .swipe(fromX:0.5,fromY:start,toX:0.5,toY:1-start,duration:distance < 0.4 ? 0.23 : 0.30)
        case "computer.hotkey":
            guard command["name"] as? String == "spotlight" else { throw invalid }
            // Spotlight gesture on the Home Screen.
            return .swipe(fromX:0.5,fromY:0.3,toX:0.5,toY:0.77,duration:0.3)
        case "computer.press":
            guard let value = command["character"] as? String, value.count == 1,
                  PhoneAction.typeText(value).inputValidationError == nil else { throw invalid }
            return .typeText(value)
        case "computer.text":
            guard !QuickLaunch.reserved(command) else { throw invalid }
            let action = PhoneAction.typeText(command["text"] as? String ?? "")
            guard action.inputValidationError == nil else { throw invalid }
            return action
        case "computer.release":
            defer { dragStart = nil }
            guard let start = dragStart, let x, let y else { return nil }
            return try swipe(start,CGPoint(x:x,y:y))
        default: throw invalid
        }
    }
}

// Return may submit something that can't be undone. Accept it once per typed
// text, and only from a command that arrived after that text was in place.
struct SendGuard {
    private var sent = false
    private var typedAt = -Double.infinity

    mutating func typed(at time: Double) { sent = false; typedAt = time }
    func permits(arrival: Double) -> Bool { !sent && arrival >= typedAt }
    mutating func submitted() { sent = true }
}

// Keep the session alive while the target app changes orientation, the
// input service reattaches, or the display waits for a fresh frame.
enum GlideControlState: Equatable {
    case disconnected, paused, ready

    static func evaluate(sameDevice: Bool, channelOpen: Bool, background: Bool,
                         inputReady: Bool, freshFrame: Bool) -> Self {
        guard sameDevice, channelOpen else { return .disconnected }
        return background && inputReady && freshFrame ? .ready : .paused
    }
}

// A screenshot can still be in flight when a swipe ends. Require the prior
// capture to have arrived after lift, and allow the page animation to settle.
// Reject commands already queued against the old view, even in the same batch.
struct NavigationFeedback {
    private(set) var pending: Date?
    private var publishedAt = -Double.infinity
    private var refusedUntil = -Double.infinity

    private(set) var vertical = false

    private(set) var tap = false
    private(set) var target: CGPoint?
    /// Recorded frames arrive within milliseconds, before an app has finished its
    /// transition. A screenshot's own delay used to cover that.
    var instant = false

    mutating func began(at lift: Date, vertical: Bool = false, tap: Bool = false, target: CGPoint? = nil) {
        self.target = target
        self.tap = tap
        pending = lift
        self.vertical = vertical
    }

    func canSample(previous: Date, frame: Date) -> Bool {
        guard let pending else { return true }
        if vertical || (tap && target != nil) {
            // Look early at recorded frames to see how long the screen stays still.
            return frame > previous && frame.timeIntervalSince(pending) >= (tap && instant ? 0.03 : 0.12)
        }
        return ready(previous:previous,frame:frame)
    }

    func ready(previous: Date, frame: Date, switchChanged: Bool = false, settled: Bool = false, chained: Bool = false) -> Bool {
        guard let pending else { return true }
        if tap, target != nil, switchChanged, frame > previous, frame.timeIntervalSince(pending) >= 0.12 { return true }
        if tap, instant, settled || chained, frame > previous, frame.timeIntervalSince(pending) >= 0.15 { return true }
        let minimum = tap ? (instant ? 0.4 : 0.12) : (vertical ? 0.24 : (instant ? 0.5 : 0.35))
        return previous > pending && frame > previous && frame.timeIntervalSince(pending) >= minimum
    }

    mutating func published(at time: Double) {
        guard pending != nil else { return }
        pending = nil
        vertical = false
        tap = false
        target = nil
        publishedAt = time
    }

    func accepts(arrival: Double, kind: String?) -> Bool {
        switch kind {
        case "computer.inspect", "computer.sleep", "computer.wait": return true
        default: return pending == nil && arrival >= max(publishedAt,refusedUntil)
        }
    }

    /// The assistant needs longer than this to see a view and answer it, so a tap this
    /// soon still belongs to the run before it.
    func unseen(arrival: Double) -> Bool { arrival < publishedAt+0.25 }

    /// The rest of a run may still be arriving. Pressing it would leave out this tap.
    mutating func refused(at time: Double) { refusedUntil = time+0.35 }
}

// The service ends a long turn after some minutes. If the assistant was busy and then
// goes quiet, ask it to go on, but never while it may be waiting for an answer.
struct AutoContinue {
    /// Inputs that make a task long, and that show it has started again after a stop.
    /// A swipe counts as three.
    static let busy = 30, again = 10
    /// Quiet seconds before each reminder. A resumed assistant acts within about 2 seconds
    /// and the phrase takes about as long, so an ignored reminder can be repeated soon.
    static let waits = [8.0,5,6,12,30,60]
    private var inputs = 0, tries = 0
    private var last = -Double.infinity
    private var asked = false, armed = false, known = false
    private var reminded = -Double.infinity
    private var speech: Double?
    private var since = 0
    /// The assistant said that this is a long request. A card game has few inputs.
    private var declared = false
    /// Extra seconds before each reminder, for an assistant that thinks longer.
    var patience = 0.0

    /// Which reminder in a row was sent last, from 0.
    var attempt: Int { max(0,tries-1) }
    /// Several reminders brought nothing.
    var ignored: Bool { tries > 3 }

    /// The service took in speech. Soon after a reminder, that is the reminder. It also
    /// reports this in the middle of normal work, so wait and see: after a stop, only
    /// inputs already on their way still arrive.
    mutating func listened(at time: Double) {
        if time >= reminded, time-reminded < 8 { return }
        if armed { speech = time; since = 0 } else if !known { spoke() }
    }

    mutating func began(at now: Double) {
        let patience = patience
        self = AutoContinue()
        self.patience = patience
        declared = true; armed = true; known = true; last = now
    }

    mutating func acted(at now: Double) {
        inputs += 1; asked = false
        worked(at:now)
        if inputs >= (known ? Self.again : Self.busy) { armed = true; known = true; tries = 0 }
    }
    /// An input, or a wait for someone else's turn.
    mutating func worked(at now: Double) {
        last = max(last,now)
        if declared { tries = 0 }
        guard let speech else { return }
        since += 1
        if since >= 4, now-speech >= 3 { self.speech = nil }
    }
    /// A sign of life without input, such as a progress label.
    mutating func heard(at now: Double) { last = max(last,now) }
    /// The assistant said or asked something. Only new work counts again.
    mutating func spoke() { asked = true; armed = declared; inputs = 0; tries = 0; speech = nil }
    /// The assistant ended the task.
    mutating func ended() { declared = false; spoke() }

    mutating func due(at now: Double, clear: Bool) -> Bool {
        // Game sounds count as speech too. The assistant answers a stop with [done] within
        // seconds, so without one a long request goes on.
        if declared, let speech, now-speech >= 20 { self.speech = nil }
        guard clear, armed, !asked, speech == nil, tries < Self.waits.count, now-last >= Self.waits[tries]+patience else { return false }
        tries += 1; inputs = 0; last = now; reminded = now
        return true
    }
}

/// A reminder sent as a typed message. The service confirms each one, unlike speech.
/// Every other reminder is spoken, and all of them once a message was refused.
struct TypedReminder {
    private var id: String?
    private var sent = -Double.infinity
    private(set) var refused = false

    func types(attempt: Int, voice: Bool) -> Bool { !refused && (!voice || attempt % 2 == 0) }

    mutating func event(_ text: String, at now: Double) -> [String:Any] {
        let id = UUID().uuidString
        self.id = id; sent = now
        return ["type":"input.text.append","event_id":id,"text":text,"source":"typed","submission_id":UUID().uuidString]
    }
    /// True if the service took in this message and not something the person said.
    mutating func accepted(_ event: [String:Any]) -> Bool {
        guard let id, event["client_event_id"] as? String == id else { return false }
        self.id = nil
        return true
    }
    /// An error about the message. It must not end a working session.
    mutating func refuses(_ event: [String:Any], at time: Double) -> Bool {
        guard let id, !SessionNote.rateLimited(event) else { return false }
        let detail = event["error"] as? [String:Any]
        let about = (detail?["event_id"] ?? detail?["client_event_id"] ?? event["client_event_id"]) as? String
        guard about == id || (about == nil && (0..<3).contains(time-sent)) else { return false }
        self.id = nil; refused = true
        return true
    }
}

// The assistant may send a run of taps, such as the digits of a number, before it has
// seen the first one work. They all rely on the view before the first tap, so they may
// go only while the screen still looks like that. One refusal ends the whole run.
struct TapChain {
    private(set) var count = 0
    var running: Bool { count > 1 }

    func permits(kind: String?, holding: Bool, halted: Bool) -> Bool {
        (kind == "computer.move" || kind == "computer.click") && (1..<30).contains(count) && !holding && !halted
    }
    mutating func tapped(queued: Bool) { count = queued ? count+1 : 1 }
    mutating func end() { count = 0 }
}

/// What has arrived but isn't handled yet. Written off the main thread.
final class CommandQueue: @unchecked Sendable {
    enum Kind { case taps, halt, silent, other }
    private let lock = NSLock()
    private var waiting = [(kind: Kind, arrival: Double)]()

    static func kind(_ data: Data) -> Kind {
        guard let event = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return .other }
        switch event["type"] as? String {
        case "computer.safety.started", "computer.safety.finished", "error", "session.closed": return .halt
        case "computer.commands": break
        default: return .silent
        }
        let kinds = (event["updates"] as? [[String:Any]] ?? []).filter { $0["op"] as? String == "ready" }
            .map { ($0["command"] as? [String:Any])?["type"] as? String }
        if kinds.isEmpty { return .silent }
        if kinds.contains("computer.confirm") || kinds.contains("computer.hangup") { return .halt }
        return kinds.contains("computer.click") && kinds.allSatisfy { $0 == "computer.click" || $0 == "computer.move" } ? .taps : .other
    }

    func add(_ kind: Kind, at arrival: Double = ProcessInfo.processInfo.systemUptime) { lock.withLock { waiting.append((kind,arrival)) } }
    func took() { lock.withLock { if !waiting.isEmpty { waiting.removeFirst() } } }
    var tapIsNext: Bool { lock.withLock { waiting.first { $0.kind != .silent }?.kind == .taps } }
    var halted: Bool { lock.withLock { waiting.contains { $0.kind == .halt } } }

    /// The assistant sees new images during a wait and may decide before it is over. What
    /// arrives in the first half second was sent along with the wait and still has to wait.
    func overtakes(waitBegan start: Double) -> Bool {
        lock.withLock { waiting.contains { $0.kind != .silent && $0.arrival >= start+0.5 } }
    }
}

// Local routing never forwards a supplied URL, shortcut name or arguments.
// Only a complete reserved command can select one of three fixed app links.
enum QuickLaunch: String, CaseIterable {
    case clock = "f1", spotify = "f2", maps = "f3", routine = "f4"
    var pairedTarget: UInt32? {
        switch self {
        case .clock: 1
        case .spotify: 2
        case .maps: 3
        case .routine: nil
        }
    }
    static let routineURL = URL(string:"shortcuts://run-shortcut?name=Skydive%20Alarms")!

    static func reserved(_ command: [String:Any]) -> Bool {
        command["type"] as? String == "computer.text" &&
            (command["text"] as? String)?.lowercased().hasPrefix("[[skydive:") == true
    }

    static func parse(_ command: [String:Any]) -> Self? {
        if reserved(command) {
            guard command["modifiers"] == nil || (command["modifiers"] as? [Any])?.isEmpty == true else { return nil }
            switch command["text"] as? String {
            case "[[skydive:clock]]": return .clock
            case "[[skydive:spotify]]": return .spotify
            case "[[skydive:maps]]": return .maps
            default: return nil
            }
        }
        guard command["type"] as? String == "computer.press",
              command["modifiers"] == nil || (command["modifiers"] as? [Any])?.isEmpty == true,
              command["character"] == nil, command["keys"] == nil,
              (command["count"] as? Int ?? 1) == 1,
              let key = command["key"] as? String else { return nil }
        return Self(rawValue:key.lowercased())
    }

    func permitted(disabled: Bool, routineEnabled: Bool, outside: Bool, attempted: Set<Self>) -> Bool {
        guard !disabled, !attempted.contains(self) else { return false }
        return self != .routine || (routineEnabled && !outside)
    }
}
