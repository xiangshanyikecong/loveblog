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
  <div class="content-section update-root">

    <!-- ── 当前版本 / updater 能力 ── -->
    <article class="glass-card section-block">
      <div class="section-header">
        <h2>{{ t("adminUpdate.currentTitle") }}</h2>
        <button class="ghost-btn" type="button" :disabled="loading" @click="refresh">
          {{ loading ? t("adminUpdate.refreshing") : t("adminUpdate.refresh") }}
        </button>
      </div>

      <p v-if="loadError" class="tip-line tip-line--error">{{ t("adminUpdate.loadFailed") }}</p>

      <div v-if="state" class="current-layout">
        <div class="version-row">
          <span class="version-value mono">{{ currentVersionLabel }}</span>
          <span class="version-source">{{ versionSourceLabel }}</span>
        </div>
        <p v-if="!versionTagged" class="tip-line">{{ t("adminUpdate.versionNotTagged") }}</p>

        <div class="updater-row">
          <span
            class="state-badge"
            :class="updaterAvailable ? 'state-badge--ok' : 'state-badge--warn'"
          >
            {{ updaterAvailable ? t("adminUpdate.updaterReady") : t("adminUpdate.updaterUnavailable") }}
          </span>
          <span v-if="!updaterAvailable" class="updater-reason">{{ updaterReasonText }}</span>
        </div>

        <div v-if="!updaterAvailable" class="command-block">
          <p class="tip-line">{{ t("adminUpdate.manualCommandHint") }}</p>
          <div class="command-row">
            <code class="command mono">{{ manualCommand }}</code>
            <button class="ghost-btn" type="button" @click="copyManualCommand">
              {{ t("common.copy") }}
            </button>
          </div>
        </div>
      </div>
      <p v-else-if="!loading" class="tip-line">{{ t("common.noData") }}</p>
    </article>

    <!-- ── 上游最新版本 ── -->
    <article class="glass-card section-block">
      <div class="section-header">
        <h2>{{ t("adminUpdate.latestTitle") }}</h2>
        <span class="checked-at">{{ lastCheckedLabel }}</span>
      </div>

      <p v-if="checkStatusNote" class="tip-line tip-line--warn">{{ checkStatusNote }}</p>

      <p v-if="checkErrorText" class="tip-line">{{ checkErrorText }}</p>

      <div v-if="latest" class="latest-layout">
        <div class="latest-head">
          <span class="latest-version mono">{{ latest.version }}</span>
          <span v-if="versionBadge === 'new'" class="state-badge state-badge--new">
            {{ t("adminUpdate.badgeNew") }}
          </span>
          <span v-else-if="versionBadge === 'ok'" class="state-badge state-badge--ok">
            {{ t("adminUpdate.badgeUpToDate") }}
          </span>
          <span v-if="latest.prerelease" class="state-badge state-badge--warn">
            {{ t("adminUpdate.badgePrerelease") }}
          </span>
        </div>

        <p class="latest-meta">
          <span v-if="latest.name" class="latest-name">{{ latest.name }}</span>
          <span>{{ t("adminUpdate.publishedAt", { time: formatDateTime(latest.published_at) }) }}</span>
        </p>

        <div v-if="latest.assets && latest.assets.length" class="asset-block">
          <h3 class="sub-title">{{ t("adminUpdate.assetsTitle") }}</h3>
          <ul class="asset-list">
            <li v-for="asset in latest.assets" :key="asset.name" class="asset-item">
              <span class="mono">{{ asset.name }}</span>
              <span class="asset-size">{{ asset.size ? formatFileSize(asset.size) : "" }}</span>
            </li>
          </ul>
        </div>

        <div class="notes-block">
          <h3 class="sub-title">{{ t("adminUpdate.notesTitle") }}</h3>
          <!-- 纯文本渲染：GitHub 正文是不可信内容，绝不用 v-html -->
          <pre v-if="latest.notes" class="release-notes">{{ latest.notes }}</pre>
          <p v-else class="tip-line">{{ t("adminUpdate.notesEmpty") }}</p>
        </div>

        <a
          v-if="releaseUrl"
          class="release-link"
          :href="releaseUrl"
          target="_blank"
          rel="noopener noreferrer"
        >
          {{ t("adminUpdate.openRelease") }}
        </a>
      </div>
      <p v-else-if="!state" class="tip-line">{{ t("adminUpdate.loadFailed") }}</p>
      <!-- 查询成功却没有 Release：这不是网络问题，而是上游还没发布过任何版本（刚部署的
           仓库就是这个状态）。此时提示"再查一次"只会让人白跑，得说清原因。 -->
      <p v-else-if="checkStatus === 'ok'" class="tip-line">{{ t("adminUpdate.latestNoRelease") }}</p>
      <p v-else class="tip-line">{{ t("adminUpdate.latestEmpty") }}</p>
    </article>

    <!-- ── 操作 ── -->
    <article class="glass-card section-block">
      <div class="section-header">
        <h2>{{ t("adminUpdate.actionsTitle") }}</h2>
        <span v-if="cooldownHint" class="cooldown-hint">{{ cooldownHint }}</span>
      </div>

      <div class="action-row">
        <button class="ghost-btn" type="button" :disabled="checkDisabled" @click="onCheck">
          {{ checking ? t("adminUpdate.checking") : t("adminUpdate.checkBtn") }}
        </button>
        <p class="tip-line action-tip">{{ t("adminUpdate.checkHint") }}</p>
      </div>

      <div class="action-grid">
        <div class="action-cell">
          <button
            class="btn-primary"
            type="button"
            :disabled="!canApply"
            @click="startAction('apply')"
          >
            {{ t("adminUpdate.applyBtn") }}
          </button>
          <p class="tip-line">{{ applyHint }}</p>
        </div>
        <div class="action-cell">
          <button
            class="btn-secondary"
            type="button"
            :disabled="!canRedeploy"
            @click="startAction('redeploy')"
          >
            {{ t("adminUpdate.redeployBtn") }}
          </button>
          <p class="tip-line">{{ t("adminUpdate.redeployHint") }}</p>
        </div>
      </div>

      <p v-if="actionError" class="tip-line tip-line--error">{{ actionError }}</p>

      <!-- 二次因子：内联表单，样式跟随本页 -->
      <form v-if="factor.open" class="factor-form" @submit.prevent="submitFactor" @keydown.esc="cancelFactor">
        <h3 class="sub-title">{{ t("adminUpdate.factorTitle") }}</h3>
        <p class="tip-line">{{ factorHintText }}</p>
        <label class="factor-field">
          <span class="sr-only">{{ factorLabel }}</span>
          <input
            ref="factorInput"
            v-model="factor.value"
            class="input mono"
            :class="{ 'input--invalid': !!factorError }"
            :type="secondFactor === 'totp' ? 'text' : 'password'"
            :maxlength="secondFactor === 'totp' ? 16 : 128"
            :inputmode="secondFactor === 'totp' ? 'numeric' : 'text'"
            :autocomplete="secondFactor === 'totp' ? 'one-time-code' : 'current-password'"
            :placeholder="factorPlaceholder"
            :disabled="submitting"
          />
        </label>
        <p v-if="factorError" class="tip-line tip-line--error">{{ factorError }}</p>
        <div class="factor-actions">
          <button class="btn-primary" type="submit" :disabled="submitting || !factor.value.trim()">
            {{ submitting ? t("adminUpdate.submitting") : t("adminUpdate.confirmRun") }}
          </button>
          <button class="ghost-btn" type="button" :disabled="submitting" @click="cancelFactor">
            {{ t("common.cancel") }}
          </button>
        </div>
      </form>
    </article>

    <!-- ── 任务进度 ── -->
    <article class="glass-card section-block">
      <div class="section-header">
        <h2>{{ t("adminUpdate.taskTitle") }}</h2>
        <span v-if="taskUpdatedAtLabel" class="checked-at">{{ taskUpdatedAtLabel }}</span>
      </div>

      <template v-if="task">
        <div class="task-head">
          <span class="state-badge" :class="taskBadgeClass" role="status">
            {{ taskStateLabel }}
          </span>
          <span class="task-action">{{ taskActionLabel }}</span>
          <span v-if="exitCodeLabel" class="exit-code mono">
            {{ t("adminUpdate.exitCode", { code: exitCodeLabel }) }}
          </span>
        </div>

        <p v-if="task.message" class="task-message">{{ task.message }}</p>

        <div class="task-meta-row">
          <span v-if="task.started_by">{{ t("adminUpdate.startedBy", { name: task.started_by }) }}</span>
          <span v-if="task.started_at">{{ t("adminUpdate.startedAt", { time: formatDateTime(task.started_at) }) }}</span>
          <span v-if="task.task_id" class="task-id mono">{{ task.task_id }}</span>
        </div>

        <div class="log-block">
          <div class="log-head">
            <h3 class="sub-title">{{ t("adminUpdate.logTitle") }}</h3>
            <span class="log-hint">{{ t("adminUpdate.logHint") }}</span>
          </div>
          <pre
            v-if="logText"
            ref="logBox"
            class="task-log mono"
            role="log"
            aria-live="off"
            :aria-label="t('adminUpdate.logTitle')"
          >{{ logText }}</pre>
          <p v-else class="tip-line">{{ t("adminUpdate.logEmpty") }}</p>
        </div>

        <p v-if="waitingBackend" class="tip-line tip-line--warn">{{ t("adminUpdate.waitingBackend") }}</p>
        <p v-if="stalledNotice" class="tip-line tip-line--warn">{{ t("adminUpdate.stalledNotice") }}</p>
        <p v-if="completedNotice" class="tip-line tip-line--ok">{{ completedNotice }}</p>
      </template>
      <p v-else class="tip-line">{{ t("adminUpdate.taskEmpty") }}</p>
    </article>

  </div>
