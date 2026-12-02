//
//  InboxManager.swift
//  attentive-ios-sdk
//
//  Created by Umair Sharif on 1/15/26.
//

import Foundation

public enum InboxState: Sendable {
    case loading
    case loaded([Message])
    case error(Error)
}

/// Identifiers needed to call the inbox endpoints.
struct InboxIdentitySnapshot: Sendable {
    let visitorId: String
    /// Empty until the server has the device's push token: `ATTNSDK` leaves out a token whose
    /// `/token` request hasn't succeeded yet (see `ATTNSDK.inboxIdentitySnapshot()`).
    let pushToken: String
    let email: String?
    let phone: String?
    /// The Attentive domain (`c`) every inbox request for this snapshot targets. Published by
    /// `ATTNSDK` before the API switches domains, so the manager can tell that its cached state
    /// belongs to another account (see `dropStateIfDomainChanged()`).
    let domain: String

    /// This snapshot with the push token left out, for a token the server doesn't have yet.
    func withoutPushToken() -> InboxIdentitySnapshot {
        InboxIdentitySnapshot(visitorId: visitorId, pushToken: "", email: email, phone: phone, domain: domain)
    }
}

/// Closure that supplies the identifiers needed to call the inbox endpoints.
/// Resolved at call-time so the manager always uses the latest values from `ATTNSDK`.
typealias InboxIdentityProvider = @Sendable () -> InboxIdentitySnapshot

