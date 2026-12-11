import CryptoKit
import Foundation
import UIKit

/// The onboard cleanup models (GGUF files for llama.cpp). Values from flowdictate-evals docs/llm-integration.md.
///
/// Split-brain by design (2026-12-11): the fine-tuned Qwen3-4B (ft4, held-out 88.1% match-only vs 85.1% same-guard
/// stock) is the in-app model on Metal; keyboard sessions always run the stock Qwen2.5 1.5B on the CPU (iOS bans
/// GPU work in the background and the 4B is too big/slow for that path). The ft4 file is Stephen's own fine-tune,
/// so it has no public download URL: it arrives by Files import or a URL he pastes himself.
enum LLMModel: String, CaseIterable, Identifiable {
    case qwen4ft = "qwen3-4b-flowft4-q4_k_m"
    case qwen4stock = "qwen3-4b-q4_k_m"
    case qwen15 = "qwen2.5-1.5b-instruct-q4_k_m"
    case qwen05 = "qwen2.5-0.5b-instruct-q4_k_m"

    var id: String { rawValue }
    static let defaultModel = LLMModel.qwen15
    /// The model keyboard (background, CPU-only) sessions always use, whatever is selected for in-app cleanup.
    static let keyboardModel = LLMModel.qwen15

    var fileName: String { rawValue + ".gguf" }
    var title: String {
        switch self {
        case .qwen4ft: return "Qwen3 4B fine-tuned (best, in-app)"
        case .qwen4stock: return "Qwen3 4B stock (in-app)"
        case .qwen15: return "Qwen2.5 1.5B (keyboard + fallback)"
        case .qwen05: return "Qwen2.5 0.5B (fast, weaker)"
        }
    }
    var detail: String {
        switch self {
        case .qwen4ft: return "Stephen's ft4 fine-tune. Best cleanup quality; runs on the GPU while the app is open. Import the .gguf from Files or paste a download URL."
        case .qwen4stock: return "Stock Qwen3-4B, for comparing against the fine-tune in the Test Lab. GPU while the app is open."
        case .qwen15: return "Always used for keyboard dictation (CPU, background) and as the fallback when a 4B model is missing."
        case .qwen05: return "Smallest and fastest, noticeably weaker cleanup."
        }
    }
    /// 4B models only run in the foreground on Metal; background/keyboard cleanup falls back to the 1.5B.
    var foregroundOnly: Bool { self == .qwen4ft || self == .qwen4stock }
    /// Public download URL, or nil when the file must be imported / fetched from a user-pasted URL (ft4).
    var url: URL? {
        switch self {
        case .qwen4ft: return nil
        case .qwen4stock: return URL(string: "https://huggingface.co/unsloth/Qwen3-4B-GGUF/resolve/main/Qwen3-4B-Q4_K_M.gguf")!
        case .qwen15: return URL(string: "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf")!
        case .qwen05: return URL(string: "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf")!
        }
    }
    var bytes: Int64 {
        switch self {
        case .qwen4ft: return 2_497_279_008
        case .qwen4stock: return 2_497_281_312
        case .qwen15: return 1_117_320_736
        case .qwen05: return 491_400_032
        }
    }
    var sha256: String {
        switch self {
        case .qwen4ft: return "ebfb1d0d75d2eb05f45bd84a044982b65d7f905d62ae8faae4d70e19abdfca81"
        case .qwen4stock: return "f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a"
        case .qwen15: return "6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e"
        case .qwen05: return "74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db"
        }
    }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    /// The model chosen in Settings for in-app cleanup.
    static var selected: LLMModel { LLMModel(rawValue: Prefs.string(Prefs.llmModel, default: defaultModel.rawValue)) ?? defaultModel }

    /// A download URL the user pasted for this model (ft4), remembered across launches.
    var customURL: String? {
        get { UserDefaults.standard.string(forKey: "modelCustomURL." + rawValue) }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "modelCustomURL." + rawValue) }
    }
}