</template>

<script setup>
import { computed, inject, nextTick, onBeforeUnmount, onMounted, reactive, ref, watch } from "vue";
import { applySystemUpdate, checkForUpdates, fetchUpdateState } from "../lib/api";
import { confirmDialog } from "../lib/dialog";
import { t } from "../locales";
import { formatFileSize, parseError } from "../utils/helpers";

const showMessage = inject("showMessage", () => {});

const POLL_OK_MS = 3000;
const POLL_BACKOFF_START_MS = 2000;
const POLL_BACKOFF_MAX_MS = 10000;
// 升级期间后端必然重启，请求失败是预期内的：连续失败超过这个时长才提示人工刷新。
const POLL_STALL_MS = 5 * 60 * 1000;
const RELATIVE_TICK_MS = 30 * 1000;
const TERMINAL_STATES = new Set(["succeeded", "failed", "aborted", "stale"]);
const RUNNING_STATES = new Set(["queued", "running"]);

const APPLY_ERROR_KEYS = {
  second_factor_required: "errSecondFactorRequired",
  second_factor_invalid: "errSecondFactorInvalid",
  invalid_target: "errInvalidTarget",
  no_release_info: "errNoReleaseInfo",
  update_in_progress: "errUpdateInProgress",
  updater_not_configured: "errUpdaterNotConfigured",
  updater_unreachable: "errUpdaterUnreachable",
};

