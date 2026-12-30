import Foundation

enum SpectrumSource: Equatable {
    case application(String)
    case reportedProcess(owner: String, bundle: String, pid: Int32?)

    private static let excludedApplications: Set<String> = [
        "com.apple.logic10",
        "com.apple.garageband10",
        "com.apple.FinalCut",
        "com.openai.codex",
        "com.openai.codex.helper"
    ]

    static func excludes(parent: String?, bundle: String?) -> Bool {
        [parent, bundle].compactMap { $0 }.contains { excludedApplications.contains($0) }
    }

    var owner: String {
        switch self {
        case .application(let bundle), .reportedProcess(let bundle, _, _): return bundle
        }
    }

    static func resolve(parent: String?, bundle: String?, pid: Int32?, previous: SpectrumSource?,
                        compatible: Bool) -> SpectrumSource? {
        guard !excludes(parent: parent, bundle: bundle) else { return nil }
        let parent = parent.flatMap { $0.isEmpty ? nil : $0 }
        let bundle = bundle.flatMap { $0.isEmpty ? nil : $0 }
        let pid = pid.flatMap { $0 > 0 ? $0 : nil }

        if let parent, let bundle, parent != bundle {
            if pid == nil, compatible, case .reportedProcess(parent, bundle, _) = previous {
                return previous
            }
            return .reportedProcess(owner: parent, bundle: bundle, pid: pid)
        }
        if case .reportedProcess(let owner, let child, let knownPID) = previous {
            if parent == nil, bundle == child {
                // A shared helper without its parent cannot authorize a different PID.
                if let pid { return pid == knownPID ? previous : nil }
                return compatible ? previous : nil
            }
            if compatible, (parent ?? bundle) == owner, pid == nil {
                return previous
            }
        }
        guard let application = parent ?? bundle else { return compatible ? previous : nil }
        guard !application.hasPrefix("com.apple.WebKit.") else { return nil }
        return .application(application)
    }

    func verifiedObject(pid: Int32, bundle: String?, object: UInt32) -> UInt32? {
        guard case .reportedProcess(_, let expectedBundle, let expectedPID) = self,
              pid > 0, pid == expectedPID, bundle == expectedBundle, object != 0 else { return nil }
        return object
    }
}
