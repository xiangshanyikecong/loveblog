/*
 * Love Journal - a private journal + blog + real-time interaction platform for couples.
 * Copyright (C) 2026 Love Journal Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as published
 * by the Free Software Foundation, version 3 of the License.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Affero General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

// Listen / watch

export interface SongMeta {
  song_id: string;
  name: string;
  artists?: string[] | null;
  album?: string | null;
  duration_ms?: number | null;
  cover_url?: string | null;
}

export interface ListenCurrent {
  song_id?: string | null;
  song_meta?: SongMeta | null;
  paused: boolean;
  position_ms: number;
  started_by?: string | null;
  event_seq?: number | null;
  server_ts_ms?: number | null;
}

export interface ListenPartner {
  user_uid: string;
  nickname: string;
  netease_logged_in: boolean;
}

export interface ListenState {
  event_seq: number;
  current?: ListenCurrent | null;
  queue: SongMeta[];
  partners: ListenPartner[];
}

export interface SongSearch {
  items: SongMeta[];
  page: number;
  page_size: number;
  has_next: boolean;
}

export interface SongUrl {
  song_id: string;
  url?: string | null;
  expires_at_ms?: number | null;
  provider?: string | null;
  error_kind?: string | null;
}

export interface SongLyricLine {
  time_ms: number;
  text: string;
  trans?: string | null;
}

export interface SongLyric {
  song_id: string;
  lines: SongLyricLine[];
  kind: string;
}

export interface ListenHistoryRow {
  song_id: string;
  name: string;
  artists?: string[] | null;
  album?: string | null;
  duration_ms?: number | null;
  cover_url?: string | null;
  played_at_ms: number;
  started_by_uid: string;
}

export interface ListenHistoryList {
  items: ListenHistoryRow[];
}

export interface ToplistItem {
  toplist_id: string;
  name: string;
  cover_url?: string | null;
  update_frequency?: string | null;
  track_count: number;
}

export interface ToplistList {
  items: ToplistItem[];
}

export interface SongMetaList {
  items: SongMeta[];
}

export interface CookieImport {
  cookie: string;
}

export interface WatchBookmark {
  bid: string;
  position_ms: number;
  label: string;
  created_at: string;
  created_by_uid: string;
}

export interface WatchSource {
  wsid: string;
  title: string;
  kind: string;
  url: string;
  poster_url?: string | null;
  size_bytes?: number | null;
  author_uid: string;
  author_nickname: string;
  created_at: string;
  last_position_ms?: number | null;
  last_viewed_at?: string | null;
  bookmarks: WatchBookmark[];
}

export interface WatchSourceList {
  items: WatchSource[];
  total: number;
}

export interface WatchSourceCreate {
  title: string;
  url: string;
  poster_url?: string | null;
}

export interface WatchBookmarkPayload {
  bid: string;
  position_ms: number;
  label: string;
  created_at: string;
  created_by_uid: string;
}

export interface WatchSourcePatch {
  last_position_ms?: number;
  bookmarks?: WatchBookmarkPayload[];
}

export interface WatchPartner {
  user_uid: string;
  nickname: string;
  online: boolean;
}

export interface WatchCurrent {
  source_wsid?: string | null;
  source_url?: string | null;
  source_title?: string | null;
  source_kind?: string | null;
  paused: boolean;
  position_ms: number;
  rate: number;
  started_by?: string | null;
  event_seq?: number | null;
  server_ts_ms?: number | null;
}

export interface WatchState {
  current?: WatchCurrent | null;
  partners: WatchPartner[];
}

// Games / draw / canvas

export interface GamePlayer {
  uid: string;
  nickname: string;
  color?: string | null;
  online: boolean;
}

export interface GameLastMove {
  x: number;
  y: number;
  color?: number | null;
}

export interface GameState {
  game_key: string;
  phase?: string | null;
  size?: number | null;
  cells?: number[] | null;
  cols?: number | null;
  rows?: number | null;
  tiles?: number[] | null;
  states?: number[] | null;
  icons?: string[] | null;
  pending?: number[] | null;
  black_score?: number | null;
  white_score?: number | null;
  turn?: string | null;
  turn_uid?: string | null;
  winner?: string | null;
  win_line?: number[][] | null;
  legal_moves?: number[][] | null;
  last_move?: GameLastMove | null;
  move_count?: number | null;
  black_uid?: string | null;
  white_uid?: string | null;
  started_by?: string | null;
  end_reason?: string | null;
  undo_request_by?: string | null;
  seq?: number | null;
  server_ts_ms?: number | null;
  players?: GamePlayer[] | null;
}

export interface GameMatch {
  gmid: string;
  game_key: string;
  black_uid?: string | null;
  black_nickname?: string | null;
  white_uid?: string | null;
  white_nickname?: string | null;
  winner_uid?: string | null;
  is_draw: boolean;
  end_reason?: string | null;
  move_count?: number | null;
  created_at: string;
}

export interface PlayerStat {
  uid: string;
  nickname: string;
  wins: number;
}

export interface MatchList {
  items: GameMatch[];
  total: number;
  draws: number;
  stats: PlayerStat[];
}

export interface StrokeSeg {
  sid: string;
  x0: number;
  y0: number;
  x1: number;
  y1: number;
  color: string;
  size: number;
  eraser?: boolean;
}

export interface Stroke {
  sid: string;
  segs: StrokeSeg[];
}

export interface DrawGuess {
  uid: string;
  text: string;
  correct: boolean;
  ts_ms: number;
}

export interface DrawState {
  game_key?: string | null;
  phase: string;
  a_uid?: string | null;
  b_uid?: string | null;
  drawer_uid?: string | null;
  round?: number | null;
  total_rounds?: number | null;
  scores?: Record<string, number> | null;
  word_len?: number | null;
  word_mask?: string | null;
  revealed_word?: string | null;
  round_started_ms?: number | null;
  round_deadline_ms?: number | null;
  round_duration_sec?: number | null;
  guesses?: DrawGuess[] | null;
  round_winner_uid?: string | null;
  winner_uid?: string | null;
  seq?: number | null;
  server_ts_ms?: number | null;
}

export interface CanvasCollaborator {
  user_uid: string;
  nickname: string;
  stroke_count: number;
}

export interface CanvasArtwork {
  caid: string;
  title?: string | null;
  width: number;
  height: number;
  stroke_count: number;
  author_uid: string;
  author_nickname: string;
  thumb_data_url?: string | null;
  strokes_json?: string | null;
  created_at: string;
  updated_at: string;
  collaborators: CanvasCollaborator[];
}

export interface CanvasPage {
  items: CanvasArtwork[];
  total: number;
  has_next: boolean;
}

export interface StrokeDocument {
  width: number;
  height: number;
  strokes: Stroke[];
}

export interface CanvasSave {
  title?: string;
  strokes_json: string;
  thumb_data_url: string;
  width: number;
  height: number;
  idempotency_key: string;
}

// Life

export interface Coupon {
  cpid: string;
  title: string;
  description?: string | null;
  icon?: string | null;
  status: string;
  author_uid: string;
  author_nickname: string;
  is_mine: boolean;
  redeemed_at?: string | null;
  redeemed_by_uid?: string | null;
  redeemed_by_nickname?: string | null;
  created_at: string;
}

export interface CouponCreate {
  title: string;
  description?: string | null;
  icon?: string | null;
}

export interface CouponList {
  items: Coupon[];
  total: number;
  active: number;
  redeemed: number;
}

export interface LedgerEntry {
  leid: string;
  title: string;
  note?: string | null;
  amount_cents: number;
  category?: string | null;
  split_type: string;
  spent_on: string;
  payer_uid: string;
  payer_nickname: string;
  author_uid: string;
  author_nickname: string;
  created_at: string;
}

export interface LedgerUpsert {
  title: string;
  amount_cents: number;
  note?: string | null;
  category?: string | null;
  payer: string;
  split_type: string;
  spent_on: string;
}

export interface PayerBreakdown {
  uid: string;
  nickname: string;
  paid_cents: number;
}

export interface CategoryBreakdown {
  category: string;
  amount_cents: number;
}

export interface LedgerBalance {
  settled: boolean;
  debtor_uid?: string | null;
  debtor_nickname?: string | null;
  creditor_uid?: string | null;
  creditor_nickname?: string | null;
  amount_cents: number;
}

export interface LedgerSummary {
  month: string;
  total_spent_cents: number;
  entry_count: number;
  by_payer: PayerBreakdown[];
  by_category: CategoryBreakdown[];
  balance: LedgerBalance;
}

export interface LedgerPageResponse {
  items: LedgerEntry[];
  total: number;
  page: number;
  page_size: number;
  has_next: boolean;
}

export interface Reminder {
  rid: string;
  title: string;
  note?: string | null;
  remind_at: string;
  audience: string;
  is_due: boolean;
  is_done: boolean;
  author_uid: string;
  author_nickname: string;
  done_at?: string | null;
  done_by_uid?: string | null;
  done_by_nickname?: string | null;
  created_at: string;
  updated_at: string;
}

export interface ReminderUpsert {
  title: string;
  note?: string | null;
  remind_at: string;
  audience: string;
}

export interface ReminderList {
  items: Reminder[];
  total: number;
  active: number;
  done: number;
  due: number;
}

export interface PlanChecklistItem {
  key?: string | null;
  text: string;
  done: boolean;
}

export interface Plan {
  pid: string;
  title: string;
  description?: string | null;
  location?: string | null;
  plan_date?: string | null;
  status: string;
  priority: number;
  checklist: PlanChecklistItem[];
  author_uid: string;
  author_nickname: string;
  completed_at?: string | null;
  completed_by_uid?: string | null;
  completed_by_nickname?: string | null;
  created_at: string;
  updated_at: string;
}

export interface PlanUpsert {
  title: string;
  description?: string | null;
  location?: string | null;
  plan_date?: string | null;
  priority?: number;
  checklist?: PlanChecklistItem[];
  status?: string;
}

export interface PlanList {
  items: Plan[];
  total: number;
  active: number;
  completed: number;
  cancelled: number;
}

export interface WsEnvelope {
  type?: string;
  payload?: Object | null;
  event_seq?: number | null;
  origin_uid?: string | null;
  server_ts_ms?: number | null;
}
