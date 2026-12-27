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
import { ApiError } from '../core/Format';
import { ChatCrypto, CipherEnvelope, VerifierBundle } from '../core/ChatCrypto';
import {
  VaultCipherBody,
  VaultEnvelope,
  VaultEntry,
  VaultMeta,
  VaultRekey,
  VaultRekeyEntry,
  VaultSetup
} from '../core/Format';
import { Format } from '../core/Format';
import {
  LoveFab,
  AppIcon,
  LoveEmptyState,
  LoveErrorBanner,
  LoveErrorView,
  LoveLoadingView,
  LovePrimaryButton,
  LoveSectionTitle,
  LoveSoftCard,
  LoveSuccessBanner,
  LoveTextField,
  ModalSheet,
  PageHeader
} from '../design/Components';
import { confirmDialog } from '../design/Components';

class VaultItemView {
  entry: VaultEntry;
  envelope: VaultEnvelope | null;

  constructor(entry: VaultEntry, envelope: VaultEnvelope | null) {
    this.entry = entry;
    this.envelope = envelope;
  }
}

@Entry
@Component
struct VaultPage {
  @State loading: boolean = true;
  @State phase: string = 'loading';
  @State error: string = '';
  @State message: string = '';
  @State working: boolean = false;
  @State saving: boolean = false;
  @State items: VaultItemView[] = [];
  @State expandedVid: string = '';

  @State showKeySheet: boolean = false;
  @State keyMode: string = 'setup';
  @State passphrase: string = '';
  @State passphraseConfirm: string = '';
  @State keyError: string = '';

  @State showEntrySheet: boolean = false;
  @State editingVid: string = '';
  @State entryTitle: string = '';
  @State entryBody: string = '';
  @State entryError: string = '';

  @State showRekeySheet: boolean = false;
  @State rekeyPass: string = '';
  @State rekeyConfirm: string = '';
  @State rekeyError: string = '';

  private meta: VaultMeta | null = null;
  private vaultKey: cryptoFramework.SymKey | null = null;
  private plaintexts: Map<string, string> = new Map();
  private sessionGeneration: number = 0;
  private editGeneration: number = 0;
  private hasPendingDraft: boolean = false;
  private pendingDraftVid: string = '';
  private pendingDraftTitle: string = '';
  private pendingDraftBody: string = '';

  aboutToAppear(): void {
    this.start();
  }

  aboutToDisappear(): void {
    this.sessionGeneration += 1;
    this.editGeneration += 1;
    this.vaultKey = null;
    this.plaintexts.clear();
    this.showEntrySheet = false;
    this.editingVid = '';
    this.entryTitle = '';
    this.entryBody = '';
    const views: VaultItemView[] = [];
    for (const item of this.items) {
      views.push(new VaultItemView(item.entry, null));
    }
    this.items = views;
  }

  async start(): Promise<void> {
    this.sessionGeneration += 1;
    const generation = this.sessionGeneration;
    this.phase = 'loading';
    this.error = '';
    try {
      const meta = await AppEnv.getInstance().api.get<VaultMeta>('/cottage/vault/meta');
      if (generation !== this.sessionGeneration) {
        return;
      }
      this.meta = meta;
      if (meta.initialized) {
        this.phase = this.vaultKey === null ? 'locked' : 'unlocked';
        if (this.phase === 'unlocked') {
          await this.loadEntries();
        }
      } else {
        this.phase = 'setup';
      }
    } catch (loadError) {
      if (generation === this.sessionGeneration) {
        this.error = ApiError.describe(loadError as Object);
      }
    } finally {
      if (generation === this.sessionGeneration) {
        this.loading = false;
      }
    }
  }

