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

export interface Page<T> {
  items: T[];
  total: number;
}

export interface ReadAllResult {
  updated: number;
}

// Auth

export interface LoginRequest {
  username: string;
  password: string;
  totp_code?: string;
}

export interface TokenResponse {
  access_token?: string;
  token_type?: string;
  expires_in?: number;
  role?: string;
}

export interface UserProfile {
  uid: string;
  username: string;
  nickname: string;
  avatar?: string | null;
  role: string;
}

export interface BootstrapStatus {
  bootstrapped: boolean;
}

export interface BootstrapRegisterRequest {
  username: string;
  password: string;
  nickname: string;
  role: string;
  site_name?: string;
  love_start_date?: string;
}

export interface RegisterRequest {
  username: string;
  password: string;
  nickname: string;
  role: string;
}

export interface PasswordRecoveryRequest {
  username: string;
  new_password: string;
}

export interface PartnerUpdateRequest {
  nickname?: string;
}

export interface HealthResponse {
  app?: string;
  database?: string;
  redis?: string;
}

// Dashboard

export interface LoveClock {
  days: number;
  hours: number;
  minutes: number;
  seconds: number;
}

export interface DashboardStats {
  article_count: number;
  album_count: number;
  event_count: number;
  message_count: number;
}

export interface CoupleMember {
  role?: string | null;
  nickname?: string | null;
  avatar?: string | null;
}

export interface CoupleInfo {
  partner_a?: CoupleMember | null;
  partner_b?: CoupleMember | null;
}

export interface Dashboard {
  love_clock: LoveClock;
  stats: DashboardStats;
  couple: CoupleInfo;
  recent_events: Event[];
  latest_articles: ArticleSummary[];
  latest_albums: AlbumSummary[];
  latest_messages: Message[];
}

export interface OnThisDayArticle {
  aid: string;
  title: string;
  excerpt?: string | null;
  created_at: string;
}

export interface OnThisDayAlbum {
  alb_id: string;
  title: string;
  cover_url?: string | null;
  created_at: string;
}

export interface OnThisDaySong {
  song_id: string;
  name: string;
  artists: string[];
  cover_url?: string | null;
  played_at: string;
}

export interface OnThisDayTotals {
  articles: number;
  albums: number;
  songs: number;
}

export interface OnThisDayYear {
  year: number;
  articles: OnThisDayArticle[];
  albums: OnThisDayAlbum[];
  songs: OnThisDaySong[];
  totals: OnThisDayTotals;
}

export interface OnThisDay {
  date: string;
  years: OnThisDayYear[];
  totals: OnThisDayTotals;
}

// Events

export interface Event {
  eid: string;
  title: string;
  date: string;
  type: string;
  creator_uid: string;
  creator_nickname: string;
  is_important: boolean;
  is_yearly_repeat: boolean;
  visibility: string;
  tags: string[];
  next_occurrence_days?: number | null;
  created_at: string;
}

export interface EventUpsert {
  title: string;
  date: string;
  type: string;
  is_important: boolean;
  is_yearly_repeat: boolean;
  visibility: string;
  tags: string[];
}

// Comments

export interface CommentNode {
  cid: string;
  parent_cid?: string | null;
  content: string;
  author_uid: string;
  author_nickname: string;
  mention_uids: string[];
  created_at: string;
  replies: CommentNode[];
}

export interface CommentCreate {
  content: string;
  parent_cid?: string;
}

// Articles

export interface ArticleSummary {
  aid: string;
  title: string;
  excerpt?: string | null;
  cover_url?: string | null;
  status: string;
  is_encrypted: boolean;
  is_co_created: boolean;
  partner_can_edit: boolean;
  visibility: string;
  requires_password: boolean;
  tags: string[];
  version: number;
  author_uid: string;
  author_nickname: string;
  published_at?: string | null;
  created_at: string;
  collaborator_uids: string[];
}

export interface ArticleBlock {
  bid: string;
  block_type: string;
  content: string;
  sort_order: number;
  author_uid: string;
  author_nickname: string;
}

export interface ArticleDetail {
  aid: string;
  title: string;
  excerpt?: string | null;
  cover_url?: string | null;
  status: string;
  is_encrypted: boolean;
  is_co_created: boolean;
  partner_can_edit: boolean;
  visibility: string;
  requires_password: boolean;
  tags: string[];
  version: number;
  author_uid: string;
  author_nickname: string;
  published_at?: string | null;
  created_at: string;
  collaborator_uids: string[];
  blocks: ArticleBlock[];
  comments: CommentNode[];
}

