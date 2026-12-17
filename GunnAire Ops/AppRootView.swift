import SwiftUI
import AuthenticationServices
import AVKit
import AVFoundation
import os

enum GunnAireAccessibilityMotionPolicy {
    static let uiTestReduceMotionArgument = "-uiTestReduceMotion"

    static func reduceMotionEnabled(
        systemValue: Bool,
        processArguments: [String]
    ) -> Bool {
        #if DEBUG
        systemValue || processArguments.contains(uiTestReduceMotionArgument)
        #else
        systemValue
        #endif
    }

    static func shouldPlaySplashVideo(
        enabled: Bool,
        hasVideo: Bool,
        reduceMotion: Bool
    ) -> Bool {
        enabled && hasVideo && !reduceMotion
    }

    static func easeInOut(duration: TimeInterval, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: duration)
    }

    static func standardAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .default
    }
}

enum GunnAireAccessibilityTextSizePolicy {
    static let uiTestMaximumDynamicTypeArgument = "-uiTestMaximumDynamicType"

    static func forcedDynamicTypeSize(
        processArguments: [String]
    ) -> DynamicTypeSize? {
        #if DEBUG
        processArguments.contains(uiTestMaximumDynamicTypeArgument) ? .accessibility5 : nil
        #else
        nil
        #endif
    }
}

@MainActor
enum AppRootAuthenticationPolicy {
    /// An Apple credential may remain stored after Google becomes the selected
    /// business login. Revoking that old credential must not close Google.
    static func shouldEndBusinessSessionAfterAppleRevocation(
        selectedProvider: BusinessLoginProvider?,
        appleBusinessSessionAvailable: Bool,
        googleBusinessSessionAvailable: Bool
    ) -> Bool {
        BusinessLoginSelection.resolvedProvider(
            selected: selectedProvider,
            appleBusinessSessionAvailable: appleBusinessSessionAvailable,
            googleBusinessSessionAvailable: googleBusinessSessionAvailable
        ) != .google
    }
}

private struct GunnAireAccessibilityTextSizeModifier: ViewModifier {
    let forcedSize: DynamicTypeSize?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let forcedSize {
            content.dynamicTypeSize(forcedSize)
        } else {
            content
        }
    }
}

extension EnvironmentValues {
    var gunnaireReduceMotion: Bool {
        GunnAireAccessibilityMotionPolicy.reduceMotionEnabled(
            systemValue: accessibilityReduceMotion,
            processArguments: ProcessInfo.processInfo.arguments
        )
    }
}

struct AppRootView: View {
    @Environment(\.gunnaireReduceMotion) private var reduceMotion
    @AppStorage("hasAuthenticatedUser") private var hasAuthenticatedUser = false
    @AppStorage("enableSplashVideo") private var enableSplashVideo = true
    @State private var showingSplash = true
    @State private var authenticationRestored = false
    @State private var splashURL: URL?

