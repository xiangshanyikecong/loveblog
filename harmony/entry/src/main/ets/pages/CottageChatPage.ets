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

import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { AppEnv } from '../app/AppEnv';
import { ServerSettings } from '../app/ServerSettings';
import { ACTION_CHAT_SEND, OutboxEvents } from '../app/AppEnv';
import { ApiError } from '../core/Format';
import { QueryParam } from '../net/ApiClient';
import { CottageSocket, SocketFrame } from '../app/AppEnv';
import { ChatCrypto, CipherEnvelope, VerifierBundle } from '../core/ChatCrypto';
import { Ids } from '../core/ChatCrypto';
import {
  ChatHistory,
  ChatKeyMeta,
  ChatKeySetup,
  ChatMessage,
  ChatSend,
  ChatState,
  PinnedQuote
} from '../core/Format';
import { Format } from '../core/Format';
import { isoFromLocalDateTime, timeString } from '../core/Format';
import {
  AppIcon,
  LoveEmptyState,
  LoveErrorBanner,
  LoveErrorView,
  LoveImage,
  LoveLoadingView,
  LovePrimaryButton,
  LoveSectionTitle,
  LoveSuccessBanner,
  LoveTextField,
  ModalSheet,
  PageHeader
} from '../design/Components';
import { toast } from '../design/Components';

interface PresencePayload {
  uid?: string;
  online?: boolean;
}

interface PresenceSnapshotPayload {
  online?: string[];
}

interface TypingSignal {
  is_typing: boolean;
}

interface TypingFramePayload {
  uid?: string;
  is_typing?: boolean;
}

interface ChatReadPayload {
  reader_uid?: string;
  read_at?: string;
}

interface PokePayload {
  from_nickname?: string;
  label?: string;
}

interface PokeBody {
  kind: string;
}

interface PinnedQuoteBody {
  mid: string;
}

interface KeyVerifyBody {
  proof_iv: string;
  proof_cipher: string;
}

@Entry
@Component
struct CottageChatPage {
  @State loading: boolean = true;
  @State error: string = '';
  @State connected: boolean = false;
  @State partnerNickname: string = '';
  @State partnerOnline: boolean = false;
  @State partnerTyping: boolean = false;
  @State e2eeStatus: string = 'unknown';
  @State keyWorking: boolean = false;
  @State messages: ChatMessage[] = [];
  @State hasMore: boolean = false;
  @State loadingEarlier: boolean = false;
  @State sending: boolean = false;
  @State draft: string = '';
  @State futureAt: string = '';
  @State futureLabel: string = '';

  @State showKeySheet: boolean = false;
  @State keySheetMode: string = 'setup';
  @State passphraseDraft: string = '';
  @State confirmDraft: string = '';
  @State keyError: string = '';

  @State showScheduleSheet: boolean = false;
  @State scheduleDate: Date = new Date();
  @State scheduleHour: number = 0;
  @State scheduleMinute: number = 0;
  @State scheduleError: string = '';

  private selfUid: string = '';
  private partnerUid: string = '';
  private nextBeforeId: number = -1;
  private meta: ChatKeyMeta | null = null;
  private chatKey: cryptoFramework.SymKey | null = null;
  private decrypted: Map<string, string> = new Map<string, string>();
  private messageIndex: Map<string, ChatMessage> = new Map<string, ChatMessage>();
  private socket: CottageSocket | null = null;
  private typingActive: boolean = false;
  private typingResetTimer: number = -1;
  private outboxSub: number = -1;
  private scroller: Scroller = new Scroller();
  private unlockGeneration: number = 0;
  private pendingPlaintextKey: string = '';
  private pendingPlaintextDraft: string = '';
  private pendingPlaintextFutureAt: string = '';
  private pendingPlaintextFutureLabel: string = '';
  private socketOpenedOnce: boolean = false;
  private socketClosedOnce: boolean = false;
  private bootstrapped: boolean = false;

  aboutToAppear(): void {
    const profile = AppEnv.getInstance().session.profile;
    this.selfUid = profile !== null ? profile.uid : '';
    this.connectSocket();
    this.bootstrap();
    this.outboxSub = OutboxEvents.subscribe((actions: string[]) => {
      if (actions.includes(ACTION_CHAT_SEND)) {
        this.loadHistory();
      }
    });
  }

  aboutToDisappear(): void {
    this.stopTypingIfNeeded();
    if (this.typingResetTimer !== -1) {
      clearTimeout(this.typingResetTimer);
      this.typingResetTimer = -1;
    }
    if (this.outboxSub !== -1) {
      OutboxEvents.unsubscribe(this.outboxSub);
      this.outboxSub = -1;
    }
    if (this.socket !== null) {
      this.socket.close();
      this.socket = null;
    }
  }

  private connectSocket(): void {
    const socket = new CottageSocket(() => ServerSettings.webSocketUrl('/cottage/chat/ws'));
    socket.onOpen = () => {
      this.connected = true;
      const reconnected = this.socketOpenedOnce || this.socketClosedOnce;
      this.socketOpenedOnce = true;
      if (reconnected && this.bootstrapped) {
        this.refreshAfterReconnect();
      }
    };
    socket.onClose = (code: number) => {
      this.connected = false;
      this.socketClosedOnce = true;
    };
    socket.onFrame = (frame: SocketFrame) => {
      this.handleFrame(frame);
    };
    socket.connect();
    this.socket = socket;
  }

