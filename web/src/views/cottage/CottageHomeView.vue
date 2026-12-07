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
    <section class="glass-card section-block cottage-today">
      <div class="link-peer">
        <div class="link-avatar" :class="{ online: partnerOnline }">
          {{ initialOf(partnerName) }}
          <span class="link-dot" :class="{ online: partnerOnline }"></span>
        </div>
        <div class="link-meta">
          <p class="link-name">{{ partnerName || t('cottage.noPartner') }}</p>
          <p class="link-status" :class="{ online: partnerOnline }">
            {{ partnerOnline ? t('cottage.onlineStatus') : t('cottage.offlineStatus') }}
          </p>
        </div>
        <router-link to="/cottage/chat" class="link-chat-btn">
          {{ t('cottage.chatLink') }}
          <span v-if="unread > 0" class="link-unread">{{ unread > 99 ? "99+" : unread }}</span>
        </router-link>
        <router-link
          to="/cottage/reminders"
          class="cottage-reminder-btn"
          :title="t('cottage.remindersTitle')"
          :aria-label="t('cottage.remindersTitle')"
        >
          <Bell :size="18" :stroke-width="1.8" aria-hidden="true" />
        </router-link>
      </div>

      <div class="link-pokes">
        <button
          v-for="p in pokes"
          :key="p.kind"
          class="link-poke"
          :disabled="pokeBusy"
          @click="poke(p.kind)"
        >
          <span class="link-poke-emoji">{{ p.emoji }}</span>
          <span class="link-poke-label">{{ p.label }}</span>
        </button>
      </div>
    </section>

    <nav class="cottage-actions" :aria-label="t('cottage.hub')">
      <router-link
        v-for="m in todayActions"
        :key="m.key"
        :to="m.to"
        class="cottage-action glass-card"
      >
        <span class="cottage-action-icon" aria-hidden="true">
          <component :is="moduleIcon(m.key)" :size="20" :stroke-width="1.8" />
        </span>
        <span class="cottage-action-name">{{ t(m.titleKey) }}</span>
        <span v-if="m.key === 'chat' && unread > 0" class="module-badge">{{ unread > 99 ? "99+" : unread }}</span>
      </router-link>
    </nav>

    <section
      v-for="g in groupedModules"
      :key="g.key"
      class="cottage-module-group"
    >
      <h3 class="cottage-group-title">{{ t(g.titleKey) }}</h3>
      <div class="glass-card cottage-list">
        <router-link
          v-for="m in g.items"
          :key="m.key"
          :to="m.to"
          class="cottage-row"
        >
          <span class="cottage-row-icon" aria-hidden="true">
            <component :is="moduleIcon(m.key)" :size="18" :stroke-width="1.8" />
          </span>
          <span class="cottage-row-copy">
            <span class="cottage-row-name">
              {{ t(m.titleKey) }}
              <span v-if="m.key === 'chat' && unread > 0" class="module-badge">{{ unread > 99 ? "99+" : unread }}</span>
            </span>
            <span class="cottage-row-desc">{{ t(m.descKey) }}</span>
          </span>
        </router-link>
      </div>
    </section>

    <section class="cottage-module-group">
      <div class="glass-card cottage-list">
        <router-link to="/cottage/security" class="cottage-row">
          <span class="cottage-row-icon" aria-hidden="true">
            <Shield :size="18" :stroke-width="1.8" />
          </span>
          <span class="cottage-row-copy">
            <span class="cottage-row-name">{{ t('securityCenter.title') }}</span>
            <span class="cottage-row-desc">{{ t('securityCenter.subtitle') }}</span>
          </span>
        </router-link>
      </div>
    </section>

    <!-- 戳一戳飞入动画 -->
    <transition name="poke-pop">
      <div v-if="pokeFlash" class="poke-flash">
        <div class="poke-flash-emoji">{{ pokeFlash.emoji }}</div>
        <div class="poke-flash-text">{{ pokeFlash.text }}</div>
      </div>
    </transition>
  </div>
</template>