    var body: some View {
        Group {
            if showingSplash && !authenticationRestored && GunnAireAccessibilityMotionPolicy.shouldPlaySplashVideo(
                enabled: enableSplashVideo,
                hasVideo: splashURL != nil,
                reduceMotion: reduceMotion
            ), let splashURL {
                VideoSplashView(url: splashURL) {
                    showingSplash = false
                }
            } else if !authenticationRestored {
                ProgressView("Opening GunnAire Ops")
            } else {
                if hasAuthenticatedUser {
                    if GunnAireCloudKit.usesTestDatabase && !ProcessInfo.processInfo.arguments.contains("-uiTestWorkspaceProofMismatch") {
                        ContentView()
                    } else {
                        CompanyWorkspaceHost(hasAuthenticatedUser: $hasAuthenticatedUser)
                    }
                } else {
                    LoginView(hasAuthenticatedUser: $hasAuthenticatedUser)
                }
            }
        }
        .modifier(
            GunnAireAccessibilityTextSizeModifier(
                forcedSize: GunnAireAccessibilityTextSizePolicy.forcedDynamicTypeSize(
                    processArguments: ProcessInfo.processInfo.arguments
                )
            )
        )
        .onAppear {
            applyUITestAuthenticationIfRequested()
        }
        .onChange(of: reduceMotion) { _, isReduced in
            if isReduced {
                showingSplash = false
            }
        }
        .task {
            await validatePersistedAuthenticationIfNeeded()
        }
        .task {
            let resolved = await Task.detached(priority: .utility) {
                SplashVideoLocator.resolveURL()
            }.value
            splashURL = resolved
            if resolved == nil { showingSplash = false }
        }
        .onChange(of: hasAuthenticatedUser) { _, isAuthenticated in
            if !isAuthenticated {
                DailyReminderController.shared.disable()
                StaffReplicaReceiveController.shared.stopRecovery()
                CompanyWorkspaceAccessController.shared.invalidate()
                BusinessLoginSelection.clear()
            }
        }
        .onContinueUserActivity(FieldPaymentHandoff.activityType) { activity in
            // Capture the minimal, expiring route even when the receiving
            // iPhone is signed out. The authenticated workspace consumes it
            // after business-account authorization and applies its role and
            // assignment checks before showing the invoice.
            FieldPaymentHandoff.storeContinuationRoute(from: activity)
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: ASAuthorizationAppleIDProvider.credentialRevokedNotification
            )
        ) { _ in
            guard AppleAuthManager.shared.isAuthenticated else { return }
            let shouldEndBusinessSession = AppRootAuthenticationPolicy
                .shouldEndBusinessSessionAfterAppleRevocation(
                    selectedProvider: BusinessLoginSelection.selected,
                    appleBusinessSessionAvailable: AppleAuthManager.shared.isAuthenticated &&
                        AppleAuthManager.shared.workspaceSessionProof != nil,
                    googleBusinessSessionAvailable: GoogleAuthManager.shared.isAuthenticated &&
                        GoogleAuthManager.shared.workspaceSessionProof != nil
                )
            AppleAuthManager.shared.signOut()
            if shouldEndBusinessSession {
                FieldPaymentHandoff.shared.end()
                hasAuthenticatedUser = false
            }
        }
    }

    @MainActor
    private func validatePersistedAuthenticationIfNeeded() async {
        defer { authenticationRestored = true }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-uiTestAuthenticatedAdmin") ||
            arguments.contains("-uiTestAuthenticatedAccounting") ||
            arguments.contains("-uiTestAuthenticatedTechnician") ||
            arguments.contains("-uiTestAuthenticatedStandard") ||
            arguments.contains("-appStoreScreenshotFixtures") {
            return
        }
        #endif
        async let appleRestored: Void = AppleAuthManager.shared.restoreStoredSession()
        async let googleRestored: Void = GoogleAuthManager.shared.restoreStoredSession()
        _ = await (appleRestored, googleRestored)
        guard hasAuthenticatedUser else { return }
        let provider = BusinessLoginSelection.resolvedProvider(
            selected: BusinessLoginSelection.selected,
            appleBusinessSessionAvailable: AppleAuthManager.shared.isAuthenticated &&
                AppleAuthManager.shared.workspaceSessionProof != nil,
            googleBusinessSessionAvailable: GoogleAuthManager.shared.isAuthenticated &&
                GoogleAuthManager.shared.workspaceSessionProof != nil
        )
        switch provider {
        case .apple:
            if !(await AppleAuthManager.shared.validateCredentialState()) {
                FieldPaymentHandoff.shared.end()
                hasAuthenticatedUser = false
            } else if BusinessLoginSelection.selected == nil {
                BusinessLoginSelection.choose(.apple)
            }
        case .google:
            if BusinessLoginSelection.selected == nil {
                BusinessLoginSelection.choose(.google)
            }
        case nil:
            FieldPaymentHandoff.shared.end()
            hasAuthenticatedUser = false
        }
    }

    /// UI tests need to reach role-specific iPad workspaces without obtaining
    /// a real Google credential. These paths exist only in Debug builds and
    /// are deliberately keyed to explicit process arguments.
    private func applyUITestAuthenticationIfRequested() {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        let email: String
        if arguments.contains("-uiTestAuthenticatedAdmin") {
            email = AppAccess.primaryAdminEmail
        } else if arguments.contains("-uiTestAuthenticatedAccounting") {
            email = GunnAireUITestIdentity.accountingEmail
        } else if arguments.contains("-uiTestAuthenticatedTechnician") {
            email = GunnAireUITestIdentity.technicianEmail
        } else if arguments.contains("-uiTestAuthenticatedStandard") {
            email = GunnAireUITestIdentity.standardEmail
        } else if arguments.contains("-appStoreScreenshotFixtures") {
            email = AppAccess.primaryAdminEmail
        } else {
            return
        }
        UserDefaults.standard.set(email, forKey: "SignedInGoogleEmail")
        hasAuthenticatedUser = true
        #endif
    }
}

