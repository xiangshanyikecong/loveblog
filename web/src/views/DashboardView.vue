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
  <div class="content-section">
    <p v-if="staleNoticeFrom" class="offline-stale-notice" role="status">
      {{ $t('offline.staleNotice', { time: new Date(staleNoticeFrom).toLocaleString() }) }}
    </p>
    <section
      v-if="hasCouple"
      class="home-hero glass-card"
      :class="{ 'home-hero--personal': isLoggedInPartner }"
    >
      <div v-if="isLoggedInPartner" class="hero-greeting">
        <p class="hero-greeting-text">{{ greeting }}，{{ myNickname }}</p>
        <p class="hero-greeting-sub">{{ t('dashboard.greetingSub') }}</p>
      </div>
      <div class="hero-couple">
        <div class="hero-avatar-wrapper">
          <img
            v-if="couple.partner_a && couple.partner_a.avatar"
            :src="getAvatarUrl(couple.partner_a.avatar)"
            alt="Partner A"
            class="hero-avatar"
          />
          <div v-else class="hero-avatar-placeholder">{{ initialOf(couple.partner_a, 'A') }}</div>
          <div class="hero-avatar-name">{{ (couple.partner_a && couple.partner_a.nickname) || 'Partner A' }}</div>
        </div>
        <div class="hero-heart" aria-hidden="true">
          <Heart :size="30" :stroke-width="1.8" fill="currentColor" />
        </div>
        <div class="hero-avatar-wrapper">
          <img
            v-if="couple.partner_b && couple.partner_b.avatar"
            :src="getAvatarUrl(couple.partner_b.avatar)"
            alt="Partner B"
            class="hero-avatar"
          />
          <div v-else class="hero-avatar-placeholder">{{ initialOf(couple.partner_b, 'B') }}</div>
          <div class="hero-avatar-name">{{ (couple.partner_b && couple.partner_b.nickname) || 'Partner B' }}</div>
        </div>
      </div>
      <p class="hero-together">
        {{ t('dashboard.togetherDays', { n: dashboard.love_clock.days }) }}
      </p>
    </section>

    <div class="section-header">
      <div>
        <h2>{{ isLoggedInPartner ? t('dashboard.titlePartner') : t('dashboard.titleGuest') }}</h2>
        <p class="section-intro">
          {{ isLoggedInPartner ? t('dashboard.introPartner') : t('dashboard.introGuest') }}
        </p>
      </div>
      <button class="ghost-btn" @click="reloadDashboard()">{{ t('dashboard.refresh') }}</button>
    </div>

    <section v-if="!hasCouple" class="guest-summary glass-card">
      <EmptyState
        :icon="Heart"
        :title="t('dashboard.guestEmptyTitle')"
        :description="t('dashboard.guestEmptyDesc')"
        :action-label="t('dashboard.guestEmptyAction')"
        action-to="/login"
      />
    </section>

    <section v-if="memories.length" class="glass-card section-block memories-banner">
      <div class="section-header">
        <h2 class="memory-title">{{ t('dashboard.memoriesTitle', { n: memories.length }) }}</h2>
      </div>
      <div class="memories-scroll">
        <div v-for="m in memories" :key="m.mid" class="memory-item">
          <p class="memory-meta">{{ t('dashboard.memoryMeta', { year: new Date(m.timestamp).getFullYear() }) }}</p>
          <p class="memory-text">{{ m.content }}</p>
        </div>
      </div>
    </section>

    <div v-if="hasCouple" class="overview-grid">
      <article class="stat-card glass-card">
        <div class="stat-icon stat-icon--article">文</div>
        <div class="stat-info">
          <h3>{{ dashboard.stats.article_count }}</h3>
          <p>{{ t('dashboard.statArticles') }}</p>
        </div>
      </article>

      <article class="stat-card glass-card">
        <div class="stat-icon stat-icon--album">册</div>
        <div class="stat-info">
          <h3>{{ dashboard.stats.album_count }}</h3>
          <p>{{ t('dashboard.statAlbums') }}</p>
        </div>
      </article>

      <article class="stat-card glass-card">
        <div class="stat-icon stat-icon--event">事</div>
        <div class="stat-info">
          <h3>{{ dashboard.stats.event_count }}</h3>
          <p>{{ t('dashboard.statEvents') }}</p>
        </div>
      </article>
    </div>

    <div v-if="hasCouple" class="dashboard-grid">
      <LoveClockDisplay :initial-clock="dashboard.love_clock" @day-advance="onDayAdvance" />
      <CountdownCard :event="validCountdownEvent" :loading="busy" />
    </div>

    <section class="focus-section">
      <div class="section-header">
        <h2>{{ t('dashboard.focusTitle') }}</h2>
      </div>
      <div class="focus-grid">
        <router-link to="/articles" class="focus-card focus-card--content">
          <span class="focus-card-icon"><BookOpen :size="22" :stroke-width="1.8" aria-hidden="true" /></span>
          <div class="focus-card-copy">
            <p class="focus-card-label">{{ t('dashboard.focusContentLabel') }}</p>
            <h3>{{ t('dashboard.focusContentTitle') }}</h3>
            <p class="focus-card-desc">{{ t('dashboard.focusContentDesc') }}</p>
          </div>
          <ArrowUpRight class="focus-card-arrow" :size="18" :stroke-width="1.8" aria-hidden="true" />
        </router-link>
        <router-link to="/events" class="focus-card focus-card--memories">
          <span class="focus-card-icon"><CalendarHeart :size="22" :stroke-width="1.8" aria-hidden="true" /></span>
          <div class="focus-card-copy">
            <p class="focus-card-label">{{ t('dashboard.focusMemoriesLabel') }}</p>
            <h3>{{ t('dashboard.focusMemoriesTitle') }}</h3>
            <p class="focus-card-desc">{{ t('dashboard.focusMemoriesDesc') }}</p>
          </div>
          <ArrowUpRight class="focus-card-arrow" :size="18" :stroke-width="1.8" aria-hidden="true" />
        </router-link>
        <router-link to="/messages" class="focus-card focus-card--messages">
          <span class="focus-card-icon"><MessageCircle :size="22" :stroke-width="1.8" aria-hidden="true" /></span>
          <div class="focus-card-copy">
            <p class="focus-card-label">{{ t('dashboard.focusMessagesLabel') }}</p>
            <h3>{{ t('dashboard.focusMessagesTitle') }}</h3>
            <p class="focus-card-desc">{{ t('dashboard.focusMessagesDesc') }}</p>
          </div>
          <ArrowUpRight class="focus-card-arrow" :size="18" :stroke-width="1.8" aria-hidden="true" />
        </router-link>
        <router-link
          v-if="canManageContent"
          to="/cottage"
          class="focus-card focus-card--cottage"
        >
          <span class="focus-card-icon"><House :size="22" :stroke-width="1.8" aria-hidden="true" /></span>
          <div class="focus-card-copy">
            <p class="focus-card-label">{{ t('dashboard.focusCottageLabel') }}</p>
            <h3>{{ t('dashboard.focusCottageTitle') }}</h3>
            <p class="focus-card-desc">{{ t('dashboard.focusCottageDesc') }}</p>
          </div>
          <ArrowUpRight class="focus-card-arrow" :size="18" :stroke-width="1.8" aria-hidden="true" />
        </router-link>
      </div>
    </section>

    <section v-if="hasCouple || dashboard.recent_events.length" class="content-section-inner glass-card">
      <div class="section-header">
        <h2>{{ t('dashboard.recentEventsTitle') }}</h2>
      </div>

      <div v-if="dashboard.recent_events.length" class="events-list">
        <article
          v-for="(item, index) in dashboard.recent_events"
          :key="item.eid"
          class="event-pill"
          :style="eventGradient(index)"
        >
          <div class="event-pill-main">
            <p class="event-pill-title">{{ item.title }}</p>
            <p class="event-pill-desc">
              {{ item.type }}
              <span v-if="item.is_important"> · {{ t('dashboard.eventImportant') }}</span>
              <span v-if="item.is_yearly_repeat"> · {{ t('dashboard.eventYearly') }}</span>
            </p>
          </div>
          <div class="event-pill-meta">
            <p class="event-pill-date">{{ item.date }}</p>
            <p class="event-pill-days">{{ eventStatusText(item) }}</p>
          </div>
        </article>
      </div>
      <EmptyState
        v-else
        :icon="CalendarHeart"
        :title="t('dashboard.noEventsTitle')"
        :description="t('dashboard.noEventsDesc')"
        :action-label="t('dashboard.noEventsAction')"
        action-to="/events"
      />
    </section>

    <div v-if="hasCouple || dashboard.latest_articles.length || dashboard.latest_albums.length || token" class="summary-grid">
      <section v-if="hasCouple || dashboard.latest_articles.length" class="glass-card section-block">
        <div class="section-header">
          <h2>{{ t('dashboard.latestArticles') }}</h2>
          <router-link to="/articles" class="summary-link">{{ t('dashboard.allArticles') }}</router-link>
        </div>
        <ul v-if="dashboard.latest_articles.length" class="simple-list">
          <li v-for="item in dashboard.latest_articles" :key="item.aid">
            <span>{{ item.title }}</span>
            <span v-if="item.partner_can_edit" class="pill pill--mint">{{ t('dashboard.coEdit') }}</span>
          </li>
        </ul>
        <EmptyState
          v-else
          :icon="FileText"
          :title="t('dashboard.noArticlesTitle')"
          :description="t('dashboard.noArticlesDesc')"
          :action-label="t('dashboard.noArticlesAction')"
          action-to="/articles"
        />
      </section>

      <section v-if="hasCouple || dashboard.latest_albums.length" class="glass-card section-block">
        <div class="section-header">
          <h2>{{ t('dashboard.latestAlbums') }}</h2>
          <router-link to="/albums" class="summary-link">{{ t('dashboard.allAlbums') }}</router-link>
        </div>
        <ul v-if="dashboard.latest_albums.length" class="simple-list">
          <li v-for="item in dashboard.latest_albums" :key="item.alb_id">
            <span>{{ item.title }}</span>
            <span v-if="item.is_encrypted" class="pill pill--gold">{{ t('dashboard.encrypted') }}</span>
          </li>
        </ul>
        <EmptyState
          v-else
          :icon="Image"
          :title="t('dashboard.noAlbumsTitle')"
          :description="t('dashboard.noAlbumsDesc')"
          :action-label="t('dashboard.noAlbumsAction')"
          action-to="/albums"
        />
      </section>

      <MessageBoard v-if="hasCouple || token" :title="t('dashboard.latestMessages')" :max-items="6" open-page-path="/messages" :show-composer="false" />
    </div>
  </div>