<script setup>
import { computed, inject, onBeforeUnmount, onMounted, ref } from "vue";
import { useRouter } from "vue-router";
import { useI18n } from "vue-i18n";
import {
  BarChart3,
  Bell,
  CalendarDays,
  Clapperboard,
  Flower2,
  Gamepad2,
  Headphones,
  History,
  ListTodo,
  Lock,
  Map,
  MapPin,
  MessageCircle,
  MessageCircleQuestion,
  PieChart,
  Shield,
  Smile,
  Star,
  Ticket,
  Wallet
} from "@lucide/vue";
import { cottageModules, cottageGroups } from "./modules";
import { fetchChatState, sendPoke } from "../../lib/api";
import { createCottageSocket } from "../../lib/cottageChatWs";
import { parseError } from "../../utils/helpers";

const { t } = useI18n();
const showMessage = inject("showMessage", () => {});

const TODAY_KEYS = ["chat", "check-in", "mood", "listen"];

const MODULE_ICONS = {
  chat: MessageCircle,
  mood: Smile,
  questions: MessageCircleQuestion,
  "check-in": MapPin,
  plans: ListTodo,
  wishlist: Star,
  listen: Headphones,
  watch: Clapperboard,
  games: Gamepad2,
  reports: BarChart3,
  calendar: CalendarDays,
  ledger: Wallet,
  footprints: Map,
  period: Flower2,
  vault: Lock,
  coupons: Ticket,
  memories: History,
  annual: PieChart
};

function moduleIcon(key) {
  return MODULE_ICONS[key] || MessageCircle;
}

const todayActions = computed(() =>
  TODAY_KEYS.map((key) => cottageModules.find((m) => m.key === key)).filter(Boolean)
);

const groupedModules = computed(() =>
  cottageGroups
    .map((g) => {
      const items = cottageModules.filter(
        (m) => m.group === g.key && m.key !== "reminders" && !TODAY_KEYS.includes(m.key)
      );
      if (g.key === "our-records") {
        items.unshift(
          {
            key: "memories",
            titleKey: "cottageMemories.title",
            descKey: "cottageMemories.subtitle",
            to: "/cottage/memories"
          },
          {
            key: "annual",
            titleKey: "cottageAnnualReport.title",
            descKey: "cottageAnnualReport.subtitle",
            to: "/cottage/reports/annual"
          }
        );
      }
      return { ...g, items };
    })
    .filter((g) => g.items.length > 0)
);

const pokes = computed(() => [
  { kind: "miss", emoji: "💗", label: t("cottage.pokeMiss") },
  { kind: "hug", emoji: "🤗", label: t("cottage.pokeHug") },
  { kind: "poke", emoji: "👉", label: t("cottage.pokePoke") },
]);
const POKE_EMOJI = { miss: "💗", hug: "🤗", poke: "👉", kiss: "😘" };

const partnerUid = ref("");
const partnerName = ref("");
const partnerOnline = ref(false);
const unread = ref(0);
const pokeBusy = ref(false);
const pokeFlash = ref(null);

let socket = null;
let pokeFlashTimer = null;

function initialOf(name) {
  const s = String(name || "").trim();
  return s ? s.slice(0, 1).toUpperCase() : "Ta";
}

function flashPoke(text, emoji) {
  pokeFlash.value = { text, emoji: emoji || "💕" };
  if (pokeFlashTimer) clearTimeout(pokeFlashTimer);
  pokeFlashTimer = setTimeout(() => {
    pokeFlash.value = null;
  }, 2200);
}

async function poke(kind) {
  if (pokeBusy.value) return;
  pokeBusy.value = true;
  try {
    await sendPoke(kind);
    const found = pokes.value.find((p) => p.kind === kind);
    showMessage(t("cottage.pokeSent", { name: partnerName.value || "Ta", action: found ? found.label : t("cottage.pokeGreet") }));
  } catch (error) {
    showMessage(parseError(error));
  } finally {
    setTimeout(() => {
      pokeBusy.value = false;
    }, 600);
  }
}

