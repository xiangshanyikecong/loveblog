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
  <div class="page-shell">
    <header class="top-nav">
      <div class="top-nav-inner">
        <router-link to="/" class="top-nav-logo">
          <span class="top-nav-logo-main">{{ t('layout.appName') }}</span>
          <span class="top-nav-logo-sub">{{ t('layout.appSubtitle') }}</span>
        </router-link>

        <nav class="top-nav-links" :aria-label="t('nav.primary')">
          <router-link
            v-for="tab in primaryTabs"
            :key="tab.name"
            :to="tab.path"
            :class="['top-tab', isTabActive(tab) && 'top-tab--active']"
            :aria-current="isTabActive(tab) ? 'page' : undefined"
            @click="closeMobileNav"
          >
            {{ tab.label }}
          </router-link>
        </nav>

        <div class="top-nav-actions">
          <LanguageSwitcher />
          <router-link
            to="/search"
            class="nav-icon-link"
            :aria-label="t('nav.search')"
            :title="t('nav.search')"
          >
            <Search :size="19" :stroke-width="2" aria-hidden="true" />
          </router-link>
          <router-link
            v-if="token"
            to="/notifications"
            class="nav-icon-link"
            :aria-label="t('nav.notifications')"
            :title="t('nav.notifications')"
          >
            <Bell :size="19" :stroke-width="2" aria-hidden="true" />
          </router-link>
          <router-link
            v-if="canManageContent"
            to="/privacy"
            class="nav-icon-link"
            :aria-label="t('nav.privacyCenter')"
            :title="t('nav.privacyCenter')"
          >
            <ShieldCheck :size="19" :stroke-width="2" aria-hidden="true" />
          </router-link>
          <button
            type="button"
            class="nav-menu-button"
            :aria-expanded="mobileNavOpen"
            aria-controls="mobile-primary-navigation"
            :aria-label="mobileNavOpen ? t('nav.closeNav') : t('nav.openNav')"
            :title="mobileNavOpen ? t('nav.closeNav') : t('nav.openNav')"
            @click="mobileNavOpen = !mobileNavOpen"
          >
            <X v-if="mobileNavOpen" :size="20" :stroke-width="2" aria-hidden="true" />
            <Menu v-else :size="20" :stroke-width="2" aria-hidden="true" />
          </button>
          <div class="top-nav-user">
            <router-link v-if="canManageContent" to="/admin" class="top-nav-link text-decoration-none">{{ t('nav.admin') }}</router-link>
            <button v-if="token" class="top-nav-link" @click="handleLogout">{{ t('nav.logout') }}</button>
            <router-link v-else to="/login" class="top-nav-link text-decoration-none">{{ t('nav.login') }}</router-link>
          </div>
        </div>
      </div>

      <nav v-if="mobileNavOpen" id="mobile-primary-navigation" class="mobile-nav-panel" :aria-label="t('nav.primary')">
        <router-link
          v-for="tab in primaryTabs"
          :key="tab.name"
          :to="tab.path"
          :class="['mobile-nav-link', isTabActive(tab) && 'mobile-nav-link--active']"
          :aria-current="isTabActive(tab) ? 'page' : undefined"
          @click="closeMobileNav"
        >
          {{ tab.label }}
        </router-link>
      </nav>
    </header>

    <OfflineStatus />

    <main class="page-main">
      <router-view />

      <p
        v-if="message"
        :class="['global-message', `global-message--${message.tone}`]"
        :role="message.tone === 'error' ? 'alert' : 'status'"
        :aria-live="message.tone === 'error' ? 'assertive' : 'polite'"
      >
        {{ message.text }}
      </p>

      <footer class="legal-footer">
        <router-link to="/licenses">{{ t('nav.licenses') }}</router-link>
      </footer>
    </main>

    <ListenMiniPlayer v-if="canManageContent" />
  </div>
</template>

