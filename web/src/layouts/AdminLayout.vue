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
  <div class="admin-shell">
    <aside class="admin-sidebar">
      <div class="sidebar-brand">
        <router-link to="/" class="brand-link">
          <span class="brand-main">{{ t('adminLayout.brandMain') }}</span>
          <span class="brand-sub">Love Node Admin</span>
        </router-link>
      </div>

      <nav class="sidebar-nav">
        <div v-for="group in navGroups" :key="group.label" class="nav-group">
          <p class="nav-group-label">{{ group.label }}</p>
          <div class="nav-group-links">
            <router-link
              v-for="item in group.items"
              :key="item.to"
              :to="item.to"
              class="nav-item"
              :exact-active-class="item.exact ? 'nav-item--active' : undefined"
              :active-class="item.exact ? undefined : 'nav-item--active'"
            >
              {{ item.label }}
            </router-link>
          </div>
        </div>
      </nav>

      <div class="sidebar-footer">
        <router-link to="/" class="nav-item">
          {{ t('adminLayout.backToFrontend') }}
        </router-link>
      </div>
    </aside>

    <main class="admin-main">
      <header class="admin-header">
        <div class="header-left">
          <h1 class="page-title">{{ pageTitle }}</h1>
        </div>
        <div class="header-right">
          <span class="admin-role">{{ token ? t('adminLayout.loggedIn') : t('adminLayout.loggedOut') }}</span>
          <button class="text-btn" @click="handleLogout">{{ t('adminLayout.logout') }}</button>
        </div>
      </header>

      <div class="admin-content">
        <router-view />
        <p v-if="message" class="global-message">
          {{ message }}
        </p>
      </div>
    </main>
  </div>
</template>

<script setup>
import { computed, ref, provide } from "vue";
import { useRoute, useRouter } from "vue-router";
import { useI18n } from "vue-i18n";
import { useAuth } from "../stores/auth";

const { t } = useI18n();
const route = useRoute();
const router = useRouter();
const { token, logout } = useAuth();

const navGroups = computed(() => [
  {
    label: t("adminLayout.groupContent"),
    items: [
      { to: "/admin/articles", label: t("adminLayout.articles") },
      { to: "/admin/albums", label: t("adminLayout.albums") },
      { to: "/admin/messages", label: t("adminLayout.messages") },
      { to: "/admin/timeline", label: t("adminLayout.timeline") },
      { to: "/admin/capsules", label: t("adminLayout.capsules") }
    ]
  },
  {
    label: t("adminLayout.groupSystem"),
    items: [
      { to: "/admin", label: t("adminLayout.siteSettings"), exact: true },
      { to: "/admin/accounts", label: t("adminLayout.accounts") },
      { to: "/admin/security", label: t("adminLayout.security") },
      { to: "/admin/storage", label: t("adminLayout.storage") },
      { to: "/admin/update", label: t("adminLayout.update") }
    ]
  },
  {
    label: t("adminLayout.groupData"),
    items: [
      { to: "/admin/export", label: t("adminLayout.export") },
      { to: "/admin/recycle-bin", label: t("adminLayout.recycleBin") }
    ]
  }
]);

const pageTitle = computed(() => {
  for (const group of navGroups.value) {
    const hit = group.items.find((item) => item.to === route.path);
    if (hit) return hit.label;
  }
  return t("adminLayout.pageTitle");
});

const message = ref("");

function showMessage(msg) {
  message.value = msg;
  setTimeout(() => {
    if (message.value === msg) {
      message.value = "";
    }
  }, 5000);
}

provide("showMessage", showMessage);

async function handleLogout() {
  await logout();
  router.push("/");
}
</script>

<style scoped>
.admin-shell {
  display: flex;
  height: 100vh;
  background-color: #f4f6f8;
  font-family: "Segoe UI", sans-serif;
  color: var(--text-main);
}