function handleEvent(e) {
  if (!e || typeof e !== "object") return;
  if (e.type === "PRESENCE") {
    if (e.payload && e.payload.uid === partnerUid.value) {
      partnerOnline.value = !!e.payload.online;
    }
  } else if (e.type === "PRESENCE_SNAPSHOT") {
    const online = (e.payload && e.payload.online) || [];
    if (partnerUid.value) partnerOnline.value = online.includes(partnerUid.value);
  } else if (e.type === "POKE") {
    const p = e.payload || {};
    flashPoke(t("cottage.pokeReceived", { name: p.from_nickname || "Ta" }), POKE_EMOJI[p.kind]);
  } else if (e.type === "CHAT_MESSAGE") {
    if (e.payload && e.payload.sender_uid && e.payload.sender_uid === partnerUid.value) {
      unread.value += 1;
    }
  }
}

// Dev-only sanity check (V3): every cottageModules.to must point to a
// registered route whose meta.requiresPartner === true.
if (import.meta.env.DEV) {
  const router = useRouter();
  const registered = router.getRoutes();
  for (const m of cottageModules) {
    const hit = registered.find((r) => r.path === m.to);
    if (!hit || hit.meta?.requiresPartner !== true) {
      throw new Error(`[cottage-shell] Module "${m.key}" has an invalid partner route: "${m.to}".`);
    }
  }
}

onMounted(async () => {
  try {
    const state = await fetchChatState();
    partnerUid.value = state.partner_uid || "";
    partnerName.value = state.partner_nickname || "";
    partnerOnline.value = !!state.partner_online;
    unread.value = state.unread || 0;
  } catch (_) {
    /* ignore */
  }
  socket = createCottageSocket({ onEvent: handleEvent });
});

onBeforeUnmount(() => {
  if (socket) socket.close();
  if (pokeFlashTimer) clearTimeout(pokeFlashTimer);
});
</script>

<style scoped>
.cottage-today {
  display: grid;
  gap: 0.9rem;
}

.cottage-reminder-btn {
  flex: 0 0 auto;
  width: 40px;
  height: 40px;
  border-radius: var(--radius-control);
  display: inline-flex;
  align-items: center;
  justify-content: center;
  text-decoration: none;
  color: var(--brand-strong);
  background: var(--brand-soft);
  border: 1px solid rgb(var(--brand-rgb) / 0.35);
}

/* 改版前这里靠位移+投影做反馈，换成令牌后至少保留一次可感知的悬停变化。 */
.cottage-reminder-btn:hover {
  background: rgb(var(--brand-rgb) / 0.14);
}

.link-peer {
  display: flex;
  align-items: center;
  gap: 0.75rem;
}
.link-avatar {
  position: relative;
  width: 48px;
  height: 48px;
  border-radius: 50%;
  display: flex;
  align-items: center;
  justify-content: center;
  font-weight: 700;
  color: var(--text-main);
  background: var(--surface-subtle);
  flex: 0 0 auto;
}
.link-avatar.online {
  color: #fff;
  background: var(--brand);
}
.link-dot {
  position: absolute;
  right: 0;
  bottom: 0;
  width: 13px;
  height: 13px;
  border-radius: 50%;
  border: 2px solid #fff;
  background: var(--border-strong);
}
.link-dot.online { background: var(--mint); }
.link-meta { flex: 1; min-width: 0; }
.link-name {
  margin: 0;
  font-size: 1.02rem;
  font-weight: 700;
  color: var(--text-main);
}
.link-status {
  margin: 0;
  font-size: 0.78rem;
  color: var(--text-soft);
}
.link-status.online { color: var(--mint-deep); }
.link-chat-btn {
  position: relative;
  flex: 0 0 auto;
  display: inline-flex;
  align-items: center;
  gap: 0.3rem;
  padding: 0.45rem 1rem;
  border-radius: 999px;
  background: var(--brand-strong);
  color: #fff;
  font-size: 0.84rem;
  font-weight: 600;
  text-decoration: none;
}
.link-unread {
  min-width: 18px;
  height: 18px;
  padding: 0 5px;
  border-radius: 999px;
  background: #fff;
  color: var(--brand-strong);
  font-size: 0.68rem;
  font-weight: 700;
  display: inline-flex;
  align-items: center;
  justify-content: center;
}
.link-pokes {
  display: grid;
  grid-template-columns: repeat(3, 1fr);
  gap: 0.5rem;
}
.link-poke {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 0.4rem;
  padding: 0.5rem 0.4rem;
  border-radius: 14px;
  border: 1px solid var(--border-subtle);
  background: var(--surface-subtle);
  cursor: pointer;
}
.link-poke:disabled { opacity: 0.55; cursor: not-allowed; }
.link-poke-emoji { font-size: 1.15rem; line-height: 1; }
.link-poke-label { font-size: 0.8rem; color: var(--text-main); }