</template>

<script setup>
import { computed, inject, onMounted, reactive, ref, watch } from "vue";
import { useI18n } from "vue-i18n";
import { ArrowUpRight, BookOpen, CalendarHeart, FileText, Heart, House, Image, MessageCircle } from "@lucide/vue";
import CountdownCard from "../components/CountdownCard.vue";
import EmptyState from "../components/EmptyState.vue";
import LoveClockDisplay from "../components/LoveClockDisplay.vue";
import MessageBoard from "../components/MessageBoard.vue";
import { fetchDashboard, fetchMemories, resolveAssetUrl } from "../lib/api";
import { loadSnapshot, saveSnapshot } from "../lib/offline/snapshots";
import { isLogoutPending, shouldNotifyExpiredSession, shouldRefreshForNewIdentity, useAuth } from "../stores/auth";
import { eventGradient, eventStatusText, parseError } from "../utils/helpers";

const { t } = useI18n();
const showMessage = inject("showMessage");
const { token, canManageContent, currentUserRole, authEpoch, epochReason, logoutSettled } = useAuth();

const dashboard = reactive({
  love_clock: { days: 0, hours: 0, minutes: 0, seconds: 0 },
  stats: { article_count: 0, album_count: 0, event_count: 0, message_count: 0 },
  couple: { partner_a: null, partner_b: null },
  recent_events: [],
  latest_articles: [],
  latest_albums: []
});