  private async loadEntries(): Promise<void> {
    const generation = this.sessionGeneration;
    const key = this.vaultKey;
    if (key === null) {
      return;
    }
    try {
      const entries = await AppEnv.getInstance().api.get<VaultEntry[]>('/cottage/vault/entries');
      if (generation !== this.sessionGeneration || this.vaultKey !== key) {
        return;
      }
      const views: VaultItemView[] = [];
      for (const entry of entries) {
        if (generation !== this.sessionGeneration || this.vaultKey !== key) {
          return;
        }
        const envelope = await this.decryptEnvelope(entry);
        if (generation !== this.sessionGeneration || this.vaultKey !== key) {
          return;
        }
        views.push(new VaultItemView(entry, envelope));
      }
      if (generation !== this.sessionGeneration || this.vaultKey !== key) {
        return;
      }
      this.items = views;
      this.error = '';
    } catch (loadError) {
      if (generation === this.sessionGeneration && this.vaultKey === key) {
        this.error = ApiError.describe(loadError as Object);
      }
    }
  }

  private async decryptEnvelope(entry: VaultEntry): Promise<VaultEnvelope | null> {
    const key = this.vaultKey;
    const generation = this.sessionGeneration;
    if (key === null) {
      return null;
    }
    let json = this.plaintexts.get(entry.vid);
    if (json === undefined) {
      try {
        json = await ChatCrypto.decryptString(key, entry.iv, entry.ciphertext);
      } catch (error) {
        return null;
      }
      if (generation !== this.sessionGeneration || this.vaultKey !== key) {
        return null;
      }
      this.plaintexts.set(entry.vid, json);
    }
    try {
      const envelope = JSON.parse(json) as VaultEnvelope;
      if (typeof envelope.title === 'string' && typeof envelope.body === 'string') {
        return envelope;
      }
      return null;
    } catch (error) {
      return null;
    }
  }

  private openKeySheet(mode: string): void {
    this.keyMode = mode;
    this.passphrase = '';
    this.passphraseConfirm = '';
    this.keyError = '';
    this.showKeySheet = true;
  }

  private async submitKeySheet(): Promise<void> {
    if (this.keyMode === 'setup') {
      if (this.passphrase.length < 6) {
        this.keyError = '口令至少 6 位';
        return;
      }
      if (this.passphrase !== this.passphraseConfirm) {
        this.keyError = '两次输入的口令不一致';
        return;
      }
      await this.setupVault(this.passphrase);
    } else {
      await this.unlockVault(this.passphrase);
    }
  }

  private async setupVault(passphrase: string): Promise<void> {
    const generation = this.sessionGeneration;
    this.working = true;
    this.keyError = '';
    try {
      const salt = ChatCrypto.randomSaltBase64();
      const key = await ChatCrypto.deriveKey(passphrase, salt, ChatCrypto.defaultIterations);
      if (generation !== this.sessionGeneration) {
        return;
      }
      const verifier: VerifierBundle = await ChatCrypto.makeVerifier(key, ChatCrypto.vaultVerifierToken);
      if (generation !== this.sessionGeneration) {
        return;
      }
      const body: VaultSetup = {
        salt: salt,
        kdf: 'PBKDF2',
        kdf_hash: 'SHA-256',
        iterations: ChatCrypto.defaultIterations,
        algo: 'AES-GCM',
        verifier_iv: verifier.iv,
        verifier_cipher: verifier.cipher
      };
      const meta = await AppEnv.getInstance().api.post<VaultMeta>('/cottage/vault/setup', body);
      if (generation !== this.sessionGeneration) {
        return;
      }
      this.sessionGeneration += 1;
      this.meta = meta;
      this.vaultKey = key;
      this.phase = 'unlocked';
      this.showKeySheet = false;
      this.message = '保险箱口令已设置';
      await this.loadEntries();
    } catch (error) {
      if (generation === this.sessionGeneration) {
        this.keyError = ApiError.describe(error as Object);
      }
    } finally {
      this.working = false;
    }
  }