export interface ArticleBlockInput {
  bid?: string | null;
  block_type: string;
  content: string;
  sort_order: number;
}

export interface ArticleUpsert {
  title: string;
  excerpt?: string | null;
  status: string;
  is_encrypted: boolean;
  is_co_created: boolean;
  partner_can_edit: boolean;
  visibility: string;
  cover_url?: string | null;
  tags: string[];
  blocks: ArticleBlockInput[];
}

export interface ContentVersion {
  vid: string;
  content_type: string;
  content_id: string;
  version: number;
  title?: string | null;
  snapshot?: Object | null;
  note?: string | null;
  actor_uid?: string | null;
  actor_nickname?: string | null;
  created_at: string;
}

export interface ContentVersionList {
  items: ContentVersion[];
  total: number;
}

// Albums

export interface AlbumSummary {
  alb_id: string;
  title: string;
  description?: string | null;
  cover_url?: string | null;
  is_encrypted: boolean;
  is_public: boolean;
  visibility: string;
  requires_password: boolean;
  tags: string[];
  author_uid: string;
  author_nickname: string;
  media_count: number;
  created_at: string;
}

export interface AlbumMedia {
  media_id: string;
  media_type: string;
  file_url: string;
  thumbnail_url?: string | null;
  file_size?: number | null;
  mime_type?: string | null;
  is_encrypted: boolean;
}

export interface AlbumDetail {
  alb_id: string;
  title: string;
  description?: string | null;
  cover_url?: string | null;
  is_encrypted: boolean;
  is_public: boolean;
  visibility: string;
  requires_password: boolean;
  tags: string[];
  author_uid: string;
  author_nickname: string;
  media_count: number;
  created_at: string;
  media_items: AlbumMedia[];
  comments: CommentNode[];
}

export interface AlbumMediaInput {
  media_type: string;
  file_url: string;
  thumbnail_url?: string | null;
  file_size?: number | null;
  mime_type?: string | null;
  is_encrypted: boolean;
}

export interface AlbumUpsert {
  title: string;
  description?: string | null;
  cover_url?: string | null;
  is_encrypted: boolean;
  is_public: boolean;
  visibility: string;
  tags: string[];
  media_items: AlbumMediaInput[];
}

// Messages

export interface Message {
  msg_id: string;
  content: string;
  is_public: boolean;
  tags: string[];
  is_deleted: boolean;
  version: number;
  created_at: string;
  updated_at: string;
  author_uid?: string | null;
  author_nickname?: string | null;
  visitor_name?: string | null;
}

export interface MessageCreate {
  content: string;
  is_public: boolean;
  tags: string[];
}

export interface MessagePatch {
  content?: string;
  is_public?: boolean;
}

// Timeline

export interface Moment {
  mid: string;
  author_uid: string;
  author_nickname: string;
  content: string;
  media_urls: string[];
  audio_url?: string | null;
  audio_duration_sec?: number | null;
  location?: string | null;
  visibility: string;
  tags: string[];
  timestamp: string;
  comments: CommentNode[];
}

export interface TimelineList {
  items: Moment[];
  page: number;
  page_size: number;
  total: number;
  has_next: boolean;
  sort: string;
}

export interface MomentCreate {
  content: string;
  media_urls: string[];
  visibility: string;
}

// Search

export interface SearchResultItem {
  type: string;
  id: string;
  title: string;
  snippet: string;
  url: string;
  date: string;
  tags: string[];
  visibility: string;
  is_encrypted: boolean;
  author_nickname?: string | null;
}

export interface SearchResponse {
  items: SearchResultItem[];
  total: number;
  page: number;
  page_size: number;
}

// Notifications

export interface AppNotification {
  nid: string;
  type: string;
  title: string;
  body?: string | null;
  link?: string | null;
  source_type?: string | null;
  source_id?: string | null;
  is_read: boolean;
  created_at: string;
  read_at?: string | null;
}

export interface NotificationList {
  items: AppNotification[];
  total: number;
  unread_count: number;
}

// Upload / capsules

export interface UploadResult {
  url: string;
  thumbnail_url?: string | null;
  file_name: string;
  content_type: string;
  size: number;
}

export interface Capsule {
  uuid: string;
  content?: string | null;
  open_at: string;
  created_at: string;
  author_uid: string;
  author_nickname: string;
  is_open: boolean;
  has_media: boolean;
  media_type?: string | null;
  media_duration_sec?: number | null;
  media_url?: string | null;
}

