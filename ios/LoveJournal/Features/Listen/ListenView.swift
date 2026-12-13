/*
 * Love Journal - a private journal + blog + real-time interaction platform for couples.
 * Copyright (C) 2026 Love Journal Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as published by
 * the Free Software Foundation, version 3 of the License.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Affero General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

import AVFoundation
import Observation
import SwiftUI

import LoveCore

// MARK: - Contracts local to this screen
//
// The history row is a FLAT `SongMeta + played_at_ms` (server
// `ListenHistoryItem`), not the nested shape of
// `MediaSyncDTOs.HistoryEntry`; the toplist entry has no LoveCore twin yet.
// Both live here until they graduate into LoveCore.

struct ToplistItem: Decodable, Identifiable {
    var toplistId: String
    var name: String
    var coverUrl: String?
    var updateFrequency: String?
    var trackCount: Int

    var id: String { toplistId }

    enum CodingKeys: String, CodingKey {
        case name
        case toplistId = "toplist_id"
        case coverUrl = "cover_url"
        case updateFrequency = "update_frequency"
        case trackCount = "track_count"
    }
}

private struct ToplistList: Decodable {
    var items: [ToplistItem]
}

struct ListenHistoryRow: Decodable, Identifiable {
    var songId: String
    var name: String
    var artists: [String]?
    var album: String?
    var durationMs: Int?
    var coverUrl: String?
    var playedAtMs: Int
    var startedByUid: String

    var id: String { songId + String(playedAtMs) }
    var artistLine: String { artists?.joined(separator: " / ") ?? "" }

    enum CodingKeys: String, CodingKey {
        case name, artists, album
        case songId = "song_id"
        case durationMs = "duration_ms"
        case coverUrl = "cover_url"
        case playedAtMs = "played_at_ms"
        case startedByUid = "started_by_uid"
    }
}

private struct HistoryList: Decodable {
    var items: [ListenHistoryRow]
}

private struct SongMetaList: Decodable {
    var items: [MediaSyncDTOs.SongMeta]
}

// MARK: - View model

/// Drives the shared listen-together room: room state over REST, playback
/// sync over WebSocket frames, AVPlayer as the local engine.
///
/// Sync model (mirrors the Android client, no incremental frame math):
/// any room event → `GET /state` → realign the player. Local actions drive
/// the player FIRST, then broadcast the frame.
@MainActor
@Observable
final class ListenViewModel {
    // Room / connection
    var loading = true
    var error: String?
    var message: String?
    var connected = false
    var roomState: MediaSyncDTOs.ListenState?
    var loginPanelForced = false
    var importingCookie = false

    // Playback snapshot (player-driven, refreshed every 0.5s)
    var positionMs = 0
    var durationMs = 0
    var isPlaying = false
    var resolvingUrl = false

    // Lyric
    var lyricLines: [MediaSyncDTOs.SongLyricLine] = []
    var lyricKind = "none"
    var lyricLoading = false

    // Library tabs
    var searchKeyword = ""
    var searchResults: [MediaSyncDTOs.SongMeta] = []
    var searchLoading = false
    var toplists: [ToplistItem] = []
    var toplistTracks: [MediaSyncDTOs.SongMeta] = []
    var selectedToplist: ToplistItem?
    var chartsLoading = false
    var history: [ListenHistoryRow] = []
    var historyLoading = false
    var localTracks: [MediaSyncDTOs.SongMeta] = []
    var localLoading = false

    let player = AVPlayer()

    private let api: LoveAPIClient
    private let selfUid: String?
    private let socket: CottageSocket
    private var heartbeatTimer: Timer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var started = false
    private var lastResolvedSongId: String?
    private var lastMediaUrl: URL?
    private var lastAppliedEventSeq = -1
    private var lastLyricSongId: String?
    private var lyricTask: Task<Void, Never>?

    // Direct-URL lifecycle. NetEase hands out signed CDN links that stop
    // working after a while, so every resolve is remembered per song until it
    // actually expires (capped at 10 minutes like web `cottageListenAudio.js`
    // R8.5) and re-fetched when it ages out, when the socket realigns after a
    // reconnect, or when the player stalls / its item fails. Without this,
    // seeking into an unbuffered range of an expired item stalls playback
    // forever with no retry and no visible error.
    private var urlCache: [String: CachedSongUrl] = [:]
    private var itemStatusObservation: NSKeyValueObservation?
    private var waitingSince: Date?
    /// Media position seen on the previous stall tick; a stall is "the room is
    /// playing and this stopped changing", which `timeControlStatus` alone
    /// cannot express under `automaticallyWaitsToMinimizeStalling = false`.
    private var lastProgressPosition: Int?
    /// The song a resolve last failed for. The backoff is keyed on it so a
    /// failed head cannot freeze the room for the next song switch.
    private var lastResolveFailureSong: String?
    private var lastResolveFailureAt: Date?
    private var forceRealign = false
    /// Song the item currently in `player` belongs to. A re-resolve usually
    /// returns a *different* signed link for the same song, and swapping a
    /// healthy item for it would audibly restart a stream that works.
    private var loadedSongId: String?
    /// Set by a recovery path that wants the item reloaded even though it
    /// still looks like ours (stalled or failed).
    private var forceItemReload = false
    /// Shared budget for automatic recovery — a stall and a failed item chase
    /// the same dead URL, so they spend the same retry count. Reset when the
    /// song changes or once audio actually flows.
    private var recoveries = 0
    private var recoverySongId: String?
    private static let maxRecoveries = 3
    /// Pending delayed re-pull, tracked so `stop()` can cancel it instead of
    /// letting a resurrection fire after the view is gone. Only one is kept:
    /// every recovery asks for the same thing (fresh resolve + re-anchor), so a
    /// newer request supersedes the pending timer rather than queueing up.
    private var recoveryTask: Task<Void, Never>?
    /// Wall-clock companion to the periodic time observer, which stops firing
    /// once media time freezes — without it a stalled item has no tick left to
    /// notice the stall on.
    private var stallTask: Task<Void, Never>?
    /// Identifies the current visit to the page. Bumped by `start()` and
    /// `stop()` so a resolve, seek or state reply that was still in flight when
    /// the view went away cannot write into the player or re-activate the audio
    /// session afterwards.
    private var visitGeneration = 0
    /// True while the transient "retrying" notice is what `message` shows, so
    /// resuming playback clears that one line and leaves any other message.
    private var retryHintShown = false
    /// True once the automatic-recovery budget ran out and the terminal
    /// "playback failed" line was shown, so the 1 s watchdog does not rewrite
    /// it every tick. Cleared with the budget (`timeControlStatus == .playing`)
    /// and whenever the room moves to another track.
    private var gaveUpHintShown = false

    init(api: LoveAPIClient, selfUid: String?) {
        self.api = api
        self.selfUid = selfUid
        socket = CottageSocket(makeURL: { ServerSettings.webSocketURL(path: "/cottage/listen/ws") })
        player.automaticallyWaitsToMinimizeStalling = false
    }

    /// One resolved direct URL and when it was fetched.
    private struct CachedSongUrl {
        /// `nil` means the backend answered "no playable URL" (copyright / VIP
        /// / region). Negative answers are cached too, so an unplayable head
        /// does not re-hit `/songs/<id>/url` on every incoming frame.
        let url: URL?
        let fetchedAt: Date
        /// The link's own expiry when the backend reports one.
        let expiresAt: Date?

        /// Trust the entry until the signed link actually expires (less a
        /// minute of margin) or 10 minutes, whichever comes first — the same
        /// cap the web client applies in `cottageListenAudio.js` (R8.5).
        /// Local tracks report no expiry and just use the cap.
        var isFresh: Bool {
            let now = Date()
            if now.timeIntervalSince(fetchedAt) >= Self.maxAge { return false }
            if let expiresAt, now >= expiresAt.addingTimeInterval(-Self.expiryMargin) { return false }
            return true
        }
        static let maxAge: TimeInterval = 600
        static let expiryMargin: TimeInterval = 60
    }

    // MARK: Derived

    var current: MediaSyncDTOs.ListenCurrent? { roomState?.current }
    var queue: [MediaSyncDTOs.SongMeta] { roomState?.queue ?? [] }
    var partners: [MediaSyncDTOs.ListenPartner] { roomState?.partners ?? [] }

    var selfNeteaseLoggedIn: Bool {
        partners.first(where: { $0.userUid == selfUid })?.neteaseLoggedIn ?? false
    }

    /// Show the cookie panel while the room is loaded and either the state
    /// says we are logged out, or a 409 / COOKIE_EXPIRED forced it open.
    var needLoginPanel: Bool {
        roomState != nil && (loginPanelForced || !selfNeteaseLoggedIn)
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        visitGeneration += 1
        // Without a .playback session the default .soloAmbient category mutes
        // audio when the Ring/Silent switch is on and stops it on lock or
        // backgrounding — "the room plays but nothing can be heard". Only the
        // category is set here: *activating* interrupts whatever else the user
        // is listening to, so that waits for an actual play request (applyRate).
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        // `stop()` may have run on a previous visit and dropped the item, and
        // the cached link has had all that time in between to expire.
        forceRealign = true
        socket.onOpen = { [weak self] in
            self?.connected = true
            // Auto-reconnect may have missed frames: realign with the room.
            // The signed direct URL may also have expired while suspended.
            self?.forceRealign = true
            Task { await self?.loadState(silent: true) }
        }
        socket.onClose = { [weak self] _ in self?.connected = false }
        socket.onError = { [weak self] _ in self?.connected = false }
        socket.onFrame = { [weak self] frame in self?.handleFrame(frame) }
        socket.connect()
        startHeartbeat()
        observePlayer()
        startStallWatchdog()
        Task {
            await loadState()
            await loadHistory()
            await loadLocalTracks()
            await loadToplists()
        }
    }

    func stop() {
        started = false
        visitGeneration += 1
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        lyricTask?.cancel()
        recoveryTask?.cancel()
        recoveryTask = nil
        stallTask?.cancel()
        stallTask = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        // The view is reused across visits (`model` lives in `@State`) and the
        // session now carries `audio` background mode, so an item left running
        // here keeps streaming — and keeps the app alive — with no socket to
        // follow the room and no UI to stop it.
        player.pause()
        player.replaceCurrentItem(with: nil)
        lastMediaUrl = nil
        loadedSongId = nil
        lastResolvedSongId = nil
        // Leaving the page is a deliberate break: the next visit is a fresh
        // user action, not an automatic retry, so it must not inherit the
        // previous song's backoff window.
        lastResolveFailureAt = nil
        lastResolveFailureSong = nil
        forceItemReload = false
        waitingSince = nil
        lastProgressPosition = nil
        recoveries = 0
        recoverySongId = nil
        retryHintShown = false
        gaveUpHintShown = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        socket.close()
    }

    private func startHeartbeat() {
        let socket = socket
        let timer = Timer(timeInterval: 20, repeats: true) { _ in
            socket.send(type: "HEARTBEAT")
        }
        heartbeatTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func observePlayer() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.updatePlaybackSnapshot() }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let songId = self.current?.songId else { return }
                // Song ended: advance the shared room, then re-pull state
                // after the server applied the queue pop (250ms like Android).
                self.socket.send(type: "NEXT", payload: ["expected_song_id": songId])
                try? await Task.sleep(nanoseconds: 250_000_000)
                await self.loadState(silent: true)
            }
        }
    }

    // MARK: WebSocket

    private func handleFrame(_ frame: CottageSocket.Frame) {
        switch frame.type {
        case "COOKIE_EXPIRED":
            if selfUid == nil || frame.payload?["user_uid"] as? String == selfUid {
                loginPanelForced = true
                message = String(localized: "m4.listen.netease.expired")
            }
            Task { await loadState(silent: true) }
        case "LOGIN_OK", "LOGOUT":
            Task { await loadState(silent: true) }
        case "AUTO_PAUSED":
            message = String(localized: "m4.listen.auto.paused")
            Task { await loadState(silent: true) }
        case "PLAY", "PAUSE", "SEEK", "NEXT", "PREV",
             "QUEUE_APPEND", "QUEUE_REMOVE", "QUEUE_CLEAR":
            // No incremental frame math: re-pull the room and realign.
            if frame.type == "PLAY" || frame.type == "NEXT" {
                Task { await loadHistory() }
            }
            Task { await loadState(silent: true) }
        default:
            break
        }
    }

    // MARK: Room state

    func loadState(silent: Bool = false) async {
        if !silent { loading = true }
        let generation = visitGeneration
        do {
            let state = try await api.request(
                MediaSyncDTOs.ListenState.self, "GET", "/cottage/listen/state"
            )
            let fetchedAt = Date()
            // A reply from a visit that already ended (or that the user left and
            // re-entered) must not drive the player or the shared room state.
            guard started, generation == visitGeneration else {
                loading = false
                return
            }
            // Guard against event_seq regression: a slow REST reply must
            // never roll back state already applied from a newer WS event.
            let seq = state.current?.eventSeq ?? state.eventSeq
            if seq >= lastAppliedEventSeq {
                lastAppliedEventSeq = seq
                roomState = state
                error = nil
                await syncPlayer(state.current, fetchedAt: fetchedAt)
                maybeLoadLyric(state.current?.songId)
            }
        } catch {
            if roomState == nil {
                self.error = friendly(error)
            } else {
                message = friendly(error)
            }
        }
        loading = false
    }

    /// Realigned the player with the authoritative room head. `fetchedAt` is
    /// when the state reply landed: the head's position is a snapshot from that
    /// instant, and anything awaited below (a resolve) moves "now" past it.
    private func syncPlayer(
        _ current: MediaSyncDTOs.ListenCurrent?,
        fetchedAt: Date = Date()
    ) async {
        guard let current, let songId = current.songId, !songId.isEmpty else {
            player.replaceCurrentItem(with: nil)
            lastResolvedSongId = nil
            lastMediaUrl = nil
            loadedSongId = nil
            urlCache.removeAll()
            positionMs = 0
            durationMs = 0
            isPlaying = false
            resolvingUrl = false
            waitingSince = nil
            lastProgressPosition = nil
            recoveries = 0
            recoverySongId = nil
            retryHintShown = false
            gaveUpHintShown = false
            return
        }

        // New track starts with a full recovery budget; the counter itself is
        // keyed on the song, not on `lastResolvedSongId`, because every
        // recovery deliberately clears that marker to force a re-resolve.
        if recoverySongId != songId {
            recoverySongId = songId
            recoveries = 0
            waitingSince = nil
            lastProgressPosition = nil
            retryHintShown = false
            gaveUpHintShown = false
        }

        // Re-resolve when the song changed, when a reconnect forced a
        // realignment, or while playing with a URL that aged out. A paused
        // head keeps its (possibly stale) item: resume plays from buffered
        // data and the stall watchdog fetches a fresh URL if it runs out.
        let cached = urlCache[songId]
        let reanchor = forceRealign
        let needsResolve = songId != lastResolvedSongId
            || reanchor
            || (!current.paused && !(cached?.isFresh ?? false))
        // Re-anchoring the playhead is only right when the player really is (or
        // is about to be) somewhere else: a new song, a swap of the item, a
        // reconnect realignment, or a paused head. A plain age-out only refreshes
        // the cache under a stream that keeps playing — seeking that back to a
        // snapshot would rewind the listener by the resolve latency.
        let mustAnchor = reanchor || forceItemReload || loadedSongId != songId || current.paused
        forceRealign = false
        if needsResolve, canAttemptResolve(songId) {
            // A reconnect re-anchors the head anyway, so adopt the fresh link
            // outright, and so does a stall/failure recovery that already asked
            // for it (`forceItemReload`). A plain age-out only refreshes the
            // cache: the working item keeps playing and picks the new link up
            // the moment it stalls or fails, instead of restarting for nothing.
            forceItemReload = reanchor || forceItemReload
            await resolveSong(songId)
        } else {
            forceItemReload = false
        }

        if lastMediaUrl != nil {
            let headMs = Self.advancedHead(current, fetchedAt: fetchedAt)
            let drift = abs(playerPositionMs() - headMs)
            // Re-seek when the item changed, on drift beyond 1.5s, or whenever
            // the room is paused (a paused head must never be "close enough").
            if mustAnchor || drift > 1500 {
                seekPlayer(toMs: headMs, rate: current.paused ? 0 : 1)
            } else {
                applyRate(current.paused ? 0 : 1)
            }
        }
        updatePlaybackSnapshot()
    }

    /// Age a room-head snapshot forward to now. The server computes
    /// `position_ms` while answering `GET /state`, so a head read before a slow
    /// resolve is behind by that latency; using it raw pulls the playhead back.
    /// A paused head does not advance, and the result never passes the track.
    private static func advancedHead(
        _ current: MediaSyncDTOs.ListenCurrent,
        fetchedAt: Date
    ) -> Int {
        let base = max(0, current.positionMs)
        guard !current.paused else { return base }
        let elapsed = max(0, Int(Date().timeIntervalSince(fetchedAt) * 1000))
        let head = base + elapsed
        let duration = current.songMeta?.durationMs ?? 0
        return duration > 0 ? min(head, duration) : head
    }

    /// Automatic retries (state loads, stall watchdog) back off briefly so a
    /// hard failure cannot turn into a request storm — but only for the song
    /// that failed: the room moving on to the next track must be resolved right
    /// away, otherwise the previous item keeps playing under the new title.
    /// Explicit user actions call resolveSong directly and bypass this.
    private func canAttemptResolve(_ songId: String?) -> Bool {
        guard let failedAt = lastResolveFailureAt, lastResolveFailureSong == songId else {
            return true
        }
        return Date().timeIntervalSince(failedAt) >= 3
    }

    /// Fetches the playable URL for `songId` and swaps the AVPlayer item.
    /// `url == null` (copyright / VIP) shows a hint and does NOT auto-skip.
    private func resolveSong(_ songId: String) async {
        resolvingUrl = true
        let generation = visitGeneration
        // `forceItemReload` is a one-shot ask from a recovery path; it must not
        // outlive the resolve it was set for, or a later healthy reload is
        // swapped out for nothing.
        defer { resolvingUrl = false; forceItemReload = false }
        do {
            let resp = try await api.request(
                MediaSyncDTOs.SongUrl.self, "GET", "/cottage/listen/songs/\(songId)/url"
            )
            // The view can be gone by the time the request lands; writing the
            // player back would restart audio `stop()` just stopped. `started`
            // alone is not enough — the user may already be back and on another
            // song, and this reply belongs to the visit before theirs.
            guard started, generation == visitGeneration else { return }
            lastResolveFailureAt = nil
            lastResolveFailureSong = nil
            lastResolvedSongId = songId
            let expiresAt = resp.expiresAtMs.map { Date(timeIntervalSince1970: Double($0) / 1000) }
            if let raw = resp.url, let url = ServerSettings.mediaURL(raw) {
                urlCache[songId] = CachedSongUrl(url: url, fetchedAt: Date(), expiresAt: expiresAt)
                // Reload only when the loaded item cannot serve this song: a
                // fresh signature for an item that is playing fine would
                // restart the stream and force a seek back (local tracks even
                // resolve to the identical path every time). "Fine" means audio
                // is actually flowing — with automatic stalling off a starved
                // item sits in `.paused`, which is exactly when the new link
                // *should* take over.
                let keepsWorking = loadedSongId == songId
                    && player.currentItem != nil
                    && player.currentItem?.status != .failed
                    && player.timeControlStatus == .playing
                    && !forceItemReload
                if !keepsWorking {
                    lastMediaUrl = url
                    player.replaceCurrentItem(with: AVPlayerItem(asset: Self.mediaAsset(for: url)))
                    loadedSongId = songId
                    // Fresh item, fresh stall clock: the outgoing item may have
                    // ended its life parked on exactly this position.
                    waitingSince = nil
                    lastProgressPosition = nil
                    // After the swap: `observeItemStatus` attaches to
                    // `player.currentItem`, so calling it beforehand watches the
                    // outgoing item and the new one never reports failure.
                    observeItemStatus()
                }
            } else {
                lastMediaUrl = nil
                loadedSongId = nil
                // Remember the refusal: without it the entry never looks fresh
                // and every room frame re-resolves an unplayable head.
                urlCache[songId] = CachedSongUrl(url: nil, fetchedAt: Date(), expiresAt: nil)
                player.replaceCurrentItem(with: nil)
                observeItemStatus()
                message = resp.errorKind != nil
                    ? String(localized: "m4.listen.unavailable")
                    : String(localized: "m4.listen.no.url")
            }
        } catch {
            guard started, generation == visitGeneration else { return }
            // Record the failure for the retry backoff — against this song, so
            // the room switching tracks is not held hostage by it — but keep a
            // still-loaded item for the SAME song: a transient error during a
            // mid-song re-resolve must not kill live playback. A previous
            // song's item must go, though — the room has moved on.
            lastResolveFailureAt = Date()
            lastResolveFailureSong = songId
            // Ownership of the loaded audio is `loadedSongId`, not the resolve
            // marker: every recovery clears `lastResolvedSongId` on purpose to
            // force a re-resolve, and reading it here would drop a still-usable
            // item on exactly the path that needs it most — leaving an empty
            // player, no stall to measure, and the remaining budget unused.
            if lastMediaUrl == nil || loadedSongId != songId
                || player.currentItem?.status == .failed {
                lastMediaUrl = nil
                loadedSongId = nil
                player.replaceCurrentItem(with: nil)
                observeItemStatus()
            }
            message = friendly(error)
        }
    }

    /// KVO on the item currently in `player`, so a dead asset (expired signed
    /// URL, CDN 403, ATS block) surfaces and recovers instead of failing
    /// silently. Only meaningful *after* `replaceCurrentItem`.
    private func observeItemStatus() {
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        guard let item = player.currentItem else { return }
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] failedItem, _ in
            guard failedItem.status == .failed else { return }
            Task { @MainActor [weak self] in self?.handleItemFailure(failedItem) }
        }
    }

    /// - Parameter item: the item the observation was attached to, so the queued
    ///   handler can tell whether it still refers to what is loaded now.
    private func handleItemFailure(_ item: AVPlayerItem) {
        guard started else { return }
        // The observation dies with every swap, but a failure that fired just
        // before can already be queued. Only the item actually in the player may
        // spend the recovery budget — otherwise the outgoing song's error eats
        // the retries the new one needs.
        guard item === player.currentItem else { return }
        // Only react to the song we intended to play; `loadedSongId` is whose
        // audio is in the player, `current` is where the room has got to.
        guard let songId = loadedSongId, songId == lastResolvedSongId else { return }
        guard recoveries < Self.maxRecoveries else {
            // The link is not coming back on its own (dead CDN, region block).
            // Say so once instead of re-pulling the room forever.
            giveUpPlaybackHint()
            return
        }
        recoveries += 1
        lastResolvedSongId = nil
        lastResolveFailureAt = Date()
        lastResolveFailureSong = songId
        message = String(localized: "m4.listen.playback.retrying")
        retryHintShown = true
        // A failed item reports .paused (not waiting), so the stall watchdog
        // never fires for it — this is the only recovery path. Wait out the
        // 3s resolve backoff, then reload the room to re-resolve once.
        scheduleRecovery(after: 3.5)
    }

    /// Tracked delayed re-pull. Held in `recoveryTask` so leaving the view
    /// cancels it, and always asks for a fresh item: by the time the timer
    /// fires the stalled item may look healthy again while still being dead.
    private func scheduleRecovery(after seconds: Double) {
        recoveryTask?.cancel()
        let nanos = UInt64(max(0, seconds) * 1_000_000_000)
        recoveryTask = Task { [weak self] in
            guard let self else { return }
            if nanos > 0 { try? await Task.sleep(nanoseconds: nanos) }
            guard !Task.isCancelled, self.started else { return }
            self.recoveryTask = nil
            self.forceItemReload = true
            await self.loadState(silent: true)
        }
    }

    private func updatePlaybackSnapshot() {
        let playerDurationMs = playerDuration()
        let remoteDuration = current?.songMeta?.durationMs ?? 0
        durationMs = max(playerDurationMs, remoteDuration)
        if player.currentItem != nil {
            positionMs = max(0, playerPositionMs())
        } else if let remote = current?.positionMs {
            positionMs = remote
        }
        isPlaying = player.timeControlStatus == .playing
        checkStall()
    }

    /// Wall-clock stall tick. The periodic time observer drives playback
    /// snapshots, but it counts media time, so the moment a stream dies the
    /// callbacks — and with them any check built on them — stop arriving. This
    /// task is the independent heartbeat the watchdog needs; it is cancelled on
    /// `stop()` and superseded by the next `start()`.
    private func startStallWatchdog() {
        stallTask?.cancel()
        let generation = visitGeneration
        stallTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled, self.started,
                      generation == self.visitGeneration else { return }
                self.checkStall()
            }
        }
    }

    /// The room says "playing" but the local stream is not keeping up: the
    /// signed URL has almost certainly expired, the CDN connection died, or a
    /// recovery resolve failed and left the player with nothing at all.
    /// Measured on wall time against the last observed position rather than on
    /// `timeControlStatus`, because `automaticallyWaitsToMinimizeStalling` is
    /// off: a starved item goes to `.paused`, never to
    /// `.waitingToPlayAtSpecifiedRate`, so the status alone hides the stall.
    /// The capped retry count keeps a dead network from looping forever, any
    /// real progress resets it, and spending the budget ends with a notice.
    private func checkStall() {
        // Audio is flowing: the stall clock is irrelevant, the budget is whole
        // again, and a "retrying" notice left over from the recovery is stale.
        if player.timeControlStatus == .playing {
            waitingSince = nil
            lastProgressPosition = playerPositionMs()
            recoveries = 0
            if retryHintShown || gaveUpHintShown {
                message = nil
                retryHintShown = false
                gaveUpHintShown = false
            }
            return
        }
        guard let current, !current.paused else {
            waitingSince = nil
            lastProgressPosition = nil
            return
        }
        // A failed item is `handleItemFailure`'s path, and letting both spend the
        // budget would double-fire on the same dead link. An explicit "no
        // playable URL" answer (copyright / VIP) is not a stall either: the
        // backend already said no, and retrying cannot change that.
        if player.currentItem?.status == .failed {
            waitingSince = nil
            lastProgressPosition = nil
            return
        }
        if let cached = current.songId.flatMap({ urlCache[$0] }),
           cached.url == nil, player.currentItem == nil, lastResolvedSongId == current.songId {
            waitingSince = nil
            lastProgressPosition = nil
            return
        }
        // A resolve is still in flight for this attempt; do not stack another.
        // While the login panel was forced (409 / COOKIE_EXPIRED) retrying is
        // pointless: the answer is a cookie, not another request, and the
        // "log in first" line must not be replaced by a give-up notice.
        guard !resolvingUrl, !loginPanelForced else { return }
        // An item that has not finished preparing is not a stall, and a dead
        // asset that does fail lands in `.failed` for `handleItemFailure`.
        if let item = player.currentItem, item.status != .readyToPlay { return }
        // The budget is spent: stop asking and say so once. This is the only
        // place the exhaustion is visible on the stall path — a stalled item
        // never reaches `.failed`, so `handleItemFailure` does not run for it.
        if recoveries >= Self.maxRecoveries {
            giveUpPlaybackHint()
            return
        }
        // Nothing loaded is a stall too, not just a frozen playhead: after a
        // recovery resolve failed the item is gone, and without this tick the
        // remaining budget would never be spent — the room keeps playing while
        // the phone stays silent until the user touches something.
        let position = playerPositionMs()
        if position != lastProgressPosition {
            lastProgressPosition = position
            waitingSince = nil
            return
        }
        let since = waitingSince ?? Date()
        waitingSince = since
        guard Date().timeIntervalSince(since) >= 5,
              canAttemptResolve(current.songId) else { return }
        recoveries += 1
        waitingSince = nil
        lastResolvedSongId = nil
        message = String(localized: "m4.listen.playback.retrying")
        retryHintShown = true
        scheduleRecovery(after: 0)
    }

    /// Terminal line for "automatic recovery is done trying". Shown once per
    /// exhaustion so the watchdog does not rewrite it every second; `message` is
    /// still free to be replaced by anything the user does next.
    private func giveUpPlaybackHint() {
        guard !gaveUpHintShown else { return }
        gaveUpHintShown = true
        retryHintShown = false
        message = String(localized: "m4.listen.playback.failed")
    }

    private func playerPositionMs() -> Int {
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return 0 }
        return Int(max(0, seconds * 1000))
    }

    private func playerDuration() -> Int {
        let seconds = player.currentItem?.duration.seconds ?? 0
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int(seconds * 1000)
    }

    /// Cookie-gated asset: `/uploads/**` media needs the session cookie,
    /// NetEase CDN links simply carry no matching cookie through.
    static func mediaAsset(for url: URL) -> AVURLAsset {
        let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
        // The ObjC constant AVURLAssetOptionsCookiesKey is not exposed to
        // Swift in this SDK; its value is the literal key string below.
        return AVURLAsset(url: url, options: ["AVURLAssetOptionsCookiesKey": cookies])
    }

    /// AVPlayer seeks are async: park the rate and apply it in the
    /// completion handler so playback never starts from a stale position.
    private func seekPlayer(toMs: Int, rate: Float) {
        let clamped = max(0, toMs)
        let time = CMTime(value: CMTimeValue(clamped), timescale: 1000)
        let generation = visitGeneration
        player.seek(
            to: time,
            toleranceBefore: .positiveInfinity,
            toleranceAfter: .positiveInfinity
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // Cancelling `recoveryTask` does not reach a seek completion that
                // is already queued: without the generation check a resume from
                // the previous visit re-activates the audio session that
                // `stop()` just released, and the user has left the page.
                guard let self, self.started, generation == self.visitGeneration else { return }
                self.applyRate(rate)
            }
        }
        positionMs = clamped
    }

    private func applyRate(_ rate: Float) {
        guard started else { return }
        if rate == 0 {
            player.pause()
        } else {
            // Activating the .playback session interrupts whoever else holds
            // audio, so it happens on the first real play request rather than
            // on entering the page (see `start`). Idempotent and cheap.
            try? AVAudioSession.sharedInstance().setActive(true)
            player.rate = rate
        }
        isPlaying = rate != 0
    }

    // MARK: Local controls (drive the player first, then broadcast)

    func playPause() {
        guard let current else { return }
        let songId = current.songId ?? ""
        // "Usable" means an item for the song the room is on that has not
        // failed. A dead item still occupies `currentItem`, and answering
        // PLAY/PAUSE from it broadcasts position 0 — rewinding the partner.
        let hasPlayableItem = loadedSongId == songId
            && player.currentItem != nil
            && player.currentItem?.status != .failed

        if current.paused {
            // Start the room from our head — or, when we hold no playable
            // item (a previous resolve failed), fetch one first so playback
            // actually starts here instead of only un-pausing the partner.
            if hasPlayableItem {
                applyRate(1)
                setPausedOptimistic(false)
                var payload: [String: Any] = ["song_id": songId, "position_ms": broadcastPositionMs(current.positionMs)]
                if let meta = current.songMeta {
                    payload["song_meta"] = Self.songMetaPayload(meta)
                }
                socket.send(type: "PLAY", payload: payload)
            } else if !songId.isEmpty {
                recoveries = 0
                gaveUpHintShown = false
                Task {
                    await resolveSong(songId)
                    // Re-read the room before touching the shared head. `current`
                    // is the snapshot taken when the tap happened and the fetch
                    // below may take seconds; the server applies `PLAY`
                    // unconditionally (no expected_song_id), so broadcasting it
                    // would drag both clients back to that stale song/position.
                    await loadState(silent: true)
                    guard started, let head = self.current,
                          head.songId == songId, head.paused else { return }
                    if lastMediaUrl != nil {
                        seekPlayer(toMs: head.positionMs, rate: 1)
                    }
                    var payload: [String: Any] = ["song_id": songId, "position_ms": head.positionMs]
                    if let meta = head.songMeta {
                        payload["song_meta"] = Self.songMetaPayload(meta)
                    }
                    socket.send(type: "PLAY", payload: payload)
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    await loadState(silent: true)
                }
            }
        } else if !hasPlayableItem {
            // The room is playing but we hold nothing playable: fetch the
            // URL and join live playback locally WITHOUT touching the shared
            // head (the web client's resume affordance). Pausing the room
            // from a dead local player would stop the partner's music too.
            guard !songId.isEmpty else { return }
            recoveries = 0
            gaveUpHintShown = false
            Task {
                await resolveSong(songId)
                // `loadState` is the alignment step: `syncPlayer` reads the head
                // fresh, ages it to now across the fetch latency, and seeks the
                // new item there with the room's own rate. Seeking again here off
                // the tap-time snapshot would rewind the local playhead by exactly
                // that latency, and there is no broadcast to guard.
                await loadState(silent: true)
            }
        } else {
            player.pause()
            isPlaying = false
            setPausedOptimistic(true)
            socket.send(type: "PAUSE", payload: ["position_ms": broadcastPositionMs(current.positionMs)])
        }
    }

    /// Position to broadcast, falling back to the room's own head whenever the
    /// local item cannot answer (nothing loaded, still preparing, or failed) so
    /// a broken player never writes 0 into the shared position.
    private func broadcastPositionMs(_ fallback: Int) -> Int {
        guard player.currentItem?.status == .readyToPlay else { return max(0, fallback) }
        return playerPositionMs()
    }

    func next() {
        var payload: [String: Any] = [:]
        if let songId = current?.songId { payload["expected_song_id"] = songId }
        socket.send(type: "NEXT", payload: payload.isEmpty ? nil : payload)
        Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            await loadState(silent: true)
        }
    }

    /// PREV restarts the current song from zero.
    func prev() {
        seekPlayer(toMs: 0, rate: current?.paused == true ? 0 : 1)
        socket.send(type: "PREV")
        Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            await loadState(silent: true)
        }
    }

    func seekTo(_ ms: Int) {
        let clamped = max(0, ms)
        seekPlayer(toMs: clamped, rate: current?.paused == true ? 0 : 1)
        socket.send(type: "SEEK", payload: ["position_ms": clamped])
    }

    /// Optimistically resolve + start the song locally, then broadcast PLAY.
    func playNow(
        songId: String,
        name: String,
        artists: [String]?,
        album: String?,
        durationMs: Int?,
        coverUrl: String?
    ) {
        guard !songId.isEmpty else { return }
        message = nil
        lastResolvedSongId = nil
        Task {
            await resolveSong(songId)
            if lastMediaUrl != nil {
                seekPlayer(toMs: 0, rate: 1)
            }
            socket.send(type: "PLAY", payload: [
                "song_id": songId,
                "song_meta": Self.songMetaPayload(
                    songId: songId, name: name, artists: artists, album: album,
                    durationMs: durationMs, coverUrl: coverUrl
                ),
                "position_ms": 0,
            ])
            try? await Task.sleep(nanoseconds: 250_000_000)
            await loadState(silent: true)
        }
    }

    func playNow(_ song: MediaSyncDTOs.SongMeta) {
        playNow(
            songId: song.songId, name: song.name, artists: song.artists,
            album: song.album, durationMs: song.durationMs, coverUrl: song.coverUrl
        )
    }

    func appendQueue(_ song: MediaSyncDTOs.SongMeta) {
        guard !song.songId.isEmpty else { return }
        socket.send(type: "QUEUE_APPEND", payload: [
            "song_id": song.songId,
            "song_meta": Self.songMetaPayload(song),
        ])
        message = String(localized: "m4.listen.queue.added")
    }

    func removeQueue(at index: Int) {
        guard roomState != nil, queue.indices.contains(index) else { return }
        let song = queue[index]
        roomState?.queue.remove(at: index)
        socket.send(type: "QUEUE_REMOVE", payload: ["index": index, "song_id": song.songId])
    }

    func clearQueue() {
        roomState?.queue.removeAll()
        socket.send(type: "QUEUE_CLEAR")
    }

    private func setPausedOptimistic(_ paused: Bool) {
        // ListenCurrent has no public initializer, so patch in place.
        roomState?.current?.paused = paused
    }

    static func songMetaPayload(_ song: MediaSyncDTOs.SongMeta) -> [String: Any] {
        songMetaPayload(
            songId: song.songId, name: song.name, artists: song.artists,
            album: song.album, durationMs: song.durationMs, coverUrl: song.coverUrl
        )
    }

    private static func songMetaPayload(
        songId: String,
        name: String,
        artists: [String]?,
        album: String?,
        durationMs: Int?,
        coverUrl: String?
    ) -> [String: Any] {
        var meta: [String: Any] = ["song_id": songId, "name": name, "artists": artists ?? []]
        if let album { meta["album"] = album }
        if let durationMs { meta["duration_ms"] = durationMs }
        if let coverUrl { meta["cover_url"] = coverUrl }
        return meta
    }

    // MARK: Lyric

    private func maybeLoadLyric(_ songId: String?) {
        guard let songId, !songId.isEmpty else {
            lastLyricSongId = nil
            lyricLines = []
            lyricKind = "none"
            lyricLoading = false
            lyricTask?.cancel()
            return
        }
        guard songId != lastLyricSongId else { return }
        lastLyricSongId = songId
        lyricTask?.cancel()
        lyricLoading = true
        lyricTask = Task { [weak self] in
            guard let self else { return }
            do {
                let lyric = try await self.api.request(
                    MediaSyncDTOs.SongLyric.self, "GET", "/cottage/listen/songs/\(songId)/lyric"
                )
                guard !Task.isCancelled else { return }
                self.lyricLines = lyric.lines
                self.lyricKind = lyric.kind
            } catch {
                guard !Task.isCancelled else { return }
                self.lyricLines = []
                self.lyricKind = "none"
            }
            self.lyricLoading = false
        }
    }

    // MARK: Library tabs

    func search(_ keyword: String? = nil) async {
        let clean = (keyword ?? searchKeyword).trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            searchKeyword = ""
            searchResults = []
            return
        }
        searchKeyword = clean
        searchLoading = true
        do {
            let resp = try await api.request(
                MediaSyncDTOs.SongSearch.self, "GET", "/cottage/listen/search",
                query: [URLQueryItem(name: "keyword", value: clean)]
            )
            searchResults = resp.items
        } catch {
            searchResults = []
            message = friendly(error)
        }
        searchLoading = false
    }

    func loadToplists() async {
        chartsLoading = true
        do {
            toplists = try await api.request(
                ToplistList.self, "GET", "/cottage/listen/discover/toplist"
            ).items
        } catch {
            message = friendly(error)
        }
        chartsLoading = false
    }

    func loadToplistTracks(_ toplist: ToplistItem) async {
        selectedToplist = toplist
        toplistTracks = []
        chartsLoading = true
        do {
            toplistTracks = try await api.request(
                MediaSyncDTOs.SongSearch.self,
                "GET", "/cottage/listen/discover/toplist/\(toplist.toplistId)/tracks"
            ).items
        } catch {
            message = friendly(error)
        }
        chartsLoading = false
    }

    func closeToplist() {
        selectedToplist = nil
        toplistTracks = []
    }

    func loadHistory() async {
        historyLoading = true
        do {
            history = try await api.request(
                HistoryList.self, "GET", "/cottage/listen/history",
                query: [URLQueryItem(name: "limit", value: "50")]
            ).items
        } catch {
            message = friendly(error)
        }
        historyLoading = false
    }

    func loadLocalTracks() async {
        localLoading = true
        do {
            localTracks = try await api.request(
                SongMetaList.self, "GET", "/cottage/listen/local-tracks"
            ).items
        } catch {
            message = friendly(error)
        }
        localLoading = false
    }

    func deleteLocalTrack(_ song: MediaSyncDTOs.SongMeta) async {
        do {
            try await api.requestVoid("DELETE", "/cottage/listen/local-tracks/\(song.songId)")
            localTracks.removeAll { $0.songId == song.songId }
        } catch {
            message = friendly(error)
        }
    }

    // MARK: NetEase login

    func importCookie(_ raw: String) async {
        let cookie = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cookie.contains("MUSIC_U=") else {
            message = String(localized: "m4.listen.netease.invalid")
            return
        }
        importingCookie = true
        defer { importingCookie = false }
        do {
            try await api.requestVoid(
                "POST", "/cottage/listen/auth/import-cookie",
                body: MediaSyncDTOs.CookieImport(cookie: cookie)
            )
            message = String(localized: "m4.listen.netease.imported")
            loginPanelForced = false
            await loadState(silent: true)
            await loadToplists()
        } catch {
            message = friendly(error)
        }
    }

    // MARK: Errors

    private func friendly(_ error: Error) -> String {
        guard let apiError = error as? APIError else { return error.localizedDescription }
        if case .http(let status, _) = apiError, status == 409 {
            loginPanelForced = true
            return String(localized: "m4.listen.login.required")
        }
        return apiError.message
    }
}

// MARK: - View

private enum ListenTab: String, CaseIterable, Identifiable {
    case search
    case charts
    case history
    case local
    case queue

    var id: String { rawValue }

    var titleKey: LocalizedStringKey {
        switch self {
        case .search: "m4.listen.tab.search"
        case .charts: "m4.listen.tab.charts"
        case .history: "m4.listen.tab.history"
        case .local: "m4.listen.tab.local"
        case .queue: "m4.listen.tab.queue"
        }
    }
}

struct CottageListenView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var model: ListenViewModel?
    @State private var tab: ListenTab = .search

    var body: some View {
        Group {
            if let model {
                content(model)
            } else {
                LoveLoadingView()
            }
        }
        .loveScreenBackground()
        .navigationTitle("m4.listen.title")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if model == nil {
                var uid: String?
                if case .loggedIn(let profile) = environment.session.state { uid = profile.uid }
                model = ListenViewModel(api: environment.api, selfUid: uid)
            }
            model?.start()
        }
        .onDisappear { model?.stop() }
    }

    private func content(_ model: ListenViewModel) -> some View {
        VStack(spacing: 12) {
            if let message = model.message {
                LoveSuccessBanner(message: message)
            }
            if let error = model.error, model.roomState == nil {
                LoveErrorView(message: error) {
                    Task { await model.loadState() }
                }
            } else {
                NowPlayingCard(model: model)
                LyricPanel(model: model)
                    .frame(height: 170)
                if model.needLoginPanel {
                    NeteaseLoginCard(model: model)
                }
                tabPills(model)
                tabContent(model)
                    .frame(maxHeight: .infinity)
            }
        }
        .padding(16)
    }

    private func tabPills(_ model: ListenViewModel) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ListenTab.allCases) { item in
                    Button {
                        tab = item
                    } label: {
                        Text(item.titleKey)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(tab == item ? .white : LoveTheme.primaryAccessible)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                tab == item ? AnyShapeStyle(LoveTheme.gradient) : AnyShapeStyle(LoveTheme.surface),
                                in: Capsule()
                            )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func tabContent(_ model: ListenViewModel) -> some View {
        switch tab {
        case .search: SearchTab(model: model)
        case .charts: ChartsTab(model: model)
        case .history: HistoryTab(model: model)
        case .local: LocalTab(model: model)
        case .queue: QueueTab(model: model)
        }
    }
}

// MARK: - Now playing

private struct NowPlayingCard: View {
    let model: ListenViewModel

    var body: some View {
        LoveSoftCard {
            HStack {
                ConnectionBadge(connected: model.connected, partners: model.partners.count)
                Spacer()
                if model.resolvingUrl {
                    ProgressView()
                        .tint(LoveTheme.primaryAccessible)
                }
            }
            if let current = model.current, let songId = current.songId, !songId.isEmpty {
                HStack(spacing: 12) {
                    LoveAsyncImage(url: ServerSettings.mediaURL(current.songMeta?.coverUrl))
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text((current.songMeta?.name ?? "").isEmpty
                             ? String(localized: "m4.listen.unknown.song")
                             : current.songMeta!.name)
                            .font(.headline)
                            .foregroundStyle(LoveTheme.text)
                            .lineLimit(1)
                        Text(current.songMeta?.artistLine ?? "")
                            .font(.footnote)
                            .foregroundStyle(LoveTheme.secondaryText)
                            .lineLimit(1)
                        if let album = current.songMeta?.album, !album.isEmpty {
                            Text(album)
                                .font(.caption2)
                                .foregroundStyle(LoveTheme.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                ListenSeekBar(
                    positionMs: model.positionMs,
                    durationMs: model.durationMs,
                    onSeek: { model.seekTo($0) }
                )
                HStack(spacing: 28) {
                    Button {
                        model.prev()
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.title3)
                            .foregroundStyle(LoveTheme.primaryAccessible)
                    }
                    .accessibilityLabel(Text("m4.listen.prev"))
                    Button {
                        model.playPause()
                    } label: {
                        Image(systemName: current.paused ? "play.circle.fill" : "pause.circle.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(LoveTheme.gradient)
                    }
                    .accessibilityLabel(Text(current.paused ? "m4.listen.play" : "m4.listen.pause"))
                    Button {
                        model.next()
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.title3)
                            .foregroundStyle(LoveTheme.primaryAccessible)
                    }
                    .accessibilityLabel(Text("m4.listen.next"))
                }
                .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "music.note")
                        .font(.title)
                        .foregroundStyle(LoveTheme.secondaryText)
                        .frame(width: 64, height: 64)
                        .background(LoveTheme.outline.opacity(0.3))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("m4.listen.empty.title")
                            .font(.headline)
                            .foregroundStyle(LoveTheme.text)
                        Text("m4.listen.empty.hint")
                            .font(.footnote)
                            .foregroundStyle(LoveTheme.secondaryText)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

private struct ConnectionBadge: View {
    let connected: Bool
    let partners: Int

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(connected ? LoveTheme.mint : LoveTheme.outline)
                .frame(width: 8, height: 8)
            Text(connected
                 ? String(localized: "m4.listen.synced \(partners)")
                 : String(localized: "m4.listen.connecting"))
                .font(.caption)
                .foregroundStyle(LoveTheme.secondaryText)
        }
    }
}

private struct ListenSeekBar: View {
    let positionMs: Int
    let durationMs: Int
    let onSeek: (Int) -> Void

    @State private var dragging = false
    @State private var dragValue: Double = 0

    private var fraction: Double {
        durationMs > 0 ? min(1, max(0, Double(positionMs) / Double(durationMs))) : 0
    }

    var body: some View {
        VStack(spacing: 2) {
            Slider(
                value: Binding(
                    get: { dragging ? dragValue : fraction },
                    set: { dragValue = $0 }
                ),
                onEditingChanged: { editing in
                    if editing {
                        dragValue = fraction
                        dragging = true
                    } else {
                        dragging = false
                        if durationMs > 0 {
                            onSeek(Int(dragValue * Double(durationMs)))
                        }
                    }
                }
            )
            .tint(LoveTheme.primaryAccessible)
            .disabled(durationMs <= 0)
            HStack {
                Text(Self.format(displayMs))
                Spacer()
                Text(Self.format(durationMs))
            }
            .font(.caption2)
            .foregroundStyle(LoveTheme.secondaryText)
        }
    }

    private var displayMs: Int {
        if dragging, durationMs > 0 {
            return Int(dragValue * Double(durationMs))
        }
        return positionMs
    }

    static func format(_ ms: Int) -> String {
        let total = max(0, ms) / 1000
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Lyric

private struct LyricPanel: View {
    let model: ListenViewModel

    private var currentIndex: Int {
        guard !model.lyricLines.isEmpty else { return 0 }
        var index = 0
        for (offset, line) in model.lyricLines.enumerated() where line.timeMs <= model.positionMs {
            index = offset
        }
        return index
    }

    var body: some View {
        Group {
            if model.lyricLoading {
                VStack(spacing: 8) {
                    ProgressView().tint(LoveTheme.primaryAccessible)
                    Text("m4.listen.lyric.loading")
                        .font(.footnote)
                        .foregroundStyle(LoveTheme.secondaryText)
                }
                .frame(maxHeight: .infinity)
            } else if model.lyricKind == "instrumental" {
                Text("m4.listen.lyric.instrumental")
                    .font(.subheadline)
                    .foregroundStyle(LoveTheme.secondaryText)
                    .frame(maxHeight: .infinity)
            } else if model.lyricLines.isEmpty {
                Text("m4.listen.lyric.none")
                    .font(.subheadline)
                    .foregroundStyle(LoveTheme.secondaryText)
                    .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(Array(model.lyricLines.enumerated()), id: \.offset) { offset, line in
                                let active = offset == currentIndex
                                VStack(spacing: 2) {
                                    Text(line.text)
                                        .font(active ? .body.weight(.semibold) : .subheadline)
                                        .foregroundStyle(active ? LoveTheme.primaryAccessible : LoveTheme.secondaryText)
                                        .multilineTextAlignment(.center)
                                    if let translation = line.translation, !translation.isEmpty {
                                        Text(translation)
                                            .font(.caption)
                                            .foregroundStyle(LoveTheme.secondaryText)
                                            .multilineTextAlignment(.center)
                                    }
                                }
                                .id(offset)
                            }
                        }
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: currentIndex) { _, newValue in
                        withAnimation {
                            proxy.scrollTo(newValue, anchor: .center)
                        }
                    }
                }
            }
        }
        .background(LoveTheme.surface.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - NetEase login

private struct NeteaseLoginCard: View {
    let model: ListenViewModel
    @State private var cookieText = ""

    var body: some View {
        LoveSoftCard {
            Text("m4.listen.netease.title")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(LoveTheme.text)
            Text("m4.listen.netease.hint")
                .font(.footnote)
                .foregroundStyle(LoveTheme.secondaryText)
            HStack(spacing: 6) {
                ForEach(model.partners, id: \.userUid) { partner in
                    LovePill(
                        text: partner.nickname + " · " + String(
                            localized: partner.neteaseLoggedIn
                                ? "m4.listen.netease.on" : "m4.listen.netease.off"
                        ),
                        tint: partner.neteaseLoggedIn ? LoveTheme.mint : LoveTheme.outline
                    )
                }
            }
            TextEditor(text: $cookieText)
                .font(.footnote)
                .frame(height: 72)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(LoveTheme.background.opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(LoveTheme.outline, lineWidth: 1)
                }
                .overlay(alignment: .topLeading) {
                    if cookieText.isEmpty {
                        Text("m4.listen.netease.paste")
                            .font(.footnote)
                            .foregroundStyle(LoveTheme.secondaryText.opacity(0.6))
                            .padding(12)
                            .allowsHitTesting(false)
                    }
                }
            LovePrimaryButton(
                titleKey: "m4.listen.netease.import",
                loading: model.importingCookie,
                enabled: cookieText.contains("MUSIC_U=")
            ) {
                Task { await model.importCookie(cookieText) }
            }
        }
    }
}

// MARK: - Tabs

private struct SearchTab: View {
    let model: ListenViewModel

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                TextField("m4.listen.search.placeholder", text: Binding(
                    get: { model.searchKeyword },
                    set: { model.searchKeyword = $0 }
                ))
                .onSubmit { Task { await model.search() } }
                .submitLabel(.search)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(LoveTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Button {
                    Task { await model.search() }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(LoveTheme.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            if model.searchLoading {
                ProgressView()
                    .tint(LoveTheme.primaryAccessible)
                    .frame(maxWidth: .infinity)
            } else if model.searchResults.isEmpty {
                LoveEmptyState(
                    systemImage: "music.quarternote.3",
                    titleKey: "m4.listen.tab.search",
                    messageKey: model.searchKeyword.isEmpty
                        ? "m4.listen.search.hint" : "m4.listen.search.empty"
                )
            } else {
                SongList(songs: model.searchResults, model: model)
            }
        }
    }
}

private struct ChartsTab: View {
    let model: ListenViewModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if let selected = model.selectedToplist {
                    HStack {
                        Button {
                            model.closeToplist()
                        } label: {
                            Label("m4.listen.back", systemImage: "chevron.left")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(LoveTheme.primaryAccessible)
                        }
                        Spacer()
                        Text(selected.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(LoveTheme.text)
                            .lineLimit(1)
                        Spacer()
                        LovePill(text: String(localized: "m4.listen.tracks.count \(model.toplistTracks.count)"))
                    }
                    .padding(.horizontal, 4)
                    if model.chartsLoading {
                        ProgressView().tint(LoveTheme.primaryAccessible)
                    }
                    ForEach(model.toplistTracks) { song in
                        SongRow(song: song, model: model)
                    }
                } else if model.chartsLoading, model.toplists.isEmpty {
                    ProgressView()
                        .tint(LoveTheme.primaryAccessible)
                        .padding(.top, 24)
                } else if model.toplists.isEmpty {
                    LoveEmptyState(
                        systemImage: "chart.bar.fill",
                        titleKey: "m4.listen.tab.charts",
                        messageKey: "m4.listen.charts.empty"
                    )
                } else {
                    ForEach(model.toplists) { toplist in
                        Button {
                            Task { await model.loadToplistTracks(toplist) }
                        } label: {
                            LoveSoftCard {
                                HStack(spacing: 12) {
                                    LoveAsyncImage(url: ServerSettings.mediaURL(toplist.coverUrl))
                                        .frame(width: 48, height: 48)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(toplist.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(LoveTheme.text)
                                            .lineLimit(1)
                                        Text([toplist.updateFrequency, String(localized: "m4.listen.tracks.count \(toplist.trackCount)")]
                                            .compactMap { $0 }
                                            .joined(separator: " · "))
                                            .font(.caption)
                                            .foregroundStyle(LoveTheme.secondaryText)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(LoveTheme.outline)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

private struct HistoryTab: View {
    let model: ListenViewModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if model.historyLoading, model.history.isEmpty {
                    ProgressView()
                        .tint(LoveTheme.primaryAccessible)
                        .padding(.top, 24)
                } else if model.history.isEmpty {
                    LoveEmptyState(
                        systemImage: "clock.arrow.circlepath",
                        titleKey: "m4.listen.tab.history",
                        messageKey: "m4.listen.history.empty"
                    )
                } else {
                    ForEach(model.history) { row in
                        LoveSoftCard {
                            HStack(spacing: 12) {
                                LoveAsyncImage(url: ServerSettings.mediaURL(row.coverUrl))
                                    .frame(width: 46, height: 46)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.name.isEmpty ? String(localized: "m4.listen.unknown.song") : row.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(LoveTheme.text)
                                        .lineLimit(1)
                                    Text(row.artistLine)
                                        .font(.caption)
                                        .foregroundStyle(LoveTheme.secondaryText)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Button {
                                    model.playNow(
                                        songId: row.songId, name: row.name, artists: row.artists,
                                        album: row.album, durationMs: row.durationMs, coverUrl: row.coverUrl
                                    )
                                } label: {
                                    Image(systemName: "play.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(LoveTheme.primaryAccessible)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .refreshable { await model.loadHistory() }
    }
}

private struct LocalTab: View {
    let model: ListenViewModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if model.localLoading, model.localTracks.isEmpty {
                    ProgressView()
                        .tint(LoveTheme.primaryAccessible)
                        .padding(.top, 24)
                } else if model.localTracks.isEmpty {
                    LoveEmptyState(
                        systemImage: "waveform",
                        titleKey: "m4.listen.tab.local",
                        messageKey: "m4.listen.local.empty"
                    )
                } else {
                    ForEach(model.localTracks) { song in
                        SongRow(song: song, model: model, trailing: {
                            AnyView(
                                Image(systemName: "trash")
                                    .font(.footnote)
                                    .foregroundStyle(LoveTheme.rose)
                            )
                        }, trailingAction: {
                            Task { await model.deleteLocalTrack(song) }
                        })
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .refreshable { await model.loadLocalTracks() }
    }
}

private struct QueueTab: View {
    let model: ListenViewModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack {
                    LovePill(text: String(localized: "m4.listen.tracks.count \(model.queue.count)"))
                    Spacer()
                    Button("m4.listen.queue.clear") {
                        model.clearQueue()
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(LoveTheme.rose)
                    .disabled(model.queue.isEmpty)
                }
                .padding(.horizontal, 4)
                if model.queue.isEmpty {
                    LoveEmptyState(
                        systemImage: "list.bullet",
                        titleKey: "m4.listen.tab.queue",
                        messageKey: "m4.listen.queue.empty"
                    )
                } else {
                    ForEach(Array(model.queue.enumerated()), id: \.offset) { index, song in
                        LoveSoftCard {
                            HStack(spacing: 12) {
                                Text("\(index + 1)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(LoveTheme.primaryAccessible)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(song.name.isEmpty ? String(localized: "m4.listen.unknown.song") : song.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(LoveTheme.text)
                                        .lineLimit(1)
                                    Text(song.artistLine)
                                        .font(.caption)
                                        .foregroundStyle(LoveTheme.secondaryText)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Button {
                                    model.removeQueue(at: index)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(LoveTheme.rose)
                                }
                                .buttonStyle(.plain)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { model.playNow(song) }
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

// MARK: - Song rows

private struct SongList: View {
    let songs: [MediaSyncDTOs.SongMeta]
    let model: ListenViewModel

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(songs) { song in
                    SongRow(song: song, model: model)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// Reusable library row: tap = play now, plus = queue append.
private struct SongRow: View {
    let song: MediaSyncDTOs.SongMeta
    let model: ListenViewModel
    var trailingIcon: AnyView?
    var trailingAction: (() -> Void)?

    init(
        song: MediaSyncDTOs.SongMeta,
        model: ListenViewModel,
        trailing: (() -> AnyView)? = nil,
        trailingAction: (() -> Void)? = nil
    ) {
        self.song = song
        self.model = model
        self.trailingIcon = trailing.map { $0() }
        self.trailingAction = trailingAction
    }

    var body: some View {
        LoveSoftCard {
            HStack(spacing: 12) {
                LoveAsyncImage(url: ServerSettings.mediaURL(song.coverUrl))
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.name.isEmpty ? String(localized: "m4.listen.unknown.song") : song.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(LoveTheme.text)
                        .lineLimit(1)
                    Text(song.artistLine)
                        .font(.caption)
                        .foregroundStyle(LoveTheme.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button {
                    model.playNow(song)
                } label: {
                    Image(systemName: "play.fill")
                        .font(.subheadline)
                        .foregroundStyle(LoveTheme.primaryAccessible)
                }
                .buttonStyle(.plain)
                Button {
                    model.appendQueue(song)
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.subheadline)
                        .foregroundStyle(LoveTheme.primaryAccessible.opacity(0.7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("m4.listen.queue.added"))
                if let trailingIcon {
                    Button {
                        trailingAction?()
                    } label: {
                        trailingIcon
                    }
                    .buttonStyle(.plain)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { model.playNow(song) }
        }
    }
}
