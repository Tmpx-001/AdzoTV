import AVKit
import SwiftUI
import VLCKitSPM

/// Deux moteurs : celui d'Apple quand le format le permet (AirPlay, image dans l'image),
/// VLC pour le reste (MKV, AVI, TS) et pour Chromecast.
@MainActor final class PlayerModel: NSObject, ObservableObject, VLCMediaPlayerDelegate, VLCRendererDiscovererDelegate {
    enum Engine { case apple, vlc, dlna(DLNADevice) }

    let item: Item
    @Published var engine: Engine
    @Published var error: String?
    @Published var playing = true
    @Published var buffering = true
    @Published var position: Double = 0
    @Published var elapsed = ""
    @Published var remaining = ""
    @Published var chromecasts: [VLCRendererItem] = []
    @Published var castName: String?

    let apple = AVPlayer()
    let vlc = VLCMediaPlayer()
    let screen = UIView()
    var scrubbing = false
    private var observers: [NSKeyValueObservation] = []
    private var discoverer: VLCRendererDiscoverer?

    init(item: Item) {
        self.item = item
        let playable = ["mp4", "m4v", "mov", "m3u8"]
        engine = item.hls != nil || playable.contains(item.url?.pathExtension.lowercased() ?? "") ? .apple : .vlc
        super.init()
        vlc.delegate = self
        vlc.drawable = screen
    }