  private async unlockVault(passphrase: string): Promise<void> {
    const meta = this.meta;
    if (meta === null || !meta.initialized || meta.salt === null || meta.salt === undefined ||
      meta.iterations === null || meta.iterations === undefined ||
      meta.verifier_iv === null || meta.verifier_iv === undefined ||
      meta.verifier_cipher === null || meta.verifier_cipher === undefined) {
      this.keyError = '保险箱元数据缺失，请稍后重试';
      return;
    }
    if (meta.iterations < ChatCrypto.defaultIterations) {
      this.keyError = '保险箱参数异常：密钥派生迭代次数过低';
      return;
    }
    if (meta.kdf !== null && meta.kdf !== undefined && meta.kdf !== 'PBKDF2') {
      this.keyError = '保险箱参数异常：不支持的密钥派生算法';
      return;
    }
    if (meta.kdf_hash !== null && meta.kdf_hash !== undefined && meta.kdf_hash !== 'SHA-256') {
      this.keyError = '保险箱参数异常：不支持的摘要算法';
    }
    if (meta.algo !== null && meta.algo !== undefined && meta.algo !== 'AES-GCM') {
      this.keyError = '保险箱参数异常：不支持的加密算法';
      return;
    }
    const generation = this.sessionGeneration;
    this.working = true;
    this.keyError = '';
    try {
      const key = await ChatCrypto.deriveKey(passphrase, meta.salt, meta.iterations);
      if (generation !== this.sessionGeneration) {
        return;
      }
      const matches = await ChatCrypto.verifierMatches(
        key, meta.verifier_iv, meta.verifier_cipher, ChatCrypto.vaultVerifierToken
      );
      if (generation !== this.sessionGeneration) {
        return;
      }
      if (!matches) {
        this.keyError = '口令不正确，请重试';
        return;
      }
      this.sessionGeneration += 1;
      this.vaultKey = key;
      this.phase = 'unlocked';
      this.showKeySheet = false;
      const resumeEditGeneration = this.editGeneration;
      await this.loadEntries();
      if (this.hasPendingDraft && resumeEditGeneration === this.editGeneration &&
        this.vaultKey === key && this.phase === 'unlocked') {
        this.editingVid = this.pendingDraftVid;
        this.entryTitle = this.pendingDraftTitle;
        this.entryBody = this.pendingDraftBody;
        this.entryError = '';
        this.editGeneration += 1;
        this.hasPendingDraft = false;
        this.pendingDraftVid = '';
        this.pendingDraftTitle = '';
        this.pendingDraftBody = '';
        this.showEntrySheet = true;
        this.error = '';
        this.message = '草稿已恢复，请确认后重新保存';
      }
    } catch (error) {
      if (generation === this.sessionGeneration) {
        this.keyError = ApiError.describe(error as Object);
      }
    } finally {
      this.working = false;
    }
  }

  private lockVault(): void {
    this.sessionGeneration += 1;
    this.editGeneration += 1;
    this.vaultKey = null;
    this.plaintexts.clear();
    this.hasPendingDraft = false;
    this.pendingDraftVid = '';
    this.pendingDraftTitle = '';
    this.pendingDraftBody = '';
    this.phase = 'locked';
    this.expandedVid = '';
    this.showEntrySheet = false;
    this.editingVid = '';
    this.entryTitle = '';
    this.entryBody = '';
    this.entryError = '';
    this.showRekeySheet = false;
    this.rekeyPass = '';
    this.rekeyConfirm = '';
    this.rekeyError = '';
    this.saving = false;
    this.working = false;
    const views: VaultItemView[] = [];
    for (const item of this.items) {
      views.push(new VaultItemView(item.entry, null));
    }
    this.items = views;
  }

  private openEntrySheet(item: VaultItemView | null): void {
    this.editGeneration += 1;
    this.entryError = '';
    if (item === null) {
      this.editingVid = '';
      this.entryTitle = '';
      this.entryBody = '';
    } else {
      this.editingVid = item.entry.vid;
      this.entryTitle = item.envelope !== null ? item.envelope.title : '';
      this.entryBody = item.envelope !== null ? item.envelope.body : '';
    }
    this.showEntrySheet = true;
  }