<script setup>
import { computed, provide, ref } from "vue";
import { useRoute, useRouter } from "vue-router";
import { useI18n } from "vue-i18n";
import { Bell, Menu, Search, ShieldCheck, X } from "@lucide/vue";
import { useAuth } from "../stores/auth";
import ListenMiniPlayer from "../views/cottage/listen/ListenMiniPlayer.vue";
import LanguageSwitcher from "../components/LanguageSwitcher.vue";
import OfflineStatus from "../components/OfflineStatus.vue";

const { t } = useI18n();
const route = useRoute();
const router = useRouter();
const { token, canManageContent, logout } = useAuth();

const message = ref(null);
const mobileNavOpen = ref(false);
let messageTimer = null;

function showMessage(text, tone = "info") {
  const msg = String(text || "").trim();
  if (!msg) return;

  message.value = { text: msg, tone };
  clearTimeout(messageTimer);
  messageTimer = setTimeout(() => {
    message.value = null;
  }, 5000);
}

provide("showMessage", showMessage);

const allTabs = computed(() => [
  { name: "dashboard", path: "/", label: t("nav.home") },
  { name: "articles", path: "/articles", label: t("nav.articles") },
  { name: "events", path: "/events", label: t("nav.events") },
  { name: "messages", path: "/messages", label: t("nav.messages") },
  { name: "albums", path: "/albums", label: t("nav.albums") },
  { name: "timeline", path: "/timeline", label: t("nav.timeline") },
  { name: "search", path: "/search", label: t("nav.search") },
  { name: "notifications", path: "/notifications", label: t("nav.notifications"), requiresAuth: true },
  { name: "capsules", path: "/capsules", label: t("nav.capsules"), requiresPartner: true },
  { name: "cottage", path: "/cottage", label: t("nav.cottage"), requiresPartner: true }
]);

function canShowTab(tab) {
  if (tab.requiresPartner && !canManageContent.value) {
    return false;
  }
  if (tab.requiresAuth && !token.value) {
    return false;
  }
  return true;
}

const primaryTabs = computed(() => {
  const names = ["dashboard", "articles", "events", "messages", "cottage"];
  return allTabs.value.filter((tab) => names.includes(tab.name) && canShowTab(tab));
});

const groupedRoutes = {
  dashboard: ["dashboard"],
  articles: ["articles", "article-detail", "article-editor", "albums", "album-detail", "timeline"],
  events: ["events", "capsules"],
  messages: ["messages"],
  cottage: [
    "cottage",
    "cottage-check-in",
    "cottage-check-in-history",
    "cottage-listen",
    "cottage-chat",
    "cottage-mood",
    "cottage-questions",
    "cottage-plans",
    "cottage-reminders",
    "cottage-reports",
    "cottage-wishlist",
    "cottage-watch"
  ]
};

function isTabActive(tab) {
  const names = groupedRoutes[tab.name] || [tab.name];
  return names.includes(route.name);
}

function closeMobileNav() {
  mobileNavOpen.value = false;
}

async function handleLogout() {
  const serverEnded = await logout();
  showMessage(
    serverEnded ? t("auth.logoutSuccess") : t("auth.logoutPartialFail"),
    serverEnded ? "info" : "error"
  );
  router.push("/");
}
</script>

<style scoped>
.page-shell {
  min-height: 100vh;
}

.top-nav {
  /* fixed → sticky：固定定位的页头不占文档空间，内容只能靠一个写死的 padding-top
     让位；页头一旦换行变高（窄屏 + 英文 + 可管理账号会到 114px），写死的 80px 就把
     第一段内容压在页头下面。sticky 让页头保留自己的文档高度，换几行都由浏览器结算，
     滚动时依旧吸顶，视觉上与原来的 fixed 一致。body{overflow-x:hidden} 会向视口传递，
     body 自身的 used value 仍是 visible，不会把这里变成滚动容器把吸顶废掉。 */
  position: sticky;
  top: 0;
  z-index: 30;
  backdrop-filter: blur(14px);
  background: rgb(255 255 255 / 0.9);
  border-bottom: 1px solid var(--border-subtle);
}