const couple = computed(() => dashboard.couple || { partner_a: null, partner_b: null });
const hasCouple = computed(() => Boolean(couple.value.partner_a || couple.value.partner_b));
const isLoggedInPartner = computed(() => canManageContent.value);

const greeting = computed(() => {
  const hour = new Date().getHours();
  if (hour < 6) return t("dashboard.greetingLateNight");
  if (hour < 9) return t("dashboard.greetingMorning");
  if (hour < 12) return t("dashboard.greetingForenoon");
  if (hour < 14) return t("dashboard.greetingNoon");
  if (hour < 18) return t("dashboard.greetingAfternoon");
  return t("dashboard.greetingEvening");
});

const myNickname = computed(() => {
  if (currentUserRole.value === "PartnerA") return couple.value.partner_a?.nickname || t("dashboard.defaultNickname");
  if (currentUserRole.value === "PartnerB") return couple.value.partner_b?.nickname || t("dashboard.defaultNickname");
  return t("dashboard.defaultNickname");
});

function initialOf(member, fallback) {
  const nickname = member?.nickname?.trim();
  return nickname ? nickname.charAt(0).toUpperCase() : fallback;
}

const busy = ref(false);
const memories = ref([]);
// 离线快照回退时记录数据时间（null 表示展示的是实时数据）。
const staleFrom = ref(null);
// 记忆摘要的快照时间戳独立跟踪：它的回退/提示不依赖 dashboard 请求的成败与先后。
const memoriesStaleFrom = ref(null);
const staleNoticeFrom = computed(() => {
  const times = [staleFrom.value, memoriesStaleFrom.value].filter(Boolean);
  // 取最早的一份快照时间：只要页面任一区块是离线数据，提示就按最旧的时间标注。
  return times.length ? Math.min(...times) : null;
});