  private async saveEntry(): Promise<void> {
    const title = this.entryTitle.trim();
    if (title.length === 0) {
      this.entryError = '请输入条目标题';
      return;
    }
    const key = this.vaultKey;
    if (key === null) {
      this.entryError = '保险箱已锁定，请先解锁';
      return;
    }
    if (this.working) {
      this.entryError = '保险箱正在处理改密或解锁，请稍后重试';
      return;
    }
    const sessionGeneration = this.sessionGeneration;
    const editGeneration = this.editGeneration;
    const targetVid = this.editingVid;
    const meta = this.meta;
    const expectedSalt = meta !== null && meta.salt !== null && meta.salt !== undefined ? meta.salt : '';
    this.saving = true;
    this.entryError = '';
    try {
      const envelope: VaultEnvelope = { title: title, body: this.entryBody };
      const plaintext = JSON.stringify(envelope);
      const sealed: CipherEnvelope = await ChatCrypto.encryptString(key, plaintext);
      if (sessionGeneration !== this.sessionGeneration || this.vaultKey !== key) {
        return;
      }
      const body: VaultCipherBody = { iv: sealed.iv, ciphertext: sealed.ciphertext };
      if (expectedSalt.length > 0) {
        body.expected_key_salt = expectedSalt;
      }
      let entry: VaultEntry;
      if (targetVid.length > 0) {
        entry = await AppEnv.getInstance().api.put<VaultEntry>(`/cottage/vault/entries/${targetVid}`, body);
      } else {
        entry = await AppEnv.getInstance().api.post<VaultEntry>('/cottage/vault/entries', body);
      }
      if (sessionGeneration !== this.sessionGeneration || this.vaultKey !== key) {
        return;
      }
      this.plaintexts.set(entry.vid, plaintext);
      const view = new VaultItemView(entry, envelope);
      const next: VaultItemView[] = [];
      let replaced = false;
      for (const current of this.items) {
        if (current.entry.vid === entry.vid) {
          next.push(view);
          replaced = true;
        } else {
          next.push(current);
        }
      }
      if (!replaced) {
        next.unshift(view);
      }
      this.items = next;
      if (editGeneration === this.editGeneration) {
        this.showEntrySheet = false;
        this.editGeneration += 1;
        this.hasPendingDraft = false;
        this.pendingDraftVid = '';
        this.pendingDraftTitle = '';
        this.pendingDraftBody = '';
        this.message = targetVid.length > 0 ? '条目已更新' : '条目已加密保存';
      }
    } catch (error) {
      if (sessionGeneration === this.sessionGeneration && this.vaultKey === key &&
        editGeneration === this.editGeneration) {
        if (error instanceof ApiError && error.kind === 'http' && error.status === 409) {
          await this.recoverDraftAfterKeyChange(targetVid);
        } else {
          this.entryError = ApiError.describe(error as Object);
        }
      }
    } finally {
      this.saving = false;
    }
  }

  private async recoverDraftAfterKeyChange(targetVid: string): Promise<void> {
    this.hasPendingDraft = true;
    this.pendingDraftVid = targetVid;
    this.pendingDraftTitle = this.entryTitle;
    this.pendingDraftBody = this.entryBody;
    this.sessionGeneration += 1;
    this.editGeneration += 1;
    const generation = this.sessionGeneration;
    this.vaultKey = null;
    this.meta = null;
    this.plaintexts.clear();
    this.phase = 'loading';
    this.error = '';
    this.expandedVid = '';
    this.showEntrySheet = false;
    this.showRekeySheet = false;
    this.showKeySheet = false;
    this.entryError = '';
    const views: VaultItemView[] = [];
    for (const item of this.items) {
      views.push(new VaultItemView(item.entry, null));
    }
    this.items = views;
    try {
      const meta = await AppEnv.getInstance().api.get<VaultMeta>('/cottage/vault/meta');
      if (generation !== this.sessionGeneration || this.vaultKey !== null) {
        return;
      }
      this.meta = meta;
      if (meta.initialized) {
        this.phase = 'locked';
        this.error = '保险箱密钥已更新，请重新解锁以恢复并保存草稿';
        this.openKeySheet('unlock');
      } else {
        this.phase = 'setup';
        this.error = '保险箱密钥已变更，请重新初始化';
      }
    } catch (metaError) {
      if (generation === this.sessionGeneration && this.vaultKey === null) {
        this.meta = null;
        this.phase = 'loading';
        this.error = '保险箱密钥已更新，但刷新元数据失败，请点击重试';
      }
    }
  }

