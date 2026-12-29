import SwiftUI
import AVFoundation

@main
struct GhiAmApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

final class Recorder: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var files: [URL] = []
    @Published var isRecording = false
    @Published var isPaused = false
    @Published var playing: URL?
    @Published var message: String?
    private(set) var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    override init() {
        super.init()
        reload()
        // Tạm dừng khi có cuộc gọi đến; người dùng bấm Tiếp tục sau đó
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, self.isRecording,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            self.recorder?.pause()
            self.isPaused = true
            self.message = "Ghi âm tạm dừng do bị gián đoạn. Bấm Tiếp tục."
        }
    }

    func reload() {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        files = all.filter { $0.pathExtension == "m4a" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func start() {
        AVAudioSession.sharedInstance().requestRecordPermission { ok in
            DispatchQueue.main.async {
                if ok { self.begin() } else { self.message = "Hãy bật quyền micro trong Cài đặt." }
            }
        }
    }

    private func begin() {
        do {
            player?.stop(); playing = nil
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd HH-mm-ss"
            let url = folder.appendingPathComponent(f.string(from: Date()) + ".m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 22050,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32000
            ]
            let r = try AVAudioRecorder(url: url, settings: settings)
            guard r.record() else { message = "Không bắt đầu ghi được."; return }
            recorder = r
            isRecording = true; isPaused = false; message = nil
        } catch {
            message = "Lỗi ghi âm: \(error.localizedDescription)"
        }
    }

    func togglePause() {
        if isPaused {
            try? AVAudioSession.sharedInstance().setActive(true)
            if recorder?.record() == true { isPaused = false; message = nil }
        } else {
            recorder?.pause(); isPaused = true
        }
    }

    func stop() {
        recorder?.stop(); recorder = nil
        isRecording = false; isPaused = false; message = nil
        reload()
    }

    func play(_ url: URL) {
        if playing == url { player?.stop(); playing = nil; return }
        player = try? AVAudioPlayer(contentsOf: url)
        player?.delegate = self
        playing = player?.play() == true ? url : nil
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { playing = nil }

    func delete(_ offsets: IndexSet) {
        for i in offsets {
            let base = files[i].deletingPathExtension()
            for ext in ["m4a", "txt", "summary.txt"] {
                try? FileManager.default.removeItem(at: base.appendingPathExtension(ext))
            }
        }
        reload()
    }
}

struct Item: Identifiable { let id: URL }

struct ContentView: View {
    @StateObject private var rec = Recorder()
    @State private var selected: Item?
    @State private var showKeys = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(rec.files, id: \.self) { url in
                    HStack {
                        Button { rec.play(url) } label: {
                            Label(url.deletingPathExtension().lastPathComponent,
                                  systemImage: rec.playing == url ? "stop.fill" : "play.fill")
                        }
                        .disabled(rec.isRecording)
                        Spacer()
                        Button { selected = Item(id: url) } label: { Image(systemName: "doc.text") }
                            .disabled(rec.isRecording)
                        ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                    }
                    .buttonStyle(.borderless)
                }
                .onDelete(perform: rec.delete)
            }
            .navigationTitle("Bản ghi")
            .toolbar { Button { showKeys = true } label: { Image(systemName: "key") } }
            .sheet(item: $selected) { DetailView(audio: $0.id) }
            .sheet(isPresented: $showKeys) { KeysView() }
            .safeAreaInset(edge: .bottom) { controls }
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if let m = rec.message { Text(m).font(.footnote) }
            if rec.isRecording {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    let s = Int(rec.recorder?.currentTime ?? 0)
                    Text(String(format: "%02d:%02d", s / 60, s % 60))
                        .font(.largeTitle.monospacedDigit())
                }
                HStack {
                    Button(rec.isPaused ? "Tiếp tục" : "Tạm dừng") { rec.togglePause() }
                        .buttonStyle(.bordered)
                    Button("Dừng và lưu") { rec.stop() }
                        .buttonStyle(.borderedProminent).tint(.red)
                }
            } else {
                Button("Ghi âm mới") { rec.start() }
                    .buttonStyle(.borderedProminent).tint(.red)
            }
        }
        .controlSize(.large)
        .frame(maxWidth: .infinity)
        .padding()
        .background(.bar)
    }
}