/**
 * 身份一变（登出、换账号、被动过期）就把已渲染的私有内容清干净。
 *
 * 光挡住"晚到的响应"不够：`handleLogout()` 之后 `router.push("/")` 命中的就是当前这条
 * 首页路由，组件不会重新挂载，于是 A 的统计数字、文章标题、伴侣昵称会一直留在屏幕上，
 * 直到下一次真实刷新——共享电脑上这正是登出要解决的那件事。代次是这里唯一的可靠信号：
 * 三种身份变化都会抬它，而登录后的首次拉取本来就会把公开首页填回来。
 */
function clearIdentityBoundView() {
  dashboard.love_clock = { days: 0, hours: 0, minutes: 0, seconds: 0 };
  dashboard.stats = { article_count: 0, album_count: 0, event_count: 0, message_count: 0 };
  dashboard.couple = { partner_a: null, partner_b: null };
  dashboard.recent_events = [];
  dashboard.latest_articles = [];
  dashboard.latest_albums = [];
  memories.value = [];
  staleFrom.value = null;
  memoriesStaleFrom.value = null;
}

// 清场之后最多为当前身份补看几次。上限存在的理由不是省流量：被动过期每来一个 401 都会
// 抬一次代次（拦截器不看状态），补看请求自己也可能再撞一个 401，不设上限就会和后端互相
// 触发。两次足够把"过期后首页空着"这个真实场景救回来，再多就该交给用户手动刷新了。
const MAX_IDENTITY_REFRESHES = 2;
let identityRefreshes = 0;

/**
 * 身份已经换定、且这一刻补看是安全的时候，为**当前**身份重拉一次首页。
 *
 * `reloadDashboard()` 内部的代次检查与重试只覆盖"请求还在途时代次变了"；等挂载时那一批
 * 请求全都跑完，就没有人再管这份被清空的数据了。真实顺序是并行发出 dashboard 与
 * memories：公开首页已经显示并落盘，memories 随后才回 401，于是代次被抬起来、视图被清空，
 * 页面停在空状态直到用户手动刷新。判据收在 store 的 `shouldRefreshForNewIdentity` 里，
 * 和 `reloadDashboard` 用同一份来源，避免两边规则漂开。
 */