  private scrollToBottom(): void {
    setTimeout(() => {
      this.scroller.scrollEdge(Edge.Bottom);
    }, 60);
  }

  private async bootstrap(): Promise<void> {
    await this.loadKeyMeta();
    await this.refreshChatState();
    await this.loadHistory();
    await this.markChatRead();
    this.bootstrapped = true;
    this.loading = false;
  }

  private async refreshAfterReconnect(): Promise<void> {
    await this.loadKeyMeta();
    await this.refreshChatState();
    await this.loadHistory();
    await this.markChatRead();
  }

  private async refreshChatState(): Promise<void> {
    try {
      const state = await AppEnv.getInstance().api.get<ChatState>('/cottage/chat/state');
      this.partnerUid = state.partner_uid;
      this.partnerNickname = state.partner_nickname;
      this.partnerOnline = state.partner_online;
      this.error = '';
    } catch (stateError) {
      this.error = ApiError.describe(stateError as Object);
    }
  }

  private async markChatRead(): Promise<void> {
    try {
      await AppEnv.getInstance().api.postVoid('/cottage/chat/read');
    } catch (readError) {
      // Marking read is best effort.
    }
  }

  private async loadKeyMeta(): Promise<void> {
    try {
      const meta = await AppEnv.getInstance().api.get<ChatKeyMeta>('/cottage/chat/keys/meta');
      this.meta = meta;
      if (meta.initialized) {
        this.e2eeStatus = this.chatKey === null ? 'locked' : 'unlocked';
      } else {
        this.e2eeStatus = 'off';
      }
    } catch (metaError) {
      // State unproven: keep sending blocked.
    }
  }

  private async setupEncryption(passphrase: string): Promise<string> {
    const generation = this.unlockGeneration;
    this.keyWorking = true;
    try {
      const salt = ChatCrypto.randomSaltBase64();
      const key = await ChatCrypto.deriveKey(passphrase, salt, ChatCrypto.defaultIterations);
      const verifier: VerifierBundle = await ChatCrypto.makeVerifier(key);
      const body: ChatKeySetup = {
        salt: salt,
        kdf: 'PBKDF2',
        kdf_hash: 'SHA-256',
        iterations: ChatCrypto.defaultIterations,
        algo: 'AES-GCM',
        verifier_iv: verifier.iv,
        verifier_cipher: verifier.cipher,
        verifier_hash: verifier.hash
      };
      const meta = await AppEnv.getInstance().api.post<ChatKeyMeta>('/cottage/chat/keys/setup', body);
      if (generation !== this.unlockGeneration) {
        return '加密状态已变更，请重试';
      }
      this.meta = meta;
      this.chatKey = key;
      this.e2eeStatus = 'unlocked';
      this.emitMessages();
      toast('端到端加密已启用');
      return '';
    } catch (error) {
      if (error instanceof ApiError && error.status === 409) {
        await this.loadKeyMeta();
        const refreshed = this.meta;
        if (refreshed !== null && refreshed.initialized) {
          this.keySheetMode = 'unlock';
          this.passphraseDraft = '';
          this.confirmDraft = '';
          this.keyError = '';
          toast('对方已设置加密口令，请输入共享口令解锁');
          return '';
        }
        return '已存在加密口令，但刷新加密状态失败，请稍后重试';
      }
      return ApiError.describe(error as Object);
    } finally {
      this.keyWorking = false;
    }
  }

  private async unlockEncryption(passphrase: string): Promise<string> {
    const meta = this.meta;
    if (meta === null || !meta.initialized || meta.salt === null || meta.salt === undefined ||
      meta.iterations === null || meta.iterations === undefined ||
      meta.verifier_iv === null || meta.verifier_iv === undefined ||
      meta.verifier_cipher === null || meta.verifier_cipher === undefined) {
      return '加密元数据不可用，请稍后重试';
    }
    if (meta.iterations < ChatCrypto.defaultIterations) {
      return '加密参数异常：密钥派生迭代次数过低，已阻止解锁';
    }
    if (meta.kdf !== null && meta.kdf !== undefined && meta.kdf !== 'PBKDF2') {
      return '加密参数异常：不支持的密钥派生算法';
    }
    if (meta.kdf_hash !== null && meta.kdf_hash !== undefined && meta.kdf_hash !== 'SHA-256') {
      return '加密参数异常：不支持的摘要算法';
    }
    if (meta.algo !== null && meta.algo !== undefined && meta.algo !== 'AES-GCM') {
      return '加密参数异常：不支持的加密算法';
    }
    const generation = this.unlockGeneration;
    this.keyWorking = true;
    try {
      const key = await ChatCrypto.deriveKey(passphrase, meta.salt, meta.iterations);
      const matches = await ChatCrypto.verifierMatches(key, meta.verifier_iv, meta.verifier_cipher);
      if (generation !== this.unlockGeneration) {
        return '解锁状态已变更，请重试';
      }
      if (!matches) {
        return '口令不正确';
      }
      this.chatKey = key;
      this.e2eeStatus = 'unlocked';
      this.emitMessages();
      try {
        const proof: CipherEnvelope = await ChatCrypto.makeProof(key);
        const verifyBody: KeyVerifyBody = { proof_iv: proof.iv, proof_cipher: proof.ciphertext };
        await AppEnv.getInstance().api.postVoid('/cottage/chat/keys/verify', verifyBody);
      } catch (verifyError) {
        // Local unlock already succeeded; the proof report is advisory.
      }
      return '';
    } catch (error) {
      return ApiError.describe(error as Object);
    } finally {
      this.keyWorking = false;
    }
  }

