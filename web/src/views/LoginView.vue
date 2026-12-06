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
  <div class="content-section login-view">
    <div v-if="setupJustDone" class="setup-success-banner">
      <CircleCheck :size="18" :stroke-width="2" aria-hidden="true" />
      <span>{{ t('auth.loginSetupDone') }}</span>
    </div>
    <article class="glass-card section-block login-block">
      <div class="section-header">
        <h2>{{ totpStep ? t('loginTotp.title') : t('auth.loginTitle') }}</h2>
      </div>
      <form v-if="!totpStep" class="form-stack" @submit.prevent="login">
        <label class="form-field">
          <span>{{ t('auth.username') }}</span>
          <input v-model="loginForm.username" class="input" autocomplete="username" :placeholder="t('auth.usernamePlaceholder')" required />
        </label>
        <label class="form-field">
          <span>{{ t('auth.password') }}</span>
          <input v-model="loginForm.password" class="input" type="password" autocomplete="current-password" :placeholder="t('auth.passwordPlaceholder')" required />
        </label>
        <button class="btn-primary button-with-icon" :disabled="busy.login">
          <LogIn :size="17" :stroke-width="1.8" aria-hidden="true" />
          {{ busy.login ? t('auth.loginSubmitting') : t('auth.loginSubmit') }}
        </button>
      </form>

      <form v-else class="form-stack" @submit.prevent="loginWithTotp">
        <p class="totp-hint">{{ t('loginTotp.desc') }}</p>
        <label class="form-field">
          <span>{{ t('loginTotp.title') }}</span>
          <input
            v-model="totpCode"
            class="input totp-input"
            autocomplete="one-time-code"
            maxlength="16"
            :placeholder="t('loginTotp.placeholder')"
            required
          />
        </label>
        <button class="btn-primary button-with-icon" :disabled="busy.login">
          <LogIn :size="17" :stroke-width="1.8" aria-hidden="true" />
          {{ busy.login ? t('auth.loginSubmitting') : t('loginTotp.submit') }}
        </button>
        <button class="text-btn totp-back" type="button" @click="backToCredentials">
          {{ t('loginTotp.back') }}
        </button>
      </form>

      <div class="recovery-toggle-row">
        <button class="text-btn" type="button" @click="showRecovery = !showRecovery">
          {{ t('auth.forgotPasswordToggle') }}
        </button>
      </div>

      <form v-if="showRecovery" class="form-stack recovery-form" @submit.prevent="submitRecovery">
        <p class="recovery-hint">{{ t('auth.forgotPasswordHint') }}</p>
        <label class="form-field">
          <span>{{ t('auth.username') }}</span>
          <input v-model="recoveryForm.username" class="input" autocomplete="username" :placeholder="t('auth.usernamePlaceholder')" required />
        </label>
        <label class="form-field">
          <span>{{ t('auth.forgotPasswordNewPassword') }}</span>
          <input v-model="recoveryForm.newPassword" class="input" type="password" autocomplete="new-password" :placeholder="t('auth.passwordPlaceholder')" minlength="8" maxlength="128" required />
        </label>
        <label class="form-field">
          <span>{{ t('auth.forgotPasswordToken') }}</span>
          <input v-model="recoveryForm.bootstrapToken" class="input" type="password" autocomplete="off" required />
        </label>
        <div class="recovery-actions">
          <button type="button" class="text-btn" @click="showRecovery = false">{{ t('auth.forgotPasswordCancel') }}</button>
          <button class="btn-primary" :disabled="busy.recovery">
            {{ busy.recovery ? t('auth.forgotPasswordSubmitting') : t('auth.forgotPasswordSubmit') }}
          </button>
        </div>
      </form>

      <div class="status-card">
        <p>{{ t('auth.loginStatus') }}{{ token ? t('auth.loggedIn') : t('auth.loggedOut') }}</p>
        <button v-if="token" class="text-btn" @click="handleLogout">{{ t('nav.logout') }}</button>
      </div>
    </article>
  </div>
</template>