/// Where model files live: the app container's Application Support/Models, excluded from iCloud/iTunes backup.
/// Deliberately NOT the App Group container: the keyboard extension never loads Qwen (memory limit), so there is
/// no reason to put multi-GB files in the shared container.
enum ModelFiles {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("Models", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    static func url(for model: LLMModel) -> URL { directory.appendingPathComponent(model.fileName) }
    static func markerURL(for model: LLMModel) -> URL { directory.appendingPathComponent(model.fileName + ".sha256") }
    static func resumeDataURL(for model: LLMModel) -> URL { directory.appendingPathComponent(model.fileName + ".resume") }

    /// The verified model file, or nil if it is missing or not verified yet. Cheap (no hashing): verification writes a
    /// marker with the checksum once.
    static func readyURL(for model: LLMModel) -> URL? {
        let file = url(for: model)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              (attrs[.size] as? NSNumber)?.int64Value == model.bytes,
              let marker = try? String(contentsOf: markerURL(for: model), encoding: .utf8),
              marker.trimmingCharacters(in: .whitespacesAndNewlines) == model.sha256 else { return nil }
        return file
    }

    /// SHA-256 of a file, hashed in 8 MB chunks (constant memory).
    static func sha256(of url: URL, progress: ((Double) -> Void)? = nil) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let total = Double((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 1)
        var hasher = SHA256()
        var done = 0.0
        while true {
            let chunk = try autoreleasepool { try handle.read(upToCount: 8 << 20) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            done += Double(chunk.count)
            progress?(min(1, done / max(total, 1)))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Verifies a downloaded or imported file and moves it into place. Throws with a readable message.
    static func install(_ source: URL, as model: LLMModel, progress: ((Double) -> Void)? = nil) throws {
        let size = (try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size == model.bytes else {
            throw ModelError.message("Wrong size: " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file) + ", expected " + model.sizeText + ".")
        }
        let hash = try sha256(of: source, progress: progress)
        guard hash == model.sha256 else { throw ModelError.message("Checksum mismatch (file damaged or a different model).") }
        let dest = url(for: model)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: source, to: dest)
        try model.sha256.write(to: markerURL(for: model), atomically: true, encoding: .utf8)
    }

    static func delete(_ model: LLMModel) {
        for u in [url(for: model), markerURL(for: model), resumeDataURL(for: model)] { try? FileManager.default.removeItem(at: u) }
    }
}

enum ModelError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
}

/// Downloads the onboard model: resumable (resume data is kept across pauses, failures and app restarts), Wi-Fi only
/// unless cellular is allowed, verified with SHA-256 before use. Also imports a .gguf picked in Files.
@MainActor
final class ModelDownloader: NSObject, ObservableObject {
    static let shared = ModelDownloader()

    enum State: Equatable {
        case missing
        case paused(received: Int64)
        case downloading(fraction: Double, received: Int64)
        case verifying(fraction: Double)
        case ready
        case failed(String)
    }

    @Published private(set) var states: [LLMModel: State] = [:]
    private var tasks: [LLMModel: URLSessionDownloadTask] = [:]
    private var sessions: [LLMModel: URLSession] = [:]
    private var backgroundTasks: [LLMModel: UIBackgroundTaskIdentifier] = [:]

    override private init() {
        super.init()
        refresh()
    }

    func state(_ model: LLMModel) -> State { states[model] ?? .missing }

    func refresh() {
        for m in LLMModel.allCases where tasks[m] == nil {
            let current = states[m] ?? .missing
            if case .verifying = current { continue }
            if ModelFiles.readyURL(for: m) != nil {
                states[m] = .ready
            } else if let data = try? Data(contentsOf: ModelFiles.resumeDataURL(for: m)), !data.isEmpty {
                if case .failed = current { continue }
                states[m] = .paused(received: 0)
            } else if case .failed = current {
                continue
            } else {
                states[m] = .missing
            }
        }
    }

    var isBusy: Bool { states.values.contains { if case .downloading = $0 { return true }; if case .verifying = $0 { return true }; return false } }

    /// Starts (or resumes) a download. `customURL` is a user-pasted URL for models with no public one (ft4);
    /// it is remembered, and changing it discards any resume data from the old URL.
    func start(_ model: LLMModel, allowCellular: Bool, customURL: String? = nil) {
        guard tasks[model] == nil else { return }
        if ModelFiles.readyURL(for: model) != nil { states[model] = .ready; return }
        if let customURL {
            let trimmed = customURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != model.customURL {
                try? FileManager.default.removeItem(at: ModelFiles.resumeDataURL(for: model))
                model.customURL = trimmed
            }
        }
        guard let downloadURL = model.customURL.flatMap(URL.init(string:)) ?? model.url else {
            states[model] = .failed("No download URL for this model yet. Paste one, or import the .gguf from Files.")
            return
        }
        let config = URLSessionConfiguration.default
        config.allowsCellularAccess = allowCellular
        config.allowsExpensiveNetworkAccess = allowCellular
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 3600
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        sessions[model] = session
        let task: URLSessionDownloadTask
        let resumeURL = ModelFiles.resumeDataURL(for: model)
        if let data = try? Data(contentsOf: resumeURL), !data.isEmpty {
            task = session.downloadTask(withResumeData: data)
        } else {
            task = session.downloadTask(with: downloadURL)
        }
        try? FileManager.default.removeItem(at: resumeURL)
        task.taskDescription = model.rawValue
        tasks[model] = task
        states[model] = .downloading(fraction: 0, received: 0)
        // A short trip to another app shouldn't kill the download; resume data covers longer ones.
        let bg = UIApplication.shared.beginBackgroundTask(withName: "ModelDownload") { [weak self] in
            Task { @MainActor in self?.pause(model) }
        }
        backgroundTasks[model] = bg
        task.resume()
    }

    func pause(_ model: LLMModel) {
        guard let task = tasks[model] else { return }
        task.cancel { data in
            if let data { try? data.write(to: ModelFiles.resumeDataURL(for: model)) }
        }
    }

    func delete(_ model: LLMModel) {
        tasks[model]?.cancel()
        tasks[model] = nil
        ModelFiles.delete(model)
        states[model] = .missing
        Task { await LlamaRunner.shared.unload() }
    }

    /// Imports a .gguf chosen in Files: picks the catalog model by size, then verifies it.
    func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard let model = LLMModel.allCases.first(where: { $0.bytes == size }) else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            states[LLMModel.selected] = .failed("That file isn't one of the supported models (size " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file) + ").")
            return
        }
        let temp = ModelFiles.directory.appendingPathComponent(model.fileName + ".import")
        try? FileManager.default.removeItem(at: temp)
        do {
            try FileManager.default.copyItem(at: url, to: temp)
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            states[model] = .failed("Couldn't copy the file: " + error.localizedDescription)
            return
        }
        if scoped { url.stopAccessingSecurityScopedResource() }
        verifyAndInstall(temp, as: model, selectOnSuccess: true)
    }

    private func verifyAndInstall(_ file: URL, as model: LLMModel, selectOnSuccess: Bool = false) {
        states[model] = .verifying(fraction: 0)
        Task.detached(priority: .utility) {
            do {
                var last = 0.0
                try ModelFiles.install(file, as: model) { f in
                    if f - last > 0.02 || f >= 1 {
                        last = f
                        Task { @MainActor in ModelDownloader.shared.states[model] = .verifying(fraction: f) }
                    }
                }
                await MainActor.run {
                    ModelDownloader.shared.states[model] = .ready
                    // An imported model becomes the in-app selection right away (importing the ft4 is a deliberate act).
                    if selectOnSuccess { UserDefaults.standard.set(model.rawValue, forKey: Prefs.llmModel) }
                }
            } catch {
                try? FileManager.default.removeItem(at: file)
                let message = error.localizedDescription
                await MainActor.run { ModelDownloader.shared.states[model] = .failed(message) }
            }
        }
    }

    fileprivate func finished(_ model: LLMModel, file: URL?, error: String?, resumeData: Data?) {
        guard tasks[model] != nil else { return }  // deleted meanwhile
        tasks[model] = nil
        sessions[model]?.finishTasksAndInvalidate()
        sessions[model] = nil
        if let bg = backgroundTasks.removeValue(forKey: model) { UIApplication.shared.endBackgroundTask(bg) }
        if let resumeData { try? resumeData.write(to: ModelFiles.resumeDataURL(for: model)) }
        if let file {
            verifyAndInstall(file, as: model)
        } else if let error {
            let hasResume = FileManager.default.fileExists(atPath: ModelFiles.resumeDataURL(for: model).path)
            if error == "cancelled" {
                states[model] = .paused(received: 0)
            } else {
                states[model] = .failed(hasResume ? error + " Tap Resume to continue where it stopped." : error)
            }
        }
    }

    fileprivate func progress(_ model: LLMModel, received: Int64, expected: Int64) {
        guard tasks[model] != nil else { return }
        let total = expected > 0 ? expected : model.bytes
        states[model] = .downloading(fraction: Double(received) / Double(max(total, 1)), received: received)
    }
}