  private lockEncryption(): void {
    this.unlockGeneration += 1;
    this.chatKey = null;
    this.decrypted.clear();
    if (this.e2eeStatus === 'unlocked') {
      this.e2eeStatus = 'locked';
    }
    this.emitMessages();
  }

  private async loadHistory(): Promise<void> {
    try {
      const page = await AppEnv.getInstance().api.get<ChatHistory>(
        '/cottage/chat/messages', [new QueryParam('limit', '30')]
      );
      for (const message of page.items) {
        this.mergeMessage(message, false);
      }
      this.nextBeforeId = page.next_before_id !== null && page.next_before_id !== undefined ? page.next_before_id : -1;
      this.hasMore = page.has_more;
      this.emitMessages();
      this.error = '';
      this.scrollToBottom();
    } catch (historyError) {
      this.error = ApiError.describe(historyError as Object);
    }
  }

  private async loadEarlier(): Promise<void> {
    if (this.loadingEarlier || !this.hasMore || this.nextBeforeId < 0) {
      return;
    }
    this.loadingEarlier = true;
    try {
      const page = await AppEnv.getInstance().api.get<ChatHistory>('/cottage/chat/messages', [
        new QueryParam('before_id', `${this.nextBeforeId}`),
        new QueryParam('limit', '30')
      ]);
      for (const message of page.items) {
        this.mergeMessage(message, false);
      }
      this.nextBeforeId = page.next_before_id !== null && page.next_before_id !== undefined ? page.next_before_id : -1;
      this.hasMore = page.has_more;
      this.emitMessages();
    } catch (historyError) {
      toast(ApiError.describe(historyError as Object));
    } finally {
      this.loadingEarlier = false;
    }
  }

  private mergeMessage(message: ChatMessage, emit: boolean, complete: boolean = true): void {
    const existing = this.messageIndex.get(message.mid);
    if (existing !== undefined) {
      if (!complete) {
        // WebSocket 帧缺少收藏/未来消息等字段时保留本地已知值。
        message.is_favorite = existing.is_favorite;
        message.is_future = existing.is_future;
        message.can_recall = existing.can_recall;
        message.is_self = existing.is_self;
      }
      if (message.read_at === null || message.read_at === undefined) {
        message.read_at = existing.read_at;
      }
      if (message.content === null || message.content === undefined) {
        message.content = existing.content;
      }
    } else if (!complete) {
      message.is_favorite = false;
      message.is_future = false;
      message.can_recall = false;
      message.is_self = message.sender_uid === this.selfUid;
    }
    this.messageIndex.set(message.mid, message);
    if (emit) {
      this.emitMessages();
    }
  }

  private indexedMessages(): ChatMessage[] {
    const out: ChatMessage[] = [];
    this.messageIndex.forEach((value: ChatMessage) => {
      out.push(value);
    });
    return out;
  }

  private async predecrypt(): Promise<void> {
    const key = this.chatKey;
    const generation = this.unlockGeneration;
    if (key === null || this.e2eeStatus !== 'unlocked') {
      return;
    }
    let changed = false;
    const entries: ChatMessage[] = this.indexedMessages();
    for (const message of entries) {
      if (this.unlockGeneration !== generation || this.chatKey !== key || this.e2eeStatus !== 'unlocked') {
        return;
      }
      if (!message.is_encrypted || message.is_recalled) {
        continue;
      }
      if (message.iv === null || message.iv === undefined || message.ciphertext === null || message.ciphertext === undefined) {
        continue;
      }
      if (this.decrypted.has(message.mid)) {
        continue;
      }
      try {
        const plain = await ChatCrypto.decryptString(key, message.iv, message.ciphertext);
        if (this.unlockGeneration !== generation || this.chatKey !== key || this.e2eeStatus !== 'unlocked') {
          return;
        }
        this.decrypted.set(message.mid, plain);
        changed = true;
      } catch (decryptError) {
        // Wrong key or tampered ciphertext stays as placeholder.
      }
    }
    if (changed && this.unlockGeneration === generation && this.chatKey === key && this.e2eeStatus === 'unlocked') {
      this.publishSortedMessages();
    }
  }

  private publishSortedMessages(): void {
    const all: ChatMessage[] = this.indexedMessages();
    all.sort((a: ChatMessage, b: ChatMessage): number => a.id - b.id);
    this.messages = all;
  }

  private emitMessages(): void {
    this.publishSortedMessages();
    this.predecrypt();
  }

  private futureBadge(message: ChatMessage): string {
    if (!message.is_future || message.visible_at === null || message.visible_at === undefined) {
      return '';
    }
    const visibleMs = Format.parseServerDate(message.visible_at);
    if (visibleMs === null || visibleMs <= Date.now()) {
      return '';
    }
    return `定时：${Format.formatDateTime(visibleMs)} 可见`;
  }

  private displayText(message: ChatMessage): string {
    if (message.is_recalled) {
      return '消息已撤回';
    }
    if (message.is_encrypted) {
      if (this.e2eeStatus !== 'unlocked' || this.chatKey === null) {
        return '已加密，解锁后查看';
      }
      const plain = this.decrypted.get(message.mid);
      if (plain !== undefined) {
        return plain;
      }
      return '解密失败';
    }
    return message.content ?? '';
  }

