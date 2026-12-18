import Foundation

extension ProfileResolver {
    /// Only earlier profiles can shadow a matcher. Keep Linux paths byte-exact:
    /// Swift String equality would merge distinct composed and decomposed filenames.
    public func matcherWarnings(for kind: DictationProfileMatcher.Kind) -> [UUID: [String]] {
        var owners: [MatcherKey: DictationProfile] = [:]
        var warnings: [UUID: [String]] = [:]
        for profile in profiles {
            for matcher in profile.matchers where matcher.kind == kind {
                guard let key = Self.matcherKey(matcher) else { continue }
                if let owner = owners[key] {
                    guard owner.id != profile.id else { continue }
                    warnings[profile.id, default: []].append(
                        "“\(owner.name)” matches \(matcher.value) first. Move this profile above it "
                            + "or remove this \(kind == .bundleID ? "app" : "path") from this profile."
                    )
                } else {
                    owners[key] = profile
                }
            }
        }
        return warnings
    }

    private enum MatcherKey: Hashable {
        case normalized(String)
        case bytes(Data)
    }

    private static func matcherKey(_ matcher: DictationProfileMatcher) -> MatcherKey? {
        switch matcher.kind {
        case .bundleID:
            return normalized(matcher.value).map(MatcherKey.normalized)
        case .windowsExecutablePath:
            guard DictationProfileMatcher.isFullWindowsExecutablePath(matcher.value) else { return nil }
            return DictationProfileMatcher.normalizedWindowsExecutablePath(matcher.value).map(MatcherKey.normalized)
        case .linuxExecutablePath:
            guard DictationProfileMatcher.isFullLinuxExecutablePath(matcher.value) else { return nil }
            return .bytes(Data(matcher.value.utf8))
        case .urlPattern:
            return nil
        }
    }
}