function refreshForCurrentIdentity() {
  if (!shouldRefreshForNewIdentity({
    epochReason: epochReason.value,
    logoutPending: isLogoutPending(),
    refreshesDone: identityRefreshes,
    maxRefreshes: MAX_IDENTITY_REFRESHES,
  })) {
    return false;
  }
  identityRefreshes += 1;
  // 这次补看自己不再走 `reloadDashboard` 的内部重试：代次再变会回到这个监听器，由同一个
  // 上限接着管，免得两条重试链叠起来把次数算花。
  void reloadDashboard({ retryAfterEpochChange: false });
  return true;
}

watch([authEpoch, logoutSettled], ([epoch], [prevEpoch] = []) => {
  if (epoch !== prevEpoch) clearIdentityBoundView();
  // 待登出窗口里这一步会被判掉（服务端会话往往还活着），墓碑清掉时 `logoutSettled` 还会
  // 再进来一次，那时才补——主动登出停在首页上的用户因此也能重新看到公开首页。
  refreshForCurrentIdentity();
});

const validCountdownEvent = computed(() => {
  const now = new Date();
  now.setHours(0, 0, 0, 0);

  return (
    dashboard.recent_events.find((event) => {
      if (event.is_yearly_repeat) {
        return true;
      }
      const target = new Date(`${event.date}T00:00:00`);
      return target.getTime() >= now.getTime();
    }) || null
  );
});

function getAvatarUrl(path) {
  return resolveAssetUrl(path);
}

function onDayAdvance() {
  // Keep the hero "together for N days" copy in sync; fires once per 24h.
  dashboard.love_clock.days += 1;
}

async function applyDashboardData(data) {
  dashboard.love_clock = data.love_clock;
  dashboard.stats = data.stats;
  dashboard.couple = data.couple || { partner_a: null, partner_b: null };
  dashboard.recent_events = data.recent_events || [];
  dashboard.latest_articles = data.latest_articles || [];
  dashboard.latest_albums = data.latest_albums || [];
}

async function reloadDashboard({ retryAfterEpochChange = true } = {}) {
  busy.value = true;
  // 记录发起时的鉴权代次：若请求在登出（或换账号）之后才返回，结果属于上一个
  // 会话，既不能渲染也不能写快照——否则会把前任账号/伴侣的首页数据以共享的
  // "dashboard" key 存下来，被下一个用户看到。
  const epoch = authEpoch.value;
  // 代次变了说明这份结果属于上一个身份：不能渲染、也不能写快照。但当前身份（多数
  // 是刚被 401 打回匿名）本来就看得到公开首页，所以为它重看一次，而不是停在空状态
  // 等用户手动点刷新——那是加这段代次检查时引入的回归。只重试一次，防止
  // "重载 → 代次又变 → 再重载" 打转。
  // 待登出期间**不能**补看：`logout()` 先立墓碑再异步调服务端（5 秒超时，失败还要留到
  // 下次初始化重试），这段时间服务端会话往往还活着，而请求拦截器不拦 GET。于是这次
  // "为当前身份"的补看会带着旧 Cookie 拿回上一个账号的首页，并且因为代次已经是新的而
  // 躲过后面所有封口检查——既渲染进页面，又以匿名作用域落进快照。登出后的刷新交给
  // 登出流程自己的重新挂载，这里宁可不补。
  const rerunForCurrentIdentity = () => {
    if (!retryAfterEpochChange || isLogoutPending()) return null;
    return reloadDashboard({ retryAfterEpochChange: false });
  };
  try {
    // 封口判据要用它（§7.1）：这份响应的密级只代表「请求发出那一刻」的状态，
    // 之后用户把内容改成密码保护时，还在途的旧响应必须写不进快照。
    const requestedAt = Date.now();
    const data = await fetchDashboard();
    if (authEpoch.value !== epoch) {
      await rerunForCurrentIdentity();
      return;
    }
    await applyDashboardData(data);
    if (authEpoch.value !== epoch) return;
    await saveSnapshot("dashboard", data, { issuedAt: requestedAt });
    staleFrom.value = null;
  } catch (error) {
    if (authEpoch.value !== epoch) {
      // 提示规则：只有**这次请求自己**撞上 401，且代次确实是"被动过期"抬起来的，才告诉
      // 用户"会话已过期"——拦截器只清状态不弹提示，parseError 对 401 给出的正是
      // errors.authExpired 那句，不弹就是他只能看到一片空白。
      // 光看状态码不够：用户主动登出（或换账号）后，在途的首页请求也会回一个 401，那时
      // "退出"是他自己按的，再弹"会话已过期"就是误导。这条判据由 auth store 给出
      // （`shouldNotifyExpiredSession`），用例覆盖它的真值表。
      if (shouldNotifyExpiredSession({
        status: error?.response?.status,
        epochReason: epochReason.value,
        logoutPending: isLogoutPending(),
      })) {
        showMessage(parseError(error), "error");
      }
      await rerunForCurrentIdentity();
      return;
    }
    // 离线/请求失败时退回最近一份快照，明确标注数据时间。
    const snapshot = await loadSnapshot("dashboard");
    if (authEpoch.value !== epoch) return;
    if (snapshot) {
      await applyDashboardData(snapshot.payload);
      staleFrom.value = snapshot.fetchedAt;
    } else {
      showMessage(parseError(error), "error");
    }
  } finally {
    busy.value = false;
  }
}

