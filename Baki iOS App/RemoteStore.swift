import SwiftUI

/// Loading state of one server resource, shared by a screen's iOS and Mac views: it starts from the
/// cached copy, refreshes from the server, and keeps the last good value when a refresh fails.
/// Views own one as `@State` and only render it; cancelled loads are ignored.
@Observable
final class RemoteStore<Value> {
    /// The cached or last fetched value, or the placeholder before anything arrived.
    private(set) var value: Value
    /// True once there is something to show: a cached value, or a finished fetch (even a failed one).
    private(set) var hasLoaded: Bool
    private(set) var isLoading = false
    /// The last fetch's error; nil after a successful fetch.
    private(set) var error: Error?
    /// Bumped after every successful fetch, so views can react to fresh data.
    private(set) var version = 0

    @ObservationIgnored private let fetch: () async throws -> Value

    /// - Parameters:
    ///   - cached: The cached server response, if any.
    ///   - placeholder: Shown until the cache or the server provides a value.
    ///   - prepare: Turns a server response into what the screen shows (e.g. sorts it). Applied to the
    ///     cached and the fetched response alike, so the list never reorders after loading.
    init<Response>(
        cached: Response?,
        placeholder: Value,
        prepare: @escaping (Response) -> Value,
        fetch: @escaping () async throws -> Response
    ) {
        value = cached.map(prepare) ?? placeholder
        hasLoaded = cached != nil
        self.fetch = { prepare(try await fetch()) }
    }

    var loadFailed: Bool { error != nil }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await fetch()
            guard !Task.isCancelled else { return }
            value = fetched
            error = nil
            hasLoaded = true
            version += 1
        } catch {
            guard !error.isCancellation, !Task.isCancelled else { return }
            self.error = error
            hasLoaded = true
        }
    }
}