export interface CapsuleCreate {
  content: string;
  open_at: string;
}

// Cottage chat / keys

export interface ChatKeyMeta {
  initialized: boolean;
  salt?: string | null;
  kdf?: string | null;
  kdf_hash?: string | null;
  iterations?: number | null;
  algo?: string | null;
  verifier_iv?: string | null;
  verifier_cipher?: string | null;
  needs_re_encrypt?: boolean | null;
}

export interface ChatKeySetup {
  salt: string;
  kdf: string;
  kdf_hash: string;
  iterations: number;
  algo: string;
  verifier_iv: string;
  verifier_cipher: string;
  verifier_hash: string;
}

export interface ChatKeyVerify {
  proof_iv: string;
  proof_cipher: string;
}

export interface ReplyPreview {
  mid: string;
  sender_nickname: string;
  type: string;
  content?: string | null;
  is_recalled: boolean;
}

export interface ChatMessage {
  id: number;
  mid: string;
  sender_uid: string;
  sender_nickname: string;
  is_self: boolean;
  type: string;
  content?: string | null;
  media_url?: string | null;
  audio_duration_sec?: number | null;
  is_favorite: boolean;
  is_future: boolean;
  is_recalled: boolean;
  can_recall: boolean;
  recalled_at?: string | null;
  reply_to?: ReplyPreview | null;
  read_at?: string | null;
  visible_at?: string | null;
  created_at: string;
  is_encrypted: boolean;
  iv?: string | null;
  ciphertext?: string | null;
  algo?: string | null;
}

export interface ChatHistory {
  items: ChatMessage[];
  has_more: boolean;
  first_unread_mid?: string | null;
  next_before_id?: number | null;
}

export interface ChatSend {
  type: string;
  content?: string | null;
  media_url?: string | null;
  audio_duration_sec?: number | null;
  visible_at?: string | null;
  reply_to_mid?: string | null;
  is_encrypted: boolean;
  iv?: string | null;
  ciphertext?: string | null;
  algo?: string | null;
}

export interface ChatState {
  partner_uid: string;
  partner_nickname: string;
  partner_online: boolean;
  partner_online_since?: string | null;
  partner_last_active_at?: string | null;
  self_online: boolean;
  unread: number;
}

export interface PinnedQuote {
  mid: string;
  content: string;
  sender_nickname: string;
  created_at: string;
}

// Mood / check-in / wishes / questions

export interface Mood {
  mid: string;
  author_uid: string;
  author_nickname: string;
  is_self: boolean;
  mood_date: string;
  mood: string;
  emoji?: string | null;
  note?: string | null;
  created_at: string;
  updated_at: string;
}

export interface MoodCreate {
  mood: string;
  emoji?: string | null;
  note?: string | null;
  mood_date?: string | null;
}

export interface TodayMoods {
  mine?: Mood | null;
  partner?: Mood | null;
}

export interface MoodCalendar {
  year: number;
  month: number;
  items: Mood[];
}

export interface CheckIn {
  cid: string;
  author_uid: string;
  author_nickname: string;
  content?: string | null;
  media_urls: string[];
  location_text?: string | null;
  location_status: string;
  location_provider?: string | null;
  created_at: string;
}

export interface CheckInCreate {
  content?: string | null;
  media_urls: string[];
}

export interface CheckInList {
  items: CheckIn[];
  page: number;
  page_size: number;
  total: number;
  has_next: boolean;
}

export interface Wish {
  wid: string;
  title: string;
  description?: string | null;
  category?: string | null;
  status: string;
  priority: number;
  target_date?: string | null;
  author_uid: string;
  author_nickname: string;
  completed_at?: string | null;
  completed_by_uid?: string | null;
  completed_by_nickname?: string | null;
  created_at: string;
}

export interface WishCreate {
  title: string;
  description?: string | null;
  category?: string | null;
  target_date?: string | null;
  priority: number;
}

export interface WishList {
  items: Wish[];
  total: number;
  pending: number;
  completed: number;
}

export interface QuestionAnswer {
  aid?: string | null;
  author_uid: string;
  author_nickname: string;
  is_self: boolean;
  answered: boolean;
  content_visible: boolean;
  content?: string | null;
  created_at?: string | null;
  updated_at?: string | null;
}