const state = ref(null);
const loading = ref(false);
const loadError = ref(false);
const checking = ref(false);
const submitting = ref(false);
const actionError = ref("");
const completedNotice = ref("");
const waitingBackend = ref(false);
const stalledNotice = ref(false);
const cooldownLeft = ref(0);
const nowTick = ref(Date.now());
const logBox = ref(null);
const factorInput = ref(null);
const factor = reactive({ open: false, action: "apply", value: "" });
const factorError = ref("");

// 202 之后后端可能当场被重启，state 里短时间取不到任务，用本地快照把任务卡片撑住。
const localTask = ref(null);
// 确认框弹出那一刻的目标版本快照：表单打开期间用户仍可点「检查更新」，
// latest 会跟着变，提交必须按用户真正确认过的那个版本发出去。
const pendingTarget = ref("");

let pollTimer = null;
let cooldownTimer = null;
let relativeTimer = null;
let pollDelay = POLL_BACKOFF_START_MS;
let firstFailureAt = 0;
let unmounted = false;

// ── 派生数据 ────────────────────────────────────────────────────────────────
// 一条 state 响应可能是在提交新任务之前发出、却在提交响应之后才返回的，它讲的是上一个
// 任务（服务端只保留一条任务记录）。所以 task_id 对不上的响应没有资格判定本地任务，
// 否则旧任务的终态会把新任务的轮询提前结束，页面还停在旧任务上。
// 展示与轮询判定必须用同一个选择结果，这里一次性给出：current 是要处理的任务，
// serverIsTracked 表示服务端确实在讲这个任务（可以拿它覆盖本地快照）。
function matchTrackedTask(payload) {
  const serverTask = payload?.task ?? null;
  const local = localTask.value;
  if (!serverTask) return { current: local, serverIsTracked: false };
  if (!local) return { current: serverTask, serverIsTracked: true };
  const serverId = String(serverTask.task_id || "");
  const localId = String(local.task_id || "");
  // 任一侧缺 task_id 时无从比对（apply 响应一定带 task_id，这里只是兜底），按同一任务处理。
  if (serverId && localId && serverId !== localId) return { current: local, serverIsTracked: false };
  return { current: serverTask, serverIsTracked: true };
}

const latest = computed(() => state.value?.latest ?? null);
const task = computed(() => matchTrackedTask(state.value).current);
const taskIsRunning = computed(() => RUNNING_STATES.has(task.value?.state));
const updaterAvailable = computed(() => state.value?.updater_available === true);
const updateAvailable = computed(() => state.value?.update_available === true);
const checkStatus = computed(() => String(state.value?.check_status || ""));
const secondFactor = computed(() => (state.value?.second_factor === "password" ? "password" : "totp"));
const versionTagged = computed(() => state.value?.version_source === "env");

const currentVersionLabel = computed(() => state.value?.current_version || "unknown");

const versionSourceLabel = computed(() => {
  const source = state.value?.version_source;
  if (source === "env") return t("adminUpdate.versionSourceEnv");
  if (source === "file") return t("adminUpdate.versionSourceFile");
  return t("adminUpdate.versionSourceUnknown");
});

const updaterReasonText = computed(() => {
  const reason = state.value?.updater_reason;
  if (reason === "unreachable") return t("adminUpdate.updaterReasonUnreachable");
  if (reason === "not_configured") return t("adminUpdate.updaterReasonNotConfigured");
  return t("adminUpdate.updaterReasonUnknown");
});

