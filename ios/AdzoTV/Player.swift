import AVKit
import SwiftUI
import VLCKitSPM

/// Deux moteurs : celui d'Apple quand le format le permet (AirPlay, image dans l'image),
/// VLC pour le reste (MKV, AVI, TS). Pour la télé : voir Cast.swift.
@MainActor final class PlayerModel: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    enum Engine { case apple, vlc, dlna(DLNADevice), chromecast(CastSession) }

    let item: Item
    @Published var engine: Engine
    @Published var error: String?
    @Published var playing = true
    @Published var buffering = true
    @Published var position: Double = 0
    @Published var elapsed = ""
    @Published var remaining = ""
    @Published var chromecasts: [CastDevice] = []
    @Published var castName: String?
    /// iOS a endormi l'appli malgré tout
    @Published var castNote: String?
    /// Derniers événements de la diffusion, affichés en petit pour comprendre une panne
    @Published var journal: [String] = []
    private var watchers: [NSObjectProtocol] = []
    private var launched = false
    /// Pourquoi AirPlay n'est pas possible pour cette vidéo
    @Published var airPlayError: String?

    let apple = AVPlayer()
    let vlc = VLCMediaPlayer()
    let screen = UIView()
    var scrubbing = false
    private var observers: [NSKeyValueObservation] = []
    private let castBrowser = CastBrowser()
    private var resumeAt: Int32 = 0
    private var triedAirPlay = false
    private var dlnaTask: Task<Void, Never>?
    private var dlnaProxy: CastProxy?
    private let awake = KeepAwake()

    init(item: Item) {
        self.item = item
        let playable = ["mp4", "m4v", "mov", "m3u8"]
        engine = item.hls != nil || playable.contains(item.url?.pathExtension.lowercased() ?? "") ? .apple : .vlc
        super.init()
        vlc.delegate = self
        vlc.drawable = screen
        awake.onSleep = { [weak self] s in
            guard let self else { return }
            self.castNote = "iOS a mis l'appli en veille pendant \(s) s."
            if case .chromecast(let c) = self.engine { c.wake() }
        }
    }

    private func log(_ t: String) {
        journal = Array((journal + ["\(Date().formatted(date: .omitted, time: .standard)) \(t)"]).suffix(7))
    }

    func start() {
        guard !launched else { return }
        launched = true
        for (n, t) in [(UIApplication.didEnterBackgroundNotification, "arrière-plan"), (UIApplication.willEnterForegroundNotification, "retour dans l'appli")] {
            watchers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.castName != nil { self?.log(t) } }
            })
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        UIApplication.shared.isIdleTimerDisabled = true
        if case .apple = engine { startApple() } else { startVLC() }
    }

    private func startApple(_ other: URL? = nil) {
        guard let url = other ?? item.hls ?? item.url else { return }
        engine = .apple
        let i = AVPlayerItem(url: url)
        observers = [i.observe(\.status) { [weak self] i, _ in
            guard i.status == .failed else { return }
            Task { @MainActor in self?.appleFailed() }
        }]
        apple.replaceCurrentItem(with: i)
        if resumeAt > 0 { apple.seek(to: CMTime(value: CMTimeValue(resumeAt), timescale: 1000)); resumeAt = 0 }
        apple.play()
    }

    /// AirPlay passe par le lecteur d'Apple, qui ne lit pas le MKV. Beaucoup de serveurs proposent
    /// la même vidéo en HLS : on la tente, et on revient à VLC si elle n'existe pas.
    func tryAirPlay() {
        guard let url = item.hls ?? item.url.map({ $0.deletingPathExtension().appendingPathExtension("m3u8") }) else { return }
        if !item.isLive { resumeAt = vlc.time.intValue }
        airPlayError = nil; error = nil; triedAirPlay = true
        stopLocal()
        startApple(url)
    }

    /// Format refusé par le lecteur d'Apple : on passe à VLC
    private func appleFailed() {
        guard case .apple = engine else { return }
        if triedAirPlay {
            airPlayError = "Ton fournisseur ne donne pas cette vidéo dans un format compatible AirPlay."
            triedAirPlay = false
        }
        startVLC()
    }

    private func startVLC() {
        guard let url = item.url ?? item.hls else { error = "Adresse de la vidéo invalide"; return }
        stopLocal()
        engine = .vlc; error = nil; buffering = true
        castName = nil
        let m = VLCMedia(url: url)
        m.addOption(":http-user-agent=\(Network.userAgent)")
        m.addOption(":network-caching=1500")
        vlc.media = m
        vlc.play()
    }

    private func stopLocal() {
        observers = []
        apple.pause(); apple.replaceCurrentItem(with: nil)
        if vlc.media != nil { vlc.stop() }
    }

    func close() {
        watchers.forEach(NotificationCenter.default.removeObserver); watchers = []
        stopCast()
        castBrowser.stop()
        vlc.delegate = nil
        stopLocal()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: Diffusion

    private func stopCast() {
        awake.stop(); castNote = nil
        dlnaTask?.cancel(); dlnaTask = nil
        dlnaProxy?.stop(); dlnaProxy = nil
        switch engine {
        case .dlna(let d): Task { try? await d.stop() }
        case .chromecast(let s): s.close()
        default: break
        }
    }

    func cast(to d: DLNADevice) {
        stopCast()
        stopLocal()   // beaucoup d'abonnements n'autorisent qu'une seule lecture à la fois
        awake.start()
        engine = .dlna(d); castName = d.name; error = nil; playing = true
        buffering = true
        let proxy = CastProxy()
        dlnaProxy = proxy
        dlnaTask = Task {
            do {
                try await d.play(item, proxy: proxy)
                if !Task.isCancelled { buffering = false }
            } catch {
                if !Task.isCancelled { buffering = false; playing = false; self.error = error.localizedDescription }
            }
        }
    }
    func cast(to d: CastDevice) {
        stopCast()
        stopLocal()
        awake.start()
        castName = d.name; error = nil; playing = true; buffering = true
        let s = CastSession(device: d, item: item) { [weak self] e in
            Task { @MainActor in
                guard let self, case .chromecast = self.engine else { return }
                switch e {
                case .loading: self.buffering = true
                case .playing(let on): self.buffering = false; self.playing = on
                case .note(let t): self.log(t)
                case .failed(let why): self.buffering = false; self.playing = false; self.error = why
                }
            }
        }
        engine = .chromecast(s)
        s.start()
    }
    func backToPhone() {
        stopCast()
        castName = nil; error = nil; playing = true
        stopLocal()
        let ext = item.url?.pathExtension.lowercased() ?? ""
        if item.hls != nil || ["mp4", "m4v", "mov"].contains(ext) { startApple() } else { startVLC() }
    }

    func findChromecasts() {
        var known: [CastDevice] = []
        #if DEBUG
        // Essais automatiques : appareil à une adresse fixe, sans recherche sur le réseau
        if let h = UserDefaults.standard.string(forKey: "castTest") {
            known = [CastDevice(name: "Cast d'essai", endpoint: .hostPort(host: .init(h), port: 8009))]
            chromecasts = known
        }
        #endif
        castBrowser.start { [weak self] l in Task { @MainActor in self?.chromecasts = known + l } }
    }

    // MARK: Commandes (VLC et télé)

    func toggle() {
        playing.toggle()
        let play = playing
        switch engine {
        case .dlna(let d): Task { do { if play { try await d.resume() } else { try await d.pause() } } catch { self.error = error.localizedDescription } }
        case .chromecast(let s): s.setPlaying(play)
        case .vlc: play ? vlc.play() : vlc.pause()
        case .apple: play ? apple.play() : apple.pause()
        }
    }
    func jump(_ s: Int32) {
        if case .chromecast(let c) = engine { c.jump(Double(s)); return }
        s > 0 ? vlc.jumpForward(s) : vlc.jumpBackward(-s)
    }

    nonisolated func mediaPlayerStateChanged(_ n: Notification) {
        Task { @MainActor in
            guard case .vlc = self.engine else { return }
            switch self.vlc.state {
            case .error: self.error = "Lecture impossible. La chaîne ou le fichier ne répond pas."; self.buffering = false
            case .playing: self.playing = true; self.buffering = false
            case .paused: self.playing = false
            default: break
            }
        }
    }
    nonisolated func mediaPlayerTimeChanged(_ n: Notification) {
        Task { @MainActor in
            self.buffering = false
            guard !self.scrubbing else { return }
            self.position = Double(self.vlc.position)
            self.elapsed = self.vlc.time.stringValue
            self.remaining = self.vlc.remainingTime?.stringValue ?? ""
        }
    }
}

