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
          <p v-if="partnerClock" class="link-clock">
            <Clock :size="12" :stroke-width="1.8" aria-hidden="true" />
            {{ t('cottage.partnerClock', { time: partnerClock }) }}
            <span v-if="partnerResting" class="link-resting">🌙 {{ t('cottage.partnerResting') }}</span>
          </p>
        </div>
        <router-link to="/cottage/chat" class="link-chat-btn">
          {{ t('cottage.chatLink') }}
          <span v-if="unread > 0" class="link-unread">{{ unread > 99 ? "99+" : unread }}</span>
        </router-link>
        <button
          class="link-pref-btn"
          type="button"
          :title="t('cottage.timeSettings')"
          :aria-label="t('cottage.timeSettings')"
          @click="togglePrefs"
        >
          <Settings :size="18" :stroke-width="1.8" aria-hidden="true" />
        </button>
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

      <form v-if="prefsOpen" class="link-prefs" @submit.prevent="savePrefs">
        <div class="link-prefs-head">
          <strong>{{ t('cottage.timeSettings') }}</strong>
          <button class="text-action" type="button" @click="prefsOpen = false">{{ t('cottage.cancel') }}</button>
        </div>
        <label class="link-prefs-field">
          <span>{{ t('cottage.timezone') }}</span>
          <span class="link-prefs-inline">
            <input v-model="prefs.timezone" class="input" list="cottage-tz-options" :placeholder="t('cottage.timezonePlaceholder')" />
            <button class="text-action" type="button" @click="useDeviceTimezone">{{ t('cottage.timezoneAuto') }}</button>
          </span>
        </label>
        <datalist id="cottage-tz-options">
          <option v-for="zone in timezoneOptions" :key="zone" :value="zone"></option>
        </datalist>
        <div class="link-prefs-field">
          <span>{{ t('cottage.quietHours') }}</span>
          <span class="link-prefs-inline">
            <input v-model="prefs.quiet_start" class="input" type="time" :aria-label="t('cottage.quietStart')" />
            <span>—</span>
            <input v-model="prefs.quiet_end" class="input" type="time" :aria-label="t('cottage.quietEnd')" />
          </span>
        </div>
        <p class="link-prefs-hint">{{ t('cottage.quietHint') }}</p>
        <button class="btn" type="submit" :disabled="prefsSaving || !prefsReady">
          {{ prefsSaving ? t('cottage.savingPreferences') : t('cottage.savePreferences') }}
        </button>
      </form>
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
import { computed, inject, onBeforeUnmount, onMounted, reactive, ref } from "vue";
import { useRouter } from "vue-router";
import { useI18n } from "vue-i18n";
import {
  BarChart3,
  Bell,
  CalendarDays,
  Clapperboard,
  Clock,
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
  Settings,
  Shield,
  Smile,
  Star,
  Ticket,
  Wallet
} from "@lucide/vue";
import { cottageModules, cottageGroups } from "./modules";
import { fetchChatState, fetchMe, sendPoke, updateMyPreferences } from "../../lib/api";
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
  annual: PieChart,
  meetups: CalendarDays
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
const partnerTimezone = ref("");
const partnerQuietStart = ref("");
const partnerQuietEnd = ref("");
const unread = ref(0);
const pokeBusy = ref(false);
const pokeFlash = ref(null);
const prefsOpen = ref(false);
const prefsSaving = ref(false);
const prefsReady = ref(false);
const nowTs = ref(Date.now());
const prefs = reactive({ timezone: "", quiet_start: "", quiet_end: "" });

const timezoneOptions = [
  "Asia/Shanghai",
  "Asia/Hong_Kong",
  "Asia/Taipei",
  "Asia/Tokyo",
  "Asia/Seoul",
  "Asia/Singapore",
  "Asia/Bangkok",
  "Asia/Kolkata",
  "Asia/Dubai",
  "Europe/London",
  "Europe/Paris",
  "Europe/Berlin",
  "Europe/Moscow",
  "America/New_York",
  "America/Chicago",
  "America/Denver",
  "America/Los_Angeles",
  "America/Vancouver",
  "America/Sao_Paulo",
  "Australia/Sydney",
  "Pacific/Auckland",
  "UTC"
];

let socket = null;
let pokeFlashTimer = null;
let clockTimer = null;
let disposed = false;

function partnerLocalMinutes() {
  if (!partnerTimezone.value) return null;
  try {
    const parts = new Intl.DateTimeFormat("en-US", {
      timeZone: partnerTimezone.value,
      hour: "2-digit",
      minute: "2-digit",
      hourCycle: "h23"
    }).formatToParts(new Date(nowTs.value));
    const hour = Number(parts.find((part) => part.type === "hour")?.value);
    const minute = Number(parts.find((part) => part.type === "minute")?.value);
    if (Number.isNaN(hour) || Number.isNaN(minute)) return null;
    return hour * 60 + minute;
  } catch (_) {
    return null;
  }
}