// 上游不可达 / 已关闭检查时，缓存结果不能当成结论播报，所以此时不给版本徽标。
const versionBadge = computed(() => {
  if (!latest.value || checkStatus.value !== "ok") return "";
  return updateAvailable.value ? "new" : "ok";
});

const checkStatusNote = computed(() => {
  switch (checkStatus.value) {
    case "unreachable":
      return t("adminUpdate.checkUnreachable");
    case "disabled":
      return t("adminUpdate.checkDisabled");
    case "throttled":
      return t("adminUpdate.checkThrottled");
    case "invalid_repo":
      return t("adminUpdate.checkInvalidRepo");
    default:
      return "";
  }
});

const lastCheckedLabel = computed(() =>
  state.value?.last_checked_at
    ? t("adminUpdate.lastChecked", { time: formatDateTime(state.value.last_checked_at) })
    : t("adminUpdate.neverChecked")
);

// check_error 是服务端原文诊断信息，直接展示，便于 partner 定位上游问题。
const checkErrorText = computed(() => String(state.value?.check_error || ""));

// 只放行 https 的发布页链接：html_url 来自上游响应，不假设它一定是安全的。
const releaseUrl = computed(() => {
  const url = String(latest.value?.html_url || "");
  return /^https:\/\/[^\s"'<>]+$/i.test(url) ? url : "";
});

// 后端未部署 updater 时的兜底路径：让 partner 直接复制到服务器上执行。
// 带上版本号是因为 deploy.sh --tag 会把源码与 IMAGE_TAG 一起钉住；只写 --update
// 会让源码跟到主干，与镜像版本再次错配（这正是本功能要消除的问题）。
const manualCommand = computed(() => {
  const version = String(latest.value?.version || "");
  return version ? `./deploy.sh --update --tag ${version}` : "./deploy.sh --update";
});

const cooldownHint = computed(() =>
  cooldownLeft.value > 0 && !taskIsRunning.value
    ? t("adminUpdate.cooldown", { n: cooldownLeft.value })
    : ""
);

const checkDisabled = computed(
  () => checking.value || loading.value || (cooldownLeft.value > 0 && !taskIsRunning.value)
);

const canApply = computed(
  () =>
    updateAvailable.value &&
    updaterAvailable.value &&
    !!latest.value?.version &&
    !taskIsRunning.value &&
    !submitting.value
);

const canRedeploy = computed(() => updaterAvailable.value && !taskIsRunning.value && !submitting.value);

const applyHint = computed(() => {
  if (!updaterAvailable.value) return t("adminUpdate.applyNeedUpdater");
  if (taskIsRunning.value) return t("adminUpdate.applyBusy");
  if (!updateAvailable.value) return t("adminUpdate.applyNoUpdate");
  return t("adminUpdate.applyTarget", { version: latest.value?.version || "" });
});

const factorHintText = computed(() =>
  secondFactor.value === "totp" ? t("adminUpdate.factorTotpHint") : t("adminUpdate.factorPasswordHint")
);
const factorPlaceholder = computed(() =>
  secondFactor.value === "totp"
    ? t("adminUpdate.factorTotpPlaceholder")
    : t("adminUpdate.factorPasswordPlaceholder")
);
const factorLabel = computed(() =>
  secondFactor.value === "totp"
    ? t("adminUpdate.factorTotpPlaceholder")
    : t("adminUpdate.factorPasswordPlaceholder")
);

const taskStateLabel = computed(() => {
  const map = {
    queued: "stateQueued",
    running: "stateRunning",
    succeeded: "stateSucceeded",
    failed: "stateFailed",
    aborted: "stateAborted",
    stale: "stateStale",
  };
  const key = map[task.value?.state];
  return key ? t(`adminUpdate.${key}`) : String(task.value?.state || "");
});

const taskBadgeClass = computed(() => {
  const current = task.value?.state;
  if (RUNNING_STATES.has(current)) return "state-badge--busy";
  if (current === "succeeded") return "state-badge--ok";
  if (TERMINAL_STATES.has(current)) return "state-badge--bad";
  return "state-badge--idle";
});

const taskActionLabel = computed(() => {
  const current = task.value;
  if (!current) return "";
  if (current.action === "redeploy") return t("adminUpdate.actionRedeploy");
  return t("adminUpdate.actionApplyTo", { version: current.target_version || "" });
});

const exitCodeLabel = computed(() => {
  const code = task.value?.exit_code;
  return code === null || code === undefined ? "" : String(code);
});

const logText = computed(() =>
  Array.isArray(task.value?.log_tail) ? task.value.log_tail.join("\n") : ""
);

const taskUpdatedAtLabel = computed(() =>
  task.value?.updated_at
    ? t("adminUpdate.updatedAt", { time: relativeLabel(task.value.updated_at) })
    : ""
);

// ── 格式化 ──────────────────────────────────────────────────────────────────
// task.started_at 是后端 time.time() 的浮点秒，updated_at / published_at 才是 ISO 串，
// 两种都要能吃：把秒当成毫秒会一路显示成 1970 年。
function fromEpoch(value) {
  const ms = Math.abs(value) < 1e11 ? value * 1000 : value;
  const date = new Date(ms);
  return Number.isNaN(date.getTime()) ? null : date;
}

function toDate(raw) {
  if (raw === null || raw === undefined || raw === "") return null;
  if (typeof raw === "number") return Number.isFinite(raw) ? fromEpoch(raw) : null;
  if (typeof raw === "string") {
    const trimmed = raw.trim();
    if (!trimmed) return null;
    if (/^-?\d+(\.\d+)?$/.test(trimmed)) return fromEpoch(Number(trimmed));
    const date = new Date(trimmed);
    return Number.isNaN(date.getTime()) ? null : date;
  }
  return null;
}

function formatDateTime(raw) {
  const date = toDate(raw);
  return date ? date.toLocaleString() : "-";
}

function relativeLabel(raw) {
  const date = toDate(raw);
  if (!date) return "-";
  const diffMs = Math.max(0, nowTick.value - date.getTime());
  const minutes = Math.floor(diffMs / 60000);
  if (minutes < 1) return t("common.justNow");
  if (minutes < 60) return t("common.minutesAgo", { n: minutes });
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return t("common.hoursAgo", { n: hours });
  const days = Math.floor(hours / 24);
  if (days < 30) return t("common.daysAgo", { n: days });
  return formatDateTime(raw);
}

// ── 状态读取与轮询 ──────────────────────────────────────────────────────────
function applyCooldown(payload) {
  const raw = Number(payload?.next_check_after_seconds);
  cooldownLeft.value = Number.isFinite(raw) && raw > 0 ? Math.floor(raw) : 0;
  ensureCooldownTicker();
}

function ensureCooldownTicker() {
  if (cooldownTimer || cooldownLeft.value <= 0) return;
  cooldownTimer = setInterval(() => {
    cooldownLeft.value = Math.max(0, cooldownLeft.value - 1);
    if (cooldownLeft.value === 0) {
      clearInterval(cooldownTimer);
      cooldownTimer = null;
    }
  }, 1000);
}

function stopPolling() {
  if (pollTimer) {
    clearTimeout(pollTimer);
    pollTimer = null;
  }
  waitingBackend.value = false;
  firstFailureAt = 0;
  pollDelay = POLL_BACKOFF_START_MS;
}

function ensurePolling() {
  if (pollTimer || unmounted) return;
  pollTimer = setTimeout(pollTick, POLL_OK_MS);
}

function scheduleRetry() {
  if (pollTimer || unmounted) return;
  pollTimer = setTimeout(pollTick, pollDelay);
}

// 返回 true 表示任务已经可以定论（成功 / 失败），不必再轮询。
function resolveTaskOutcome(payload) {
  const { current, serverIsTracked } = matchTrackedTask(payload);
  // 服务端讲的就是这个任务时让服务端记录接管：它带最终状态与退出码，本地快照该退场了。
  if (serverIsTracked) localTask.value = null;
  if (!current) return true;

  // 后端重启完了不等于 deploy.sh 跑完了：此时服务端任务可能仍是 running，要优先等它进
  // 终态，才拿得到退出码，也不会让本地任务一直挂在执行中把按钮锁死。只有服务端确实没有
  // 这条任务记录（被重启等方式丢掉）时，"版本已等于目标版本"才当最硬的成功证据兜底。
  const version = String(payload?.current_version || "");
  if (
    !serverIsTracked &&
    version &&
    current.target_version &&
    version === current.target_version &&
    RUNNING_STATES.has(current.state)
  ) {
    // 兜底判定也必须结束本地任务，否则 taskIsRunning 永远为真，升级/重建按钮只能靠刷新页面解开。
    localTask.value = {
      ...current,
      state: "succeeded",
      exit_code: null,
      message: "",
      updated_at: new Date().toISOString(),
    };
    completedNotice.value = t("adminUpdate.doneByVersion", { version: current.target_version });
    return true;
  }
  if (current.state === "succeeded") {
    completedNotice.value = t("adminUpdate.doneSucceeded");
    return true;
  }
  if (TERMINAL_STATES.has(current.state)) {
    completedNotice.value = "";
    return true;
  }
  return false;
}

function syncTaskTracking(payload) {
  if (resolveTaskOutcome(payload)) {
    stopPolling();
    stalledNotice.value = false;
    return;
  }
  ensurePolling();
}

async function loadState({ silent = false } = {}) {
  if (!silent) loading.value = true;
  try {
    const data = await fetchUpdateState();
    state.value = data;
    loadError.value = false;
    applyCooldown(data);
    syncTaskTracking(data);
    return data;
  } catch (error) {
    if (!silent) {
      loadError.value = true;
      showMessage(parseError(error));
    }
    return null;
  } finally {
    if (!silent) loading.value = false;
  }
}

async function pollTick() {
  pollTimer = null;
  if (unmounted) return;
  try {
    const data = await fetchUpdateState();
    state.value = data;
    loadError.value = false;
    applyCooldown(data);
    pollDelay = POLL_BACKOFF_START_MS;
    firstFailureAt = 0;
    waitingBackend.value = false;
    stalledNotice.value = false;
    if (resolveTaskOutcome(data)) {
      stopPolling();
      stalledNotice.value = false;
      return;
    }
    ensurePolling();
  } catch {
    // 升级期间后端会被重启：这里不弹错误、不停轮询，只退避重试。
    if (taskIsRunning.value) waitingBackend.value = true;
    if (!firstFailureAt) firstFailureAt = Date.now();
    if (Date.now() - firstFailureAt > POLL_STALL_MS) stalledNotice.value = true;
    pollDelay = Math.min(pollDelay * 2, POLL_BACKOFF_MAX_MS);
    scheduleRetry();
  }
}

async function refresh() {
  await loadState();
}

// ── 检查更新 ────────────────────────────────────────────────────────────────
function extractWaitSeconds(error) {
  const data = error?.response?.data;
  const candidates = [data?.next_check_after_seconds, data?.detail?.next_check_after_seconds];
  for (const value of candidates) {
    const num = Number(value);
    if (Number.isFinite(num) && num > 0) return Math.floor(num);
  }
  return 0;
}

async function onCheck() {
  if (checkDisabled.value) return;
  checking.value = true;
  actionError.value = "";
  try {
    const data = await checkForUpdates(true);
    state.value = data;
    applyCooldown(data);
    syncTaskTracking(data);
    showMessage(t("adminUpdate.checkDone"));
  } catch (error) {
    const detail = error?.response?.data?.detail;
    const throttled =
      error?.response?.status === 429 ||
      (detail && typeof detail === "object" && detail.code === "update_check_throttled");
    if (throttled) {
      // 429 的错误体里带 next_check_after_seconds：拿得到就顺着它倒计时。
      const wait = extractWaitSeconds(error);
      if (wait > 0) {
        cooldownLeft.value = wait;
        ensureCooldownTicker();
        actionError.value = t("adminUpdate.checkTooFrequent", { n: wait });
      } else {
        actionError.value = t("adminUpdate.checkThrottled");
      }
    } else {
      actionError.value = parseError(error);
    }
  } finally {
    checking.value = false;
  }
}

// ── 升级 / 重建 ─────────────────────────────────────────────────────────────
async function startAction(action) {
  actionError.value = "";
  // 目标版本在这里一次性定格：确认框与二次验证表单都可能被拉长，期间用户点「检查更新」
  // 会让 latest 变成别的版本，绝不能把没确认过的版本提交上去。
  const target = action === "apply" ? String(latest.value?.version || "") : "";
  if (action === "apply" && !target) {
    actionError.value = t("adminUpdate.errNoReleaseInfo");
    return;
  }
  pendingTarget.value = target;
  const message =
    action === "redeploy"
      ? t("adminUpdate.confirmRedeploy")
      : t("adminUpdate.confirmApply", { version: target });
  if (!(await confirmDialog(message, { danger: true, confirmText: t("adminUpdate.confirmRun") }))) {
    pendingTarget.value = "";
    return;
  }
  factor.action = action;
  factor.value = "";
  factorError.value = "";
  factor.open = true;
  await nextTick();
  factorInput.value?.focus();
}

function closeFactor() {
  factor.open = false;
  factor.value = "";
  factorError.value = "";
  pendingTarget.value = "";
}

function cancelFactor() {
  if (submitting.value) return;
  closeFactor();
}

function applyErrorCode(error) {
  const detail = error?.response?.data?.detail;
  return detail && typeof detail === "object" ? String(detail.code || "") : String(detail || "");
}

function describeApplyError(error) {
  const key = APPLY_ERROR_KEYS[applyErrorCode(error)];
  if (key) return t(`adminUpdate.${key}`);
  const detail = error?.response?.data?.detail;
  if (detail && typeof detail === "object" && detail.message) return String(detail.message);
  return parseError(error);
}

async function submitFactor() {
  const value = factor.value.trim();
  if (!value) {
    factorError.value =
      secondFactor.value === "totp"
        ? t("adminUpdate.factorNeedCode")
        : t("adminUpdate.factorNeedPassword");
    return;
  }
  const action = factor.action;
  // 只提交确认那一刻定格的快照版本；服务端若已换了最新版本，会按它自己的比对结果拒绝。
  const target = action === "apply" ? pendingTarget.value : "";
  if (action === "apply" && !target) {
    factorError.value = t("adminUpdate.errNoReleaseInfo");
    return;
  }
  submitting.value = true;
  actionError.value = "";
  const payload = { action };
  if (action === "apply") payload.target_version = target;
  if (secondFactor.value === "totp") payload.totp = value;
  else payload.password = value;

  try {
    const result = await applySystemUpdate(payload);
    localTask.value = {
      task_id: String(result?.task_id || ""),
      action,
      target_version: payload.target_version ?? null,
      state: result?.state || "queued",
      started_at: new Date().toISOString(),
      updated_at: new Date().toISOString(),
      exit_code: null,
      message: t("adminUpdate.taskQueuedHint"),
      log_tail: [],
      started_by: null,
    };
    completedNotice.value = "";
    stalledNotice.value = false;
    closeFactor();
    showMessage(t("adminUpdate.submitted"));
    // 先挂上轮询：提交后后端很可能当场被重启，state 未必读得到。
    ensurePolling();
    loadState({ silent: true });
  } catch (error) {
    if (action === "apply" && applyErrorCode(error) === "invalid_target") {
      // 目标版本被服务端换掉了：把界面重新对齐到服务端缓存的最新版本，让用户重新确认。
      closeFactor();
      actionError.value = t("adminUpdate.errTargetChanged");
      loadState({ silent: true });
    } else {
      factorError.value = describeApplyError(error);
    }
  } finally {
    submitting.value = false;
  }
}

async function copyManualCommand() {
  try {
    await navigator.clipboard.writeText(manualCommand.value);
    showMessage(t("common.copied"));
  } catch {
    showMessage(t("privacyCenter.clipboardDenied"));
  }
}

// 日志只回传尾部，始终滚到最新一行。
watch(logText, async () => {
  await nextTick();
  const el = logBox.value;
  if (el) el.scrollTop = el.scrollHeight;
});

onMounted(() => {
  relativeTimer = setInterval(() => {
    nowTick.value = Date.now();
  }, RELATIVE_TICK_MS);
  loadState();
});

onBeforeUnmount(() => {
  unmounted = true;
  if (pollTimer) clearTimeout(pollTimer);
  if (cooldownTimer) clearInterval(cooldownTimer);
  if (relativeTimer) clearInterval(relativeTimer);
  pollTimer = null;
  cooldownTimer = null;
  relativeTimer = null;
});
</script>

<style scoped>
.update-root {
  display: grid;
  gap: 1.2rem;
}

.mono {
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
}

.sr-only {
  position: absolute;
  width: 1px;
  height: 1px;
  padding: 0;
  margin: -1px;
  overflow: hidden;
  clip: rect(0 0 0 0);
  white-space: nowrap;
  border: 0;
}

.sub-title {
  margin: 0;
  color: var(--text-main);
  font-size: 0.88rem;
  font-weight: 800;
}

.tip-line {
  margin: 0.45rem 0 0;
  color: var(--text-soft);
  font-size: 0.82rem;
  line-height: 1.55;
}

.tip-line--error {
  color: var(--danger);
}

.tip-line--warn {
  color: var(--amber-800);
}

.tip-line--ok {
  color: var(--emerald-800);
}

.checked-at {
  color: var(--text-soft);
  font-size: 0.78rem;
}

/* 当前版本 */
.current-layout {
  display: grid;
  gap: 0.7rem;
}

.version-row {
  display: flex;
  align-items: baseline;
  flex-wrap: wrap;
  gap: 0.7rem;
}

.version-value {
  font-size: 2rem;
  font-weight: 800;
  color: var(--text-main);
  line-height: 1.2;
  word-break: break-all;
}

.version-source {
  color: var(--text-soft);
  font-size: 0.78rem;
}

.updater-row {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 0.6rem;
}

.updater-reason {
  color: var(--text-soft);
  font-size: 0.82rem;
}

.command-block {
  display: grid;
  gap: 0.35rem;
}

.command-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 0.6rem;
  border: 1px solid var(--border-subtle);
  border-radius: var(--radius-control);
  background: var(--surface-subtle);
  padding: 0.45rem 0.55rem;
}