    func start() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        UIApplication.shared.isIdleTimerDisabled = true
        if case .apple = engine { startApple() } else { startVLC(on: nil) }
    }

    private func startApple() {
        guard let url = item.hls ?? item.url else { return }
        engine = .apple
        let i = AVPlayerItem(url: url)
        observers = [i.observe(\.status) { [weak self] i, _ in
            guard i.status == .failed else { return }
            Task { @MainActor in self?.appleFailed() }
        }]
        apple.replaceCurrentItem(with: i)
        apple.play()
    }

    /// Format refusé par le lecteur d'Apple : on passe à VLC
    private func appleFailed() {
        if case .apple = engine { startVLC(on: nil) }
    }

    private func startVLC(on renderer: VLCRendererItem?) {
        guard let url = item.url ?? item.hls else { error = "Adresse de la vidéo invalide"; return }
        stopLocal()
        engine = .vlc; error = nil; buffering = true
        castName = renderer?.name
        let m = VLCMedia(url: url)
        m.addOption(":http-user-agent=\(Network.userAgent)")
        m.addOption(":network-caching=1500")
        vlc.media = m
        vlc.setRendererItem(renderer)
        vlc.play()
    }

    private func stopLocal() {
        observers = []
        apple.pause(); apple.replaceCurrentItem(with: nil)
        if vlc.media != nil { vlc.stop() }
    }

    func close() {
        if case .dlna(let d) = engine { Task { try? await d.stop() } }
        discoverer?.stop(); discoverer = nil
        vlc.delegate = nil
        stopLocal()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: Diffusion

    func cast(to d: DLNADevice) {
        stopLocal()   // beaucoup d'abonnements n'autorisent qu'une seule lecture à la fois
        engine = .dlna(d); castName = d.name; error = nil; playing = true
        Task {
            do { try await d.play(item) } catch { self.error = error.localizedDescription }
        }
    }
    func cast(to r: VLCRendererItem) { startVLC(on: r) }
    func backToPhone() {
        if case .dlna(let d) = engine { Task { try? await d.stop() } }
        castName = nil; error = nil; playing = true
        stopLocal()
        let ext = item.url?.pathExtension.lowercased() ?? ""
        if item.hls != nil || ["mp4", "m4v", "mov"].contains(ext) { startApple() } else { startVLC(on: nil) }
    }

    func findChromecasts() {
        guard discoverer == nil, let d = VLCRendererDiscoverer.list()?.first else { return }
        discoverer = VLCRendererDiscoverer(name: d.name)
        discoverer?.delegate = self
        _ = discoverer?.start()
    }
    nonisolated func rendererDiscovererItemAdded(_ d: VLCRendererDiscoverer, item: VLCRendererItem) {
        Task { @MainActor in if !self.chromecasts.contains(item) { self.chromecasts.append(item) } }
    }
    nonisolated func rendererDiscovererItemDeleted(_ d: VLCRendererDiscoverer, item: VLCRendererItem) {
        Task { @MainActor in self.chromecasts.removeAll { $0 == item } }
    }

    // MARK: Commandes (VLC et télé)

    func toggle() {
        playing.toggle()
        let play = playing
        switch engine {
        case .dlna(let d): Task { do { if play { try await d.resume() } else { try await d.pause() } } catch { self.error = error.localizedDescription } }
        case .vlc: play ? vlc.play() : vlc.pause()
        case .apple: play ? apple.play() : apple.pause()
        }
    }
    func jump(_ s: Int32) { s > 0 ? vlc.jumpForward(s) : vlc.jumpBackward(-s) }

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

    private let xtream: Xtream?

    init(item: Item, xtream: Xtream?) {
        self.xtream = xtream
        _model = StateObject(wrappedValue: PlayerModel(item: item))
    }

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
                case .dlna: Image(systemName: "tv").font(.system(size: 72)).foregroundStyle(Color.accentTV)
                }
                if let e = model.error { Text(e).multilineTextAlignment(.center).padding().background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 10)).padding() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if model.item.isLive, xtream != nil { NowNext(item: model.item, xtream: xtream) }
            if let n = model.castName {
                HStack { Text("Sur \(n)"); Button("Revenir sur l'iPhone") { model.backToPhone() } }.font(.subheadline).padding(.vertical, 6)
            }
            controls
        }
        .foregroundStyle(.white).background(Color.black.ignoresSafeArea())
        .onAppear { model.start() }
        .onDisappear { model.close() }
        .sheet(isPresented: $casting) { CastSheet(model: model).presentationDetents([.medium, .large]) }
    }

    @ViewBuilder private var controls: some View {
        switch model.engine {
        case .apple: EmptyView()   // le lecteur d'Apple a ses propres commandes
        case .dlna: playButton.padding()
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
                    if !model.item.isLive { Button { model.jump(-10) } label: { Image(systemName: "gobackward.10").frame(width: 44, height: 44) }.accessibilityLabel("Reculer de 10 secondes") }
                    playButton
                    if !model.item.isLive { Button { model.jump(30) } label: { Image(systemName: "goforward.30").frame(width: 44, height: 44) }.accessibilityLabel("Avancer de 30 secondes") }
                    tracks("captions.bubble", "Sous-titres", model.vlc.videoSubTitlesNames, model.vlc.videoSubTitlesIndexes) { model.vlc.currentVideoSubTitleIndex = $0 }
                }.font(.title2)
            }.padding(.horizontal).padding(.bottom, 6)
        }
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
                SwiftUI.Section("Télés sur ton Wi-Fi") {
                    ForEach(devices) { d in Button { model.cast(to: d); dismiss() } label: { Label(d.name, systemImage: "tv") } }
                    if scanning { HStack { ProgressView(); Text("Recherche…") } }
                    else {
                        if devices.isEmpty { Text("Aucune télé trouvée. Allume-la et vérifie qu'elle est sur le même Wi-Fi.").foregroundStyle(.secondary) }
                        Button("Chercher à nouveau") { Task { await scan() } }
                    }
                }
                if !model.chromecasts.isEmpty {
                    SwiftUI.Section("Chromecast") {
                        ForEach(model.chromecasts, id: \.self) { r in Button { model.cast(to: r); dismiss() } label: { Label(r.name, systemImage: "tv.badge.wifi") } }
                    }
                }
                if case .apple = model.engine {
                    SwiftUI.Section("AirPlay") { HStack { Text("Choisir une télé AirPlay"); Spacer(); AirPlayButton().frame(width: 44, height: 44) } }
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
