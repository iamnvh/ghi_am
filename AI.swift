import SwiftUI
import Security

// Lưu khóa API trong Keychain
enum Keys {
    static func get(_ name: String) -> String {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrAccount as String: name, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
    static func set(_ name: String, _ value: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: name]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = Data(value.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

struct AppError: LocalizedError {
    let errorDescription: String?
    init(_ m: String) { errorDescription = m }
}

enum AI {
    static func send(_ req: URLRequest) async throws -> [String: Any] {
        let (data, res) = try await URLSession.shared.data(for: req)
        let code = (res as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppError("Máy chủ trả lỗi \(code): " + String(decoding: data.prefix(300), as: UTF8.self))
        }
        return json
    }

    static func transcribe(_ audio: URL) async throws -> String {
        let boundary = UUID().uuidString
        var req = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue(Keys.get("eleven"), forHTTPHeaderField: "xi-api-key")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func add(_ s: String) { body.append(Data(s.utf8)) }
        for (k, v) in ["model_id": "scribe_v2", "language_code": "vie", "diarize": "true", "tag_audio_events": "false"] {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n")
        }
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n")
        body.append(try Data(contentsOf: audio))
        add("\r\n--\(boundary)--\r\n")
        req.httpBody = body
        let json = try await send(req)

        var result = "", speaker = "", names: [String] = []
        for w in json["words"] as? [[String: Any]] ?? [] {
            let text = w["text"] as? String ?? ""
            let id = w["speaker_id"] as? String ?? speaker
            if id != speaker {
                speaker = id
                if !names.contains(id) { names.append(id) }
                result += "\n\nNgười \(names.firstIndex(of: id)! + 1): "
            }
            result += text
        }
        let clean = result.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { throw AppError("Không nhận được lời nói nào.") }
        return clean
    }

    static func summarize(_ transcript: String) async throws -> String {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue(Keys.get("anthropic"), forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        let prompt = "Tóm tắt bản chép lời dưới đây bằng tiếng Việt, văn bản thuần, gồm: Ý chính, Quyết định, Việc cần làm (ai, hạn nào). Chỉ dùng thông tin có trong bản chép; mục nào không có thì ghi Không có.\n\n" + transcript
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": "claude-haiku-5-5", "max_tokens": 4000,
            "messages": [["role": "user", "content": prompt]]
        ])
        let json = try await send(req)
        let text = (json["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
        if text.isEmpty { throw AppError("Không nhận được bản tóm tắt.") }
        return text
    }
}

struct DetailView: View {
    let audio: URL
    @State private var transcript = ""
    @State private var summary = ""
    @State private var busy = false
    @State private var error: String?
    private var textURL: URL { audio.deletingPathExtension().appendingPathExtension("txt") }
    private var sumURL: URL { audio.deletingPathExtension().appendingPathExtension("summary.txt") }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if busy { ProgressView("Đang xử lý, hãy giữ app mở...") }
                    if let error { Text(error).foregroundColor(.red) }
                    if transcript.isEmpty {
                        Button("Chép lời") {
                            run { transcript = try await AI.transcribe(audio); try transcript.write(to: textURL, atomically: true, encoding: .utf8) }
                        }.buttonStyle(.borderedProminent)
                    } else {
                        Button(summary.isEmpty ? "Tóm tắt" : "Tóm tắt lại") {
                            run { summary = try await AI.summarize(transcript); try summary.write(to: sumURL, atomically: true, encoding: .utf8) }
                        }.buttonStyle(.borderedProminent)
                        if !summary.isEmpty { Text("Tóm tắt").font(.headline); Text(summary) }
                        Text("Chép lời").font(.headline)
                        Text(transcript)
                        ShareLink("Chia sẻ văn bản", item: summary + "\n\n" + transcript)
                    }
                }
                .textSelection(.enabled)
                .disabled(busy)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("Nội dung")
        }
        .onAppear {
            transcript = (try? String(contentsOf: textURL, encoding: .utf8)) ?? ""
            summary = (try? String(contentsOf: sumURL, encoding: .utf8)) ?? ""
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true; error = nil
        Task { @MainActor in
            do { try await work() } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

struct KeysView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var eleven = Keys.get("eleven")
    @State private var anthropic = Keys.get("anthropic")

    var body: some View {
        NavigationStack {
            Form {
                Section("ElevenLabs (chép lời)") { SecureField("Khóa API", text: $eleven) }
                Section("Anthropic (tóm tắt)") { SecureField("Khóa API", text: $anthropic) }
                Button("Lưu") { Keys.set("eleven", eleven); Keys.set("anthropic", anthropic); dismiss() }
            }
            .navigationTitle("Khóa API")
        }
    }
}