  private deleteEntry(item: VaultItemView): void {
    confirmDialog('删除条目', '删除后保险箱内将不再显示该条目，确定继续吗？', async () => {
      const generation = this.sessionGeneration;
      const key = this.vaultKey;
      try {
        await AppEnv.getInstance().api.delVoid(`/cottage/vault/entries/${item.entry.vid}`);
        if (generation !== this.sessionGeneration || this.vaultKey !== key) {
          return;
        }
        this.items = this.items.filter((current: VaultItemView): boolean => current.entry.vid !== item.entry.vid);
        this.plaintexts.delete(item.entry.vid);
        this.message = '条目已删除';
      } catch (error) {
        if (generation === this.sessionGeneration && this.vaultKey === key) {
          this.message = ApiError.describe(error as Object);
        }
      }
    });
  }

  private openRekey(): void {
    this.rekeyPass = '';
    this.rekeyConfirm = '';
    this.rekeyError = '';
    this.showRekeySheet = true;
  }

  private async submitRekey(): Promise<void> {
    const newPass = this.rekeyPass;
    if (newPass.length < 6) {
      this.rekeyError = '新口令至少 6 位';
      return;
    }
    if (newPass !== this.rekeyConfirm) {
      this.rekeyError = '两次输入的口令不一致';
      return;
    }
    const oldKey = this.vaultKey;
    if (oldKey === null) {
      this.rekeyError = '保险箱已锁定，请先解锁';
      return;
    }
    if (this.saving) {
      this.rekeyError = '正在保存条目，请稍后重试改密';
      return;
    }
    const generation = this.sessionGeneration;
    this.working = true;
    this.rekeyError = '';
    let submitted = false;
    try {
      const latestEntries = await AppEnv.getInstance().api.get<VaultEntry[]>('/cottage/vault/entries');
      if (generation !== this.sessionGeneration || this.vaultKey !== oldKey) {
        return;
      }
      const decryptedJson: string[] = [];
      let failedEntry = false;
      for (const entry of latestEntries) {
        if (generation !== this.sessionGeneration || this.vaultKey !== oldKey) {
          return;
        }
        try {
          const json = await ChatCrypto.decryptString(oldKey, entry.iv, entry.ciphertext);
          if (generation !== this.sessionGeneration || this.vaultKey !== oldKey) {
            return;
          }
          decryptedJson.push(json);
        } catch (decryptError) {
          if (generation !== this.sessionGeneration || this.vaultKey !== oldKey) {
            return;
          }
          failedEntry = true;
          break;
        }
      }
      if (generation !== this.sessionGeneration || this.vaultKey !== oldKey) {
        return;
      }
      if (failedEntry) {
        this.rekeyError = '存在无法解密的条目，请确认口令与条目状态后重试';
        return;
      }
      const newSalt = ChatCrypto.randomSaltBase64();
      const newKey = await ChatCrypto.deriveKey(newPass, newSalt, ChatCrypto.defaultIterations);
      if (generation !== this.sessionGeneration || this.vaultKey !== oldKey) {
        return;
      }
      const verifier = await ChatCrypto.makeVerifier(newKey, ChatCrypto.vaultVerifierToken);
      if (generation !== this.sessionGeneration || this.vaultKey !== oldKey) {
        return;
      }
      const resealed: VaultRekeyEntry[] = [];
      const refreshedPlaintexts: Map<string, string> = new Map<string, string>();
      for (let i = 0; i < latestEntries.length; i++) {
        if (generation !== this.sessionGeneration || this.vaultKey !== oldKey) {
          return;
        }
        const entry = latestEntries[i];
        const json = decryptedJson[i];
        const sealed = await ChatCrypto.encryptString(newKey, json);
        if (generation !== this.sessionGeneration || this.vaultKey !== oldKey) {
          return;
        }
        resealed.push({
          vid: entry.vid,
          iv: sealed.iv,
          ciphertext: sealed.ciphertext,
          expected_updated_at: entry.updated_at
        });
        refreshedPlaintexts.set(entry.vid, json);
      }
      const body: VaultRekey = {
        salt: newSalt,
        kdf: 'PBKDF2',
        kdf_hash: 'SHA-256',
        iterations: ChatCrypto.defaultIterations,
        algo: 'AES-GCM',
        verifier_iv: verifier.iv,
        verifier_cipher: verifier.cipher,
        entries: resealed
      };
      if (generation !== this.sessionGeneration || this.vaultKey !== oldKey) {
        return;
      }
      submitted = true;
      const newMeta = await AppEnv.getInstance().api.post<VaultMeta>('/cottage/vault/rekey', body);
      if (generation !== this.sessionGeneration || this.vaultKey !== oldKey) {
        return;
      }
      this.sessionGeneration += 1;
      this.meta = newMeta;
      this.vaultKey = newKey;
      this.plaintexts = refreshedPlaintexts;
      this.showRekeySheet = false;
      this.rekeyPass = '';
      this.rekeyConfirm = '';
      this.message = '保险箱口令已更新';
      await this.loadEntries();
    } catch (error) {
      if (generation !== this.sessionGeneration || this.vaultKey !== oldKey) {
        return;
      }
      if (submitted) {
        const explicitClientError = error instanceof ApiError && error.kind === 'http' &&
          error.status >= 400 && error.status < 500;
        if (explicitClientError) {
          if (error instanceof ApiError && error.status === 409) {
            this.rekeyError = '部分条目已被对方修改，请重新读取后再试';
            this.plaintexts.clear();
            await this.loadEntries();
          } else {
            this.rekeyError = ApiError.describe(error as Object);
          }
        } else {
          await this.handleUncertainRekey();
        }
      } else {
        this.rekeyError = ApiError.describe(error as Object);
      }
    } finally {
      this.working = false;
    }
  }