  private canRecall(message: ChatMessage): boolean {
    if (message.is_recalled || message.sender_uid !== this.selfUid) {
      return false;
    }
    if (message.can_recall) {
      return true;
    }
    const created = Format.parseServerDate(message.created_at);
    if (created === null) {
      return false;
    }
    return Date.now() - created < 110000;
  }

  private inputChanged(value: string): void {
    this.draft = value;
    const active = value.trim().length > 0;
    if (active === this.typingActive) {
      return;
    }
    this.typingActive = active;
    const signal: TypingSignal = { is_typing: active };
    if (this.socket !== null) {
      this.socket.sendFrame('TYPING', signal);
    }
  }

  private stopTypingIfNeeded(): void {
    if (!this.typingActive) {
      return;
    }
    this.typingActive = false;
    const signal: TypingSignal = { is_typing: false };
    if (this.socket !== null) {
      this.socket.sendFrame('TYPING', signal);
    }
  }

  private async sendMessage(): Promise<void> {
    const text = this.draft.trim();
    if (text.length === 0 || this.sending) {
      return;
    }
    this.stopTypingIfNeeded();
    if (this.e2eeStatus === 'unknown') {
      toast('正在同步加密状态，请稍候');
      this.loadKeyMeta();
      return;
    }
    if (this.e2eeStatus === 'locked') {
      toast('请先解锁悄悄话口令');
      return;
    }
    const draftAtSend = this.draft;
    const futureAtAtSend = this.futureAt;
    const futureLabelAtSend = this.futureLabel;
    this.sending = true;
    try {
      const body: ChatSend = {
        type: 'text',
        content: text,
        is_encrypted: false
      };
      if (this.futureAt.length > 0) {
        body.visible_at = this.futureAt;
      }
      const key = this.chatKey;
      const generation = this.unlockGeneration;
      if (this.e2eeStatus === 'unlocked') {
        if (key === null) {
          toast('请先解锁悄悄话口令');
          return;
        }
        try {
          const envelope = await ChatCrypto.encryptString(key, text);
          if (this.unlockGeneration !== generation || this.chatKey !== key || this.e2eeStatus !== 'unlocked') {
            toast('加密状态已变更，请重新解锁后发送');
            return;
          }
          body.content = null;
          body.is_encrypted = true;
          body.iv = envelope.iv;
          body.ciphertext = envelope.ciphertext;
          body.algo = 'AES-GCM';
        } catch (encryptError) {
          toast('加密失败，消息未发送');
          return;
        }
      }
      const pendingMatches = this.pendingPlaintextKey.length > 0 &&
        draftAtSend === this.pendingPlaintextDraft &&
        futureAtAtSend === this.pendingPlaintextFutureAt &&
        futureLabelAtSend === this.pendingPlaintextFutureLabel;
      if (body.is_encrypted && pendingMatches) {
        const resolution = await this.resolvePendingPlaintext(futureAtAtSend, draftAtSend, futureLabelAtSend);
        if (resolution === 'sent' || resolution === 'unconfirmed') {
          return;
        }
        this.clearPendingPlaintext();
      }
      const reusePlaintext = !body.is_encrypted && pendingMatches;
      const idempotencyKey = reusePlaintext ? this.pendingPlaintextKey : Ids.next();
      if (!reusePlaintext) {
        this.clearPendingPlaintext();
      }
      const scope = AppEnv.getInstance().outbox.captureScope();
      try {
        const message = await AppEnv.getInstance().api.post<ChatMessage>('/cottage/chat/messages', body, idempotencyKey);
        if (idempotencyKey === this.pendingPlaintextKey) {
          this.clearPendingPlaintext();
        }
        if (message.is_encrypted && key !== null && this.chatKey === key &&
          this.unlockGeneration === generation && this.e2eeStatus === 'unlocked') {
          this.decrypted.set(message.mid, text);
        }
        this.mergeMessage(message, true);
        this.clearComposerIfUnchanged(draftAtSend, futureAtAtSend, futureLabelAtSend);
        this.scrollToBottom();
      } catch (sendError) {
        if (sendError instanceof ApiError && sendError.isTransport) {
          if (!body.is_encrypted) {
            this.pendingPlaintextKey = idempotencyKey;
            this.pendingPlaintextDraft = draftAtSend;
            this.pendingPlaintextFutureAt = futureAtAtSend;
            this.pendingPlaintextFutureLabel = futureLabelAtSend;
            toast('网络异常，未加密消息不会离线保存，请恢复网络后重试');
          } else {
            const queued = await AppEnv.getInstance().outbox.enqueue(
              ACTION_CHAT_SEND, JSON.stringify(body), idempotencyKey, scope
            );
            if (queued) {
              this.clearComposerIfUnchanged(draftAtSend, futureAtAtSend, futureLabelAtSend);
              toast('已离线暂存，将在恢复网络后自动发送');
            } else {
              toast('离线暂存失败，消息未保存，请稍后重试');
            }
          }
        } else {
          toast(ApiError.describe(sendError as Object));
        }
      }
    } finally {
      this.sending = false;
    }
  }