.command {
  font-size: 0.8rem;
  color: var(--text-main);
  word-break: break-all;
}

/* 徽标 */
.state-badge {
  display: inline-flex;
  align-items: center;
  gap: 0.35rem;
  border-radius: 999px;
  padding: 0.2rem 0.65rem;
  font-size: 0.75rem;
  font-weight: 700;
  width: fit-content;
}

.state-badge--ok {
  background: var(--emerald-100);
  color: var(--emerald-800);
}

.state-badge--warn {
  background: var(--warning-soft);
  color: var(--amber-800);
}

.state-badge--bad {
  background: var(--danger-soft);
  color: var(--red-800);
}

.state-badge--new {
  background: var(--brand-soft);
  color: var(--brand-strong);
}

.state-badge--idle {
  background: var(--surface-subtle);
  color: var(--text-soft);
}

.state-badge--busy {
  background: rgb(var(--brand-rgb) / 0.14);
  color: var(--brand-strong);
}

.state-badge--busy::before {
  content: "";
  width: 7px;
  height: 7px;
  border-radius: 50%;
  background: var(--brand);
  animation: update-pulse 1.1s ease-in-out infinite;
}

@keyframes update-pulse {
  0%,
  100% {
    opacity: 0.35;
  }
  50% {
    opacity: 1;
  }
}