export interface DailyQuestion {
  qid: string;
  question_date: string;
  prompt: string;
  author_uid: string;
  author_nickname: string;
  revealed: boolean;
  answered_count: number;
  partner_count: number;
  answers: QuestionAnswer[];
  created_at: string;
  updated_at: string;
}

export interface TodayQuestion {
  item?: DailyQuestion | null;
}

export interface QuestionCreate {
  prompt: string;
}

export interface QuestionAnswerBody {
  content: string;
}

// Achievements / taps / AI

export interface CoupleLevel {
  level: number;
  title: string;
  points: number;
  next_level_points?: number | null;
  next_level_title?: string | null;
  progress_percent: number;
}

export interface BadgeProgress {
  code: string;
  name: string;
  description: string;
  icon: string;
  category: string;
  tier: string;
  achieved: boolean;
  current: number;
  next_target?: number | null;
}

export interface Achievements {
  generated_at: string;
  stats: Record<string, number>;
  level: CoupleLevel;
  badges: BadgeProgress[];
}

export interface Tap {
  tid: string;
  kind: string;
  from_uid: string;
  from_nickname: string;
  to_uid: string;
  to_nickname: string;
  created_at: string;
}

export interface TapCreate {
  kind: string;
}

export interface TapList {
  items: Tap[];
  total_kept: number;
}

export interface AIStatus {
  enabled: boolean;
  chat_model?: string | null;
  embedding_model?: string | null;
  features: string[];
}

export interface PolishRequest {
  content: string;
  mode: string;
}

export interface PolishResponse {
  text: string;
}

export interface SemanticSearchRequest {
  query: string;
  top_k: number;
}

export interface SemanticSearchResult {
  aid: string;
  title: string;
  snippet: string;
  score: number;
  updated_at?: string | null;
}

export interface SemanticSearchResponse {
  query: string;
  results: SemanticSearchResult[];
  indexed_count: number;
}

export interface MonthlyReportAIRequest {
  year: number;
  month: number;
}

export interface MonthlyReportAIResponse {
  year: number;
  month: number;
  text: string;
}

export interface QuestionsRequest {
  count: number;
}

export interface QuestionsResponse {
  questions: string[];
}

// Care / account

export interface VaultMeta {
  initialized: boolean;
  salt?: string | null;
  kdf?: string | null;
  kdf_hash?: string | null;
  iterations?: number | null;
  algo?: string | null;
  verifier_iv?: string | null;
  verifier_cipher?: string | null;
}

export interface VaultSetup {
  salt: string;
  kdf: string;
  kdf_hash: string;
  iterations: number;
  algo: string;
  verifier_iv: string;
  verifier_cipher: string;
}

export interface VaultEntry {
  vid: string;
  iv: string;
  ciphertext: string;
  author_uid: string;
  created_at: string;
  updated_at: string;
}

export interface VaultCipherBody {
  iv: string;
  ciphertext: string;
  expected_key_salt?: string;
}

export interface VaultEnvelope {
  title: string;
  body: string;
}

export interface VaultRekeyEntry {
  vid: string;
  iv: string;
  ciphertext: string;
  expected_updated_at?: string;
}

export interface VaultRekey {
  salt: string;
  kdf: string;
  kdf_hash: string;
  iterations: number;
  algo: string;
  verifier_iv: string;
  verifier_cipher: string;
  entries: VaultRekeyEntry[];
}

export interface Period {
  pcid: string;
  start_date: string;
  end_date?: string | null;
  note?: string | null;
  length_days?: number | null;
  author_uid: string;
  author_nickname: string;
  created_at: string;
}

export interface PeriodUpsert {
  start_date: string;
  end_date?: string | null;
  note?: string | null;
}

export interface PeriodList {
  items: Period[];
  total: number;
}

export interface PeriodSummary {
  cycle_count: number;
  avg_cycle_days?: number | null;
  avg_period_days?: number | null;
  last_start?: string | null;
  last_end?: string | null;
  predicted_next_start?: string | null;
  predicted_days_until?: number | null;
  phase: string;
}

export interface FootprintCity {
  city: string;
  count: number;
  first_at?: string | null;
  last_at?: string | null;
}

export interface FootprintRecent {
  city: string;
  author_nickname: string;
  created_at: string;
}

export interface Footprints {
  cities: FootprintCity[];
  total_cities: number;
  total_checkins: number;
  recent: FootprintRecent[];
}

export interface MonthlyStats {
  checkins: number;
  moods: number;
  questions: number;
  answers: number;
  chat_messages: number;
  wishes_created: number;
  wishes_completed: number;
  plans_created: number;
  plans_completed: number;
  reminders_created: number;
}