.admin-sidebar {
  width: 250px;
  background-color: #ffffff;
  border-right: 1px solid var(--border-subtle);
  display: flex;
  flex-direction: column;
}

.sidebar-brand {
  padding: 1.5rem;
  border-bottom: 1px solid var(--border-subtle);
}

.brand-link {
  text-decoration: none;
  display: flex;
  flex-direction: column;
}

.brand-main {
  font-size: 1.25rem;
  font-weight: 700;
  color: var(--text-main);
}

.brand-sub {
  font-size: 0.75rem;
  color: var(--text-soft);
  letter-spacing: 0.05em;
  margin-top: 0.2rem;
}

.sidebar-nav {
  padding: 1rem 1rem 1.5rem;
  flex: 1;
  display: flex;
  flex-direction: column;
  gap: 1rem;
  overflow-y: auto;
}

.nav-group {
  display: grid;
  gap: 0.35rem;
}

.nav-group-label {
  margin: 0;
  padding: 0 0.4rem;
  font-size: 0.72rem;
  font-weight: 700;
  letter-spacing: 0.04em;
  color: var(--text-soft);
}

.nav-group-links {
  display: grid;
  gap: 0.25rem;
}

.nav-item {
  text-decoration: none;
  padding: 0.75rem 1rem;
  border-radius: 8px;
  color: var(--text-soft);
  font-weight: 500;
  transition: all 0.2s ease;
  display: flex;
  align-items: center;
  gap: 0.5rem;
}

.nav-item:hover {
  background-color: var(--surface-subtle);
  color: var(--text-main);
}

.nav-item--active {
  background-color: var(--brand-soft);
  color: var(--brand-strong);
  font-weight: 600;
}

.sidebar-footer {
  padding: 1.5rem 1rem;
  border-top: 1px solid var(--border-subtle);
}

.admin-main {
  flex: 1;
  display: flex;
  flex-direction: column;
  overflow: hidden;
}

.admin-header {
  height: 70px;
  background-color: #ffffff;
  border-bottom: 1px solid var(--border-subtle);
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 0 2rem;
}

.page-title {
  margin: 0;
  font-size: 1.1rem;
  font-weight: 600;
  color: var(--text-main);
}

.header-right {
  display: flex;
  align-items: center;
  gap: 1.5rem;
}

.admin-role {
  font-size: 0.85rem;
  color: var(--text-soft);
}

.text-btn {
  background: transparent;
  border: none;
  color: var(--red-500);
  cursor: pointer;
  font-weight: 500;
}

.text-btn:hover {
  text-decoration: underline;
}

.admin-content {
  flex: 1;
  overflow-y: auto;
  padding: 2rem;
}

.global-message {
  margin-top: 1rem;
  border-radius: 8px;
  background: #eff6ff;
  border: 1px solid #bfdbfe;
  color: #1e40af;
  padding: 0.75rem 1rem;
  font-size: 0.9rem;
}

@media (max-width: 768px) {
  .admin-shell {
    flex-direction: column;
    height: auto;
    min-height: 100vh;
  }

  .admin-sidebar {
    width: 100%;
    border-right: none;
    border-bottom: 1px solid var(--border-subtle);
  }

  .sidebar-brand {
    padding: 0.9rem 1rem;
  }

  .sidebar-nav {
    overflow-x: auto;
    -webkit-overflow-scrolling: touch;
    padding: 0.6rem 0.8rem;
    gap: 0.7rem;
  }

  .nav-group-links {
    display: flex;
    gap: 0.4rem;
  }

  .sidebar-nav::-webkit-scrollbar {
    display: none;
  }

  .nav-item {
    white-space: nowrap;
    flex-shrink: 0;
    padding: 0.55rem 0.8rem;
  }

  .sidebar-footer {
    display: none;
  }

  .admin-header {
    height: auto;
    padding: 0.8rem 1rem;
  }

  .admin-content {
    padding: 1rem;
  }
}
</style>