/* 最新版本 */
.latest-layout {
  display: grid;
  gap: 0.6rem;
}

.latest-head {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 0.55rem;
}

.latest-version {
  font-size: 1.25rem;
  font-weight: 800;
  color: var(--text-main);
  word-break: break-all;
}

.latest-meta {
  display: flex;
  align-items: baseline;
  flex-wrap: wrap;
  gap: 0.7rem;
  margin: 0;
  color: var(--text-soft);
  font-size: 0.8rem;
}

.latest-name {
  color: var(--text-main);
  font-weight: 600;
}

.asset-block,
.notes-block,
.log-block {
  display: grid;
  gap: 0.4rem;
  margin-top: 0.35rem;
}

.asset-list {
  display: grid;
  gap: 0.25rem;
  margin: 0;
  padding: 0;
  list-style: none;
  font-size: 0.78rem;
  color: var(--text-main);
}

.asset-item {
  display: flex;
  justify-content: space-between;
  gap: 0.8rem;
  word-break: break-all;
}

.asset-size {
  color: var(--text-soft);
  flex-shrink: 0;
}

.release-notes {
  margin: 0;
  max-height: 20rem;
  overflow: auto;
  white-space: pre-wrap;
  word-break: break-word;
  border: 1px solid var(--border-subtle);
  border-radius: var(--radius-control);
  background: var(--surface-subtle);
  padding: 0.7rem 0.8rem;
  font-size: 0.8rem;
  line-height: 1.6;
  color: var(--text-main);
}