#if DEBUG
enum GunnAireUITestIdentity {
    static let standardEmail = "standard-ui-test@gunnaire.com"
    static let technicianEmail = "technician-ui-test@gunnaire.com"
    static let accountingEmail = "accounting-ui-test@gunnaire.com"
}
#endif

private struct VideoSplashView: View {
    let url: URL
    let onFinished: () -> Void

    @State private var player: AVPlayer?
    @State private var didFinish = false
    @State private var timeoutWork: DispatchWorkItem?
    @State private var playbackEndObserver: NSObjectProtocol?
    @State private var playbackFailureObserver: NSObjectProtocol?
    @AppStorage("maximumSplashDurationSeconds") private var maximumSplashDurationSeconds = 6.0
    @AppStorage("allowSplashTapToSkip") private var allowSplashTapToSkip = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
                PlayerLayerView(player: player)
                    .ignoresSafeArea()
                    .accessibilityLabel("Loading")
            } else {
                Image("AppLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 240)
                    .opacity(0.9)
                    .accessibilityHidden(true)
            }

            if allowSplashTapToSkip {
                VStack {
                    HStack {
                        Spacer()
                        Text("Tap to skip")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .padding()
                    Spacer()
                }
                .foregroundStyle(.white)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard allowSplashTapToSkip else { return }
            finishImmediately()
        }
        .onAppear(perform: start)
        .onDisappear(perform: cleanup)
    }

    private func start() {
        let finishOnce: () -> Void = {
            if !didFinish {
                didFinish = true
                onFinished()
            }
        }

        // Load and play the first available splash video once (muted).
        // This supports either a bundled asset or a Loading.mp4 dropped into
        // the app's Application Support / Documents directories.
        let work = DispatchWorkItem {
            finishOnce()
        }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + splashTimeoutDelay, execute: work)

        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        self.player = player

        playbackEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { _ in
            finishOnce()
        }

        playbackFailureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { _ in
            finishOnce()
        }

        player.play()
    }

    private var splashTimeoutDelay: TimeInterval {
        min(max(maximumSplashDurationSeconds, 1.2), 6.0)
    }

    private func cleanup() {
        timeoutWork?.cancel()
        timeoutWork = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if let playbackEndObserver {
            NotificationCenter.default.removeObserver(playbackEndObserver)
            self.playbackEndObserver = nil
        }
        if let playbackFailureObserver {
            NotificationCenter.default.removeObserver(playbackFailureObserver)
            self.playbackFailureObserver = nil
        }
    }

    private func finishImmediately() {
        guard !didFinish else { return }
        didFinish = true
        cleanup()
        onFinished()
    }
}

enum SplashVideoLocator {
    enum Source: Sendable {
        case custom
        case bundled
        case fallback

        nonisolated var description: String {
            switch self {
            case .custom:
                return "Custom Loading.mp4"
            case .bundled:
                return "Bundled Loading.mp4"
            case .fallback:
                return "Logo Fallback"
            }
        }
    }

    struct VideoDetails: Sendable {
        let filename: String
        let fileSizeDescription: String
        let modifiedDescription: String
        let durationDescription: String?
        let resolutionDescription: String?
        let advisoryMessage: String?
    }

    enum ValidationError: LocalizedError {
        case unsupportedFormat
        case unreadableVideo

        var errorDescription: String? {
            switch self {
            case .unsupportedFormat:
                return "Only MP4 loading videos are supported."
            case .unreadableVideo:
                return "The selected video could not be read as a playable splash clip."
            }
        }
    }