struct PlayerScreen: View {
    @StateObject private var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var casting = false

    init(item: Item) { _model = StateObject(wrappedValue: PlayerModel(item: item)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }.accessibilityLabel("Fermer")
                Text(model.item.name).font(.headline).lineLimit(1).frame(maxWidth: .infinity)
                Button { casting = true } label: { Image(systemName: model.castName == nil ? "tv.badge.wifi" : "tv.badge.wifi.fill").frame(width: 44, height: 44) }
                    .accessibilityLabel("Diffuser sur la télé")
            }.padding(.horizontal, 8)
            ZStack {
                switch model.engine {
                case .apple: ApplePlayer(player: model.apple)
                case .vlc:
                    VLCScreen(view: model.screen)
                    if model.buffering && model.error == nil { ProgressView().controlSize(.large) }
                case .dlna, .chromecast:
                    VStack(spacing: 16) {
                        Image(systemName: "tv").font(.system(size: 72)).foregroundStyle(Color.accentTV)
                        if model.error == nil {
                            Text(model.buffering ? "Envoi à la télé…" : model.playing ? "Lecture sur la télé" : "En pause")
                            Text("Tu peux verrouiller l'iPhone ou changer d'appli, mais ne ferme pas ADZO TV.").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
                        }
                    }
                }
                if model.castName != nil {
                    VStack(alignment: .leading, spacing: 2) {
                        Spacer()
                        if let n = model.castNote { Text(n) }
                        ForEach(Array(model.journal.enumerated()), id: \.offset) { Text($0.element) }
                    }.font(.caption2.monospaced()).foregroundStyle(.secondary).padding().frame(maxWidth: .infinity, alignment: .leading)
                }
                if let e = model.error { Text(e).multilineTextAlignment(.center).padding().background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 10)).padding() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let n = model.castName {
                HStack { Text("Sur \(n)"); Button("Revenir sur l'iPhone") { model.backToPhone() } }.font(.subheadline).padding(.vertical, 6)
            }
            controls
        }
        .foregroundStyle(.white).background(Color.black.ignoresSafeArea())
        .onAppear { model.start() }
        // Jamais d'arrêt parce que l'appli passe en arrière-plan
        .onDisappear { if UIApplication.shared.applicationState != .background { model.close() } }
        .sheet(isPresented: $casting) { CastSheet(model: model).presentationDetents([.medium, .large]) }
    }

    @ViewBuilder private var controls: some View {
        switch model.engine {
        case .apple: EmptyView()   // le lecteur d'Apple a ses propres commandes
        case .dlna: if model.error == nil { playButton.padding() }
        case .chromecast(let s):
            if model.error != nil {
                Button("Réessayer") { model.cast(to: s.device) }.buttonStyle(.borderedProminent).foregroundStyle(.black).padding()
            } else {
                HStack(spacing: 24) { if !model.item.isLive { back }; playButton; if !model.item.isLive { forward } }.font(.title2).padding()
            }
        case .vlc:
            VStack(spacing: 4) {
                if !model.item.isLive {
                    Slider(value: $model.position, in: 0...1) { editing in
                        model.scrubbing = editing
                        if !editing { model.vlc.position = Float(model.position) }
                    }.accessibilityLabel("Position")
                    HStack { Text(model.elapsed); Spacer(); Text(model.remaining) }.font(.caption.monospacedDigit())
                }
                HStack(spacing: 24) {
                    tracks("waveform", "Langue", model.vlc.audioTrackNames, model.vlc.audioTrackIndexes) { model.vlc.currentAudioTrackIndex = $0 }
                    if !model.item.isLive { back }
                    playButton
                    if !model.item.isLive { forward }
                    tracks("captions.bubble", "Sous-titres", model.vlc.videoSubTitlesNames, model.vlc.videoSubTitlesIndexes) { model.vlc.currentVideoSubTitleIndex = $0 }
                }.font(.title2)
            }.padding(.horizontal).padding(.bottom, 6)
        }
    }

    private var back: some View {
        Button { model.jump(-10) } label: { Image(systemName: "gobackward.10").frame(width: 44, height: 44) }.accessibilityLabel("Reculer de 10 secondes")
    }
    private var forward: some View {
        Button { model.jump(30) } label: { Image(systemName: "goforward.30").frame(width: 44, height: 44) }.accessibilityLabel("Avancer de 30 secondes")
    }

    private var playButton: some View {
        Button { model.toggle() } label: { Image(systemName: model.playing ? "pause.fill" : "play.fill").font(.largeTitle).frame(width: 56, height: 56) }
            .accessibilityLabel(model.playing ? "Pause" : "Lecture")
    }

    private func tracks(_ icon: String, _ label: String, _ names: [Any]?, _ ids: [Any]?, _ pick: @escaping (Int32) -> Void) -> some View {
        let list = Array(zip((ids ?? []).compactMap { ($0 as? NSNumber)?.int32Value }, (names ?? []).map { "\($0)" }))
        return Menu { ForEach(list, id: \.0) { t in Button(t.1) { pick(t.0) } } } label: { Image(systemName: icon).frame(width: 44, height: 44) }
            .disabled(list.isEmpty).accessibilityLabel(label)
    }
}