.release-link {
  color: var(--mint-deep);
  font-size: 0.82rem;
  text-decoration: underline;
  width: fit-content;
}

/* 操作区 */
.action-row {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 0.7rem;
}

.action-tip {
  margin: 0;
}

.cooldown-hint {
  color: var(--text-soft);
  font-size: 0.78rem;
}

.action-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(min(100%, 260px), 1fr));
  gap: 0.8rem;
  margin-top: 0.9rem;
}

.action-cell {
  display: grid;
  align-content: start;
  gap: 0.35rem;
  border: 1px solid var(--border-subtle);
  border-radius: var(--radius-control);
  background: var(--surface-subtle);
  padding: 0.8rem 0.9rem;
}

.action-cell .btn-primary,
.action-cell .btn-secondary {
  justify-self: start;
}

/* 二次因子内联表单 */
.factor-form {
  display: grid;
  gap: 0.5rem;
  margin-top: 1rem;
  border: 1px solid rgb(var(--brand-rgb) / 0.28);
  border-radius: var(--radius-control);
  background: var(--surface-raised);
  padding: 0.85rem 0.9rem;
}

.factor-field {
  display: block;
  max-width: 22rem;
}

.factor-field .input {
  width: 100%;
  letter-spacing: 0.08em;
}

.input--invalid {
  border-color: var(--danger);
}