extension ModelDownloader: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let model = downloadTask.taskDescription.flatMap(LLMModel.init(rawValue:)) else { return }
        // Throttle UI updates to about one per MB.
        if totalBytesWritten >> 20 == (totalBytesWritten - bytesWritten) >> 20 && totalBytesWritten != totalBytesExpectedToWrite { return }
        Task { @MainActor in ModelDownloader.shared.progress(model, received: totalBytesWritten, expected: totalBytesExpectedToWrite) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let model = downloadTask.taskDescription.flatMap(LLMModel.init(rawValue:)) else { return }
        // The temporary file is deleted when this returns: move it now.
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let dest = ModelFiles.directory.appendingPathComponent(model.fileName + ".download")
        try? FileManager.default.removeItem(at: dest)
        if status >= 400 {
            Task { @MainActor in ModelDownloader.shared.finished(model, file: nil, error: "Download failed (HTTP " + String(status) + ").", resumeData: nil) }
            return
        }
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            Task { @MainActor in ModelDownloader.shared.finished(model, file: dest, error: nil, resumeData: nil) }
        } catch {
            let message = error.localizedDescription
            Task { @MainActor in ModelDownloader.shared.finished(model, file: nil, error: message, resumeData: nil) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let model = task.taskDescription.flatMap(LLMModel.init(rawValue:)) else { return }
        let ns = error as NSError
        let resume = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let message = ns.code == NSURLErrorCancelled ? "cancelled" : error.localizedDescription
        Task { @MainActor in ModelDownloader.shared.finished(model, file: nil, error: message, resumeData: resume) }
    }
}
