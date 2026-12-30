import Foundation

@main enum SpectrumSourceCheck {
    static func main() {
        let safari = "com.apple.Safari"
        let helper = "com.apple.WebKit.GPU"
        func source(_ parent: String?, _ bundle: String?, _ pid: Int32? = nil,
                    previous: SpectrumSource? = nil, compatible: Bool = false) -> SpectrumSource? {
            SpectrumSource.resolve(parent: parent, bundle: bundle, pid: pid, previous: previous, compatible: compatible)
        }

        let first = source(safari, helper, 48263)!
        precondition(first == .reportedProcess(owner: safari, bundle: helper, pid: 48263) && first.owner == safari)
        precondition(first.verifiedObject(pid: 48263, bundle: helper, object: 147) == 147)
        precondition(first.verifiedObject(pid: 874, bundle: safari, object: 127) == nil)
        precondition(first.verifiedObject(pid: 48263, bundle: safari, object: 127) == nil)
        precondition(first.verifiedObject(pid: 38263, bundle: helper, object: 999) == nil)
        precondition(first.verifiedObject(pid: 48263, bundle: nil, object: 147) == nil)
        precondition(first.verifiedObject(pid: 48263, bundle: helper, object: 0) == nil)

        let replacement = source(safari, helper, 61234, previous: first, compatible: true)!
        precondition(first != replacement && replacement.owner == first.owner)
        precondition(replacement.verifiedObject(pid: 48263, bundle: helper, object: 147) == nil)
        precondition(replacement.verifiedObject(pid: 61234, bundle: helper, object: 172) == 172)

        precondition(source(safari, helper, previous: first, compatible: true) == first)
        precondition(source(safari, nil, previous: first, compatible: true) == first)
        precondition(source(nil, helper, 48263, previous: first) == first)
        precondition(source(nil, helper, 61234, previous: first, compatible: true) == nil)
        precondition(source(nil, helper, 48263) == nil)
        precondition(source(nil, nil, previous: first, compatible: false) == nil)
        let waiting = source(safari, helper, -7)!
        precondition(waiting == .reportedProcess(owner: safari, bundle: helper, pid: nil))
        precondition(waiting.verifiedObject(pid: 48263, bundle: helper, object: 147) == nil)

        let music = "com.apple.Music"
        let spotify = "com.spotify.client"
        precondition(source(music, music, 111) == .application(music))
        precondition(source(nil, spotify, 222, previous: first) == .application(spotify))
        precondition(source(nil, nil, previous: .application(music), compatible: true) == .application(music))
        let logic = "com.apple.logic10"
        precondition(source(nil, logic, 101) == nil)
        precondition(source(logic, helper, 102, previous: first, compatible: true) == nil)
        precondition(source(nil, "com.apple.garageband10", 103) == nil)
        precondition(source(nil, "com.apple.FinalCut", 104) == nil)
        precondition(source(nil, "com.openai.codex", 106) == nil)
        precondition(source("com.openai.codex", nil, 107, previous: first, compatible: true) == nil)
        precondition(source(nil, "com.openai.codex.helper", 108) == nil)
        precondition(source(nil, "com.openai.codex.other", 109) == .application("com.openai.codex.other"))
        precondition(source(nil, "com.netease.163music", 105) == .application("com.netease.163music"))
        print("PASS exact helper PID, wrong attribution, late appearance, replacement and inherited regular player routes")
    }
}