.top-nav-inner {
  max-width: 1260px;
  margin: 0 auto;
  min-height: 68px;
  padding: 0.65rem 1rem;
  display: flex;
  align-items: center;
  gap: 1rem;
  /* 这一片把搜索/通知/隐私三个图标并进了右侧操作簇，窄屏下右侧比原来宽了约 160px。
     旧结构是「logo 和操作区都 flex-shrink:0 + 不换行」，一放不下 flex 就把整簇顶出
     视口右边；页头是 position:fixed，溢出部分既看不见也点不着（管理/退出直接报废）。
     现在让 logo 成为唯一可牺牲的项（下面 min-width:0 + 省略号），并加换行兜底：
     先截断 logo，再不行就换行，控件永远留在屏内。 */
  flex-wrap: wrap;
}

.top-nav-logo {
  /* 从 flex-shrink: 0 改为允许收缩，配合 min-width: 0 才能真的缩下去 */
  min-width: 0;
  text-decoration: none;
  display: flex;
  flex-direction: column;
}

.top-nav-logo-main {
  font-size: 1.1rem;
  font-weight: 700;
  letter-spacing: 0;
  color: var(--text-main);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}

.top-nav-logo-sub {
  font-size: 0.58rem;
  letter-spacing: 0.08em;
  color: var(--text-soft);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}

.top-nav-links {
  flex: 1;
  display: flex;
  gap: 0.45rem;
  min-width: 0;
  /* 页签是 white-space: nowrap，缩不动。769–1030px 这一段（英文下五个页签约 480px）
     会和右侧操作簇叠在一起。让它在自己的盒子里横向滚动，操作区就能始终贴右可见；
     滚动条藏掉，避免页头多一条杠。 */
  overflow-x: auto;
  scrollbar-width: none;
}

.top-nav-links::-webkit-scrollbar {
  display: none;
}

.top-tab {
  border: 1px solid transparent;
  border-radius: var(--radius-control);
  padding: 0.48rem 0.78rem;
  font-size: 0.8rem;
  font-weight: 600;
  color: var(--text-soft);
  white-space: nowrap;
  cursor: pointer;
  background: transparent;
  text-decoration: none;
  transition: background 0.15s ease, color 0.15s ease;
}

.top-tab:hover {
  color: var(--text-main);
  background: var(--surface-subtle);
}

.top-tab--active {
  color: var(--brand-strong);
  border-color: #efc3d1;
  background: var(--brand-soft);
}

.top-nav-actions {
  flex-shrink: 0;
  /* 与页头的 flex-wrap 配套：极端宽度下整簇靠右换行，而不是把最后一个按钮顶出屏幕 */
  margin-left: auto;
  display: flex;
  align-items: center;
  justify-content: flex-end;
  gap: 0.5rem;
  row-gap: 0.35rem;
  flex-wrap: wrap;
}

.top-nav-user {
  flex-shrink: 0;
  display: flex;
  gap: 0.5rem;
  align-items: center;
}

.top-nav-link {
  border: 1px solid var(--border-strong);
  background: var(--surface-raised);
  border-radius: 999px;
  padding: 0.35rem 0.8rem;
  font-size: 0.75rem;
  color: var(--text-main);
  cursor: pointer;
  text-decoration: none;
  display: inline-block;
}

.nav-menu-button {
  display: none;
  width: 44px;
  height: 44px;
  align-items: center;
  justify-content: center;
  padding: 0;
  color: var(--text-main);
  border: 1px solid var(--border-strong);
  border-radius: var(--radius-control);
  background: var(--surface-raised);
  cursor: pointer;
}

.nav-icon-link {
  width: 40px;
  height: 40px;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  flex: 0 0 auto;
  color: var(--text-main);
  border: 1px solid var(--border-strong);
  border-radius: var(--radius-control);
  background: var(--surface-raised);
  text-decoration: none;
  transition: color 0.15s ease, border-color 0.15s ease, background 0.15s ease;
}

.nav-icon-link:hover,
.nav-icon-link.router-link-active {
  color: var(--brand-strong);
  border-color: #efc3d1;
  background: var(--brand-soft);
}

.mobile-nav-panel {
  display: none;
}