async function loadMemories() {
  if (!token.value) {
    memories.value = [];
    memoriesStaleFrom.value = null;
    return;
  }
  try {
    // 快照必须存原始响应：memories.value 是 Vue 响应式代理，IndexedDB 无法克隆。
    // 封口判据要用它（§7.1）：这份响应的密级只代表「请求发出那一刻」的状态，
    // 之后用户把内容改成密码保护时，还在途的旧响应必须写不进快照。
    const requestedAt = Date.now();
    const data = await fetchMemories();
    memories.value = data;
    memoriesStaleFrom.value = null;
    await saveSnapshot("memories", data, { issuedAt: requestedAt });
  } catch {
    // 可选的记忆摘要失败不阻塞首页：只要自己有快照就回退，按自身时间戳标注离线。
    const snapshot = await loadSnapshot("memories");
    if (snapshot) {
      memories.value = snapshot.payload;
      memoriesStaleFrom.value = snapshot.fetchedAt;
    }
  }
}

onMounted(() => {
  reloadDashboard();
  loadMemories();
});
</script>

<style scoped>
.section-intro {
  margin: 0.35rem 0 0;
  font-size: 0.84rem;
  color: #64748b;
}

.memories-banner {
  background: var(--surface-tint);
  border-color: #efc3d1;
}

.memory-title {
  color: var(--brand-strong);
  font-weight: 800;
}

.memories-scroll {
  display: flex;
  flex-direction: column;
  gap: 1rem;
}

.memory-item {
  padding-left: 1rem;
  border-left: 3px solid var(--brand);
}

.memory-meta {
  font-size: 0.8rem;
  font-weight: 700;
  color: var(--brand-strong);
  margin: 0 0 0.25rem;
}

.memory-text {
  font-size: 0.95rem;
  color: var(--text-main);
  margin: 0;
}

.home-hero {
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 1.25rem;
  padding: 2rem;
  background: var(--surface-tint);
  border-color: #efc3d1;
  text-align: center;
}

.home-hero--personal {
  background: #fff7fa;
  box-shadow: 0 14px 30px rgb(128 62 85 / 0.1);
}

.hero-greeting {
  display: grid;
  gap: 0.3rem;
}

.hero-greeting-text {
  margin: 0;
  font-size: 1.6rem;
  font-weight: 800;
  color: var(--brand-strong);
}

.hero-greeting-sub {
  margin: 0;
  font-size: 0.9rem;
  color: var(--text-soft);
}

.hero-couple {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 2.5rem;
}

.hero-avatar-wrapper {
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 0.6rem;
}