<script setup>
import { reactive, inject, computed, ref } from "vue";
import { useRouter, useRoute } from "vue-router";
import { useI18n } from "vue-i18n";
import { CircleCheck, LogIn } from "@lucide/vue";
import { api } from "../lib/api";
import { parseError } from "../utils/helpers";
import { previousAccountUid, rememberLastUid, useAuth, wipeAfterAccountSwitch } from "../stores/auth";
import { resumeOutboxAfterAuth } from "../lib/offline/outbox";

const { t } = useI18n();
const showMessage = inject("showMessage");
const router = useRouter();
const route = useRoute();
const { token, setAuthToken, canManageContent, logout, prepareForLogin } = useAuth();

const setupJustDone = computed(() => route.query.setup === "done");

const busy = reactive({
  login: false,
  recovery: false
});

const loginForm = reactive({
  username: "",
  password: ""
});

const totpStep = ref(false);
const totpCode = ref("");

function isTotpRequired(error) {
  return error?.response?.status === 401 && error?.response?.data?.detail === "totp_required";
}

async function completeLogin(payload) {
  const { data } = await api.post("/v1/auth/login", payload);
  // 新会话一建立，上一个账号的 uid 就两份都不能再用了：
  // - love_outbox_uid：队列归属，必须立刻失效，否则 A 的待重放写入会用
  //   当前会话发出去；
  // - love_uid：聊天草稿的分 key。若不清，/me 失败时新账号的草稿会写进
  //   旧账号的 key，等于把两个账号的内容混在一起。
  //
  // 代价是 /me 失败时草稿暂时落到匿名 key。这比串账号安全：匿名 key 的内容
  // 不会被当成别人的。等 /me 成功后再写回正确 uid。
  // 摘 key 之前先把旧 uid 抄下来：会话过期后的"同一个人重新登录"必须保住他还没
  // 同步出去的队列与草稿（§6.2），只有确认换了别人才清库（下面的 wipeAfterAccountSwitch）。
  // 用 previousAccountUid() 而不是直接读 love_uid：A 的会话被动过期时 love_uid 已被删，
  // 那份标识只剩 love_last_uid，直接读 love_uid 会让"过期后换人登录"认不出换过人。
  let previousUid = null;
  try {
    previousUid = previousAccountUid();
    window.localStorage.removeItem("love_outbox_uid");
    window.localStorage.removeItem("love_uid");
  } catch (_) {
    // 存储不可用时队列与草稿本来也无法工作，忽略。
  }
  setAuthToken(data.access_token, data.role, { newSession: true });
  // 登录即记录 uid，聊天草稿等按账号隔离的本地数据依赖它分 key。
  try {
    const me = await api.get("/v1/auth/me");
    if (me?.data?.uid) {
      window.localStorage.setItem("love_uid", me.data.uid);
      window.localStorage.setItem("love_outbox_uid", me.data.uid);
      rememberLastUid(me.data.uid);
      // 换了人 = 这台电脑上的隐私边界重新生效，主动登出之外唯一允许清库的一条路。
      wipeAfterAccountSwitch(previousUid, me.data.uid);
    }
  } catch (_) {
    // uid 不是登录的硬性依赖；拿不到时草稿退回匿名 key，不阻塞登录。
    // 两个 key 都保持为空：队列项一律不派发（见 outbox.belongsToCurrentAccount），
    // 宁可暂不同步，也不能把上一个账号的内容用当前会话提交。
  }

  // 重新登录成功就是"解除 401 暂停"的唯一时机：光把会话救回来不会自动
  // 恢复重放——authPaused 之前只有队列面板的「立即同步」会清除，用户被动
  // 过期后重新登录，队列会一直显示暂停、每轮 flush 直接返回。
  // 换账号也走这里：归属校验（belongsToCurrentAccount）在派发时逐条把关，
  // 别人的队列项不会用当前会话发出去，只是不再整体卡住。
  resumeOutboxAfterAuth();

  showMessage(canManageContent.value ? t("auth.loginSuccess") : t("auth.loginSuccessLimited"));

  // 仅接受站内路径：必须以单个 "/" 开头（"//" 是协议相对 URL，会指向外部
  // 站点），也不接受 "/\..." 之类变体。
  const rawRedirect = typeof route.query.redirect === "string" ? route.query.redirect : "";
  const redirect =
    /^\/(?!\/)[^\\]*$/.test(rawRedirect) ? rawRedirect : { name: "dashboard" };
  router.push(redirect);
}