.cottage-actions {
  display: grid;
  grid-template-columns: repeat(4, minmax(0, 1fr));
  gap: 0.75rem;
}
.cottage-action {
  display: flex;
  align-items: center;
  gap: 0.65rem;
  min-height: 64px;
  padding: 0.75rem 0.9rem;
  border-radius: var(--radius-card);
  text-decoration: none;
  color: var(--text-main);
}
.cottage-action-icon {
  width: 36px;
  height: 36px;
  flex: 0 0 auto;
  display: grid;
  place-items: center;
  border-radius: 10px;
  color: var(--brand-strong);
  background: var(--brand-soft);
}
.cottage-action-name {
  font-size: 0.92rem;
  font-weight: 700;
}

.cottage-module-group {
  display: grid;
  gap: 0.55rem;
}
.cottage-group-title {
  margin: 0;
  font-size: 0.84rem;
  font-weight: 700;
  color: var(--text-soft);
  padding-left: 0.15rem;
}
.cottage-list {
  display: grid;
  padding: 0.2rem 0;
}
.cottage-row {
  display: flex;
  align-items: center;
  gap: 0.75rem;
  padding: 0.72rem 0.95rem;
  text-decoration: none;
  color: var(--text-main);
  border-top: 1px solid var(--border-subtle);
}
.cottage-row:first-child { border-top: 0; }
.cottage-row:hover { background: var(--surface-subtle); }
.cottage-row-icon {
  width: 32px;
  height: 32px;
  flex: 0 0 auto;
  display: grid;
  place-items: center;
  border-radius: 8px;
  color: var(--mint-deep);
  background: var(--mint-soft);
}
.cottage-row-copy {
  min-width: 0;
  display: grid;
  gap: 0.15rem;
}
.cottage-row-name {
  display: flex;
  align-items: center;
  gap: 0.4rem;
  font-size: 0.92rem;
  font-weight: 700;
}
.cottage-row-desc {
  font-size: 0.8rem;
  color: var(--text-soft);
  line-height: 1.45;
}
.module-badge {
  min-width: 18px;
  height: 18px;
  padding: 0 5px;
  border-radius: 999px;
  background: var(--brand);
  color: #fff;
  font-size: 0.66rem;
  font-weight: 700;
  display: inline-flex;
  align-items: center;
  justify-content: center;
}

.poke-flash {
  position: fixed;
  inset: 0;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  pointer-events: none;
  z-index: 60;
}
.poke-flash-emoji {
  font-size: 5rem;
  animation: poke-bounce 0.6s ease;
}
.poke-flash-text {
  margin-top: 0.5rem;
  background: var(--brand-strong);
  color: #fff;
  padding: 0.4rem 1rem;
  border-radius: 999px;
  font-size: 0.9rem;
}
@keyframes poke-bounce {
  0% { transform: scale(0.3); opacity: 0; }
  50% { transform: scale(1.25); opacity: 1; }
  100% { transform: scale(1); }
}
.poke-pop-enter-active { transition: opacity 0.2s ease; }
.poke-pop-leave-active { transition: opacity 0.5s ease; }
.poke-pop-enter-from, .poke-pop-leave-to { opacity: 0; }

@media (max-width: 768px) {
  .cottage-actions { grid-template-columns: repeat(2, minmax(0, 1fr)); }
  .link-chat-btn { padding: 0.4rem 0.75rem; }
}
</style>