const partnerClock = computed(() => {
  if (!partnerTimezone.value) return "";
  try {
    return new Intl.DateTimeFormat(undefined, {
      timeZone: partnerTimezone.value,
      hour: "2-digit",
      minute: "2-digit",
      hour12: false
    }).format(new Date(nowTs.value));
  } catch (_) {
    return "";
  }
});

const partnerResting = computed(() => {
  const start = partnerQuietStart.value;
  const end = partnerQuietEnd.value;
  if (!start || !end || start === end) return false;
  const minutes = partnerLocalMinutes();
  if (minutes === null) return false;
  const toMinutes = (value) => {
    const [hour, minute] = value.split(":").map(Number);
    return hour * 60 + minute;
  };
  const startMinutes = toMinutes(start);
  const endMinutes = toMinutes(end);
  if (startMinutes < endMinutes) {
    return minutes >= startMinutes && minutes < endMinutes;
  }
  return minutes >= startMinutes || minutes < endMinutes;
});

async function togglePrefs() {
  if (prefsOpen.value) {
    prefsOpen.value = false;
    return;
  }
  prefsReady.value = false;
  try {
    const me = await fetchMe();
    prefs.timezone = me.timezone || "";
    prefs.quiet_start = me.quiet_hours_start || "";
    prefs.quiet_end = me.quiet_hours_end || "";
    prefsReady.value = true;
  } catch (error) {
    // Never open a saveable empty form: saving it would silently clear the
    // partner's existing quiet-hours window.
    showMessage(parseError(error));
    return;
  }
  prefsOpen.value = true;
}

function useDeviceTimezone() {
  try {
    prefs.timezone = Intl.DateTimeFormat().resolvedOptions().timeZone || "";
  } catch (_) {
    /* ignore */
  }
}

async function savePrefs() {
  const hasStart = !!prefs.quiet_start;
  const hasEnd = !!prefs.quiet_end;
  if (hasStart !== hasEnd) {
    showMessage(t("cottage.quietPairRequired"));
    return;
  }
  prefsSaving.value = true;
  try {
    await updateMyPreferences({
      timezone: prefs.timezone.trim() || null,
      quiet_hours_start: hasStart ? prefs.quiet_start : null,
      quiet_hours_end: hasStart ? prefs.quiet_end : null
    });
    showMessage(t("cottage.savedPreferences"));
    prefsOpen.value = false;
  } catch (error) {
    showMessage(parseError(error));
  } finally {
    prefsSaving.value = false;
  }
}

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
  // Start the clock synchronously so unmount always has a timer to clear,
  // even if the user navigates away while the state request is in flight.
  clockTimer = setInterval(() => {
    nowTs.value = Date.now();
  }, 15000);
  try {
    const state = await fetchChatState();
    if (disposed) return;
    partnerUid.value = state.partner_uid || "";
    partnerName.value = state.partner_nickname || "";
    partnerOnline.value = !!state.partner_online;
    partnerTimezone.value = state.partner_timezone || "";
    partnerQuietStart.value = state.partner_quiet_hours_start || "";
    partnerQuietEnd.value = state.partner_quiet_hours_end || "";
    unread.value = state.unread || 0;
  } catch (_) {
    /* ignore */
  }
  if (disposed) return;
  socket = createCottageSocket({ onEvent: handleEvent });
});

onBeforeUnmount(() => {
  disposed = true;
  if (socket) socket.close();
  if (pokeFlashTimer) clearTimeout(pokeFlashTimer);
  if (clockTimer) clearInterval(clockTimer);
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
.link-clock {
  margin: 0.1rem 0 0;
  display: flex;
  align-items: center;
  gap: 0.3rem;
  font-size: 0.74rem;
  color: var(--text-soft);
  font-variant-numeric: tabular-nums;
}
.link-resting {
  color: var(--brand-strong);
}
.link-pref-btn {
  flex: 0 0 auto;
  width: 40px;
  height: 40px;
  border-radius: var(--radius-control);
  display: inline-flex;
  align-items: center;
  justify-content: center;
  color: var(--text-soft);
  background: var(--surface-subtle);
  border: 1px solid var(--border-subtle);
  cursor: pointer;
}
.link-prefs {
  display: grid;
  gap: 0.6rem;
  padding: 0.75rem;
  border-radius: 12px;
  border: 1px dashed var(--border-subtle);
  background: var(--surface-subtle);
}
.link-prefs-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
}
.link-prefs-field {
  display: grid;
  gap: 0.25rem;
  font-size: 0.8rem;
  color: var(--text-soft);
}
.link-prefs-inline {
  display: flex;
  align-items: center;
  gap: 0.5rem;
}
.link-prefs-hint {
  margin: 0;
  font-size: 0.74rem;
  color: var(--text-soft);
}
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