    nonisolated static func resolveURL(fileManager: FileManager = .default) -> URL? {
        let bundledURL = Bundle.main.url(forResource: "Loading", withExtension: "mp4")
        let storedCandidates = storedCandidateURLs(fileManager: fileManager)
        return preferredURL(bundledURL: bundledURL, storedCandidates: storedCandidates, fileManager: fileManager)
    }

    nonisolated static func currentSource(fileManager: FileManager = .default) -> Source {
        if let storedURL = storedCandidateURLs(fileManager: fileManager).first,
           fileManager.fileExists(atPath: storedURL.path) {
            return .custom
        }
        if Bundle.main.url(forResource: "Loading", withExtension: "mp4") != nil {
            return .bundled
        }
        return .fallback
    }

    nonisolated static func preferredURL(
        bundledURL: URL?,
        storedCandidates: [URL],
        fileManager: FileManager = .default
    ) -> URL? {
        for candidate in storedCandidates where fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }
        return bundledURL
    }

    nonisolated static func storedCandidateURLs(fileManager: FileManager = .default) -> [URL] {
        var urls: [URL] = []
        if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            urls.append(appSupport.appendingPathComponent("Loading.mp4"))
        }
        if let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
            urls.append(documents.appendingPathComponent("Loading.mp4"))
        }
        return urls
    }

    nonisolated static func installVideoAsync(from sourceURL: URL) async throws -> VideoDetails {
        let shouldStopAccessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if shouldStopAccessing { sourceURL.stopAccessingSecurityScopedResource() }
        }
        _ = try await inspectVideo(at: sourceURL, fileManager: .default)
        let destinationURL = try await Task.detached(priority: .utility) {
            let fileManager = FileManager.default
            let destinationURL = try ensureStorageURL(fileManager: fileManager)
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
            return destinationURL
        }.value
        return try await inspectVideo(at: destinationURL, fileManager: .default)
    }

    nonisolated static func removeStoredVideoAsync() async throws {
        try await Task.detached(priority: .utility) {
            let fileManager = FileManager.default
            guard let storedURL = storedCandidateURLs(fileManager: fileManager).first,
                  fileManager.fileExists(atPath: storedURL.path) else { return }
            try fileManager.removeItem(at: storedURL)
        }.value
    }

    nonisolated static func currentSourceDescription(fileManager: FileManager = .default) -> String {
        currentSource(fileManager: fileManager).description
    }

    nonisolated static func currentStoredVideoDetails(fileManager: FileManager = .default) async -> VideoDetails? {
        guard case .custom = currentSource(fileManager: fileManager) else { return nil }
        guard let storedURL = storedCandidateURLs(fileManager: fileManager).first,
              fileManager.fileExists(atPath: storedURL.path),
              let attributes = try? fileManager.attributesOfItem(atPath: storedURL.path) else {
            return nil
        }

        let byteCount = attributes[.size] as? NSNumber
        let modifiedDate = attributes[.modificationDate] as? Date
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB]
        formatter.countStyle = .file
        let videoMetrics = await inspectVideoMetrics(at: storedURL)

        return VideoDetails(
            filename: storedURL.lastPathComponent,
            fileSizeDescription: formatter.string(fromByteCount: byteCount?.int64Value ?? 0),
            modifiedDescription: modifiedDate?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown",
            durationDescription: describe(duration: videoMetrics?.durationSeconds),
            resolutionDescription: describe(size: videoMetrics?.pixelSize),
            advisoryMessage: advisoryMessage(forDuration: videoMetrics?.durationSeconds)
        )
    }

    nonisolated static func currentResolvedVideoDetails(fileManager: FileManager = .default) async -> VideoDetails? {
        guard let resolvedURL = resolveURL(fileManager: fileManager) else { return nil }
        return try? await inspectVideo(at: resolvedURL, fileManager: fileManager)
    }

    nonisolated static func currentResolvedVideoDetailsAsync(fileManager: FileManager = .default) async -> VideoDetails? {
        await currentResolvedVideoDetails(fileManager: fileManager)
    }

    nonisolated static func preferredFinishDelay(for url: URL, maximumDuration: TimeInterval = 6.0) async -> TimeInterval {
        let durationSeconds = await inspectVideoMetrics(at: url)?.durationSeconds ?? 0
        return preferredFinishDelay(durationSeconds: durationSeconds, maximumDuration: maximumDuration)
    }

    nonisolated static func preferredFinishDelay(durationSeconds: TimeInterval, maximumDuration: TimeInterval = 6.0) -> TimeInterval {
        let fallbackDelay: TimeInterval = 3.0
        guard durationSeconds.isFinite, durationSeconds > 0 else {
            return fallbackDelay
        }

        let paddedDuration = durationSeconds + 0.2
        return min(max(paddedDuration, 1.2), max(maximumDuration, 1.2))
    }

    nonisolated private static func inspectVideo(at url: URL, fileManager: FileManager) async throws -> VideoDetails {
        guard url.pathExtension.lowercased() == "mp4" else {
            throw ValidationError.unsupportedFormat
        }

        guard fileManager.fileExists(atPath: url.path) else {
            throw CocoaError(.fileNoSuchFile)
        }

        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else {
            throw ValidationError.unreadableVideo
        }

        guard let videoMetrics = await inspectVideoMetrics(at: url) else {
            throw ValidationError.unreadableVideo
        }

        let byteCount = attributes[.size] as? NSNumber
        let modifiedDate = attributes[.modificationDate] as? Date
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB]
        formatter.countStyle = .file

        return VideoDetails(
            filename: url.lastPathComponent,
            fileSizeDescription: formatter.string(fromByteCount: byteCount?.int64Value ?? 0),
            modifiedDescription: modifiedDate?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown",
            durationDescription: describe(duration: videoMetrics.durationSeconds),
            resolutionDescription: describe(size: videoMetrics.pixelSize),
            advisoryMessage: advisoryMessage(forDuration: videoMetrics.durationSeconds)
        )
    }

    nonisolated private static func inspectVideoMetrics(at url: URL) async -> (durationSeconds: TimeInterval, pixelSize: CGSize?)? {
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration)
            let isPlayable = try await asset.load(.isPlayable)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard isPlayable || !tracks.isEmpty else { return nil }

            let pixelSize: CGSize?
            if let track = tracks.first {
                let naturalSize = try await track.load(.naturalSize)
                let preferredTransform = try await track.load(.preferredTransform)
                let transformedSize = naturalSize.applying(preferredTransform)
                pixelSize = CGSize(width: abs(transformedSize.width), height: abs(transformedSize.height))
            } else {
                pixelSize = nil
            }
            return (CMTimeGetSeconds(duration), pixelSize)
        } catch {
            return nil
        }
    }

    nonisolated private static func describe(duration: TimeInterval?) -> String? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        if duration < 10 {
            return String(format: "%.1f seconds", duration)
        }
        return String(format: "%.0f seconds", duration.rounded())
    }

    nonisolated private static func describe(size: CGSize?) -> String? {
        guard let size, size.width > 0, size.height > 0 else { return nil }
        return "\(Int(size.width.rounded())) x \(Int(size.height.rounded()))"
    }

    nonisolated private static func advisoryMessage(forDuration duration: TimeInterval?) -> String? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        if duration > 6 {
            return "Long splash videos are trimmed to roughly the first 6 seconds during app launch."
        }
        if duration < 1 {
            return "Very short splash videos may finish before the app is fully visible."
        }
        return nil
    }

    nonisolated private static func ensureStorageURL(fileManager: FileManager) throws -> URL {
        guard let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        return appSupport.appendingPathComponent("Loading.mp4")
    }
}

private struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerView, context: Context) {
        uiView.playerLayer.player = player
    }

    final class PlayerView: UIView {
        private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "GunnAireOps", category: "SplashVideo")

        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer {
            if let playerLayer = layer as? AVPlayerLayer {
                return playerLayer
            }
            Self.logger.error("PlayerView.layer was not an AVPlayerLayer as expected.")
            return AVPlayerLayer()
        }
    }
}
