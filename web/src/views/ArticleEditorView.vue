<!--
  Love Journal - a private journal + blog + real-time interaction platform for couples.
  Copyright (C) 2026 Love Journal Contributors

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU Affero General Public License as published
  by the Free Software Foundation, version 3 of the License.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU Affero General Public License for more details.

  You should have received a copy of the GNU Affero General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.
-->

<template>
  <div class="editor-page">
    <!-- 顶部工具栏 -->
    <div class="editor-toolbar">
      <div class="toolbar-left">
        <button class="btn-ghost" @click="goBack">
          <span class="icon">←</span> {{ t('articleEditor.back') }}
        </button>
        <div class="editor-title-input">
          <input 
            v-model="article.title" 
            class="title-input" 
            :placeholder="t('articleEditor.titlePlaceholder')"
            @input="markAsModified"
          />
        </div>
      </div>
      
      <div class="toolbar-right">
        <span v-if="hasUnsavedChanges" class="unsaved-indicator">{{ t('articleEditor.unsaved') }}</span>
        <span v-else-if="lastSaved" class="saved-indicator">{{ t('articleEditor.saved') }}</span>
        <span v-if="lastLocalSaved" class="local-draft-indicator" :title="t('articleEditor.localDraftHint')">
          {{ t('articleEditor.localSaved', { time: lastLocalSaved }) }}
        </span>
        <span v-if="draftSuppressed" class="draft-suppressed-indicator" role="status" :title="t('articleEditor.draftNotStoredHint')">
          {{ t('articleEditor.draftNotStored') }}
        </span>
        <span v-if="saveError" class="save-error" role="alert">{{ saveError }}</span>
        
        <button class="btn-secondary" @click="showSettingsModal = true">
          <span class="icon">⚙️</span> {{ t('articleEditor.settings') }}
        </button>
        
        <button 
          v-if="article.status === 'Draft'" 
          class="btn-secondary" 
          :disabled="saving"
          @click="saveDraft"
        >
          <span class="icon">💾</span> {{ saving ? t('articleEditor.saving') : t('articleEditor.saveDraft') }}
        </button>
        
        <button 
          class="btn-primary" 
          :disabled="saving || !article.title"
          @click="publish"
        >
          <span class="icon">🚀</span> {{ article.status === 'Published' ? t('articleEditor.update') : t('articleEditor.publish') }}
        </button>
      </div>
    </div>

    <!-- 编辑器主体 -->
    <div class="editor-container">
      <RichTextEditor
        ref="editorRef"
        v-model="article.content"
        :height="editorHeight"
        :mode="editorMode"
        :upload-url="uploadUrl"
        :placeholder="t('articleEditor.contentPlaceholder')"
        @change="markAsModified"
        @upload="handleUpload"
      />
    </div>

    <!-- 设置模态框 -->
    <div v-if="showSettingsModal" class="modal-overlay" @click.self="showSettingsModal = false">
      <div class="modal-content settings-modal">
        <div class="modal-header">
          <h3>{{ t('articleEditor.settingsTitle') }}</h3>
          <button class="btn-icon" @click="showSettingsModal = false">✕</button>
        </div>
        
        <div class="modal-body">
          <div class="form-group">
            <label>{{ t('articleEditor.excerpt') }}</label>
            <textarea
              v-model="article.excerpt"
              class="input"
              rows="3"
              :placeholder="t('articleEditor.excerptPlaceholder')"
              @input="markAsModified"
            ></textarea>
          </div>

          <div class="form-group">
            <label>{{ t('articleEditor.coverImage') }}</label>
            <div class="cover-upload">
              <div v-if="article.cover_url" class="cover-preview">
                <img :src="resolveAssetUrl(article.cover_url)" :alt="t('articleEditor.coverAlt')" />
                <button class="btn-remove" @click="article.cover_url = null; markAsModified()">
                  {{ t('articleEditor.remove') }}
                </button>
              </div>
              <div v-else class="cover-placeholder">
                <input 
                  ref="coverInput" 
                  type="file"
                  accept="image/*" 
                  style="display: none"
                  @change="handleCoverUpload"
                />
                <button class="btn-secondary" @click="$refs.coverInput.click()">
                  {{ t('articleEditor.uploadCover') }}
                </button>
              </div>
            </div>
          </div>

          <div class="form-group">
            <label>{{ t('articleEditor.tags') }}</label>
            <input
              v-model="article.tagsText"
              class="input"
              :placeholder="t('articleEditor.tagsPlaceholder')"
              @input="markAsModified"
            />
          </div>

          <div class="form-row">
            <div class="form-group">
              <label>{{ t('articleEditor.visibility') }}</label>
              <select v-model="article.visibility" class="input" @change="markAsModified">
                <option value="public">{{ t('articleEditor.visibilityPublic') }}</option>
                <option value="guest_viewable">{{ t('articleEditor.visibilityGuest') }}</option>
                <option value="partners_only">{{ t('articleEditor.visibilityPartners') }}</option>
                <option value="private">{{ t('articleEditor.visibilityPrivate') }}</option>
                <option value="password_protected">{{ t('articleEditor.visibilityPassword') }}</option>
              </select>
            </div>

            <div class="form-group">
              <label>{{ t('articleEditor.status') }}</label>
              <select v-model="article.status" class="input" @change="markAsModified">
                <option value="Draft">{{ t('articleEditor.statusDraft') }}</option>
                <option value="Published">{{ t('articleEditor.statusPublished') }}</option>
              </select>
            </div>
          </div>

          <div v-if="article.visibility === 'password_protected'" class="form-group">
            <label>{{ t('articleEditor.accessPassword') }}</label>
            <input 
              v-model="article.password" 
              type="password" 
              class="input" 
              :placeholder="t('articleEditor.passwordPlaceholder')"
              @input="markAsModified"
            />
          </div>

          <div class="form-group">
            <label class="checkbox-label">
              <input
                v-model="article.partner_can_edit"
                type="checkbox"
                @change="markAsModified"
              />
              <span>{{ t('articleEditor.allowPartnerEdit') }}</span>
            </label>
          </div>

          <div class="form-group">
            <label class="checkbox-label">
              <input
                v-model="article.is_co_created"
                type="checkbox"
                :disabled="article.is_co_created"
                @change="markAsModified"
              />
              <span>
                {{ t('articleEditor.markCoCreated') }}
                <small v-if="article.is_co_created" class="muted-hint">
                  {{ t('articleEditor.coCreatedLockedHint') }}
                </small>
                <small v-else class="muted-hint">
                  {{ t('articleEditor.coCreatedEnableHint') }}
                </small>
              </span>
            </label>
          </div>

          <div class="form-group">
            <label>{{ t('articleEditor.editorMode') }}</label>
            <div class="mode-selector">
              <button
                :class="['mode-btn', editorMode === 'wysiwyg' && 'active']"
                @click="editorMode = 'wysiwyg'"
              >
                {{ t('articleEditor.modeWysiwyg') }}
              </button>
              <button
                :class="['mode-btn', editorMode === 'ir' && 'active']"
                @click="editorMode = 'ir'"
              >
                {{ t('articleEditor.modeIR') }}
              </button>
              <button
                :class="['mode-btn', editorMode === 'sv' && 'active']"
                @click="editorMode = 'sv'"
              >
                {{ t('articleEditor.modeSV') }}
              </button>
            </div>
          </div>
        </div>

        <div class="modal-footer">
          <button class="btn-secondary" @click="showSettingsModal = false">
            {{ t('articleEditor.close') }}
          </button>
        </div>
      </div>
    </div>
  </div>