.page-main {
  max-width: 1260px;
  margin: 0 auto;
  /* 页头改成 sticky 后不再需要 5rem 的避让内边距：页头自己占了文档高度，这里只留
     正常的内容上间距（原来 5rem 减去 90px 页头，视觉间距也就 10px 左右）。 */
  padding: 1rem 1rem 2rem;
}

.global-message {
  position: fixed;
  top: 84px;
  right: 1rem;
  z-index: 40;
  max-width: min(420px, calc(100vw - 2rem));
  margin: 0;
  border-radius: var(--radius-control);
  border: 1px solid #b9d9d2;
  background: #edf8f5;
  color: #23685f;
  font-size: 0.84rem;
  padding: 0.72rem 0.85rem;
  box-shadow: 0 12px 24px rgb(39 57 50 / 0.12);
}

.global-message--error {
  border-color: #efb9c8;
  background: #fff2f5;
  color: #9f3f55;
}

.legal-footer {
  padding: 1.8rem 0 0.4rem;
  text-align: center;
  font-size: 0.76rem;
}

.legal-footer a {
  color: #5c6785;
  text-decoration: none;
}

.legal-footer a:hover {
  color: var(--text-main);
  text-decoration: underline;
}

@media (max-width: 768px) {
  .page-main {
    padding-top: 0.75rem;
  }

  .top-nav-inner {
    min-height: 64px;
    padding: 0.55rem 0.75rem;
    gap: 0.55rem;
  }

  .top-nav-links {
    display: none;
  }

  .top-nav-actions {
    /* margin-left: auto 已上移到基础规则，这里只收紧间距 */
    gap: 0.45rem;
  }

  .top-nav-user {
    gap: 0.4rem;
  }

  .nav-menu-button {
    display: inline-flex;
  }

  .top-nav-link {
    min-height: 42px;
    display: inline-flex;
    align-items: center;
    padding: 0.4rem 0.7rem;
    font-size: 0.74rem;
  }

  .global-message {
    top: 72px;
    right: 0.75rem;
    left: 0.75rem;
    max-width: none;
  }

  .mobile-nav-panel {
    position: absolute;
    top: 100%;
    left: 0;
    right: 0;
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 0.5rem;
    padding: 0.75rem;
    background: rgb(255 255 255 / 0.98);
    border-bottom: 1px solid var(--border-subtle);
    box-shadow: 0 12px 24px rgb(39 57 50 / 0.1);
  }

  .mobile-nav-link {
    min-height: 48px;
    display: flex;
    align-items: center;
    padding: 0 0.75rem;
    color: var(--text-main);
    border: 1px solid var(--border-subtle);
    border-radius: var(--radius-control);
    background: var(--surface-raised);
    font-size: 0.86rem;
    font-weight: 700;
    text-decoration: none;
  }

  .mobile-nav-link--active {
    color: var(--brand-strong);
    border-color: #efc3d1;
    background: var(--brand-soft);
  }
}

/* ≤560px：收缩控件而不是收缩可点区域。语言切换器收成图标（自身样式里做，按钮
   已带 aria-label，文案隐藏不影响读屏），文字按钮减内边距，间距同步收紧。按英文
   界面 + 可管理账号这条最宽的组合估算：语言 40 + 三个图标 120 + 菜单 44 +
   管理/退出 ~96 + 间距 ~28 ≈ 328px，加页头内边距后在 480px 下仍留出 logo 位置，
   七个控件全部可见可点（min-height 保持 42px，不牺牲触达面积）。 */
@media (max-width: 560px) {
  .top-nav-inner {
    gap: 0.4rem;
    padding: 0.5rem 0.6rem;
  }

  .top-nav-actions {
    gap: 0.35rem;
  }

  .top-nav-user {
    gap: 0.3rem;
  }

  .top-nav-link {
    padding: 0.35rem 0.55rem;
    font-size: 0.72rem;
  }
}

/* Very narrow phones: drop the logo sub-label to give the scrolling tabs room. */
@media (max-width: 380px) {
  .top-nav-logo-sub {
    display: none;
  }
}
</style>
