import Foundation

/// Serve a read-only snapshot on demand. The port goes away with the app, even after a crash.
enum LiveSessionServer {
    @MainActor
    static func start() -> CFMessagePort? {
        let port = CFMessagePortCreateLocal(nil, SessionStore.livePortName as CFString, { _, _, _, _ in
            MainActor.assumeIsolated {
                // A JSON null means the app is running with no video open.
                guard let data = try? JSONEncoder().encode(ProjectModel.shared.liveSession) else { return nil }
                return Unmanaged.passRetained(data as CFData)
            }
        }, nil, nil)
        guard let port else {
            NSLog("Could not register the Action Replay live session port.")
            return nil
        }
        CFMessagePortSetDispatchQueue(port, .main)
        return port
    }
}