  private async handleUncertainRekey(): Promise<void> {
    this.sessionGeneration += 1;
    const generation = this.sessionGeneration;
    this.editGeneration += 1;
    this.vaultKey = null;
    this.meta = null;
    this.plaintexts.clear();
    this.phase = 'loading';
    this.error = '';
    this.expandedVid = '';
    this.showEntrySheet = false;
    this.editingVid = '';
    this.entryTitle = '';
    this.entryBody = '';
    this.entryError = '';
    this.saving = false;
    this.showRekeySheet = false;
    this.rekeyPass = '';
    this.rekeyConfirm = '';
    const views: VaultItemView[] = [];
    for (const item of this.items) {
      views.push(new VaultItemView(item.entry, null));
    }
    this.items = views;
    const message = '改密结果不确定，已锁定保险箱，请重新解锁并确认条目内容';
    this.rekeyError = message;
    try {
      const meta = await AppEnv.getInstance().api.get<VaultMeta>('/cottage/vault/meta');
      if (generation === this.sessionGeneration && this.vaultKey === null) {
        this.meta = meta;
        this.error = message;
        this.phase = meta.initialized ? 'locked' : 'setup';
      }
    } catch (metaError) {
      if (generation === this.sessionGeneration && this.vaultKey === null) {
        this.meta = null;
        this.phase = 'loading';
        this.error = `${message}，且刷新元数据失败，请点击重试`;
      }
    }
  }

  private resetVault(): void {
    confirmDialog('重置保险箱', '将彻底删除保险箱口令和全部加密条目，且无法恢复。确定继续吗？', async () => {
      this.working = true;
      try {
        await AppEnv.getInstance().api.postVoid('/cottage/vault/reset');
        this.sessionGeneration += 1;
        this.editGeneration += 1;
        this.vaultKey = null;
        this.meta = null;
        this.plaintexts.clear();
        this.items = [];
        this.phase = 'setup';
        this.expandedVid = '';
        this.showEntrySheet = false;
        this.editingVid = '';
        this.entryTitle = '';
        this.entryBody = '';
        this.entryError = '';
        this.showRekeySheet = false;
        this.rekeyError = '';
        this.error = '';
        this.message = '保险箱已重置';
      } catch (error) {
        const failure = ApiError.describe(error as Object);
        if (this.phase === 'unlocked') {
          this.message = failure;
        } else {
          this.error = failure;
        }
      } finally {
        this.working = false;
      }
    });
  }

  @Builder
  private headerActions() {
    Row({ space: 8 }) {
      Text('锁定')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_primary'))
        .padding(4)
        .onClick(() => {
          this.lockVault();
        })
      Text('改密')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_primary'))
        .padding(4)
        .onClick(() => {
          this.openRekey();
        })
      Text('重置')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.love_rose'))
        .padding(4)
        .onClick(() => {
          if (!this.working) {
            this.resetVault();
          }
        })
    }
  }