struct CastSheet: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var devices: [DLNADevice] = []
    @State private var scanning = false

    var body: some View {
        NavigationStack {
            List {
                if !model.chromecasts.isEmpty {
                    SwiftUI.Section("Chromecast et box Android TV") {
                        ForEach(model.chromecasts) { d in Button { model.cast(to: d); dismiss() } label: { Label(d.name, systemImage: "tv.badge.wifi") } }
                    }
                }
                SwiftUI.Section {
                    if case .apple = model.engine {
                        HStack { Text("Choisir une télé AirPlay"); Spacer(); AirPlayButton().frame(width: 44, height: 44) }
                    } else {
                        Button("Préparer cette vidéo pour AirPlay") { model.tryAirPlay() }
                    }
                } header: { Text("AirPlay") } footer: {
                    if let e = model.airPlayError {
                        Text(e + " Essaie un des appareils de la liste.").foregroundStyle(.orange)
                    }
                }
                SwiftUI.Section("Autres télés sur ton Wi-Fi") {
                    ForEach(devices) { d in Button { model.cast(to: d); dismiss() } label: { Label(d.name, systemImage: "tv") } }
                    if scanning { HStack { ProgressView(); Text("Recherche…") } }
                    else {
                        if devices.isEmpty && model.chromecasts.isEmpty { Text("Aucune télé trouvée. Vérifie le Wi-Fi, et Réglages > Confidentialité et sécurité > Réseau local.").foregroundStyle(.secondary) }
                        Button("Chercher à nouveau") { model.findChromecasts(); Task { await scan() } }
                    }
                }
            }
            .navigationTitle("Diffuser").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Fermer") { dismiss() } }
        }
        .task { model.findChromecasts(); await scan() }
    }

    private func scan() async { scanning = true; devices = await DLNA.scan(); scanning = false }
}

struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView(); v.prioritizesVideoDevices = true; v.tintColor = .white; return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}

struct ApplePlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let c = AVPlayerViewController(); c.player = player; c.canStartPictureInPictureAutomaticallyFromInline = true; return c
    }
    func updateUIViewController(_ c: AVPlayerViewController, context: Context) {}
}

struct VLCScreen: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view.backgroundColor = .black; return view }
    func updateUIView(_ v: UIView, context: Context) {}
}