  private async resolvePendingPlaintext(
    futureAt: string, draftAtSend: string, futureLabelAtSend: string
  ): Promise<string> {
    const pendingKey = this.pendingPlaintextKey;
    if (pendingKey.length === 0) {
      return 'not_sent';
    }
    try {
      const message = await AppEnv.getInstance().api.get<ChatMessage>(
        '/cottage/chat/messages/by-idempotency', [new QueryParam('key', pendingKey)]
      );
      this.clearPendingPlaintext();
      this.mergeMessage(message, true);
      this.clearComposerIfUnchanged(draftAtSend, futureAt, futureLabelAtSend);
      toast('上一条消息已发送');
      return 'sent';
    } catch (error) {
      if (error instanceof ApiError && error.kind === 'http' && error.status === 404) {
        toast('上一轮发送结果尚未确认，请稍后重试；如需发送新内容请先修改草稿');
        return 'unconfirmed';
      }
      if (error instanceof ApiError && error.isTransport) {
        toast('网络异常，上一轮发送结果尚未确认，请恢复网络后重试');
      } else {
        toast('上一轮发送结果尚未确认，请稍后重试');
      }
      return 'unconfirmed';
    }
  }

  private clearPendingPlaintext(): void {
    this.pendingPlaintextKey = '';
    this.pendingPlaintextDraft = '';
    this.pendingPlaintextFutureAt = '';
    this.pendingPlaintextFutureLabel = '';
  }

  private clearComposerIfUnchanged(draftAtSend: string, futureAtAtSend: string, futureLabelAtSend: string): void {
    if (this.draft === draftAtSend) {
      this.draft = '';
    }
    if (this.futureAt === futureAtAtSend) {
      this.futureAt = '';
    }
    if (this.futureLabel === futureLabelAtSend) {
      this.futureLabel = '';
    }
  }

  private async poke(): Promise<void> {
    try {
      const body: PokeBody = { kind: 'poke' };
      await AppEnv.getInstance().api.postVoid('/cottage/poke', body);
      toast('已戳一戳对方');
    } catch (pokeError) {
      toast(ApiError.describe(pokeError as Object));
    }
  }

  private async toggleFavorite(message: ChatMessage): Promise<void> {
    try {
      const updated = message.is_favorite
        ? await AppEnv.getInstance().api.del<ChatMessage>(`/cottage/chat/messages/${message.mid}/favorite`)
        : await AppEnv.getInstance().api.post<ChatMessage>(`/cottage/chat/messages/${message.mid}/favorite`);
      this.mergeMessage(updated, true);
    } catch (favoriteError) {
      toast(ApiError.describe(favoriteError as Object));
    }
  }

  private async recallMessage(message: ChatMessage): Promise<void> {
    try {
      const updated = await AppEnv.getInstance().api.post<ChatMessage>(
        `/cottage/chat/messages/${message.mid}/recall`
      );
      this.decrypted.delete(message.mid);
      this.mergeMessage(updated, true);
    } catch (recallError) {
      toast(ApiError.describe(recallError as Object));
    }
  }

  private async pinMessage(message: ChatMessage): Promise<void> {
    try {
      const body: PinnedQuoteBody = { mid: message.mid };
      await AppEnv.getInstance().api.put<PinnedQuote>('/cottage/chat/pinned-quote', body);
      toast('已置顶');
    } catch (pinError) {
      toast(ApiError.describe(pinError as Object));
    }
  }

  private markSelfMessagesRead(readAt: string): void {
    const boundaryMs = Format.parseServerDate(readAt) ?? Date.now();
    const entries: ChatMessage[] = this.indexedMessages();
    let changed = false;
    for (const message of entries) {
      if (message.sender_uid !== this.selfUid || (message.read_at !== null && message.read_at !== undefined)) {
        continue;
      }
      if (message.visible_at !== null && message.visible_at !== undefined) {
        const visibleMs = Format.parseServerDate(message.visible_at);
        if (visibleMs !== null && visibleMs > boundaryMs) {
          continue;
        }
      } else if (message.is_future === true) {
        continue;
      }
      message.read_at = readAt;
      changed = true;
    }
    if (changed) {
      this.emitMessages();
    }
  }

  private handleFrame(frame: SocketFrame): void {
    const payload = frame.payload;
    if (payload === null) {
      return;
    }
    if (frame.type === 'CHAT_MESSAGE') {
      const message = payload as ChatMessage;
      this.mergeMessage(message, true, false);
      if (this.selfUid.length > 0 && message.sender_uid !== this.selfUid && message.sender_uid.length > 0) {
        AppEnv.getInstance().api.postVoid('/cottage/chat/read').catch(() => {
          // Best effort.
        });
      }
      this.scrollToBottom();
    } else if (frame.type === 'PRESENCE') {
      const presence = payload as PresencePayload;
      const uid = presence.uid ?? '';
      if (uid.length === 0 || this.partnerUid.length === 0 || uid === this.partnerUid) {
        this.partnerOnline = presence.online === true;
      }
    } else if (frame.type === 'PRESENCE_SNAPSHOT') {
      const snapshot = payload as PresenceSnapshotPayload;
      const online = snapshot.online;
      if (online !== undefined && this.partnerUid.length > 0) {
        this.partnerOnline = online.includes(this.partnerUid);
      }
    } else if (frame.type === 'TYPING') {
      const typing = payload as TypingFramePayload;
      const uid = typing.uid ?? '';
      if (uid.length > 0 && this.partnerUid.length > 0 && uid !== this.partnerUid) {
        return;
      }
      const active = typing.is_typing === true;
      this.partnerTyping = active;
      if (this.typingResetTimer !== -1) {
        clearTimeout(this.typingResetTimer);
        this.typingResetTimer = -1;
      }
      if (active) {
        this.typingResetTimer = setTimeout(() => {
          this.partnerTyping = false;
          this.typingResetTimer = -1;
        }, 6000);
      }
    } else if (frame.type === 'CHAT_READ') {
      const read = payload as ChatReadPayload;
      const reader = read.reader_uid ?? '';
      if (reader.length > 0 && reader !== this.selfUid) {
        const readAt = read.read_at !== undefined && read.read_at !== null && read.read_at.length > 0
          ? read.read_at : new Date().toISOString();
        this.markSelfMessagesRead(readAt);
      }
    } else if (frame.type === 'POKE') {
      const poke = payload as PokePayload;
      const from = poke.from_nickname ?? '';
      const label = poke.label ?? '戳了戳你';
      toast(`${from} ${label}`);
    }
  }