.factor-actions {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 0.5rem;
}

/* 任务卡片 */
.task-head {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 0.6rem;
}

.task-action {
  color: var(--text-main);
  font-size: 0.86rem;
  font-weight: 700;
}

.exit-code {
  color: var(--text-soft);
  font-size: 0.78rem;
}

.task-message {
  margin: 0.5rem 0 0;
  color: var(--text-main);
  font-size: 0.85rem;
  line-height: 1.55;
  word-break: break-word;
}

.task-meta-row {
  display: flex;
  align-items: baseline;
  flex-wrap: wrap;
  gap: 0.8rem;
  margin-top: 0.4rem;
  color: var(--text-soft);
  font-size: 0.78rem;
}

.task-id {
  word-break: break-all;
}

.log-head {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 0.6rem;
}

.log-hint {
  color: var(--text-soft);
  font-size: 0.74rem;
}

.task-log {
  margin: 0;
  max-height: 18rem;
  overflow: auto;
  border: 1px solid var(--border-subtle);
  border-radius: var(--radius-control);
  background: var(--surface-subtle);
  padding: 0.6rem 0.7rem;
  font-size: 0.74rem;
  line-height: 1.5;
  color: var(--text-main);
  white-space: pre;
}

@media (max-width: 720px) {
  .section-header {
    align-items: flex-start;
    flex-direction: column;
    gap: 0.4rem;
  }

  .version-value {
    font-size: 1.6rem;
  }
}

@media (prefers-reduced-motion: reduce) {
  .state-badge--busy::before {
    animation: none;
  }
}
</style>
