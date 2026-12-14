import AppKit
import CryptoKit

/// Updates from the project's GitHub releases: ask for the latest one, and if it is newer,
/// download its archive, check it, put it in place of this app and start again.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum State: Equatable {
        case idle, checking, latest
        case available(String), installing(String), failed(String)
    }

    @Published var state = State.idle
    /// The assistant is in the middle of something: an update waits for it to finish.
    var isBusy: () -> Bool = { false }
    private var found: (version: String, archive: URL, digest: String?, signature: URL)?

    /// The public half of the release key. Its private half never leaves the maintainer's Mac,
    /// so a release that someone else put on GitHub is not taken.
    private static let releaseKey = "YGcN8+HpM3XjyOp07PTlnXcxsbPOHFvz/syz2KKk5ho="
    private var timer: Timer?

    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    static var isAutomatic: Bool { UserDefaults.standard.object(forKey: "autoUpdate") as? Bool ?? true }

    /// Where the latest release is described. Another address is for testing a release before it is out.
    private var isTestFeed: Bool { ProcessInfo.processInfo.environment["TELLYOU_UPDATE_FEED"] != nil }

    private var feed: URL {
        URL(string: ProcessInfo.processInfo.environment["TELLYOU_UPDATE_FEED"]
            ?? "https://api.github.com/repos/webgromov/tellyou/releases/latest")!
    }

    /// Looks for a new version a little after launch and then four times a day.
    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.background() }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            await background()
        }
    }

    private func background() async {
        guard Self.isAutomatic, state != .checking else { return }
        if case .installing = state { return }
        await check()
        guard case .available = state else { return }
        // Never in the middle of a talk or a task: wait for a quiet moment.
        while isBusy() { try? await Task.sleep(nanoseconds: 30_000_000_000) }
        guard Self.isAutomatic else { return }
        await install()
    }

    func check() async {
        state = .checking
        do {
            var request = URLRequest(url: feed)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            // No release published yet is not an error: there is simply nothing newer.
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let release = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = release["tag_name"] as? String else {
                state = .latest
                return
            }
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            let assets = release["assets"] as? [[String: Any]] ?? []
            guard Self.isNewer(version, than: Self.current),
                  let asset = assets.first(where: { $0["name"] as? String == "tellyou.zip" }),
                  let link = asset["browser_download_url"] as? String, let archive = URL(string: link),
                  let signed = assets.first(where: { $0["name"] as? String == "tellyou.zip.sig" })?["browser_download_url"] as? String,
                  let signature = URL(string: signed) else {
                state = .latest
                return
            }
            found = (version, archive, asset["digest"] as? String, signature)
            state = .available(version)
            log("update: \(version) is out, this is \(Self.current)")
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func install() async {
        guard let found else { return }
        state = .installing(found.version)
        do {
            // The archive comes from GitHub over https and from nowhere else, unless a test feed is set.
            let isFromGitHub = [found.archive, found.signature].allSatisfy { $0.scheme == "https" && $0.host == "github.com" }
            guard isTestFeed || isFromGitHub else {
                throw problem(t("the download is not a valid tellyou"))
            }
            let (file, _) = try await URLSession.shared.download(from: found.archive)
            let data = try Data(contentsOf: file)
            // GitHub states the archive's SHA-256 next to it: what came must be what was published.
            // No checksum, no update.
            let own = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard let digest = found.digest, digest == "sha256:" + own else {
                throw problem(t("the download does not match the release"))
            }
            // Signed by the release key, or it is not ours.
            let (written, _) = try await URLSession.shared.data(from: found.signature)
            guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: Self.releaseKey) ?? Data()),
                  let signature = Data(base64Encoded: String(decoding: written, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
                  key.isValidSignature(signature, for: data) else {
                throw problem(t("the download is not signed by the release key"))
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tellyou-update-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard run("/usr/bin/ditto", ["-x", "-k", file.path, folder.path]) else { throw problem(t("the archive could not be opened")) }
            let fresh = folder.appendingPathComponent("tellyou.app")
            // It has to be this app, newer, and whole.
            guard let bundle = Bundle(url: fresh), bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
                  let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  Self.isNewer(version, than: Self.current),
                  run("/usr/bin/codesign", ["--verify", "--deep", "--strict", fresh.path]) else {
                throw problem(t("the download is not a valid tellyou"))
            }
            _ = try FileManager.default.replaceItemAt(Bundle.main.bundleURL, withItemAt: fresh)
            log("update: \(version) is in place, starting it")
            relaunchApp()
        } catch {
            log("update failed: \(error.localizedDescription)")
            state = .failed(error.localizedDescription)
        }
    }

    private func problem(_ text: String) -> NSError {
        NSError(domain: "tellyou", code: 40, userInfo: [NSLocalizedDescriptionKey: text])
    }

    private func run(_ tool: String, _ arguments: [String]) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return false }
        task.waitUntilExit()
        return task.terminationStatus == 0
    }

    /// "1.10.0" is newer than "1.9.2": compared number by number.
    static func isNewer(_ one: String, than other: String) -> Bool {
        let a = one.split(separator: ".").map { Int($0) ?? 0 }
        let b = other.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(a.count, b.count) {
            let (x, y) = (index < a.count ? a[index] : 0, index < b.count ? b[index] : 0)
            if x != y { return x > y }
        }
        return false
    }
}