  private openKeySheet(): void {
    if (this.e2eeStatus === 'unknown') {
      this.loadKeyMeta();
      return;
    }
    if (this.e2eeStatus === 'unlocked') {
      this.lockEncryption();
      return;
    }
    this.keySheetMode = this.e2eeStatus === 'off' ? 'setup' : 'unlock';
    this.passphraseDraft = '';
    this.confirmDraft = '';
    this.keyError = '';
    this.showKeySheet = true;
  }

  private async submitKeySheet(): Promise<void> {
    if (this.keySheetMode === 'setup') {
      if (this.passphraseDraft.length < 6) {
        this.keyError = '口令至少 6 位';
        return;
      }
      if (this.passphraseDraft !== this.confirmDraft) {
        this.keyError = '两次输入的口令不一致';
        return;
      }
      const failure = await this.setupEncryption(this.passphraseDraft);
      if (this.keySheetMode !== 'setup') {
        // 初始化冲突后已切换为解锁模式，保留弹窗让用户输入口令。
        return;
      }
      if (failure.length > 0) {
        this.keyError = failure;
      } else {
        this.showKeySheet = false;
      }
    } else {
      const failure = await this.unlockEncryption(this.passphraseDraft);
      if (failure.length > 0) {
        this.keyError = failure;
      } else {
        this.showKeySheet = false;
      }
    }
  }

  private openScheduleSheet(): void {
    const target = new Date(Date.now() + 3600 * 1000);
    const p = Format.parts(target.getTime());
    this.scheduleDate = target;
    this.scheduleHour = p.hour;
    this.scheduleMinute = p.minute;
    this.scheduleError = '';
    this.showScheduleSheet = true;
  }

  private scheduleSelectedTime(): Date {
    return new Date(2000, 0, 1, this.scheduleHour, this.scheduleMinute, 0);
  }

  private confirmSchedule(): void {
    const target = new Date(isoFromLocalDateTime(this.scheduleDate, this.scheduleHour, this.scheduleMinute));
    if (target.getTime() <= Date.now()) {
      this.scheduleError = '请选择晚于现在的时间';
      return;
    }
    this.futureAt = target.toISOString();
    this.futureLabel = `${Format.formatDate(target.getTime())} ${timeString(target)}`;
    this.showScheduleSheet = false;
  }

  private e2eeLabel(): string {
    if (this.e2eeStatus === 'off') return '设置加密';
    if (this.e2eeStatus === 'locked') return '解锁';
    if (this.e2eeStatus === 'unlocked') return '已解锁';
    return '加密状态';
  }

  private e2eeIcon(): string {
    if (this.e2eeStatus === 'off') return 'lock-open';
    if (this.e2eeStatus === 'locked') return 'lock';
    if (this.e2eeStatus === 'unlocked') return 'vault';
    return 'hourglass';
  }

  @Builder
  private headerAction() {
    Row({ space: 4 }) {
      AppIcon({ name: this.e2eeIcon(), iconSize: 14, color: $r('app.color.love_primary'), strokeWidth: 1.9 })
      Text(this.e2eeLabel())
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_primary'))
    }
    .alignItems(VerticalAlign.Center)
    .padding(6)
    .onClick(() => {
      this.openKeySheet();
    })
  }

