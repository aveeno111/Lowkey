import AppKit
import WebKit

/// Plays audio through Spotify's official Web Playback SDK in one tiny hidden web view.
@MainActor final class PlayerEngine: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    var onReady: ((Bool) -> Void)?
    var onError: ((String) -> Void)?
    var onState: ((NowPlaying?) -> Void)?
    var onSilent: (() -> Void)?         // a song couldn't be played, though Spotify may go on as if it were
    private(set) var deviceID: String?

    private let auth: SpotifyAuth
    private var web: WKWebView?
    private var host: NSWindow?
    private var volume: Double
    private var activity: NSObjectProtocol?
    private var crashes = 0
    private var refused = false          // Spotify turned the sign-in down, so it isn't the connection
    private(set) var readyAt = Date.distantPast
    private var page = 0, tries = 0, watch: Task<Void, Never>?      // which copy of the page is current, and how often it was reloaded in vain

    init(auth: SpotifyAuth, volume: Double) {
        self.auth = auth; self.volume = volume
        super.init()
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.inactiveSchedulingPolicy = .none
        cfg.userContentController.add(WeakHandler(self), name: "lowkey")
        let w = WKWebView(frame: NSRect(x: 0, y: 0, width: 1, height: 1), configuration: cfg)
        w.navigationDelegate = self
        // One fully transparent point behind everything. In a window that isn't on screen, macOS refuses to start songs that
        // don't directly follow a click, which left the host's sets paused.
        let win = NSWindow(contentRect: w.frame, styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false; win.contentView = w
        win.alphaValue = 0; win.hasShadow = false; win.ignoresMouseEvents = true; win.isExcludedFromWindowsMenu = true
        win.collectionBehavior = [.stationary, .ignoresCycle]
        win.orderBack(nil)
        web = w; host = win
        load()
    }

    /// Starts Spotify's player afresh. After a long sleep Spotify forgets it, often without a word.
    func reconnect() { tries = 0; reload() }
    private func reload() {
        deviceID = nil; keepAwake(false); onReady?(false); onState?(nil)
        load()
    }
    /// Reloads unless the player has come up by then. Waits longer each time, so being offline costs nothing.
    private func reload(after seconds: Double) {
        watch?.cancel()
        watch = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            guard !Task.isCancelled, let self, deviceID == nil else { return }
            if let s = await snapshot(), !s.paused { reload(after: seconds); return }      // still playing what it had loaded
            guard !Task.isCancelled, deviceID == nil else { return }
            tries += 1; reload()
        }
    }

    func stop() {
        watch?.cancel()
        js("p&&p.disconnect()")
        web?.configuration.userContentController.removeAllScriptMessageHandlers()
        web?.navigationDelegate = nil
        web?.loadHTMLString("", baseURL: nil)
        host?.orderOut(nil); host?.contentView = nil; web = nil; host = nil; deviceID = nil
        keepAwake(false)
    }

    func activate() { js("p&&p.activateElement()") }
    func toggle() { js("p&&p.togglePlay()") }
    func resume() { js("p&&p.activateElement();p&&p.resume()") }
    /// What the player is doing right now, asked directly instead of waiting for its next update.
    func snapshot() async -> PlaySnapshot? {
        let r = try? await web?.callAsyncJavaScript("if(!window.Spotify||!p)return null;const s=await p.getCurrentState();if(!s||!s.track_window||!s.track_window.current_track)return null;const c=s.track_window.current_track;return {uri:(c.linked_from&&c.linked_from.uri)||c.uri,title:c.name,paused:s.paused,pos:s.position}", arguments: [:], contentWorld: .page)
        guard let d = r as? [String: Any], let uri = d["uri"] as? String else { return nil }
        return PlaySnapshot(uri: uri, title: d["title"] as? String ?? "", paused: d["paused"] as? Bool ?? true, positionMs: (d["pos"] as? NSNumber)?.intValue ?? 0)
    }
    /// Only when something is playing: Spotify reports an error if it is told to pause before anything was loaded.
    static let pauseScript = "p&&p.getCurrentState().then(s=>{if(s&&!s.paused)p.pause()})"
    func pause() { js(Self.pauseScript) }
    func next() { js("p&&p.nextTrack()") }
    func previous() { js("p&&p.previousTrack()") }
    func seek(_ ms: Int) { js("p&&p.seek(\(max(0, ms)))") }
    func setVolume(_ v: Double) { volume = v; js("p&&p.setVolume(\(min(1, max(0, v))))") }

    private func js(_ s: String) { web?.evaluateJavaScript(s + ";0", completionHandler: nil) }

    private func load() {
        page += 1; refused = false; reload(after: min(120, 20 * pow(2, Double(tries))))
        web?.loadHTMLString("""
        <!doctype html><meta charset="utf-8"><script>
        let p, waiting=[];
        const send=(t,d)=>webkit.messageHandlers.lowkey.postMessage({t,g:\(page),d:d===undefined?null:d});
        const giveToken=t=>{const w=waiting;waiting=[];w.forEach(f=>f(t))};
        window.onSpotifyWebPlaybackSDKReady=()=>{
          p=new Spotify.Player({name:'Lowkey',volume:\(volume),enableMediaSession:true,
            getOAuthToken:f=>{waiting.push(f);send('token')}});
          p.addListener('ready',e=>send('ready',e.device_id));
          p.addListener('not_ready',()=>send('not_ready'));
          for(const k of ['initialization_error','authentication_error','account_error','playback_error'])
            p.addListener(k,e=>send(k,e.message));
          p.addListener('player_state_changed',s=>{
            if(!s||!s.track_window||!s.track_window.current_track)return send('state');
            const c=s.track_window.current_track, a=(c.album&&c.album.images)||[];
            send('state',{uri:(c.linked_from&&c.linked_from.uri)||c.uri,title:c.name,
              artist:(c.artists||[]).map(x=>x.name).join(', '),album:(c.album&&c.album.name)||'',
              albumURI:(c.album&&c.album.uri)||'',artists:(c.artists||[]).map(x=>({uri:x.uri||'',name:x.name||''})),
              art:a.length?a[0].url:'',dur:s.duration,pos:s.position,paused:s.paused,
              shuffle:!!s.shuffle,repeat:s.repeat_mode||0});
          });
          p.connect().then(ok=>{if(!ok)send('offline')});
        };
        </script><script src="https://sdk.scdn.co/spotify-player.js" onerror="send('offline')"></script>
        """, baseURL: URL(string: "https://lowkey.localhost/"))
    }

    fileprivate func receive(_ m: WKScriptMessage) {
        guard m.frameInfo.isMainFrame, let b = m.body as? [String: Any], let type = b["t"] as? String, (b["g"] as? NSNumber)?.intValue == page else { return }
        let text = b["d"] as? String ?? ""
        switch type {
        case "token":
            Task {
                do {
                    let t = try await auth.accessToken()
                    _ = try? await web?.callAsyncJavaScript("giveToken(t)", arguments: ["t": t], contentWorld: .page)
                } catch is URLError { reload(after: 10) }          // no connection yet, as when the Mac has just woken
                catch { onError?(error.localizedDescription) }
            }
        case "ready": crashes = 0; tries = 0; refused = false; watch?.cancel(); deviceID = text; readyAt = Date(); onReady?(true)
        case "not_ready": deviceID = nil; onReady?(false); reload(after: 15)       // it often comes back by itself
        case "state": state(b["d"] as? [String: Any])
        case "offline" where refused: break
        case "offline":
            if tries == 3 { onError?("Can't reach Spotify. Lowkey keeps trying.") }        // not the first time: Wi-Fi takes a moment after sleep
            reload(after: min(60, 5 * pow(2, Double(tries))))
        case "account_error": watch?.cancel(); onError?("Spotify Premium is required to play music in Lowkey.")
        case "authentication_error" where tries < 2 && deviceID == nil: refused = true; reload(after: 5)
        case "authentication_error": refused = true; watch?.cancel(); onError?("Spotify didn't accept the sign-in for playback. Try signing out and in again.")
        case "playback_error" where text.contains("no list was loaded"): break      // nothing has been played yet, so nothing went wrong
        case "playback_error": onSilent?()
        case "initialization_error": onError?("The Spotify player couldn't start. \(text)")
        default: break
        }
    }

    private func state(_ d: [String: Any]?) {
        guard let d, let uri = d["uri"] as? String else { keepAwake(false); onState?(nil); return }
        func int(_ k: String) -> Int { (d[k] as? NSNumber)?.intValue ?? 0 }
        func str(_ k: String) -> String { d[k] as? String ?? "" }
        let paused = d["paused"] as? Bool ?? true
        keepAwake(!paused)
        onState?(NowPlaying(
            track: Track(uri: uri, title: str("title"), artist: str("artist"), album: str("album"),
                         durationMs: int("dur"), artworkURL: URL(string: str("art")),
                         albumID: Self.id(str("albumURI")), artists: Self.artists(d["artists"])),
            paused: paused, positionMs: int("pos"), stamp: Date(),
            shuffle: d["shuffle"] as? Bool ?? false, repeatMode: int("repeat")))
    }

    /// "spotify:album:abc" to "abc"
    static func id(_ uri: String) -> String? { uri.hasPrefix("spotify:") ? uri.split(separator: ":").last.map(String.init) : nil }
    /// nil if any is missing, so the full list is looked up instead.
    static func artists(_ raw: Any?) -> [ArtistRef]? {
        guard let list = raw as? [[String: Any]], !list.isEmpty else { return nil }
        let refs = list.compactMap { a in id(a["uri"] as? String ?? "").flatMap { i in (a["name"] as? String).map { ArtistRef(id: i, name: $0) } } }
        return refs.count == list.count ? refs : nil
    }

    /// Stops macOS from napping the app mid-song; does not keep the Mac itself awake.
    private func keepAwake(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Playing music")
        } else if !on, let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { receive(m) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        deviceID = nil; onReady?(false); onState?(nil); keepAwake(false)
        crashes += 1
        if crashes <= 3 { load() } else { watch?.cancel(); onError?("The player keeps stopping. Quit and reopen Lowkey.") }
    }
}

private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var engine: PlayerEngine?
    init(_ e: PlayerEngine) { engine = e }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { engine?.receive(m) }
}