</template>

<script setup>
import { ref, computed, onMounted, onBeforeUnmount, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { useI18n } from "vue-i18n";
import RichTextEditor from '../components/RichTextEditor.vue';
import { createArticle, fetchArticle, isOutboxQueued, resolveApiUrl, resolveAssetUrl, updateArticle, uploadFile } from '../lib/api';
import { confirmDialog, alertDialog, choiceDialog } from '../lib/dialog';
import { CONFLICT_OUTCOME, decideConflictOutcome } from '../lib/saveConflict';
import { editorRouteKey, isCurrentEditorSave } from '../utils/editorSave';
import {
  adoptLocalDraftHandle,
  currentDraftUid,
  draftContentIsProtected,
  draftIsWorthRestoring,
  draftMatchesSaved,
  forgetDraftServerAid,
  isLocalDraftHandle,
  listLocalDrafts,
  loadArticleDraft,
  releaseLocalDraftHandle,
  removeArticleDraft,
  resolveDraftServerAid,
  saveArticleDraft,
  useLocalDraftHandle,
} from '../lib/offline/drafts';
import { parseTags } from '../utils/helpers';

const route = useRoute();
const router = useRouter();
const { t } = useI18n();

const editorRef = ref(null);
const coverInput = ref(null);
const showSettingsModal = ref(false);
const saving = ref(false);
const hasUnsavedChanges = ref(false);
const lastSaved = ref(null);
const saveError = ref('');
const editorMode = ref('wysiwyg'); // wysiwyg, ir, sv

// Tracks the article version that the current editor buffer was last known
// to match. Used as the `If-Match` value on save so the server can reject
// concurrent partner edits with a 409 instead of silently overwriting them.
const baseVersion = ref(null);

// 本地草稿（IndexedDB）：打开时记录的服务端 updated_at，仅作诊断/文案参考，
// 恢复判定不再使用它（跨时钟不可比，见设计文档 §5.2）。
const serverUpdatedAt = ref(null);
// 工具栏「已本地保存」指示的时间戳。
const lastLocalSaved = ref('');
// 密码保护/加密内容一律不落盘（§5.1）：此时不能让用户以为"本机有草稿兜底"。
const draftSuppressed = ref(false);
// 编辑器**打开时**的账号（§4.2 硬规则 2）。此后即使别的标签页换了账号，本编辑器
// 也只往这个 uid 的草稿键里写；对不上就整体拒写，避免 A 的正文挂到 B 名下。
const sessionUid = ref(null);
let draftSaveTimer = null;

function emptyArticle() {
  return {
    aid: null,
    title: '',
    content: '',
    excerpt: '',
    cover_url: null,
    tagsText: '',
    status: 'Draft',
    visibility: 'public',
    password: '',
    // 服务端文章行上的加密标记（§2.1）：保存载荷不带它，只判载荷会把加密文章的
    // 明文正文写进本机离线队列。新建文章没有这一状态，恒为 false。
    is_encrypted: false,
    partner_can_edit: false,
    is_co_created: false
  };
}

const article = ref(emptyArticle());
let editRevision = 0;
let loadGeneration = 0;
let saveGeneration = 0;

const uploadUrl = computed(() => {
  return resolveApiUrl("/v1/uploads/articles");
});

const editorHeight = computed(() => {
  return `${window.innerHeight - 80}px`;
});

// 加载文章
async function loadArticle() {
  const aid = route.params.aid;
  const generation = ++loadGeneration;
  saveGeneration += 1;
  saving.value = false;
  saveError.value = '';
  // 账号在打开这一刻定死（§4.2 硬规则 2）：之后本编辑器只认这个 uid 的草稿键。
  sessionUid.value = currentDraftUid();
  if (!aid || aid === 'new') {
    article.value = emptyArticle();
    baseVersion.value = null;
    editRevision = 0;
    hasUnsavedChanges.value = false;
    lastSaved.value = null;
    await maybeRestoreLocalDraft(draftScopeId(), {}, generation);
    return;
  }

  try {
    const data = await fetchArticle(aid);
    if (generation !== loadGeneration) return;
    article.value = {
      aid: data.aid,
      title: data.title || '',
      content: convertBlocksToMarkdown(data.blocks || []),
      excerpt: data.excerpt || '',
      cover_url: data.cover_url || null,
      tagsText: (data.tags || []).join(', '),
      status: data.status || 'Draft',
      visibility: data.visibility || 'public',
      password: '',
      // 密级判据之一（§2.1）：加密文章的正文在编辑缓冲区里是明文。
      is_encrypted: Boolean(data.is_encrypted),
      partner_can_edit: data.partner_can_edit || false,
      is_co_created: Boolean(data.is_co_created)
    };
    // Store the version the buffer was loaded from so subsequent saves can
    // opt into optimistic concurrency via `If-Match`.
    baseVersion.value = data.__etag ?? data.version ?? null;
    serverUpdatedAt.value = data.updated_at || null;
    editRevision = 0;
    hasUnsavedChanges.value = false;
    // 恢复判定按版本与内容标识，不再拿本地时钟和服务端时间比大小。
    await maybeRestoreLocalDraft(aid, {
      serverVersion: baseVersion.value,
      savedTitle: article.value.title,
      savedContent: article.value.content,
      // 只改可见性（公开→仅自己）也是一次未同步编辑：正文与服务端版本都没动，
      // 不比这一项就会把草稿静默删掉（设计文档 §5.2）。
      serverVisibility: data.visibility || null,
      // 摘要/标签/状态/协作开关同理：草稿里存的是编辑态，只改了它们也是一次
      // 没同步出去的编辑（§4.2 硬规则之外的字段完整性要求）。
      serverFields: {
        excerpt: data.excerpt ?? null,
        tags: data.tags ?? null,
        status: data.status ?? null,
        partnerCanEdit: data.partner_can_edit ?? null,
        isCoCreated: data.is_co_created ?? null,
      },
    }, generation);
  } catch (_error) {
    if (generation !== loadGeneration) return;
    await alertDialog(t('articleEditor.loadFailed'));
    goBack();
  }
}

// ---- 本地草稿（IndexedDB）----

function currentEditorContent() {
  return editorRef.value?.getValue() || article.value.content;
}

/**
 * 当前编辑态是否属于「正文绝不落本机」的一类（§2.1）。
 *
 * 本地草稿与离线写队列必须用**同一个**判据：两处都是明文 JSON 落盘，一处放行而另一处
 * 拦下没有意义。判据取三个来源——编辑中的 `visibility`（用户随时能改）、服务端文章行上
 * 的 `is_encrypted`（保存载荷里没有它，只判载荷就会漏）、以及是否填了访问密码。
 */
function editingContentIsProtected() {
  return draftContentIsProtected({
    visibility: article.value.visibility,
    isEncrypted: article.value.is_encrypted,
    requiresPassword: Boolean(article.value.password),
  });
}

/** 立即把当前编辑态写入本地草稿（fire-and-forget；不可用时静默）。 */
function captureLocalDraft() {
  const title = article.value.title;
  const content = currentEditorContent();
  const blank = !String(title || "").trim() && !String(content || "").trim();
  // 干净缓冲区没有新内容可存，写下去只会给刚落盘的正文盖上一个新的"待恢复"时间戳。
  // 清空正文属于"有未保存修改"，必须继续往下走：saveArticleDraft 遇到标题和正文
  // 都空会删掉旧草稿，早退等于把用户删掉的文字留在库里、下次打开还能"恢复"出来。
  if (!hasUnsavedChanges.value) return;
  saveArticleDraft({
    aid: draftScopeId(),
    title,
    content,
    coverUrl: article.value.cover_url,
    baseVersion: baseVersion.value,
    serverUpdatedAt: serverUpdatedAt.value,
    // 密级随编辑态走（§5.1）：改成密码保护（或填了访问密码）后正文不再落盘，
    // saveArticleDraft 会顺手删掉本机之前那份明文副本。
    visibility: article.value.visibility,
    isEncrypted: Boolean(article.value.is_encrypted),
    requiresPassword: Boolean(article.value.password),
    // 设置面板里那几项同样是"编辑中的内容"：不落草稿就等于离线改完一关页即丢（§4.2）。
    // 访问密码只作为上面的判据参与，值本身永不落盘。
    excerpt: article.value.excerpt || null,
    tags: parseTags(article.value.tagsText),
    status: article.value.status,
    partnerCanEdit: Boolean(article.value.partner_can_edit),
    isCoCreated: Boolean(article.value.is_co_created),
    sessionUid: sessionUid.value,
  }).then((saved) => {
    if (saved && !blank) lastLocalSaved.value = new Date().toLocaleTimeString();
    // 没写成功 = 本机不留这份草稿（§5.1 的密级判据命中，或存储不可用）。诚实告诉
    // 用户"关页就没了"，而不是让工具栏继续显示上一次成功保存的时间戳。
    if (!saved && !blank) draftSuppressed.value = true;
    else draftSuppressed.value = false;
  });
}

/** 输入防抖 3s 后写本地草稿；连续输入只在停顿后落盘一次。 */
function scheduleLocalDraft() {
  if (draftSaveTimer) clearTimeout(draftSaveTimer);
  draftSaveTimer = setTimeout(captureLocalDraft, 3000);
}

/**
 * 加载完成后检查本地草稿：草稿的基版本与服务端当前版本不同、版本相同但可见性/
 * 元数据或正文确实不同时才提示恢复。恢复会把标题/正文/封面/可见性/摘要/标签/状态/
 * 协作开关回填进编辑器并标记未保存，后续保存按设计文档 §5.2 带可验证的 If-Match，
 * 撞 409 走冲突流程。
 */
async function maybeRestoreLocalDraft(scopeId, serverState, generation) {
  const draft = await loadArticleDraft(scopeId, sessionUid.value);
  if (generation !== loadGeneration) return;
  if (!draft) {
    // 新建文章用的是本次会话自己的句柄，命中不了草稿；同账号其它没提交出去的新建
    // 还留在库里，得在这里交给用户挑选，否则它们永远躺在 IndexedDB 里（§4.2）。
    if (isLocalDraftHandle(scopeId)) await offerUnsubmittedDrafts(scopeId, generation);
    return;
  }
  if (!draftIsWorthRestoring(draft, serverState)) return;
  const time = new Date(draft.updatedAt).toLocaleString();
  const restore = await confirmDialog(
    t('articleEditor.localDraftFound', { time }),
    { confirmText: t('articleEditor.restore'), cancelText: t('articleEditor.discard') },
  );
  if (generation !== loadGeneration) return;
  if (!restore) {
    await removeArticleDraft(scopeId, sessionUid.value);
    return;
  }
  applyDraftToBuffer(draft);
}

/** 列出本账号名下其它"从没创建成功"的新建草稿，让用户挑一篇接着写。 */
async function offerUnsubmittedDrafts(scopeId, generation) {
  const drafts = await listLocalDrafts(sessionUid.value);
  if (generation !== loadGeneration) return;
  const candidates = drafts.filter(
    (item) =>
      item.aid !== scopeId &&
      (String(item.title || '').trim() || String(item.content || '').trim()),
  );
  if (!candidates.length) return;
  const choices = candidates.slice(0, 5).map((item) => ({
    label: `${String(item.title || '').trim() || t('articleEditor.untitledDraft')} · ${new Date(
      item.updatedAt || Date.now(),
    ).toLocaleString()}`,
    value: item.aid,
  }));
  choices.push({ label: t('articleEditor.keepWritingNewDraft'), value: null });
  const picked = await choiceDialog(t('articleEditor.localDraftsFound', { count: candidates.length }), choices);
  if (generation !== loadGeneration) return;
  const target = candidates.find((item) => item.aid === picked);
  if (!target) return;
  // 接着写这篇：把会话句柄换成它的句柄，后续防抖保存继续落在同一份草稿上。
  adoptLocalDraftHandle(target.aid);
  applyDraftToBuffer(target);
}

/** 把一份草稿回填进编辑缓冲（§5.2 的恢复动作）。 */
function applyDraftToBuffer(draft) {
  article.value.title = draft.title || '';
  article.value.content = draft.content || '';
  // 封面要按"草稿里存了什么"回填，包括 null：用户在本地把服务端封面删掉后，
  // 草稿存的是 coverUrl=null。只判真值会跳过这次删除，恢复出来的还是服务端
  // 那张封面，下一次保存又把用户已经删掉的封面写回服务器。
  if ('coverUrl' in draft) article.value.cover_url = draft.coverUrl ?? null;
  // 可见性也是编辑态的一部分：判据既然把"只改可见性"算作未同步改动，恢复就必须
  // 把它一起交还，否则用户恢复了正文却拿不回那次"改成仅自己可见"。受保护取值本来
  // 就不会落盘（§5.1），这里能读到的只有 public/private/partners_only。
  if (draft.visibility) article.value.visibility = draft.visibility;
  // 设置面板里那几项同理：判据把它们算作未同步改动，恢复就得一并交还（§4.2）。
  if ('excerpt' in draft) article.value.excerpt = draft.excerpt ?? '';
  if (Array.isArray(draft.tags)) article.value.tagsText = draft.tags.join(', ');
  if (draft.status) article.value.status = draft.status;
  if ('partnerCanEdit' in draft) article.value.partner_can_edit = Boolean(draft.partnerCanEdit);
  if ('isCoCreated' in draft) article.value.is_co_created = Boolean(draft.isCoCreated);
  // 草稿基于旧版本时保留其 baseVersion：保存遇到 409 会走既有冲突弹窗。
  if (draft.baseVersion != null) baseVersion.value = draft.baseVersion;
  markAsModified();
}

// 将 blocks 转换为 Markdown
function convertBlocksToMarkdown(blocks) {
  if (!blocks || blocks.length === 0) return '';
  
  return blocks.map(block => {
    switch (block.block_type) {
      case 'Heading':
        return `## ${block.content}\n`;
      case 'Quote':
        return `> ${block.content}\n`;
      case 'Image':
        return `![${t('articleEditor.imageAlt')}](${resolveAssetUrl(block.content)})\n`;
      case 'Paragraph':
      default:
        return `${block.content}\n`;
    }
  }).join('\n');
}

// 将 Markdown 转换为 blocks（用于保存）
function convertMarkdownToBlocks(markdown) {
  if (!markdown) return [];
  
  const lines = markdown.split('\n');
  const blocks = [];
  let currentParagraph = [];
  let sortOrder = 0;

  for (const line of lines) {
    const trimmed = line.trim();
    
    // 标题
    if (trimmed.startsWith('## ')) {
      if (currentParagraph.length > 0) {
        blocks.push({
          block_type: 'Paragraph',
          content: currentParagraph.join('\n'),
          sort_order: sortOrder++
        });
        currentParagraph = [];
      }
      blocks.push({
        block_type: 'Heading',
        content: trimmed.substring(3),
        sort_order: sortOrder++
      });
    }
    // 引用
    else if (trimmed.startsWith('> ')) {
      if (currentParagraph.length > 0) {
        blocks.push({
          block_type: 'Paragraph',
          content: currentParagraph.join('\n'),
          sort_order: sortOrder++
        });
        currentParagraph = [];
      }
      blocks.push({
        block_type: 'Quote',
        content: trimmed.substring(2),
        sort_order: sortOrder++
      });
    }
    // 图片
    else if (trimmed.match(/^!\[.*\]\(.*\)$/)) {
      if (currentParagraph.length > 0) {
        blocks.push({
          block_type: 'Paragraph',
          content: currentParagraph.join('\n'),
          sort_order: sortOrder++
        });
        currentParagraph = [];
      }
      const match = trimmed.match(/!\[.*\]\((.*)\)/);
      if (match) {
        blocks.push({
          block_type: 'Image',
          content: match[1],
          sort_order: sortOrder++
        });
      }
    }
    // 空行
    else if (trimmed === '') {
      if (currentParagraph.length > 0) {
        blocks.push({
          block_type: 'Paragraph',
          content: currentParagraph.join('\n'),
          sort_order: sortOrder++
        });
        currentParagraph = [];
      }
    }
    // 普通段落
    else {
      currentParagraph.push(line);
    }
  }

  // 处理最后的段落
  if (currentParagraph.length > 0) {
    blocks.push({
      block_type: 'Paragraph',
      content: currentParagraph.join('\n'),
      sort_order: sortOrder++
    });
  }

  return blocks;
}

// 保存草稿
async function saveDraft() {
  await saveArticle({ status: article.value.status, notify: true });
}

// 发布
async function publish() {
  await saveArticle({ status: 'Published', notify: true });
}

/**
 * 本草稿作用域的标识（§4.2 硬规则 3），同时是写队列里"这次创作"的资源键来源。
 *
 * 已落库的文章用服务端 aid；"新建文章"用 `local:<uuid>` 句柄——同一账号在两个
 * 标签页各写一篇时，共用 `article:new` 会让后一次保存覆盖前一次，重开只能找回一篇。
 * 句柄来自 sessionStorage，同标签页刷新后仍是同一个（找回自己那份），跨标签页各一个。
 */
function draftScopeId() {
  if (article.value.aid) return article.value.aid;
  const routeAid = route.params.aid;
  if (routeAid && String(routeAid) !== 'new') return String(routeAid);
  return useLocalDraftHandle();
}

/**
 * 认领离线创建重放后拿到的服务端 aid：把它接进当前缓冲，后续保存走更新分支。
 *
 * 只有本地还存在这次创作的草稿时才认领——映射可能属于早已关掉的会话，无脑
 * 认领会把新写的一篇文章覆盖到旧文章上。认领即消费：映射随即删除。
 */
async function adoptResolvedServerAid(saveIdentity) {
  if (article.value.aid) return;
  const localId = draftScopeId();
  const draft = await loadArticleDraft(localId, sessionUid.value);
  if (!draft) return;
  const serverAid = await resolveDraftServerAid(localId);
  if (!serverAid) return;
  article.value.aid = serverAid;
  // 服务端版本以草稿记录的基版本为准；拿不到就不带 If-Match（本次保存覆盖）。
  baseVersion.value = draft.baseVersion ?? null;
  if (saveIdentity) saveIdentity.routeKey = editorRouteKey(serverAid);
  await forgetDraftServerAid(localId);
  await router.replace({ name: 'article-editor', params: { aid: serverAid } });
}

// 保存文章。forceSave：409 冲突选「覆盖」后的重试入口——此时外层调用的
// finally 尚未执行（saving 仍为 true），不带它守卫会把递归调用静默拦下
// （覆盖按钮一度失效的原因）；重试会推进 saveGeneration，外层 finally
// 因此不会重复复位 saving。
async function saveArticle({ status = article.value.status, notify = false, forceSave = false } = {}) {
  if (saving.value && !forceSave) return false;
  if (!article.value.title.trim()) {
    if (notify) await alertDialog(t('articleEditor.titleRequired'));
    return false;
  }

  saving.value = true;
  saveError.value = '';
  const requestSaveGeneration = ++saveGeneration;
  const requestLoadGeneration = loadGeneration;
  const saveIdentity = {
    saveGeneration: requestSaveGeneration,
    loadGeneration: requestLoadGeneration,
    routeKey: editorRouteKey(route.params.aid)
  };
  const savedRevision = editRevision;
  const statusAtRequest = article.value.status;
  const passwordAtRequest = article.value.password;
  try {
    const content = editorRef.value?.getValue() || article.value.content;
    const blocks = convertMarkdownToBlocks(content);

    const payload = {
      title: article.value.title,
      excerpt: article.value.excerpt || null,
      cover_url: article.value.cover_url || null,
      tags: parseTags(article.value.tagsText),
      status,
      visibility: article.value.visibility,
      // Once a partner has touched the article the server pins
      // `is_co_created` to true; we still echo the latest value back so the
      // user can flip it on themselves for solo drafts.
      is_co_created: Boolean(article.value.is_co_created),
      partner_can_edit: article.value.partner_can_edit,
      blocks: blocks
    };

    // 密码保护
    if (article.value.visibility === 'password_protected' && article.value.password) {
      payload.password = article.value.password;
    }

    let result;
    // 离线入队要的密级声明（§2.1）：载荷里没有 `is_encrypted`，服务端文章行上的加密
    // 状态只有这里知道。不声明的话写队列只能按载荷判——「加密 + private」的文章会被
    // 放行，正文（明文）就躺在 IndexedDB 里了。
    const protection = editingContentIsProtected();
    // 保存成功后要按"请求发出时"的键清草稿：创建分支一旦成功，article.value.aid 就
    // 换成服务端 id，此时再算 draftScopeId() 已经找不到那份草稿了。
    const scopeAtRequest = draftScopeId();
    let createdArticle = false;
    if (!article.value.aid) {
      // 上一次离线创建可能已经重放成功：服务端有文章了，只是当时没把 aid 回
      // 到编辑器。先认领它，否则这次保存会再 POST 一篇重复的。
      await adoptResolvedServerAid(saveIdentity);
    }
    if (article.value.aid) {
      // 更新现有文章
      result = await updateArticle(article.value.aid, payload, {
        ifMatch: baseVersion.value,
        protection,
      });
    } else {
      // 创建新文章（带上本地句柄，供离线重放后回写服务端 id）
      result = await createArticle(payload, { localId: scopeAtRequest, protection });
      if (!saveStillCurrent(saveIdentity)) return false;
      article.value.aid = result.aid;
      createdArticle = true;
      saveIdentity.routeKey = editorRouteKey(result.aid);
      // 更新 URL
      await router.replace({ name: 'article-editor', params: { aid: result.aid } });
    }

    if (!saveStillCurrent(saveIdentity)) return false;

    // Sync the version we now know matches the server so the next save can
    // continue to opt into optimistic concurrency.
    baseVersion.value = result.__etag ?? result.version ?? baseVersion.value;

    // Publishing while the user keeps typing must still advance the local
    // status. Otherwise the next autosave would send the stale Draft value and
    // silently unpublish the article that just succeeded on the server.
    if (article.value.status === statusAtRequest) {
      article.value.status = status;
    }
    if (article.value.password === passwordAtRequest) {
      article.value.password = '';
    }
    if (editRevision === savedRevision) {
      hasUnsavedChanges.value = false;
      // 保存追上防抖窗口时，必须取消那次还没跑的 captureLocalDraft：否则它会在
      // 下面的清理之后把刚落盘的内容重新写成草稿，用户再次打开就看到一条并不
      // 存在的"未保存修改"提示。有更新修订时不能取消——那份草稿是唯一副本。
      if (draftSaveTimer) {
        clearTimeout(draftSaveTimer);
        draftSaveTimer = null;
      }
    }
    lastSaved.value = new Date().toLocaleTimeString();

    // 服务端保存成功：本地草稿只有在"内容与这次落盘的完全一致、且请求发出后没有
    // 新的编辑修订"时才清理。保存期间用户继续输入时，防抖写进去的那份草稿比
    // 刚保存的内容更新，是唯一副本——无条件删就等于丢稿，必须留着可恢复。
    // 标题正文之外还要比本次真正提交的摘要/标签/状态/协作开关（§4.2）：只改了
    // 标签的那次编辑同样可能晚于保存请求落进草稿，比标题正文看不出来。
    // 创建成功会把草稿键迁到 article:<aid>（离线重放路径），两个键各自判断。
    for (const draftAid of new Set([article.value.aid, scopeAtRequest])) {
      if (editRevision !== savedRevision) break;
      const stored = await loadArticleDraft(draftAid, sessionUid.value);
      if (!stored) continue;
      if (
        !draftMatchesSaved(stored, {
          title: payload.title,
          content,
          fields: {
            excerpt: payload.excerpt,
            tags: payload.tags,
            status: payload.status,
            partnerCanEdit: payload.partner_can_edit,
            isCoCreated: payload.is_co_created,
          },
        })
      ) {
        continue;
      }
      await removeArticleDraft(draftAid, sessionUid.value);
    }
    if (createdArticle) {
      // 这篇已经拿到服务端 id，本次创作句柄到此为止：不清的话，下一次"新建文章"
      // 会复用同一个键，把两篇不同的新建叠在同一份草稿上。
      releaseLocalDraftHandle(scopeAtRequest);
    }

    if (notify) await alertDialog(status === 'Published' ? t('articleEditor.publishSuccess') : t('articleEditor.saveSuccess'));
    return true;
  } catch (error) {
    if (!saveStillCurrent(saveIdentity)) return false;
    // 409: 另一方刚刚保存过同一篇文章。让用户在「强制覆盖」「放弃并重载」「取消」之间选择
    if (error?.name === 'ArticleVersionConflictError') {
      const choice = await handleVersionConflict(error);
      // 冲突框是模态且异步的：从发出请求到用户点「覆盖」之间，外层 finally 还没跑，
      // 但用户完全可以切走路由、触发另一次保存，或让 loadArticle 重进编辑器——那
      // 之后 saveIdentity 已经过期。身份是否仍然有效在这里一次性交给纯函数判定，
      // 顺序就不会被后来的人挪错（saveConflict.test.js 钉住了这一点）。
      const outcome = decideConflictOutcome({
        choice,
        stillCurrent: saveStillCurrent(saveIdentity),
        currentVersion: error.currentVersion,
        serverMessage: error.message,
      });
      if (outcome.kind === CONFLICT_OUTCOME.STALE) {
        // 这里的反馈不能挂在 notify 上：自动保存与快捷键保存都是 notify: false，
        // 而能走到这一支说明用户刚刚在冲突框里点了按钮，此时编辑器很可能已随路由
        // 卸载，写 saveError 没有任何地方看得见，等于静默吞掉一次明确的操作。
        // alertDialog 的状态挂在 App.vue 的 AppDialog 上，不随编辑器销毁，所以无
        // 条件弹一次，让「没有执行」这件事必须被看见。
        if (outcome.inForm) {
          saveError.value = t(outcome.messageKey);
        }
        await alertDialog(t(outcome.messageKey));
        return false;
      }
      if (outcome.kind === CONFLICT_OUTCOME.OVERWRITE) {
        // 用户选择覆盖：把 baseVersion 更新为服务端最新版本号后强制重试，
        // 重试携带的 If-Match 即服务端当前版本，乐观锁校验可通过。
        if (outcome.version) {
          baseVersion.value = outcome.version;
        }
        return await saveArticle({ status, notify, forceSave: true });
      }
      if (outcome.kind === CONFLICT_OUTCOME.RELOAD) {
        // 身份复查已在纯函数里做完：切走之后 route.params.aid 已是另一篇，这时
        // 重载会把那一篇的服务端内容当成本文的最新结果盖掉编辑态。
        saveError.value = t(outcome.messageKey);
        await loadArticle();
        return false;
      }
      // cancel
      saveError.value = outcome.message || t(outcome.messageKey);
      return false;
    }

    if (isOutboxQueued(error)) {
      // 这次保存被写进了待同步队列（断网，或同一篇还有没跑完的操作排在它前面），
      // 不是失败：载荷已落 IndexedDB，联网后按队列顺序重放。编辑态与本地草稿都
      // 保持原样——重放结果还没回来，本机这份仍是唯一可读的当前内容。
      if (notify) await alertDialog(t('articleEditor.saveQueuedNotice'));
      return false;
    }

    saveError.value = t('articleEditor.saveFailed');
    if (notify) {
      await alertDialog(t('articleEditor.saveFailedWithReason', { reason: error.response?.data?.detail || error.message }));
    }
    return false;
  } finally {
    if (requestSaveGeneration === saveGeneration) {
      saving.value = false;
    }
  }
}

// 冲突解决对话框：用户选择覆盖 / 重新载入 / 取消
async function handleVersionConflict(error) {
  const expectedVersion = error.expectedVersion ?? '?';
  const currentVersion = error.currentVersion ?? '?';
  const message = t('articleEditor.conflictMessage', { expected: expectedVersion, current: currentVersion });
  const choice = await choiceDialog(message, [
    { label: t('articleEditor.overwrite'), value: 'overwrite', danger: true },
    { label: t('articleEditor.reload'), value: 'reload' }
  ]);
  return choice; // 'overwrite' | 'reload' | null (cancelled)
}

function saveStillCurrent(saveIdentity) {
  return isCurrentEditorSave(saveIdentity, {
    saveGeneration,
    loadGeneration,
    routeKey: editorRouteKey(route.params.aid)
  });
}

// 上传封面
async function handleCoverUpload(event) {
  const file = event.target.files?.[0];
  if (!file) return;

  try {
    const result = await uploadFile(file, 'articles');
    article.value.cover_url = result.url;
    markAsModified();
    await alertDialog(t('articleEditor.coverUploadSuccess'));
  } catch (_error) {
    await alertDialog(t('articleEditor.uploadFailed'));
  }
}

// 处理编辑器上传
function handleUpload(result) {
  if (!result.success) {
    alertDialog(t('articleEditor.imageUploadFailed'));
  }
}

// 标记为已修改
function markAsModified() {
  editRevision += 1;
  hasUnsavedChanges.value = true;
  saveError.value = '';
  scheduleLocalDraft();
}

// §5.1 硬规则 4：密级变化本身就是一次必须**立即**执行的写入，不能等 3s 防抖，
// 也不能等关页 flush。拒写与"删掉本机那份明文旧草稿"的判定都发生在写入那一刻，
// 触发器不跑，明文就要一直躺到用户正常关闭或切后台为止——中途崩溃/被强杀就留下了。
watch(
  () => [article.value.visibility, Boolean(article.value.password)],
  () => {
    // 首次加载回填服务端值时缓冲是干净的：那时没有本机草稿可清（受保护内容从来没
    // 被写过盘），跑一次反而会把服务端可见性误记成一次"编辑"。
    if (!hasUnsavedChanges.value) return;
    if (draftSaveTimer) {
      clearTimeout(draftSaveTimer);
      draftSaveTimer = null;
    }
    captureLocalDraft();
  },
);

// 返回
async function goBack() {
  if (hasUnsavedChanges.value) {
    if (!(await confirmDialog(t('articleEditor.leaveWithUnsaved')))) {
      return;
    }
  }
  router.back();
}

// 自动保存（每 30 秒）
let autoSaveTimer = null;
function startAutoSave() {
  autoSaveTimer = setInterval(() => {
    if (!saving.value && hasUnsavedChanges.value && article.value.title) {
      saveArticle({ status: article.value.status, notify: false });
    }
  }, 30000);
}

// 页面离开提示
function handleBeforeUnload(e) {
  // 关页/刷新前把缓冲内容落一份本地草稿：即使这次会话没保存成功，
  // 下次打开也能恢复。IndexedDB 写入在 unload 前发起即可完成。
  if (hasUnsavedChanges.value) {
    captureLocalDraft();
    e.preventDefault();
    e.returnValue = '';
  }
}

// 切后台同样强制落盘（移动端浏览器可能随时回收标签页）。
function handleVisibilityChange() {
  if (document.visibilityState === 'hidden' && hasUnsavedChanges.value) {
    captureLocalDraft();
  }
}

// 快捷键
function handleKeyDown(e) {
  // Ctrl+S / Cmd+S 保存
  if ((e.ctrlKey || e.metaKey) && e.key === 's') {
    e.preventDefault();
    saveArticle({ status: article.value.status, notify: false });
  }
}

onMounted(() => {
  loadArticle();
  startAutoSave();
  window.addEventListener('beforeunload', handleBeforeUnload);
  window.addEventListener('keydown', handleKeyDown);
  document.addEventListener('visibilitychange', handleVisibilityChange);
});

onBeforeUnmount(() => {
  loadGeneration += 1;
  saveGeneration += 1;
  if (autoSaveTimer) {
    clearInterval(autoSaveTimer);
  }
  if (draftSaveTimer) {
    clearTimeout(draftSaveTimer);
    // 离开页面前把防抖中的草稿立即落盘（路由离开确认后仍可恢复）。
    if (hasUnsavedChanges.value) captureLocalDraft();
  }
  window.removeEventListener('beforeunload', handleBeforeUnload);
  window.removeEventListener('keydown', handleKeyDown);
  document.removeEventListener('visibilitychange', handleVisibilityChange);
});

// 监听路由变化
watch(() => route.params.aid, () => {
  if (route.name === 'article-editor') {
    if (String(route.params.aid || '') === String(article.value.aid || '')) return;
    loadArticle();
  }
});
</script>

<style scoped>
.editor-page {
  height: 100vh;
  display: flex;
  flex-direction: column;
  background: var(--surface-subtle);
}

.editor-toolbar {
  display: flex;
  justify-content: space-between;
  align-items: center;
  padding: 0.75rem 1.5rem;
  background: white;
  border-bottom: 1px solid var(--border-subtle);
  gap: 1rem;
  flex-wrap: wrap;
  position: relative;
  z-index: 10; /* 设置较低的 z-index，让工具提示能显示在上面 */
}

/* 确保工具栏不会阻止工具提示的鼠标事件 */
.editor-toolbar::before {
  content: '';
  position: absolute;
  inset: 0;
  pointer-events: none;
  z-index: -1;
}

.toolbar-left,
.toolbar-right {
  display: flex;
  align-items: center;
  gap: 0.75rem;
  flex-wrap: wrap;
}

.editor-title-input {
  flex: 1;
  min-width: 200px;
  max-width: 600px;
}

.title-input {
  width: 100%;
  border: none;
  font-size: 1.25rem;
  font-weight: 600;
  padding: 0.5rem;
  color: var(--text-main);
  background: transparent;
  outline: none;
}

.title-input:focus {
  background: var(--surface-subtle);
  border-radius: 6px;
}

.title-input::placeholder {
  color: var(--text-soft);
}

.btn-ghost,
.btn-secondary,
.btn-primary {
  display: flex;
  align-items: center;
  gap: 0.4rem;
  padding: 0.5rem 1rem;
  border: none;
  border-radius: 6px;
  font-size: 0.9rem;
  font-weight: 600;
  cursor: pointer;
  transition: all 0.2s;
  white-space: nowrap;
}

.btn-ghost {
  background: transparent;
  color: var(--text-soft);
}

.btn-ghost:hover {
  background: var(--surface-subtle);
}

.btn-secondary {
  background: var(--surface-subtle);
  color: var(--text-soft);
}

.btn-secondary:hover {
  background: var(--border-subtle);
}

.btn-primary {
  background: var(--brand-strong);
  color: white;
}

.btn-primary:hover {
  background: var(--brand);
  transform: translateY(-1px);
}

.btn-ghost:disabled,
.btn-secondary:disabled,
.btn-primary:disabled {
  opacity: 0.5;
  cursor: not-allowed;
  transform: none;
}

.icon {
  font-size: 1.1em;
}

.unsaved-indicator {
  color: var(--warning);
  font-size: 0.85rem;
  font-weight: 600;
}

.saved-indicator {
  color: var(--emerald-500);
  font-size: 0.85rem;
  font-weight: 600;
}

.save-error {
  color: var(--red-700);
  font-size: 0.82rem;
  font-weight: 600;
}

.local-draft-indicator {
  color: var(--text-soft);
  font-size: 0.78rem;
}

/* 密码保护内容不落盘：这是一条"没有兜底"的警告，不能长得像保存成功提示。 */
.draft-suppressed-indicator {
  color: var(--amber-700);
  font-size: 0.78rem;
  font-weight: 600;
}

.editor-container {
  flex: 1;
  overflow: auto; /* 改为 auto，允许滚动但不裁剪定位元素 */
  padding: 1rem;
  position: relative;
  z-index: 100; /* 让编辑器整体高于页面顶部工具栏，向上弹出的 tooltip 才不会被盖住 */
}

/* 确保编辑器内容可以正常滚动 */
.editor-container :deep(.vditor) {
  height: 100%;
  position: relative;
  z-index: 1000; /* 提升 vditor 的层级 */
}

/* 确保 Vditor 工具栏有正确的层级 */
.editor-container :deep(.vditor-toolbar) {
  position: relative;
  z-index: 1001; /* 工具栏在编辑器内容之上 */
}

/* 确保工具栏按钮有正确的定位上下文 */
.editor-container :deep(.vditor-toolbar__item) {
  position: relative;
  z-index: 1002; /* 按钮在工具栏之上 */
}

/* 模态框样式 */
.modal-overlay {
  position: fixed;
  inset: 0;
  z-index: 1000;
  display: flex;
  align-items: center;
  justify-content: center;
  background: rgba(15, 23, 42, 0.6);
  backdrop-filter: blur(4px);
  padding: 1rem;
}

.modal-content {
  background: white;
  border-radius: 12px;
  box-shadow: 0 20px 60px rgba(0, 0, 0, 0.3);
  max-width: 600px;
  width: 100%;
  max-height: 90vh;
  overflow-y: auto;
}

.modal-header {
  display: flex;
  justify-content: space-between;
  align-items: center;
  padding: 1.5rem;
  border-bottom: 1px solid var(--border-subtle);
}

.modal-header h3 {
  margin: 0;
  font-size: 1.25rem;
  color: var(--text-main);
}

.btn-icon {
  background: none;
  border: none;
  font-size: 1.5rem;
  color: var(--text-soft);
  cursor: pointer;
  padding: 0;
  width: 32px;
  height: 32px;
  display: flex;
  align-items: center;
  justify-content: center;
  border-radius: 6px;
  transition: all 0.2s;
}

.btn-icon:hover {
  background: var(--surface-subtle);
  color: var(--text-soft);
}

.modal-body {
  padding: 1.5rem;
  display: flex;
  flex-direction: column;
  gap: 1.25rem;
}

.modal-footer {
  padding: 1rem 1.5rem;
  border-top: 1px solid var(--border-subtle);
  display: flex;
  justify-content: flex-end;
  gap: 0.75rem;
}

.form-group {
  display: flex;
  flex-direction: column;
  gap: 0.5rem;
}

.form-group label {
  font-size: 0.9rem;
  font-weight: 600;
  color: var(--text-soft);
}

.form-row {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 1rem;
}

.input {
  padding: 0.75rem;
  border: 1px solid #cbd5e1;
  border-radius: 6px;
  font-size: 0.95rem;
  color: var(--text-main);
  transition: all 0.2s;
}

.input:focus {
  outline: none;
  border-color: var(--brand);
  box-shadow: 0 0 0 3px rgb(var(--brand-rgb) / 0.14);
}

.checkbox-label {
  display: flex;
  align-items: center;
  gap: 0.5rem;
  cursor: pointer;
  font-weight: normal;
}

.checkbox-label input[type="checkbox"] {
  cursor: pointer;
  width: 18px;
  height: 18px;
}

.checkbox-label input[type="checkbox"]:disabled {
  cursor: not-allowed;
  opacity: 0.6;
}

.muted-hint {
  display: block;
  margin-top: 0.2rem;
  margin-left: 1.7rem;
  font-size: 0.78rem;
  color: var(--text-soft);
  font-weight: normal;
}

.cover-upload {
  border: 2px dashed #cbd5e1;
  border-radius: 8px;
  overflow: hidden;
}

.cover-preview {
  position: relative;
}

.cover-preview img {
  width: 100%;
  height: 200px;
  object-fit: cover;
  display: block;
}

.btn-remove {
  position: absolute;
  top: 0.5rem;
  right: 0.5rem;
  background: rgba(0, 0, 0, 0.7);
  color: white;
  border: none;
  padding: 0.4rem 0.8rem;
  border-radius: 6px;
  font-size: 0.85rem;
  cursor: pointer;
  transition: all 0.2s;
}

.btn-remove:hover {
  background: rgba(0, 0, 0, 0.9);
}

.cover-placeholder {
  padding: 2rem;
  display: flex;
  justify-content: center;
  align-items: center;
}

.mode-selector {
  display: flex;
  gap: 0.5rem;
  background: var(--surface-subtle);
  padding: 0.25rem;
  border-radius: 8px;
}

.mode-btn {
  flex: 1;
  padding: 0.5rem 1rem;
  border: none;
  background: transparent;
  color: var(--text-soft);
  font-size: 0.85rem;
  font-weight: 600;
  border-radius: 6px;
  cursor: pointer;
  transition: all 0.2s;
}

.mode-btn.active {
  background: white;
  color: var(--text-main);
  box-shadow: 0 1px 3px rgba(0, 0, 0, 0.1);
}

.mode-btn:hover:not(.active) {
  color: var(--text-soft);
}

@media (max-width: 768px) {
  .editor-toolbar {
    flex-direction: column;
    align-items: stretch;
  }

  .toolbar-left,
  .toolbar-right {
    width: 100%;
    justify-content: space-between;
  }

  .editor-title-input {
    max-width: none;
  }

  .form-row {
    grid-template-columns: 1fr;
  }

  /* Reclaim horizontal room on phones and let the third-party Vditor toolbar
     wrap so every tool stays reachable instead of being clipped off-screen. */
  .editor-container {
    padding: 0.6rem;
  }

  .editor-container :deep(.vditor-toolbar) {
    flex-wrap: wrap;
  }
}
</style>