export interface MoodCount {
  mood: string;
  emoji?: string | null;
  count: number;
}

export interface ReportHighlight {
  kind: string;
  title: string;
  subtitle?: string | null;
  occurred_at?: string | null;
}

export interface MonthlyReport {
  year: number;
  month: number;
  start_date: string;
  end_date: string;
  generated_at: string;
  stats: MonthlyStats;
  top_moods: MoodCount[];
  highlights: ReportHighlight[];
}

export interface AnnualStats {
  articles: number;
  albums: number;
  photos: number;
  checkins: number;
  messages: number;
  songs_played: number;
  songs_minutes: number;
  capsules_created: number;
  wishes_completed: number;
}

export interface AnnualMonth {
  month: number;
  articles: number;
  songs: number;
  checkins: number;
}

export interface TopSong {
  song_id: string;
  name: string;
  artists?: string[] | null;
  cover_url?: string | null;
  play_count: number;
}

export interface AnnualReport {
  year: number;
  couple_since?: string | null;
  days_together: number;
  stats: AnnualStats;
  monthly: AnnualMonth[];
  top_songs: TopSong[];
  highlights: string[];
}

export interface RecycleItem {
  id: string;
  type: string;
  title: string;
  deleted_at: string;
}

export interface RecycleList {
  items: RecycleItem[];
  total: number;
}

export interface PrivacyCounts {
  'public'?: number | null;
  signed_in?: number | null;
  partners?: number | null;
  author_only?: number | null;
  password?: number | null;
  end_to_end_encrypted?: number | null;
  server_readable?: number | null;
  server_masked?: number | null;
}

export interface PrivacyModule {
  key: string;
  label: string;
  total: number;
  access?: PrivacyCounts | null;
  protection?: PrivacyCounts | null;
  manage_path?: string | null;
  note?: string | null;
}

export interface PrivacyEncryption {
  scope: string;
  label: string;
  initialized: boolean;
  algorithm?: string | null;
  kdf?: string | null;
  iterations?: number | null;
  item_count: number;
  encrypted_count: number;
  manage_path?: string | null;
}

export interface PrivacyAccount {
  uid: string;
  nickname: string;
  last_login_at?: string | null;
  last_login_ip?: string | null;
  password_changed_at?: string | null;
  session_version: number;
}

export interface PrivacySummary {
  generated_at: string;
  totals?: PrivacyCounts | null;
  protection?: PrivacyCounts | null;
  modules: PrivacyModule[];
  encryption: PrivacyEncryption[];
  account: PrivacyAccount;
}

export interface SecurityProfile {
  uid: string;
  username: string;
  nickname: string;
  role: string;
  login_failed_count: number;
  login_freeze_until?: string | null;
  password_changed_at?: string | null;
  session_version: number;
  last_login_ip?: string | null;
  last_login_at?: string | null;
}

export interface SecurityUserList {
  items: SecurityProfile[];
  total: number;
}

export interface LoginDevice {
  did: string;
  device_name: string;
  ip?: string | null;
  user_agent?: string | null;
  first_seen_at?: string | null;
  last_login_at?: string | null;
}

export interface TotpSetup {
  secret: string;
  uri: string;
}

export interface TotpStatus {
  enabled: boolean;
  recovery_codes_remaining: number;
}

export interface TotpEnabled {
  enabled: boolean;
  recovery_codes: string[];
}

export interface SiteSettings {
  site_name: string;
  love_start_date?: string | null;
  allow_registration: boolean;
  partner_a_avatar?: string | null;
  partner_b_avatar?: string | null;
}

export interface SettingsPutBody {
  site_name?: string;
  love_start_date?: string;
  allow_registration?: boolean;
  partner_a_avatar?: string;
  partner_b_avatar?: string;
}

export interface ChangePasswordBody {
  old_password: string;
  new_password: string;
}

export interface ConfirmBody {
  confirm: boolean;
}

export interface TotpCodeBody {
  code: string;
}

export interface TotpDisableBody {
  code: string;
  password: string;
}

// Route params
export interface ArticleDetailParam {
  aid: string;
}

export interface ArticleEditorParam {
  aid?: string;
}

export interface ArticleVersionsParam {
  aid: string;
}

export interface AlbumDetailParam {
  albId: string;
}

export interface AlbumEditorParam {
  albId?: string;
}

export interface GameBoardParam {
  game: string;
}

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
