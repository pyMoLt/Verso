import Combine
import Foundation

/// Eine Datei eines Modells: Quelle, Ablage, Größe und Prüfsumme.
nonisolated struct ModelFile: Equatable, Sendable {
    let repo: String
    /// Fester Stand des Repos: Eine spätere Änderung dort macht den Download nicht ungültig.
    var revision = "main"
    let remotePath: String
    /// Ablage im Ordner des Modells; Standard ist der Name aus dem Repo.
    let localPath: String
    let bytes: Int64
    let sha256: String

    init(repo: String, revision: String = "main", _ remotePath: String, as localPath: String? = nil, bytes: Int64, sha256: String) {
        self.repo = repo
        self.revision = revision
        self.remotePath = remotePath
        self.localPath = localPath ?? remotePath
        self.bytes = bytes
        self.sha256 = sha256
    }
}

/// Lädt Modelldateien, prüft sie und legt sie erst dann an ihren Platz, wenn alles vollständig ist.
nonisolated enum ModelInstaller {
    enum InstallError: LocalizedError {
        case damaged
        var errorDescription: String? { L("Die Datei ist beschädigt angekommen. Lade sie noch einmal.") }
    }

    /// Holt eine Datei aus einem Repo (austauschbar für Tests).
    typealias Fetch = @Sendable (_ file: ModelFile, _ target: URL, _ session: URLSession) async throws -> Void
    static let huggingFace: Fetch = {
        try await HuggingFaceAccount.download(repo: $0.repo, revision: $0.revision, file: $0.remotePath, to: $1, session: $2)
    }

    /// Eine einzelne Datei nach `target`.
    static func install(_ file: ModelFile, at target: URL, fetch: Fetch = huggingFace, progress: @escaping @Sendable (Double) -> Void) async throws {
        let partial = target.appendingPathExtension("partial")
        try prepare(partial, in: target.deletingLastPathComponent())
        defer { try? FileManager.default.removeItem(at: partial) }
        try await load(file, to: partial, before: 0, total: file.bytes, fetch: fetch, progress: progress)
        try replace(target, with: partial)
    }

    /// Mehrere Dateien in den Ordner `target`. `finish` darf den fertigen Ordner noch umbauen (z. B. übersetzen).
    static func install(_ files: [ModelFile], into target: URL, fetch: Fetch = huggingFace,
                        finish: @Sendable (URL) async throws -> Void = { _ in }, progress: @escaping @Sendable (Double) -> Void) async throws {
        let partial = target.appendingPathExtension("partial")
        try prepare(partial, in: target.deletingLastPathComponent())
        defer { try? FileManager.default.removeItem(at: partial) }
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        let total = files.reduce(0) { $0 + $1.bytes }
        var done: Int64 = 0
        for file in files {
            let place = partial.appendingPathComponent(file.localPath)
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await load(file, to: place, before: done, total: total, fetch: fetch, progress: progress)
            done += file.bytes
        }
        try await finish(partial)
        try Task.checkCancellation()
        try Data("{\"files\":\(files.count)}".utf8).write(to: marker(in: partial), options: .atomic)
        try replace(target, with: partial)
    }

    /// Liegt erst im Ordner, wenn alle Dateien geladen und geprüft sind.
    static func marker(in folder: URL) -> URL { folder.appendingPathComponent("ready.json") }
    static func isComplete(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: marker(in: folder).path) }

    private static func prepare(_ partial: URL, in parent: URL) throws {
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: partial)
    }

    private static func replace(_ target: URL, with partial: URL) throws {
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: partial, to: target)
    }

    private static func load(_ file: ModelFile, to place: URL, before: Int64, total: Int64, fetch: Fetch,
                             progress: @escaping @Sendable (Double) -> Void) async throws {
        let observer = DownloadProgress(before: before, total: total, report: progress)
        let session = URLSession(configuration: .default, delegate: observer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await fetch(file, place, session)
        try Task.checkCancellation()
        guard try FileChecksum.sha256(of: place) == file.sha256 else { throw InstallError.damaged }
    }

    /// Meldet den Fortschritt der laufenden Übertragung, höchstens in Prozentschritten.
    private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let before: Int64, total: Int64
        private let report: @Sendable (Double) -> Void
        private var observation: NSKeyValueObservation?

        init(before: Int64, total: Int64, report: @escaping @Sendable (Double) -> Void) {
            self.before = before
            self.total = max(1, total)
            self.report = report
        }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            let before = before, total = total, report = report
            var last = -1
            observation = task.observe(\.countOfBytesReceived) { task, _ in
                let percent = Int(100 * (before + task.countOfBytesReceived) / total)
                guard percent > last else { return }
                last = percent
                report(min(1, Double(percent) / 100))
            }
        }
    }
}

/// Ein Modell, das sich auf diesen Mac laden und wieder löschen lässt.
nonisolated protocol DownloadableModel: Hashable, Sendable {
    var isInstalled: Bool { get }
    func install(progress: @escaping @Sendable (Double) -> Void) async throws
    /// Gibt den Speicher frei und löscht die Dateien.
    func remove() async
}

/// Lädt, prüft und entfernt Modelle; Zustand für die Modellkarten.
@MainActor
class LocalModelStore<Model: DownloadableModel>: ObservableObject {
    @Published private var states: [Model: LocalModelState] = [:]
    private var tasks: [Model: Task<Void, Never>] = [:]

    func state(_ model: Model) -> LocalModelState { states[model] ?? (model.isInstalled ? .ready : .notInstalled) }

    /// `onReady`: das Modell liegt geprüft auf diesem Mac.
    func install(_ model: Model, onReady: @escaping () -> Void = {}) {
        guard tasks[model] == nil else { return }
        states[model] = .downloading(0)
        tasks[model] = Task { [weak self] in
            do {
                try await model.install { progress in
                    Task { @MainActor in
                        // Ein später Fortschritt darf einen Abbruch nicht überschreiben.
                        if self?.tasks[model] != nil { self?.states[model] = .downloading(progress) }
                    }
                }
                self?.finish(model, nil)
                onReady()
            } catch is CancellationError {
                self?.finish(model, nil)
            } catch {
                self?.finish(model, (error as? URLError)?.code == .cancelled ? nil : .failed(UserFacingError.message(error)))
            }
        }
    }

    private func finish(_ model: Model, _ state: LocalModelState?) {
        tasks[model] = nil
        states[model] = state
    }

    func cancel(_ model: Model) { tasks[model]?.cancel() }

    func remove(_ model: Model) async {
        await model.remove()
        states[model] = nil
        objectWillChange.send()
    }
}

nonisolated enum LocalModelState: Equatable, Sendable {
    case notInstalled
    case downloading(Double)
    case ready
    case failed(String)
}