.hero-avatar {
  width: 120px;
  height: 120px;
  border-radius: 50%;
  object-fit: cover;
  border: 4px solid #fff;
  box-shadow: 0 8px 20px rgb(67 82 75 / 0.14);
  transition: transform 0.3s ease, box-shadow 0.3s ease;
}

.hero-avatar:hover {
  transform: scale(1.05);
  box-shadow: 0 12px 28px rgb(67 82 75 / 0.2);
}

.hero-avatar-placeholder {
  width: 120px;
  height: 120px;
  border-radius: 50%;
  background: var(--brand);
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: 3rem;
  font-weight: 800;
  color: #fff;
  border: 4px solid #fff;
  box-shadow: 0 8px 20px rgb(128 62 85 / 0.18);
}

.hero-avatar-name {
  font-size: 0.95rem;
  font-weight: 700;
  color: var(--text-main);
  max-width: 140px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.hero-heart {
  display: grid;
  place-items: center;
  color: var(--brand);
}

.hero-together {
  margin: 0;
  font-size: 1rem;
  color: var(--text-main);
  font-weight: 600;
}

.hero-days {
  font-size: 1.4rem;
  font-weight: 800;
  color: var(--brand-strong);
  margin: 0 0.15rem;
}

.guest-summary {
  border-radius: var(--radius-card);
}

.focus-section {
  display: grid;
  gap: 1rem;
}

.focus-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(220px, 1fr));
  gap: 0.9rem;
}

.focus-card {
  position: relative;
  min-height: 136px;
  display: grid;
  grid-template-columns: auto minmax(0, 1fr) auto;
  align-items: center;
  gap: 0.85rem;
  padding: 1rem;
  border: 1px solid var(--border-subtle);
  border-radius: var(--radius-card);
  background: var(--surface-raised);
  text-decoration: none;
  color: var(--text-main);
  box-shadow: none;
  transition: border-color 0.15s ease, box-shadow 0.15s ease, transform 0.15s ease;
}

.focus-card:hover {
  transform: translateY(-2px);
  border-color: var(--focus-color);
  box-shadow: 0 10px 20px rgb(39 57 50 / 0.09);
}

.focus-card--content {
  --focus-color: #4d8798;
  --focus-wash: #e3f0f4;
}

.focus-card--memories {
  --focus-color: #b34f72;
  --focus-wash: #fbe5ed;
}

.focus-card--messages {
  --focus-color: #3e857b;
  --focus-wash: #e2f2ed;
}

.focus-card--cottage {
  --focus-color: #aa7a36;
  --focus-wash: #f8efd9;
}

.focus-card-icon {
  width: 44px;
  height: 44px;
  display: grid;
  place-items: center;
  flex: 0 0 auto;
  color: var(--focus-color);
  border-radius: 12px;
  background: var(--focus-wash);
}

.focus-card-copy {
  min-width: 0;
}

.focus-card-label {
  margin: 0;
  font-size: 0.74rem;
  font-weight: 700;
  letter-spacing: 0;
  color: var(--focus-color);
}

.focus-card h3 {
  margin: 0.22rem 0 0;
  font-size: 1rem;
  line-height: 1.35;
}

.focus-card-desc {
  margin: 0.38rem 0 0;
  font-size: 0.8rem;
  line-height: 1.55;
  color: var(--text-soft);
}

.focus-card-arrow {
  color: var(--text-soft);
}

.summary-link {
  font-size: 0.78rem;
  color: var(--brand-strong);
  text-decoration: none;
}

@media (max-width: 900px) {
  .focus-grid {
    grid-template-columns: repeat(2, minmax(0, 1fr));
  }
}

@media (max-width: 640px) {
  .hero-couple {
    gap: 1.5rem;
  }

  .hero-avatar,
  .hero-avatar-placeholder {
    width: 90px;
    height: 90px;
  }

  .hero-avatar-placeholder {
    font-size: 2.2rem;
  }

  .hero-greeting-text {
    font-size: 1.35rem;
  }

  .hero-heart {
    font-size: 2rem;
  }

  .focus-grid {
    grid-template-columns: 1fr;
  }
}
</style>