  @Builder
  private keySheet() {
    ModalSheet({
      title: this.keySheetMode === 'setup' ? '启用端到端加密' : '解锁悄悄话',
      sheetHeight: '62%',
      onClose: () => {
        this.showKeySheet = false;
      }
    }) {
      Column({ space: 12 }) {
        if (this.keySheetMode === 'setup') {
          Text('设置双方共享的加密口令。服务端只保存校验值，无法读取聊天内容。')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
            .width('100%')
        } else {
          Text('输入共享口令以在本地解密消息。口令不会上传。')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
            .width('100%')
        }
        LoveTextField({
          label: '加密口令',
          value: this.passphraseDraft,
          placeholder: '至少 6 位',
          password: true,
          onChange: (value: string) => {
            this.passphraseDraft = value;
          }
        })
        if (this.keySheetMode === 'setup') {
          LoveTextField({
            label: '确认口令',
            value: this.confirmDraft,
            placeholder: '再次输入加密口令',
            password: true,
            onChange: (value: string) => {
              this.confirmDraft = value;
            }
          })
          Text('双方必须使用同一个口令，忘记口令将无法解密历史消息。')
            .fontSize(12)
            .fontColor($r('app.color.love_secondary'))
            .width('100%')
        }
        LoveErrorBanner({ message: this.keyError })
        LovePrimaryButton({
          title: this.keySheetMode === 'setup' ? '启用加密' : '解锁',
          loading: this.keyWorking,
          onTap: () => {
            this.submitKeySheet();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private scheduleSheet() {
    ModalSheet({
      title: '定时发送',
      sheetHeight: '72%',
      onClose: () => {
        this.showScheduleSheet = false;
      }
    }) {
      Column({ space: 12 }) {
        Text('消息会在指定时间后才对对方可见。')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        Text('发送日期')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        DatePicker({
          start: new Date(),
          end: new Date(2100, 11, 31),
          selected: this.scheduleDate
        })
          .onDateChange((value: Date) => {
            this.scheduleDate = value;
          })
        Text('发送时间（24 小时制）')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        TimePicker({ selected: this.scheduleSelectedTime() })
          .useMilitaryTime(true)
          .onChange((value: TimePickerResult) => {
            this.scheduleHour = value.hour ?? 0;
            this.scheduleMinute = value.minute ?? 0;
          })
        LoveErrorBanner({ message: this.scheduleError })
        LovePrimaryButton({
          title: '设为定时发送',
          onTap: () => {
            this.confirmSchedule();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private bubble(message: ChatMessage) {
    Column({ space: 4 }) {
      if (message.reply_to !== null && message.reply_to !== undefined) {
        Column({ space: 2 }) {
          Text(message.reply_to.sender_nickname)
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
          Text(message.reply_to.content ?? '原消息不可用')
            .fontSize(11)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(8)
        .backgroundColor('#1F000000')
        .borderRadius(10)
      }
      if (message.is_recalled) {
        Text('消息已撤回')
          .fontSize(13)
          .fontStyle(FontStyle.Italic)
          .fontColor(message.sender_uid === this.selfUid ? '#CCFFFFFF' : $r('app.color.love_secondary'))
      } else if (message.type === 'image') {
        Column({ space: 6 }) {
          if (message.media_url !== null && message.media_url !== undefined && message.media_url.length > 0) {
            LoveImage({ path: message.media_url, imageRadius: 10 })
              .width(200)
              .height(150)
          }
          if (!message.is_encrypted && message.content !== null && message.content !== undefined && message.content.length > 0) {
            Text(message.content)
              .fontSize(14)
              .fontColor(message.sender_uid === this.selfUid ? Color.White : $r('app.color.love_text'))
          }
        }
        .alignItems(HorizontalAlign.Start)
      } else if (message.type === 'voice') {
        Row({ space: 5 }) {
          AppIcon({
            name: 'mic',
            iconSize: 15,
            color: message.sender_uid === this.selfUid ? Color.White : $r('app.color.love_text'),
            strokeWidth: 1.9
          })
          Text(`语音 ${message.audio_duration_sec ?? 0}″`)
            .fontSize(14)
            .fontColor(message.sender_uid === this.selfUid ? Color.White : $r('app.color.love_text'))
        }
        .alignItems(VerticalAlign.Center)
      } else if (message.is_encrypted && (this.e2eeStatus !== 'unlocked' || this.chatKey === null)) {
        Row({ space: 5 }) {
          AppIcon({
            name: 'lock',
            iconSize: 14,
            color: message.sender_uid === this.selfUid ? '#E6FFFFFF' : $r('app.color.love_secondary'),
            strokeWidth: 1.9
          })
          Text(this.displayText(message))
            .fontSize(15)
            .fontColor(message.sender_uid === this.selfUid ? Color.White : $r('app.color.love_text'))
        }
        .alignItems(VerticalAlign.Center)
      } else {
        Text(this.displayText(message))
          .fontSize(15)
          .fontColor(message.sender_uid === this.selfUid ? Color.White : $r('app.color.love_text'))
      }
      if (this.futureBadge(message).length > 0) {
        Text(this.futureBadge(message))
          .fontSize(10)
          .fontColor(message.sender_uid === this.selfUid ? '#CCFFFFFF' : $r('app.color.love_primary'))
      }
      Row({ space: 4 }) {
        if (message.is_favorite) {
          AppIcon({
            name: 'star',
            iconSize: 10,
            color: message.sender_uid === this.selfUid ? '#E6FFFFFF' : $r('app.color.love_peach'),
            strokeWidth: 1.8,
            filled: true
          })
        }
        Text(Format.formatDateTime(Format.parseServerDate(message.created_at) ?? Date.now()))
          .fontSize(10)
          .fontColor(message.sender_uid === this.selfUid ? '#CCFFFFFF' : $r('app.color.love_secondary'))
        if (message.sender_uid === this.selfUid) {
          Text(message.read_at !== null && message.read_at !== undefined ? '已读' : '已送达')
            .fontSize(10)
            .fontColor('#CCFFFFFF')
        }
      }
      Row({ space: 10 }) {
        Text(message.is_favorite ? '取消收藏' : '收藏')
          .fontSize(10)
          .fontColor(message.sender_uid === this.selfUid ? '#E6FFFFFF' : $r('app.color.love_primary'))
          .onClick(() => {
            this.toggleFavorite(message);
          })
        if (message.type === 'text' && !message.is_recalled) {
          Text('置顶')
            .fontSize(10)
            .fontColor(message.sender_uid === this.selfUid ? '#E6FFFFFF' : $r('app.color.love_primary'))
            .onClick(() => {
              this.pinMessage(message);
            })
        }
        if (this.canRecall(message)) {
          Text('撤回')
            .fontSize(10)
            .fontColor(message.sender_uid === this.selfUid ? '#FFE0E8' : $r('app.color.love_rose'))
            .onClick(() => {
              this.recallMessage(message);
            })
        }
      }
    }
    .alignItems(HorizontalAlign.Start)
    .constraintSize({ maxWidth: 280 })
    .padding({ left: 13, right: 13, top: 9, bottom: 9 })
    .backgroundColor(message.sender_uid === this.selfUid ? $r('app.color.love_primary') : $r('app.color.love_surface'))
    .borderRadius(18)
  }

  @Builder
  private messageList() {
    Scroll(this.scroller) {
      Column({ space: 10 }) {
        if (this.hasMore) {
          Text(this.loadingEarlier ? '加载中…' : '加载更早的消息')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.love_primary'))
            .padding(8)
            .onClick(() => {
              this.loadEarlier();
            })
        }
        if (this.loading) {
          LoveLoadingView()
        } else if (this.error.length > 0 && this.messages.length === 0) {
          LoveErrorView({
            message: this.error,
            onRetry: () => {
              this.bootstrap();
            }
          })
        } else if (this.messages.length === 0) {
          LoveEmptyState({ icon: 'message', title: '还没有悄悄话', message: '说第一句悄悄话吧。' })
        } else {
          ForEach(this.messages, (message: ChatMessage) => {
            Row() {
              if (message.sender_uid === this.selfUid) {
                Blank()
              }
              this.bubble(message)
              if (message.sender_uid !== this.selfUid) {
                Blank()
              }
            }
            .width('100%')
            .padding({ left: message.sender_uid === this.selfUid ? 40 : 0, right: message.sender_uid === this.selfUid ? 0 : 40 })
          }, (message: ChatMessage) => message.mid)
        }
      }
      .width('100%')
      .padding(16)
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Off)
    .backgroundColor($r('app.color.love_background'))
  }

  @Builder
  private statusBar() {
    Row({ space: 8 }) {
      Column()
        .width(8)
        .height(8)
        .borderRadius(4)
        .backgroundColor(this.connected ? $r('app.color.love_mint') : $r('app.color.love_secondary'))
      Text(this.partnerNickname.length > 0 ? this.partnerNickname : '对方')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_text'))
      Text(this.partnerOnline ? '在线' : '离线')
        .fontSize(12)
        .fontColor(this.partnerOnline ? $r('app.color.love_mint') : $r('app.color.love_secondary'))
      Blank()
      if (this.partnerTyping) {
        Text('对方正在输入…')
          .fontSize(12)
          .fontColor($r('app.color.love_primary'))
      }
      if (this.e2eeStatus === 'off') {
        Text('未加密')
          .fontSize(11)
          .fontColor($r('app.color.love_peach'))
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
    .backgroundColor($r('app.color.love_surface'))
  }

  build() {
    Stack() {
      Column() {
        PageHeader({ title: '悄悄话' }) {
          this.headerAction()
        }
        this.statusBar()
        this.messageList()
        Column({ space: 6 }) {
          if (this.futureLabel.length > 0) {
            Row({ space: 6 }) {
              Row({ space: 5 }) {
                AppIcon({ name: 'alarm', iconSize: 14, color: $r('app.color.love_primary'), strokeWidth: 1.9 })
                Text(`将于 ${this.futureLabel} 可见`)
                  .fontSize(12)
                  .fontColor($r('app.color.love_primary'))
              }
              .alignItems(VerticalAlign.Center)
              .layoutWeight(1)
              Text('取消')
                .fontSize(12)
                .fontColor($r('app.color.love_secondary'))
                .onClick(() => {
                  this.futureAt = '';
                  this.futureLabel = '';
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16 })
          }
          Row({ space: 8 }) {
            TextInput({ text: this.draft, placeholder: '说点悄悄话…' })
              .fontSize(14)
              .fontColor($r('app.color.love_text'))
              .placeholderColor($r('app.color.love_secondary'))
              .backgroundColor($r('app.color.love_surface'))
              .borderRadius(20)
              .height(42)
              .layoutWeight(1)
              .onChange((value: string) => {
                this.inputChanged(value);
              })
            Stack() {
              AppIcon({ name: 'heartbeat', iconSize: 21, color: $r('app.color.love_rose'), strokeWidth: 1.9 })
            }
            .width(36)
            .height(38)
            .accessibilityText('戳一戳')
            .onClick(() => {
              this.poke();
            })
            Stack() {
              AppIcon({ name: 'alarm', iconSize: 19, color: $r('app.color.love_primary'), strokeWidth: 1.9 })
            }
            .width(36)
            .height(38)
            .accessibilityText('定时发送')
            .onClick(() => {
              this.openScheduleSheet();
            })
            Button(this.sending ? '…' : '发送', { type: ButtonType.Capsule })
              .fontSize(13)
              .fontColor(Color.White)
              .height(40)
              .padding({ left: 14, right: 14 })
              .backgroundColor($r('app.color.love_primary'))
              .enabled(!this.sending && this.draft.trim().length > 0)
              .onClick(() => {
                this.sendMessage();
              })
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 6, bottom: 10 })
        }
        .width('100%')
        .backgroundColor($r('app.color.love_surface'))
      }
      .width('100%')
      .height('100%')

      if (this.showKeySheet) {
        this.keySheet()
      }
      if (this.showScheduleSheet) {
        this.scheduleSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