  @Builder
  private keySheet() {
    ModalSheet({
      title: this.keyMode === 'setup' ? '设置保险箱口令' : '解锁保险箱',
      sheetHeight: '64%',
      onClose: () => {
        this.showKeySheet = false;
      }
    }) {
      Column({ space: 12 }) {
        if (this.keyMode === 'setup') {
          Text('设置一个只有你们知道的口令。保险箱内容在本机加密后上传，服务端只保存校验值，无法读取明文。')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
            .width('100%')
        } else {
          Text('输入共享口令，在本地派生密钥并解密保险箱条目。口令不会离开设备。')
            .fontSize(13)
            .fontColor($r('app.color.love_secondary'))
            .width('100%')
        }
        LoveTextField({
          label: '保险箱口令',
          value: this.passphrase,
          placeholder: '至少 6 位',
          password: true,
          onChange: (value: string) => {
            this.passphrase = value;
          }
        })
        if (this.keyMode === 'setup') {
          LoveTextField({
            label: '确认口令',
            value: this.passphraseConfirm,
            placeholder: '再次输入口令',
            password: true,
            onChange: (value: string) => {
              this.passphraseConfirm = value;
            }
          })
          Text('忘记口令将无法解密已保存的条目。')
            .fontSize(12)
            .fontColor($r('app.color.love_secondary'))
            .width('100%')
        }
        LoveErrorBanner({ message: this.keyError })
        LovePrimaryButton({
          title: this.keyMode === 'setup' ? '设置口令' : '解锁',
          loading: this.working,
          onTap: () => {
            this.submitKeySheet();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private entrySheet() {
    ModalSheet({
      title: this.editingVid.length > 0 ? '编辑保险箱条目' : '新增保险箱条目',
      sheetHeight: '80%',
      onClose: () => {
        this.showEntrySheet = false;
        this.editGeneration += 1;
      }
    }) {
      Column({ space: 12 }) {
        LoveTextField({
          label: '标题',
          value: this.entryTitle,
          placeholder: '例如：给未来的一封信',
          onChange: (value: string) => {
            this.entryTitle = value;
          }
        })
        LoveTextField({
          label: '内容',
          value: this.entryBody,
          placeholder: '写下私密内容…',
          multiline: true,
          minHeight: 160,
          onChange: (value: string) => {
            this.entryBody = value;
          }
        })
        LoveErrorBanner({ message: this.entryError })
        LovePrimaryButton({
          title: '加密保存',
          loading: this.saving,
          onTap: () => {
            this.saveEntry();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private rekeySheet() {
    ModalSheet({
      title: '修改保险箱口令',
      sheetHeight: '64%',
      onClose: () => {
        this.showRekeySheet = false;
      }
    }) {
      Column({ space: 12 }) {
        Text('修改口令会用新密钥重新加密全部条目并上传，请确保当前保险箱已解锁。')
          .fontSize(13)
          .fontColor($r('app.color.love_secondary'))
          .width('100%')
        LoveTextField({
          label: '新口令',
          value: this.rekeyPass,
          placeholder: '至少 6 位',
          password: true,
          onChange: (value: string) => {
            this.rekeyPass = value;
          }
        })
        LoveTextField({
          label: '确认新口令',
          value: this.rekeyConfirm,
          placeholder: '再次输入新口令',
          password: true,
          onChange: (value: string) => {
            this.rekeyConfirm = value;
          }
        })
        LoveErrorBanner({ message: this.rekeyError })
        LovePrimaryButton({
          title: '更新口令',
          loading: this.working,
          onTap: () => {
            this.submitRekey();
          }
        })
      }
      .width('100%')
    }
  }

  @Builder
  private gateView(icon: string, title: string, message: string, buttonTitle: string, mode: string) {
    Column({ space: 16 }) {
      if (this.error.length > 0) {
        LoveErrorBanner({ message: this.error })
      }
      LoveEmptyState({ icon: icon, title: title, message: message })
      LovePrimaryButton({
        title: buttonTitle,
        loading: this.working,
        onTap: () => {
          this.openKeySheet(mode);
        }
      })
        .padding({ left: 40, right: 40 })
      if (mode === 'unlock') {
        Text('保险箱内容全程加密，解锁前只显示条目数量。')
          .fontSize(12)
          .fontColor($r('app.color.love_secondary'))
          .textAlign(TextAlign.Center)
          .padding({ left: 28, right: 28 })
        Text('忘记口令？重置保险箱')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.love_rose'))
          .padding(4)
          .onClick(() => {
            if (!this.working) {
              this.resetVault();
            }
          })
      }
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .padding(16)
  }

  @Builder
  private unlockedView() {
    Scroll() {
      Column({ space: 12 }) {
        LoveSuccessBanner({ message: this.message })
        LoveErrorBanner({ message: this.error })
        if (this.items.length === 0) {
          LoveEmptyState({ icon: 'vault', title: '保险箱是空的', message: '把不想被服务端读取的内容加密存进来。' })
        } else {
          ForEach(this.items, (item: VaultItemView) => {
            LoveSoftCard() {
              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  AppIcon({
                    name: item.envelope === null ? 'lock' : 'lock-open',
                    iconSize: 18,
                    color: item.envelope === null ? $r('app.color.love_rose') : $r('app.color.love_lavender'),
                    strokeWidth: 1.8
                  })
                  Column({ space: 2 }) {
                    Text(item.envelope !== null ? item.envelope.title : '无法解密的条目')
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_text'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(Format.formatDateTime(Format.parseServerDate(item.entry.updated_at) ?? Date.now()))
                      .fontSize(11)
                      .fontColor($r('app.color.love_secondary'))
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  AppIcon({
                    name: this.expandedVid === item.entry.vid ? 'chevron-up' : 'chevron-down',
                    iconSize: 16,
                    color: $r('app.color.love_secondary'),
                    strokeWidth: 2
                  })
                }
                .width('100%')
                .onClick(() => {
                  this.expandedVid = this.expandedVid === item.entry.vid ? '' : item.entry.vid;
                })
                if (this.expandedVid === item.entry.vid) {
                  Text(item.envelope !== null ? item.envelope.body : '无法解密该条目，可能口令不匹配。')
                    .fontSize(14)
                    .lineHeight(22)
                    .fontColor($r('app.color.love_text'))
                    .width('100%')
                    .padding(12)
                    .backgroundColor($r('app.color.love_background'))
                    .borderRadius(12)
                  Row({ space: 14 }) {
                    Text('编辑')
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_primary'))
                      .onClick(() => {
                        this.openEntrySheet(item);
                      })
                    Blank()
                    Text('删除')
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.love_rose'))
                      .onClick(() => {
                        this.deleteEntry(item);
                      })
                  }
                  .width('100%')
                }
              }
              .width('100%')
            }
          }, (item: VaultItemView) => item.entry.vid)
        }
        Column().height(80)
      }
      .width('100%')
      .padding(16)
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Column() {
        PageHeader({ title: '保险箱' }) {
          if (this.phase === 'unlocked') {
            this.headerActions()
          }
        }
        if (this.phase === 'loading') {
          if (this.error.length > 0) {
            LoveErrorView({
              message: this.error,
              onRetry: () => {
                this.start();
              }
            })
          } else {
            LoveLoadingView()
          }
        } else if (this.phase === 'setup') {
          this.gateView('vault', '设置保险箱口令', '首次使用需要设置共享口令，服务端无法读取你的保险箱内容。', '设置口令', 'setup')
        } else if (this.phase === 'locked') {
          this.gateView('lock', '保险箱已锁定', '输入共享口令以在本地解密条目。', '解锁保险箱', 'unlock')
        } else {
          this.unlockedView()
        }
      }
      .width('100%')
      .height('100%')

      if (this.phase === 'unlocked') {
        LoveFab({
          title: '新增条目',
          onTap: () => {
            this.openEntrySheet(null);
            }
        })
      }

      if (this.showKeySheet) {
        this.keySheet()
      }
      if (this.showEntrySheet) {
        this.entrySheet()
      }
      if (this.showRekeySheet) {
        this.rekeySheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.love_background'))
  }
}