actor InboxManager {
    /// Per RFC, the server clamps `page_size` to its own upper bound; this value is a client-side
    /// hint that balances first-paint latency against round-trip count.
    private static let defaultPageSize = 20

    private var messagesByID: [Message.ID: Message] = [:]
    private var messageOrder: [Message.ID] = []
    private var currentState: InboxState = .loading
    private var continuations: [UUID: AsyncStream<InboxState>.Continuation] = [:]
    /// Broadcasts every `isLoadingNextPage` transition so the ViewModel can render a footer
    /// spinner that tracks the manager's true fetch state, not an optimistic guess.
    private var loadingMoreContinuations: [UUID: AsyncStream<Bool>.Continuation] = [:]

    /// Cursor from the most recent successful page fetch. `nil` means "no more pages" (or "haven't
    /// fetched yet"); use `hasMore` for the caller-facing "can we page further" signal.
    private var nextPageToken: String?
    private var hasFetchedFirstPage: Bool = false
    /// Guards against overlapping `loadNextPage()` calls when the SwiftUI list rapidly reports
    /// the last row appearing.
    private var isLoadingNextPage: Bool = false
    /// Set while a first-page refresh is in flight. `loadNextPage()` refuses to run during this
    /// window: without the gate, a page load fired mid-refresh (e.g. last-row `.onAppear` during
    /// a pull-to-refresh) would pass the guard, capture the refresh's generation, and clobber
    /// `nextPageToken` when both settle. Distinct from `isLoadingNextPage` because a stale page
    /// load returning inside the refresh window resets that flag but must not release this one.
    private var isRefreshingFirstPage: Bool = false

    /// Cached unread count. Fully replaced by the server response from `refreshUnreadCount()` and
    /// by the mark-read / mark-unread API responses (see `applyReadStatusResponse`).
    /// `markRead(_:)`, `markUnread(_:)`, and `delete(_:)` also apply optimistic ±1 adjustments
    /// (with rollback on failure) so the badge tracks the visible dot the instant the user acts.
    /// Never derived from the loaded message list — the list is paginated, so a client-side count
    /// would undercount unread messages that live on unfetched pages. Reads should go through the
    /// `unreadCount` accessor, which awaits the init-time refresh so the first read never returns
    /// a stale 0.
    ///
    /// `didSet` mirrors every write into `unreadCountBox`; see `UnreadCountBox` for semantics.
    private var storedUnreadCount: Int = 0 {
        didSet { unreadCountBox.update(to: storedUnreadCount) }
    }

    /// Nonisolated mirror of `storedUnreadCount`; see `UnreadCountBox` below.
    private let unreadCountBox: UnreadCountBox

    private let api: ATTNAPIProtocol
    private let identityProvider: InboxIdentityProvider

    /// False when the host app turned the inbox off (`ATTNSDK.inboxEnabled` or `pushEnabled` is
    /// false). Fixed for the manager's lifetime, since both flags are set at SDK init. When off, the
    /// manager sends no requests and holds no fetches for a push token; see `requireIdentity`.
    private let isEnabled: Bool

    /// Drained exactly once by `awaitInitialRefresh()` before the first `unreadCount` /
    /// `allMessages` read returns.
    private var initialRefreshTask: Task<Void, Never>?

    /// Monotonic counter used to discard responses from unread-count fetches that have been
    /// superseded by a newer in-flight call or an identity reset.
    private var refreshGeneration: UInt = 0

    /// Monotonic counter bumped every time `storedUnreadCount` is written from an authoritative
    /// source (server count fetch, mark-read/unread PATCH response, or identity reset). Snapshot
    /// at the start of a mark-read/unread and re-checked on its rollback path so an overlapping
    /// mutation's authoritative count is not clobbered by a stale ±1 revert. Distinct from
    /// `refreshGeneration`, which only advances on count fetches and identity resets — a peer
    /// mark-read/unread response reconciles the count without bumping that generation and would
    /// otherwise slip past the existing guard.
    private var unreadCountRevision: UInt = 0

    /// Monotonic counter used to discard responses from message refresh/pagination calls that
    /// have been superseded by a newer identity or a newer top-level `refresh()`.
    private var messagesGeneration: UInt = 0

    /// Monotonic counter bumped every time the messages list is wholesale replaced from an
    /// authoritative source (successful refresh or identity reset). Distinct from
    /// `messagesGeneration`, which bumps at the *start* of a refresh — so a refresh that fails
    /// mid-DELETE would bump `messagesGeneration` but not `messagesReplacedCount`, and the
    /// delete's revert path should still apply. Read only by `delete(_:)` for that reason.
    private var messagesReplacedCount: UInt = 0

    /// The domain the cached messages, cursor, and count were fetched under. Compared against the
    /// identity snapshot's domain at the start of every operation and before every response is
    /// applied, so an `update(domain:)` drops the previous account's state on the actor itself,
    /// regardless of when the SDK's explicit reset Task lands (MSDK-545).
    private var dataDomain: String

    /// Fetches skipped because no push token was known yet. `refreshDeferredForPushToken(...)` runs
    /// them once a `/token` request with the current token has succeeded. A fetch that gets past
    /// the gate before then doesn't settle them: with a token from an earlier launch, this run's
    /// registration may not have completed yet, so that fetch may still come back empty.
    private var fetchesDeferredForPushToken: Set<DeferredFetch> = []

    var allMessages: [Message] {
        get async {
            dropStateIfDomainChanged()
            await awaitInitialRefresh()
            return orderedMessagesSnapshot()
        }
    }

    var unreadCount: Int {
        get async {
            dropStateIfDomainChanged()
            await awaitInitialRefresh()
            return storedUnreadCount
        }
    }

    /// True when the last successful fetch reported a `next_page_token`. Used by tests and any
    /// caller that wants a cheap "can we page further" signal without calling `loadNextPage()`.
    var hasMore: Bool {
        nextPageToken?.isEmpty == false
    }

    /// Test-only accessor for the current state, since we can't read `currentState` directly.
    var currentInboxStateForTesting: InboxState {
        currentState
    }

    /// Test-only synchronous read of the stored unread count. Distinct from `unreadCount`, which
    /// awaits the init-time refresh — tests need to sample the count mid-flight from an API-spy
    /// hook, where awaiting the init task would deadlock.
    var currentUnreadCountForTesting: Int {
        storedUnreadCount
    }

    private func awaitInitialRefresh() async {
        // Drain the init-time refresh exactly once; subsequent reads are constant-time.
        if let task = initialRefreshTask {
            await task.value
            initialRefreshTask = nil
        }
    }

    /// Returns an AsyncStream that immediately emits the current state,
    /// then emits all subsequent state changes.
    var stateStream: AsyncStream<InboxState> {
        dropStateIfDomainChanged()
        let currentState = self.currentState
        return AsyncStream { continuation in
            let id = UUID()
            continuation.yield(currentState)
            self.continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { [weak self] in
                    await self?.removeContinuation(id: id)
                }
            }
        }
    }

    /// Returns an AsyncStream that immediately emits the current `isLoadingNextPage`, then
    /// emits every subsequent transition. Distinct from `stateStream` so a paging-in-flight
    /// signal doesn't force the list to re-render just because a footer spinner is (dis)appearing.
    var loadingMoreStream: AsyncStream<Bool> {
        let current = self.isLoadingNextPage
        return AsyncStream { continuation in
            let id = UUID()
            continuation.yield(current)
            self.loadingMoreContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { [weak self] in
                    await self?.removeLoadingMoreContinuation(id: id)
                }
            }
        }
    }

    init(
        api: ATTNAPIProtocol,
        identityProvider: @escaping InboxIdentityProvider,
        unreadCountBox: UnreadCountBox = UnreadCountBox(),
        isEnabled: Bool = true
    ) {
        self.api = api
        self.identityProvider = identityProvider
        self.unreadCountBox = unreadCountBox
        self.isEnabled = isEnabled
        self.dataDomain = identityProvider().domain
        guard isEnabled else {
            // Nothing will ever load, so start on an empty list instead of a spinner.
            currentState = .loaded([])
            return
        }
        // Fetch the first page of messages and the unread count on construction so passive-badge
        // hosts (`sdk.unreadCount`) and stream/`allMessages` consumers both resolve without
        // needing to present `inboxView()`. Non-inbox hosts never construct the manager — see
        // `ATTNSDK.materializedInboxManager()`. Calls `performUnreadCountFetch` directly (not
        // `refreshUnreadCount`) so it doesn't try to coalesce with itself.
        initialRefreshTask = Task { [weak self] in
            await self?.performMessagesAndUnreadCountRefresh()
            // Drop the handle once it settles, so later `refresh()` / `refreshUnreadCount()` calls
            // only coalesce while the init fetch is actually running. Otherwise a stream-only host
            // (one that never reads `allMessages` / `unreadCount`) has its first refresh await the
            // finished task and return without a request.
            await self?.clearInitialRefreshTask()
        }
    }

    private func clearInitialRefreshTask() {
        initialRefreshTask = nil
    }

    /// Fetches the first page of inbox messages and the latest unread count, replacing any
    /// previously loaded messages. The two fetches run concurrently. Callers should invoke
    /// this on inbox open / pull-to-refresh / push open.
    func refresh() async {
        dropStateIfDomainChanged()
        // Coalesce with the init-time fetch. `InboxView.task` fires immediately after
        // materializing the manager, so without this the first open would double-POST and race
        // its own init generation.
        if let task = initialRefreshTask {
            initialRefreshTask = nil
            await task.value
            return
        }
        await performMessagesAndUnreadCountRefresh()
    }

    /// Fetches the next page of messages using the stored `nextPageToken` and appends them.
    /// Safe to call repeatedly — no-ops when no more pages are available, another fetch is in
    /// flight, or a first-page refresh is running. Subscribers to `loadingMoreStream` observe
    /// the in-flight state; callers do not need to inspect a return value.
    func loadNextPage() async {
        // Before reading the cursor: never send one account's `page_token` to another's domain.
        dropStateIfDomainChanged()
        guard hasFetchedFirstPage,
              !isRefreshingFirstPage,
              !isLoadingNextPage,
              let pageToken = nextPageToken,
              !pageToken.isEmpty else {
            return
        }
        guard let identity = requireIdentity(context: "inbox page load") else { return }

        setLoadingNextPage(true)
        let generation = messagesGeneration
        // Guard the release on generation: a superseded page load returning after a newer
        // refresh or another page load has bumped the counter must not clear the newer one's
        // flag (would prematurely hide the spinner and re-open the guard for a duplicate fetch).
        defer {
            if generation == messagesGeneration {
                setLoadingNextPage(false)
            }
        }

        do {
            let response = try await api.fetchInboxMessages(
                domain: identity.domain,
                pushToken: identity.pushToken,
                email: identity.email,
                phone: identity.phone,
                visitorId: identity.visitorId,
                pageSize: Self.defaultPageSize,
                pageToken: pageToken
            )
            dropStateIfDomainChanged()
            guard generation == messagesGeneration else {
                // Identity or refresh() moved on; discard this page.
                return
            }
            appendMessages(response.messages)
            nextPageToken = response.nextPageToken
            send(.loaded(orderedMessagesSnapshot()))
        } catch {
            Loggers.network.error("Failed to load next inbox page: \(error.localizedDescription, privacy: .public)")
            // Keep existing list; caller can retry by pulling up again.
        }
    }

    /// Fetches the latest unread count from the server and stores it as the
    /// authoritative value. Errors are logged; the previously stored count is preserved.
    /// If multiple refreshes are in flight, only the most recently issued one is honored.
    func refreshUnreadCount() async {
        dropStateIfDomainChanged()
        // Coalesce with the init-time fetch. A host that follows the RFC and calls
        // `refreshInboxUnreadCount()` on app launch would otherwise race the manager's own
        // init fetch and produce two identical POSTs.
        if let task = initialRefreshTask {
            initialRefreshTask = nil
            await task.value
            return
        }
        await performUnreadCountFetch(skipNotify: false)
    }

    /// Runs the fetches that were skipped while no push token was known. Called by `ATTNSDK`
    /// once the server has confirmed a `/token` registration. Messages and count are re-fetched
    /// together when the messages were skipped, so an inbox opened before the token arrived loads;
    /// when only the count was skipped (e.g. the refresh after an identity change), only the count
    /// is re-fetched, keeping the count-only rule in
    /// `ATTNSDK.refreshInboxUnreadCountForNewIdentityIfMaterialized`.
    ///
    /// Runs only if that token is still the current one, checked here on the actor rather than
    /// when the request completed: a newer token that landed while it was in flight hasn't been
    /// registered, so these fetches stay held for its own registration. The token alone, like the
    /// gate in `requireIdentity`: a domain change or logout in between doesn't stop a new fetch
    /// from going out with this token, so it doesn't strand the held ones either. Neither path
    /// re-sends `/token`, so they'd otherwise wait for the next foreground.
    ///
    /// - Parameter pushToken: The token the confirmed `/token` request registered.
    func refreshDeferredForPushToken(pushToken: String) async {
        dropStateIfDomainChanged()
        let deferred = fetchesDeferredForPushToken
        guard !deferred.isEmpty else { return }
        guard identityProvider().pushToken == pushToken else {
            Loggers.network.debug("Confirmed push token is no longer the current one; keeping inbox fetches held")
            return
        }
        // Settle now, before the first suspension, so a second token registration landing while
        // these fetches are in flight doesn't repeat them. A fetch that is still gated re-records
        // itself.
        fetchesDeferredForPushToken = []
        Loggers.network.debug("Push token registered; running inbox fetches skipped without one")
        if deferred.contains(.messagesRefresh) {
            await performMessagesAndUnreadCountRefresh()
        } else {
            await performUnreadCountFetch(skipNotify: false)
        }
    }

    /// Shows an empty inbox in place of the first load's spinner when `ATTNSDK` knows no push token
    /// is coming because APNs registration failed. Without a token the inbox makes
    /// no requests, so `.loading` would never resolve. Skipped fetches stay recorded, so a token
    /// registered later still loads the inbox.
    func showEmptyInboxWithoutPushToken() {
        guard identityProvider().pushToken.isEmpty,
              !hasFetchedFirstPage,
              case .loading = currentState else { return }
        Loggers.network.debug("No push token is coming; showing an empty inbox until one is registered")
        send(.loaded([]))
    }

    /// Fetches the first page of messages and the server-authoritative unread count concurrently.
    /// Shared by init-time load and every `refresh()`. `skipNotify: false` lets subscribers get a
    /// nudge to re-read `unreadCount` when the count arrives after the messages have already
    /// emitted `.loaded` (order between the two `async let`s is non-deterministic).
    private func performMessagesAndUnreadCountRefresh() async {
        async let messages: Void = performMessagesRefresh()
        async let count: Void = performUnreadCountFetch(skipNotify: false)
        _ = await (messages, count)
    }

    /// Internal worker used by both the init task and the public `refresh()`. Fetches page 1,
    /// resets pagination bookkeeping, and updates state.
    private func performMessagesRefresh() async {
        guard let identity = requireIdentity(context: "inbox messages refresh", deferring: .messagesRefresh) else { return }

        messagesGeneration &+= 1
        let generation = messagesGeneration
        // Cancel any in-flight page load; the bumped generation will make it a no-op on return.
        setLoadingNextPage(false)
        // Block new page loads for the duration of this refresh — even one that fires between
        // now and when the page-1 response arrives would otherwise race the refresh and clobber
        // the fresh `nextPageToken` with a stale one.
        isRefreshingFirstPage = true
        // Guard the release on generation: if a newer refresh (or `resetForIdentityChange`)
        // bumps the counter, it owns the flag and manages release itself — a superseded
        // refresh clearing the gate would re-open the exact race this flag exists to prevent.
        defer {
            if generation == messagesGeneration {
                isRefreshingFirstPage = false
            }
        }

        // Only emit .loading on the very first refresh; on subsequent refreshes keep the last
        // successful list visible until the new page arrives, mirroring iOS Mail behavior.
        if !hasFetchedFirstPage {
            send(.loading)
        }

        do {
            let response = try await api.fetchInboxMessages(
                domain: identity.domain,
                pushToken: identity.pushToken,
                email: identity.email,
                phone: identity.phone,
                visitorId: identity.visitorId,
                pageSize: Self.defaultPageSize,
                pageToken: nil
            )
            dropStateIfDomainChanged()
            guard generation == messagesGeneration else { return }
            replaceMessages(with: response.messages)
            nextPageToken = response.nextPageToken
            hasFetchedFirstPage = true
            send(.loaded(orderedMessagesSnapshot()))
        } catch {
            dropStateIfDomainChanged()
            guard generation == messagesGeneration else { return }
            Loggers.network.error("Failed to refresh inbox messages: \(error.localizedDescription, privacy: .public)")
            // Preserve the previously loaded list and its pagination cursor on error; only
            // surface `.error` if we never successfully loaded anything.
            if hasFetchedFirstPage {
                send(.loaded(orderedMessagesSnapshot()))
            } else {
                send(.error(error))
            }
        }
    }

    /// Internal worker. Always fires a network request — no coalesce check — so the init
    /// task can call this without deadlocking on itself. `skipNotify == true` when the
    /// caller (e.g. `refresh()`) will emit its own `.loaded` after updating messages.
    private func performUnreadCountFetch(skipNotify: Bool) async {
        guard let identity = requireIdentity(context: "inbox unread count refresh", deferring: .unreadCountFetch) else { return }
        refreshGeneration &+= 1
        let generation = refreshGeneration
        do {
            let count = try await api.fetchInboxUnreadCount(
                domain: identity.domain,
                pushToken: identity.pushToken,
                email: identity.email,
                phone: identity.phone,
                visitorId: identity.visitorId
            )
            // Drop superseded responses so a slow earlier call cannot overwrite a fresher one.
            dropStateIfDomainChanged()
            guard generation == refreshGeneration else { return }
            let previous = storedUnreadCount
            storedUnreadCount = count
            unreadCountRevision &+= 1
            // Re-emit only when the value actually changed and we're in a loaded state — avoids
            // waking subscribers with an identical payload on every no-op refresh.
            if !skipNotify, count != previous, case .loaded = currentState {
                send(currentState)
            }
        } catch {
            Loggers.network.error("Failed to refresh inbox unread count: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Marks a message read. Optimistically flips the local state, then reconciles from the
    /// server response. On failure the local flip is reverted so the UI reflects true state.
    func markRead(_ messageID: Message.ID) async {
        // Before the message lookup: a cached id from another account must not reach this domain.
        dropStateIfDomainChanged()
        guard let previousIsRead = messagesByID[messageID]?.isRead else { return }

        guard let identity = requireIdentity(context: "inbox mark-read") else { return }

        // Optimistically decrement the badge alongside the row-dot flip so the two agree
        // between the tap and the PATCH response. The PATCH's `unread_count` is authoritative
        // and reconciles this locally-adjusted value via `applyReadStatusResponse`; clamping at
        // 0 keeps a stale-local case from producing a negative badge.
        var didDecrementUnreadCount = false
        if !previousIsRead {
            messagesByID[messageID]?.isRead = true
            if storedUnreadCount > 0 {
                storedUnreadCount -= 1
                didDecrementUnreadCount = true
            }
            send(.loaded(orderedMessagesSnapshot()))
        }

        // Snapshot the refresh generation before the request. If an identity change
        // (`resetForIdentityChange`) or a newer `refreshUnreadCount` lands while the PATCH is in
        // flight, the generation advances and we drop this now-stale response instead of
        // restoring an old unread count. `unreadCountRevision` also catches a peer mark-read/
        // unread whose response reconciled the count without bumping `refreshGeneration` — the
        // count is now authoritative on that peer's return and this rollback must not clobber it.
        let generation = refreshGeneration
        let revisionAtStart = unreadCountRevision

        do {
            let response = try await api.markMessagesRead(
                domain: identity.domain,
                pushToken: identity.pushToken,
                visitorId: identity.visitorId,
                messageIds: [messageID]
            )
            dropStateIfDomainChanged()
            guard generation == refreshGeneration else { return }
            applyReadStatusResponse(response)
        } catch {
            Loggers.network.error("Failed to mark inbox message read: \(error.localizedDescription, privacy: .public)")
            dropStateIfDomainChanged()
            guard generation == refreshGeneration else { return }
            if messagesByID[messageID] != nil, !previousIsRead {
                messagesByID[messageID]?.isRead = previousIsRead
                // Per-message state (`isRead`) is always reverted — the row must reflect this
                // message's true state. Count is only reverted if no other authoritative write
                // landed in between; otherwise the peer already wrote the correct total.
                if didDecrementUnreadCount, revisionAtStart == unreadCountRevision {
                    storedUnreadCount += 1
                }
                send(.loaded(orderedMessagesSnapshot()))
            }
        }
    }

    /// Marks a message unread. Optimistically flips the local state, then reconciles from the
    /// server response. On failure the local flip is reverted so the UI reflects true state.
    func markUnread(_ messageID: Message.ID) async {
        dropStateIfDomainChanged()
        guard let previousIsRead = messagesByID[messageID]?.isRead else { return }

        guard let identity = requireIdentity(context: "inbox mark-unread") else { return }

        // Optimistically increment the badge alongside the row-dot flip so the two agree
        // between the swipe and the PATCH response. The PATCH's `unread_count` is authoritative
        // and reconciles this locally-adjusted value via `applyReadStatusResponse`. The paired
        // capture mirrors `markRead`'s pattern so the revert path is symmetric.
        var didIncrementUnreadCount = false
        if previousIsRead {
            messagesByID[messageID]?.isRead = false
            storedUnreadCount += 1
            didIncrementUnreadCount = true
            send(.loaded(orderedMessagesSnapshot()))
        }

        // See `markRead` for why the count-revision snapshot is separate from the refresh
        // generation.
        let generation = refreshGeneration
        let revisionAtStart = unreadCountRevision

        do {
            let response = try await api.markMessagesUnread(
                domain: identity.domain,
                pushToken: identity.pushToken,
                visitorId: identity.visitorId,
                messageIds: [messageID]
            )
            dropStateIfDomainChanged()
            guard generation == refreshGeneration else { return }
            applyReadStatusResponse(response)
        } catch {
            Loggers.network.error("Failed to mark inbox message unread: \(error.localizedDescription, privacy: .public)")
            dropStateIfDomainChanged()
            guard generation == refreshGeneration else { return }
            if messagesByID[messageID] != nil, previousIsRead {
                messagesByID[messageID]?.isRead = previousIsRead
                if didIncrementUnreadCount, revisionAtStart == unreadCountRevision {
                    storedUnreadCount -= 1
                }
                send(.loaded(orderedMessagesSnapshot()))
            }
        }
    }

    /// Deletes a message. Optimistically removes it locally, then issues the server delete.
    /// On failure the local removal is reverted (message re-inserted at its original index)
    /// so the UI reflects true state.
    func delete(_ messageID: Message.ID) async {
        dropStateIfDomainChanged()
        guard let removedMessage = messagesByID[messageID],
              let originalIndex = messageOrder.firstIndex(of: messageID) else { return }

        guard let identity = requireIdentity(context: "inbox delete") else { return }

        messagesByID.removeValue(forKey: messageID)
        messageOrder.remove(at: originalIndex)
        // The delete endpoint returns only `{ message_id }` — no authoritative unread count
        // like mark-read/unread's `UpdateReadStatusResponse`. Decrement locally so the badge
        // stays honest until the next refresh; revert on failure below.
        let didDecrementUnreadCount = !removedMessage.isRead && storedUnreadCount > 0
        if didDecrementUnreadCount {
            storedUnreadCount -= 1
        }
        send(.loaded(orderedMessagesSnapshot()))

        // Snapshot the *replaced* counter, not `messagesGeneration`, so the revert path drops
        // only when a successful refresh or identity reset actually replaced the local list —
        // a refresh that starts and fails during the DELETE preserves the current (already-
        // optimistically-removed) state, and we still need to revert.
        let replacedCountAtStart = messagesReplacedCount
        // See `markRead`: a count refresh that lands mid-DELETE writes the server's total (which
        // still includes this message), so re-adding 1 on failure would over-count.
        let revisionAtStart = unreadCountRevision

        do {
            try await api.deleteInboxMessage(
                domain: identity.domain,
                pushToken: identity.pushToken,
                visitorId: identity.visitorId,
                messageId: messageID
            )
        } catch {
            Loggers.network.error("Failed to delete inbox message: \(error.localizedDescription, privacy: .public)")
            dropStateIfDomainChanged()
            guard replacedCountAtStart == messagesReplacedCount else { return }
            guard messagesByID[messageID] == nil else { return }
            messagesByID[messageID] = removedMessage
            let insertIndex = min(originalIndex, messageOrder.count)
            messageOrder.insert(messageID, at: insertIndex)
            // The message is always restored; only the count revert depends on no authoritative
            // write having landed in between.
            if didDecrementUnreadCount, revisionAtStart == unreadCountRevision {
                storedUnreadCount += 1
            }
            send(.loaded(orderedMessagesSnapshot()))
        }
    }

    /// Reports a message tap. Delegates the read side to `markRead` (server POST + optimistic
    /// flip + count reconciliation + generation guarding) and separately fires the analytics-only
    /// click-tracking POST — the two endpoints have independent contracts and run concurrently.
    ///
    /// The click POST is fire-and-forget: errors are logged, never surfaced. It is skipped when
    /// the message has no `actionURL` because the server contract requires a non-blank
    /// `action_url` (returns 400 otherwise).
    func markClicked(_ messageID: Message.ID) async {
        dropStateIfDomainChanged()
        guard let message = messagesByID[messageID] else { return }
        guard let identity = requireIdentity(context: "inbox click tracking") else { return }

        // Server rejects clicks without an action_url with a 400; skip rather than log a swallowed error.
        let actionURL = message.actionURLString?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // Run mark-read and click POSTs concurrently — they hit different endpoints and neither
        // reads the other's response. Sequential await would double click-analytics tail latency.
        async let readTask: Void = markRead(messageID)
        async let clickTask: Void = performClickPost(
            identity: identity,
            messageId: messageID,
            actionURL: actionURL
        )
        _ = await (readTask, clickTask)
    }

    private func performClickPost(identity: InboxIdentitySnapshot, messageId: Message.ID, actionURL: String) async {
        guard !actionURL.isEmpty else {
            Loggers.network.debug("Skipping inbox click tracking: message has no actionURL")
            return
        }
        do {
            try await api.markMessageClicked(
                domain: identity.domain,
                pushToken: identity.pushToken,
                visitorId: identity.visitorId,
                messageId: messageId,
                actionURL: actionURL
            )
        } catch {
            Loggers.network.error("Failed to report inbox click: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Drops the cached state when the identity snapshot now targets a different domain than the
    /// one it was fetched under. Idempotent: once `dataDomain` matches, it's a no-op, so the SDK's
    /// explicit domain-change reset and the per-operation checks can race without double-resetting
    /// (a second reset would wipe a count the new domain already returned). Returns whether it reset.
    @discardableResult
    func dropStateIfDomainChanged() -> Bool {
        let currentDomain = identityProvider().domain
        guard currentDomain != dataDomain else { return false }
        Loggers.network.debug("Inbox domain changed from \(self.dataDomain, privacy: .public) to \(currentDomain, privacy: .public); dropping cached inbox state")
        resetForIdentityChange()
        dataDomain = currentDomain
        return true
    }

    /// Clears all cached inbox state (messages, unread count, pagination cursor) and bumps both
    /// generations so any in-flight fetches from the previous identity are discarded when they
    /// return. Called on identity changes (`clearUser`, `updateUser`) and domain changes so a
    /// previous user's or account's messages and badge are not surfaced. The re-fetch for the
    /// new identity is intentionally NOT spawned here: `updateUser` starts the server-side
    /// visitor→email/phone association *after* this reset, so a fetch fired now would run
    /// against an unlinked anonymous visitor and cache the wrong count. Callers (see
    /// `ATTNSDK.refreshInboxUnreadCountForNewIdentityIfMaterialized`) should invoke
    /// `refreshUnreadCount()` from the `/user-update` callback instead.
    func resetForIdentityChange() {
        refreshGeneration &+= 1
        messagesGeneration &+= 1
        messagesReplacedCount &+= 1
        storedUnreadCount = 0
        unreadCountRevision &+= 1
        messagesByID = [:]
        messageOrder = []
        nextPageToken = nil
        hasFetchedFirstPage = false
        setLoadingNextPage(false)
        isRefreshingFirstPage = false
        // A fetch skipped for the previous identity or domain is not owed to the new one: running
        // it on the token's arrival could reload messages right after an identity change, which
        // the SDK limits to a count-only refresh. The new identity's own fetches re-record
        // themselves if they are skipped too.
        fetchesDeferredForPushToken = []
        // Drop the init-time refresh handle. Without this, a `refreshUnreadCount()` fired from
        // ATTNSDK's `/user-update` callback would coalesce with an undrained init task, await
        // its (now-discarded) response, and return without issuing a POST — leaving the new
        // identity's badge stuck at 0. Post-reset the cached count is already 0, so any
        // `awaitInitialRefresh()` reader is served correctly by short-circuiting on nil.
        initialRefreshTask = nil
        // Surface the cleared list. A `.loading` state is replaced too: the bumped generation
        // discards the in-flight first-page response, and callers that only re-fetch the count
        // never fetch messages again, so `.loading` would otherwise be stranded indefinitely.
        // Callers that do re-fetch (`refresh()`) emit `.loading` again on their own, since
        // `hasFetchedFirstPage` is now false.
        switch currentState {
        case .loaded, .loading:
            send(.loaded([]))
        case .error:
            break
        }
    }
}

// MARK: - Private methods

extension InboxManager {
    /// A fetch that `refreshDeferredForPushToken(...)` re-runs after being skipped for lack of a
    /// push token.
    enum DeferredFetch: Hashable {
        case messagesRefresh
        case unreadCountFetch
    }

    /// Snapshots the current identity and returns it only when scoped requests are viable.
    /// Every inbox endpoint requires a non-empty `visitor_id` and push token: the server
    /// identifies the inbox recipient by push token alone, so a request without one can't be
    /// served (it comes back as a 401). Returning nil (with a scoped log) keeps the six inbox
    /// network methods aligned on a single guard instead of six near-copies. That also makes it
    /// the one place a turned-off inbox (`isEnabled == false`) is enforced.
    ///
    /// - Parameter deferring: The fetch to re-run once a push token is registered, if this one is
    ///   skipped for lack of one. `nil` for page loads and mutations, which aren't re-run.
    private func requireIdentity(context: String, deferring deferredFetch: DeferredFetch? = nil) -> InboxIdentitySnapshot? {
        guard isEnabled else {
            // Return before recording a held fetch: nothing should wait on a token for an inbox that's off.
            Loggers.network.debug("Skipping \(context, privacy: .public): the inbox is turned off")
            return nil
        }
        let identity = identityProvider()
        guard !identity.visitorId.isEmpty else {
            Loggers.network.debug("Skipping \(context, privacy: .public): empty visitor ID")
            return nil
        }
        guard !identity.pushToken.isEmpty else {
            if let deferredFetch {
                fetchesDeferredForPushToken.insert(deferredFetch)
                Loggers.network.debug("Deferring \(context, privacy: .public): no registered push token yet; it runs once one is registered")
            } else {
                Loggers.network.debug("Skipping \(context, privacy: .public): no registered push token yet")
            }
            return nil
        }
        return identity
    }

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func removeLoadingMoreContinuation(id: UUID) {
        loadingMoreContinuations.removeValue(forKey: id)
    }

    private func send(_ state: InboxState) {
        currentState = state
        for continuation in continuations.values {
            continuation.yield(state)
        }
    }

    /// Single write path for `isLoadingNextPage` so every transition also fans out on
    /// `loadingMoreStream`. Skips the fan-out when the value hasn't actually changed.
    private func setLoadingNextPage(_ newValue: Bool) {
        guard isLoadingNextPage != newValue else { return }
        isLoadingNextPage = newValue
        for continuation in loadingMoreContinuations.values {
            continuation.yield(newValue)
        }
    }

    private func orderedMessagesSnapshot() -> [Message] {
        messageOrder.compactMap { messagesByID[$0] }
    }

    private func replaceMessages(with messages: [Message]) {
        messagesByID = [:]
        messageOrder = []
        messagesReplacedCount &+= 1
        appendMessages(messages)
    }

    private func appendMessages(_ messages: [Message]) {
        // Dedup on id; the server's contract is stable per (companyId, userId, messageId) but a
        // retried page during a paginated fetch could still deliver a duplicate.
        for message in messages where messagesByID[message.id] == nil {
            messagesByID[message.id] = message
            messageOrder.append(message.id)
        }
    }

    /// Reconcile per-message read status and the authoritative unread count from a
    /// mark-read/mark-unread response.
    private func applyReadStatusResponse(_ response: UpdateReadStatusResponse) {
        for status in response.messages {
            messagesByID[status.messageId]?.isRead = status.isRead
        }
        storedUnreadCount = response.unreadCount
        unreadCountRevision &+= 1
        send(.loaded(orderedMessagesSnapshot()))
    }
}

// MARK: - Unread count box

/// Nonisolated mirror of `InboxManager.storedUnreadCount` for hosts that need a synchronous read
/// or a NotificationCenter-driven badge — powers `ATTNSDK.inboxUnreadCount` and the
/// `ATTNSDKInboxUnreadCountChanged` fanout. Same-value writes are deduped. `onChange` runs after
/// the lock is released so a re-entrant read from inside the callback does not deadlock.
///
/// **Ordering invariant:** `onChange` callbacks are only guaranteed to arrive in write-order when
/// there is a single serialized writer. In this SDK that writer is the `InboxManager` actor's
/// `didSet` on `storedUnreadCount` (see the property observer above), which is safe because
/// actor isolation serializes all writes. A second concurrent writer would race post-unlock and
/// could deliver stale counts out of order — do not introduce one without gating the callback.
final class UnreadCountBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedCount: Int = 0
    private let onChange: (Int) -> Void

    var count: Int { lock.withLock { storedCount } }

    init(onChange: @escaping (Int) -> Void = { _ in }) {
        self.onChange = onChange
    }

    /// Sets the current count. No-ops (and returns without invoking `onChange`) when the incoming
    /// value equals the stored one.
    func update(to newValue: Int) {
        lock.lock()
        guard storedCount != newValue else {
            lock.unlock()
            return
        }
        storedCount = newValue
        lock.unlock()
        onChange(newValue)
    }
}