async function login() {
  busy.login = true;
  try {
    const previousSessionEnded = await prepareForLogin();
    if (!previousSessionEnded) {
      showMessage(t("auth.loginPrevSessionFail"), "error");
      return;
    }
    await completeLogin({ ...loginForm });
  } catch (error) {
    if (isTotpRequired(error)) {
      totpStep.value = true;
      totpCode.value = "";
      return;
    }
    showMessage(parseError(error), "error");
  } finally {
    busy.login = false;
  }
}

async function loginWithTotp() {
  const code = totpCode.value.trim();
  if (!code) return;
  busy.login = true;
  try {
    await completeLogin({ ...loginForm, totp_code: code });
  } catch (error) {
    if (isTotpRequired(error) || error?.response?.status === 401) {
      showMessage(t("loginTotp.invalid"), "error");
      return;
    }
    showMessage(parseError(error), "error");
  } finally {
    busy.login = false;
  }
}

function backToCredentials() {
  totpStep.value = false;
  totpCode.value = "";
}

const showRecovery = ref(false);
const recoveryForm = reactive({
  username: "",
  newPassword: "",
  bootstrapToken: ""
});

async function submitRecovery() {
  busy.recovery = true;
  try {
    await api.post(
      "/v1/auth/password-recovery",
      { username: recoveryForm.username, new_password: recoveryForm.newPassword },
      {
        headers: { "X-Bootstrap-Token": recoveryForm.bootstrapToken },
        skipAuthInvalidation: true
      }
    );
    showMessage(t("auth.forgotPasswordSuccess"), "info");
    showRecovery.value = false;
    recoveryForm.username = "";
    recoveryForm.newPassword = "";
    recoveryForm.bootstrapToken = "";
  } catch (error) {
    showMessage(parseError(error), "error");
  } finally {
    busy.recovery = false;
  }
}

async function handleLogout() {
  const serverEnded = await logout();
  showMessage(
    serverEnded ? t("auth.logoutSuccess") : t("auth.logoutPartialFail"),
    serverEnded ? "info" : "error"
  );
  router.push({ name: "dashboard" });
}
</script>

<style scoped>
.login-block {
  max-width: 480px;
  margin: 0 auto;
}

.login-view {
  min-height: calc(100dvh - 8rem);
  align-content: center;
  padding-bottom: 2rem;
}

.setup-success-banner {
  max-width: 480px;
  margin: 0 auto;
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 0.45rem;
  border-radius: var(--radius-control);
  background: var(--mint-soft);
  border: 1px solid var(--mint-soft);
  padding: 0.8rem 1rem;
  font-size: 0.88rem;
  color: var(--mint);
  font-weight: 500;
  text-align: center;
}

.recovery-toggle-row {
  display: flex;
  justify-content: center;
  margin-top: 0.4rem;
}

.totp-hint {
  font-size: 0.82rem;
  color: var(--text-muted, #6b7280);
  line-height: 1.55;
  margin: 0 0 0.2rem;
}

.totp-input {
  text-align: center;
  letter-spacing: 0.18em;
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
}

.totp-back {
  align-self: center;
}

.recovery-form {
  margin-top: 0.6rem;
  padding-top: 0.9rem;
  border-top: 1px dashed var(--border-color, rgba(0, 0, 0, 0.08));
}

.recovery-hint {
  font-size: 0.82rem;
  color: var(--text-muted, #6b7280);
  line-height: 1.55;
  margin: 0 0 0.2rem;
}

.recovery-actions {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 0.6rem;
}
</style>
