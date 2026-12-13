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
  <div class="content-section cottage-meetups">
    <header class="meetups-header">
      <div>
        <h2>{{ t('cottageMeetups.title') }}</h2>
        <p>{{ t('cottageMeetups.subtitle') }}</p>
      </div>
      <router-link to="/cottage" class="meetups-back">{{ t('cottageMeetups.back') }}</router-link>
    </header>

    <section v-if="upcomingNext" class="glass-card section-block meetup-hero">
      <p class="meetup-hero-label">{{ t('cottageMeetups.heroLabel') }}</p>
      <div class="meetup-countdown" aria-live="polite">
        <strong>{{ countdown.days }}</strong><span>{{ t('cottageMeetups.days') }}</span>
        <em>{{ countdown.clock }}</em>
      </div>
      <h3 class="meetup-hero-title">{{ upcomingNext.title }}</h3>
      <p class="meetup-hero-meta">
        <span v-if="upcomingNext.location">📍 {{ upcomingNext.location }}</span>
        <span>{{ formatDateTime(upcomingNext.meet_at) }}</span>
      </p>
    </section>

    <section v-else class="glass-card section-block meetup-hero is-empty">
      <p class="meetup-hero-label">{{ t('cottageMeetups.heroLabel') }}</p>
      <h3 class="meetup-hero-title">{{ t('cottageMeetups.noUpcomingTitle') }}</h3>
      <p class="meetup-hero-meta">{{ t('cottageMeetups.noUpcomingDesc') }}</p>
    </section>

    <section class="glass-card section-block">
      <button class="btn meetup-toggle" type="button" @click="toggleForm">
        {{ formOpen ? t('cottageMeetups.cancel') : t('cottageMeetups.formToggle') }}
      </button>

      <form v-if="formOpen" class="meetup-form" @submit.prevent="submitForm">
        <input
          v-model="form.title"
          class="input"
          maxlength="160"
          :placeholder="t('cottageMeetups.titlePlaceholder')"
          required
        />
        <input
          v-model="form.location"
          class="input"
          maxlength="200"
          :placeholder="t('cottageMeetups.locationPlaceholder')"
        />
        <div class="meetup-form-row">
          <label class="meetup-field">
            <span>{{ t('cottageMeetups.meetAt') }}</span>
            <input v-model="form.meet_at" type="datetime-local" class="input" required />
          </label>
          <label class="meetup-field">
            <span>{{ t('cottageMeetups.endAt') }}</span>
            <input v-model="form.end_at" type="datetime-local" class="input" />
          </label>
        </div>
        <textarea
          v-model="form.note"
          class="input"
          maxlength="2000"
          :placeholder="t('cottageMeetups.notePlaceholder')"
        ></textarea>

        <div class="meetup-segments">
          <div class="meetup-section-head">
            <h4>{{ t('cottageMeetups.segments') }}</h4>
            <button class="text-action" type="button" @click="addSegment">
              {{ t('cottageMeetups.addSegment') }}
            </button>
          </div>
          <p v-if="!form.segments.length" class="empty-text">{{ t('cottageMeetups.segmentsEmpty') }}</p>
          <div v-for="(seg, index) in form.segments" :key="index" class="meetup-segment-edit">
            <div class="meetup-form-row">
              <label class="meetup-field">
                <span>{{ t('cottageMeetups.mode') }}</span>
                <select v-model="seg.mode" class="input">
                  <option v-for="mode in segmentModes" :key="mode" :value="mode">
                    {{ t(`cottageMeetups.mode-${mode}`) }}
                  </option>
                </select>
              </label>
              <label class="meetup-field">
                <span>{{ t('cottageMeetups.segmentCode') }}</span>
                <input v-model="seg.code" class="input" maxlength="32" :placeholder="t('cottageMeetups.segmentCodePlaceholder')" />
              </label>
            </div>
            <div class="meetup-form-row">
              <label class="meetup-field">
                <span>{{ t('cottageMeetups.fromCity') }}</span>
                <input v-model="seg.from_city" class="input" maxlength="64" />
              </label>
              <label class="meetup-field">
                <span>{{ t('cottageMeetups.toCity') }}</span>
                <input v-model="seg.to_city" class="input" maxlength="64" />
              </label>
            </div>
            <div class="meetup-form-row">
              <label class="meetup-field">
                <span>{{ t('cottageMeetups.departAt') }}</span>
                <input v-model="seg.depart_at" type="datetime-local" class="input" />
              </label>
              <label class="meetup-field">
                <span>{{ t('cottageMeetups.arriveAt') }}</span>
                <input v-model="seg.arrive_at" type="datetime-local" class="input" />
              </label>
            </div>
            <div class="meetup-segment-foot">
              <input v-model="seg.note" class="input" maxlength="200" :placeholder="t('cottageMeetups.segmentNote')" />
              <button class="text-action danger" type="button" @click="removeSegment(index)">
                {{ t('cottageMeetups.delete') }}
              </button>
            </div>
          </div>
        </div>

        <div class="meetup-wishes">
          <div class="meetup-section-head">
            <h4>{{ t('cottageMeetups.wishlist') }}</h4>
            <router-link to="/cottage/wishlist" class="text-action">{{ t('cottageMeetups.wishlistLink') }}</router-link>
          </div>
          <p class="meetup-hint">{{ t('cottageMeetups.wishlistHint') }}</p>
          <p v-if="!selectableWishes.length" class="empty-text">{{ t('cottageMeetups.wishlistEmpty') }}</p>
          <label v-for="wish in selectableWishes" :key="wish.wid" class="meetup-wish-option">
            <input v-model="form.linked_wish_ids" type="checkbox" :value="wish.wid" />
            <span>{{ wish.title }}</span>
          </label>
        </div>

        <div class="meetup-form-actions">
          <button class="btn" type="submit" :disabled="busy || !form.title.trim() || !form.meet_at">
            {{ busy ? t('cottageMeetups.saving') : t('cottageMeetups.save') }}
          </button>
          <button class="text-action" type="button" @click="resetForm">{{ t('cottageMeetups.cancel') }}</button>
        </div>
      </form>
    </section>

    <section class="meetup-list">
      <p v-if="loading" class="empty-text">{{ t('cottageMeetups.loading') }}</p>
      <p v-else-if="!items.length" class="empty-text">{{ t('cottageMeetups.empty') }}</p>

      <article
        v-for="item in orderedItems"
        :key="item.rid"
        class="glass-card meetup-card"
        :class="{ past: isPast(item) }"
      >
        <div class="meetup-card-head">
          <div>
            <h3>
              {{ item.title }}
              <span v-if="!isPast(item)" class="meetup-pill">{{ t('cottageMeetups.upcoming') }}</span>
              <span v-else class="meetup-pill past">{{ t('cottageMeetups.past') }}</span>
            </h3>
            <p class="meetup-card-meta">
              <span v-if="item.location">📍 {{ item.location }}</span>
              <span>{{ formatDateTime(item.meet_at) }}</span>
              <span>{{ t('cottageMeetups.createdBy', { name: item.creator_nickname }) }}</span>
            </p>
          </div>
          <div class="meetup-card-actions">
            <button class="btn-small" type="button" :disabled="busy" @click="startEdit(item)">
              {{ t('cottageMeetups.edit') }}
            </button>
            <button class="text-action danger" type="button" @click="remove(item)">
              {{ t('cottageMeetups.delete') }}
            </button>
          </div>
        </div>

        <p v-if="item.note" class="meetup-note">{{ item.note }}</p>

        <div v-if="item.segments.length" class="meetup-itinerary">
          <div v-for="(seg, index) in item.segments" :key="index" class="meetup-leg">
            <span class="meetup-leg-mode">{{ t(`cottageMeetups.mode-${seg.mode}`) }}</span>
            <span class="meetup-leg-code">{{ seg.code || "—" }}</span>
            <span class="meetup-leg-route">
              {{ seg.from_city || "?" }} → {{ seg.to_city || "?" }}
            </span>
            <span class="meetup-leg-time">
              {{ seg.depart_at ? formatShortTime(seg.depart_at) : "—" }}
              <template v-if="seg.arrive_at"> → {{ formatShortTime(seg.arrive_at) }}</template>
            </span>
            <button
              v-if="seg.arrive_at"
              class="text-action meetup-leg-reminder"
              type="button"
              :disabled="reminderBusy.has(segmentKey(item, index))"
              @click="createPickupReminder(item, seg, index)"
            >
              {{ t('cottageMeetups.pickupReminder') }}
            </button>
          </div>
        </div>
        <p v-else class="meetup-hint">{{ t('cottageMeetups.segmentsEmpty') }}</p>

        <div v-if="item.linked_wish_ids.length" class="meetup-wish-tags">
          <span
            v-for="wid in item.linked_wish_ids"
            :key="wid"
            class="meetup-wish-tag"
            :class="{ done: wishById[wid]?.status === 'completed' }"
          >
            {{ wishById[wid] ? wishById[wid].title : wid }}
            <template v-if="wishById[wid]?.status === 'completed'">✓</template>
          </span>
        </div>
      </article>
    </section>
  </div>
</template>

<script setup>
import { computed, inject, onBeforeUnmount, onMounted, reactive, ref } from "vue";
import { useI18n } from "vue-i18n";
import {
  createCottageReminder,
  createMeetup,
  deleteMeetup,
  fetchMeetups,
  fetchWishes,
  updateMeetup,
} from "../../../lib/api";
import { choiceDialog } from "../../../lib/dialog";
import { CONFLICT_OUTCOME, decideConflictOutcome } from "../../../lib/saveConflict";
import { parseError } from "../../../utils/helpers";

const { t } = useI18n();
const showMessage = inject("showMessage", () => {});

const segmentModes = ["flight", "train", "bus", "car", "other"];

const items = ref([]);
const wishes = ref([]);
const loading = ref(true);
const busy = ref(false);
const formOpen = ref(false);
const editingRid = ref(null);
const editingVersion = ref(null);
const now = ref(Date.now());
const reminderBusy = reactive(new Set());

let timer = null;
let editSession = 0;

const form = reactive({
  title: "",
  location: "",
  meet_at: "",
  end_at: "",
  note: "",
  segments: [],
  linked_wish_ids: [],
});

// Completed wishes stay visible when they are already linked to this meetup
// so the user can unlink them; other completed wishes cannot be newly added.
const selectableWishes = computed(() =>
  wishes.value.filter(
    (wish) => wish.status !== "completed" || form.linked_wish_ids.includes(wish.wid)
  )
);
const wishById = computed(() => {
  const map = {};
  for (const wish of wishes.value) map[wish.wid] = wish;
  return map;
});

function meetupTime(item) {
  const time = new Date(item.meet_at).getTime();
  return Number.isNaN(time) ? 0 : time;
}

function isPast(item) {
  return meetupTime(item) < now.value;
}

const upcomingNext = computed(() => {
  const upcoming = items.value
    .filter((item) => !isPast(item))
    .slice()
    .sort((a, b) => meetupTime(a) - meetupTime(b));
  return upcoming[0] || null;
});

const orderedItems = computed(() => {
  const upcoming = items.value
    .filter((item) => !isPast(item))
    .slice()
    .sort((a, b) => meetupTime(a) - meetupTime(b));
  const past = items.value
    .filter((item) => isPast(item))
    .slice()
    .sort((a, b) => meetupTime(b) - meetupTime(a));
  return [...upcoming, ...past];
});

const countdown = computed(() => {
  const target = upcomingNext.value ? meetupTime(upcomingNext.value) : 0;
  const diff = Math.max(0, target - now.value);
  const days = Math.floor(diff / 86400000);
  const hours = Math.floor((diff % 86400000) / 3600000);
  const minutes = Math.floor((diff % 3600000) / 60000);
  const seconds = Math.floor((diff % 60000) / 1000);
  const pad = (value) => String(value).padStart(2, "0");
  return { days, clock: `${pad(hours)}:${pad(minutes)}:${pad(seconds)}` };
});

function toLocalInput(iso) {
  if (!iso) return "";
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return "";
  const pad = (value) => String(value).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

function toIso(value) {
  if (!value) return null;
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? null : date.toISOString();
}

function formatDateTime(raw) {
  const date = new Date(raw);
  if (Number.isNaN(date.getTime())) return String(raw || "");
  return date.toLocaleString(undefined, {
    year: "numeric",
    month: "long",
    day: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  });
}

function formatShortTime(raw) {
  const date = new Date(raw);
  if (Number.isNaN(date.getTime())) return String(raw || "");
  return date.toLocaleString(undefined, { month: "numeric", day: "numeric", hour: "2-digit", minute: "2-digit" });
}

function emptySegment() {
  return { mode: "train", code: "", from_city: "", to_city: "", depart_at: "", arrive_at: "", note: "" };
}

function resetForm() {
  editSession += 1;
  editingRid.value = null;
  editingVersion.value = null;
  form.title = "";
  form.location = "";
  form.meet_at = "";
  form.end_at = "";
  form.note = "";
  form.segments = [];
  form.linked_wish_ids = [];
  formOpen.value = false;
}

function toggleForm() {
  if (formOpen.value) {
    resetForm();
    return;
  }
  formOpen.value = true;
}

function addSegment() {
  form.segments.push(emptySegment());
}

function removeSegment(index) {
  form.segments.splice(index, 1);
}

function buildPayload() {
  const payload = {
    title: form.title.trim(),
    location: form.location.trim() || null,
    meet_at: toIso(form.meet_at),
    end_at: toIso(form.end_at),
    note: form.note.trim() || null,
    segments: form.segments.map((seg) => ({
      mode: seg.mode,
      code: seg.code.trim() || null,
      from_city: seg.from_city.trim() || null,
      to_city: seg.to_city.trim() || null,
      depart_at: toIso(seg.depart_at),
      arrive_at: toIso(seg.arrive_at),
      note: seg.note.trim() || null,
    })),
    linked_wish_ids: form.linked_wish_ids,
  };
  if (editingRid.value && editingVersion.value != null) {
    payload.version = editingVersion.value;
  }
  return payload;
}

async function load() {
  loading.value = true;
  try {
    const [meetupData, wishData] = await Promise.all([fetchMeetups(), fetchWishes()]);
    items.value = meetupData.items || [];
    wishes.value = wishData.items || [];
    return true;
  } catch (error) {
    showMessage(parseError(error));
    return false;
  } finally {
    loading.value = false;
  }
}

async function submitForm() {
  if (busy.value || !form.title.trim() || !form.meet_at) return;
  busy.value = true;
  const session = editSession;
  let recovery = null;
  try {
    const payload = buildPayload();
    if (editingRid.value) {
      await updateMeetup(editingRid.value, payload);
    } else {
      await createMeetup(payload);
    }
    // Only clear the form that belongs to this submission; anything opened or
    // edited while the request was in flight must survive.
    if (editSession === session) {
      resetForm();
    }
    await load();
    showMessage(t("cottageMeetups.createdToast"));
  } catch (error) {
    showMessage(parseError(error));
    if (error?.response?.status === 409) {
      recovery = await resolveSaveConflict(session);
    }
  } finally {
    busy.value = false;
  }

  // The retry has to happen after `busy` is released: submitForm guards on it,
  // and a silent no-op would look exactly like a saved draft.
  if (!recovery) return;
  if (recovery.kind === "overwrite") {
    await submitForm();
    return;
  }
  if (recovery.kind === "reload") {
    startEdit(recovery.item);
  }
}

/**
 * Ask the user what to do after the partner saved the same meetup first.
 *
 * The draft is never dropped and the version token is never bumped on its own:
 * resubmitting the full form against a fresh version would silently overwrite
 * whatever the partner just changed. `decideConflictOutcome` is the shared
 * 409 helper (same one the article editor uses) and it also refuses to hand
 * back a version when the editing identity went stale while the dialog was open.
 */
async function resolveSaveConflict(session) {
  const rid = editingRid.value;
  // A failed refresh leaves `items` holding the pre-conflict cache, so neither
  // the version token nor the record we would load into the form is trustworthy.
  // Keep the draft untouched and let the next save report the real reason.
  if (!(await load())) {
    return null;
  }
  const latest = items.value.find((item) => item.rid === rid) || null;
  if (!latest) {
    // Deleted while the form was open. Keep the draft and the edit target: the
    // next save reports the real reason instead of quietly creating a twin.
    showMessage(t("cottageMeetups.conflictGone"));
    return null;
  }
  const choice = await choiceDialog(
    t("cottageMeetups.conflictBody", { title: latest.title }),
    [
      { label: t("cottageMeetups.conflictReload"), value: "reload" },
      { label: t("cottageMeetups.conflictOverwrite"), value: "overwrite", danger: true },
    ],
    {
      title: t("cottageMeetups.conflictTitle"),
      cancelText: t("cottageMeetups.conflictKeep"),
    }
  );
  const outcome = decideConflictOutcome({
    choice,
    stillCurrent: editSession === session && editingRid.value === rid,
    currentVersion: latest.version,
  });
  if (outcome.kind === CONFLICT_OUTCOME.STALE) {
    showMessage(t("cottageMeetups.conflictStale"));
    return null;
  }
  if (outcome.kind === CONFLICT_OUTCOME.OVERWRITE) {
    if (outcome.version != null) {
      editingVersion.value = outcome.version;
    }
    return { kind: "overwrite" };
  }
  if (outcome.kind === CONFLICT_OUTCOME.RELOAD) {
    return { kind: "reload", item: latest };
  }
  return null;
}

function startEdit(item) {
  if (busy.value) return;
  editSession += 1;
  editingRid.value = item.rid;
  editingVersion.value = item.version ?? null;
  form.title = item.title;
  form.location = item.location || "";
  form.meet_at = toLocalInput(item.meet_at);
  form.end_at = toLocalInput(item.end_at);
  form.note = item.note || "";
  form.segments = item.segments.map((seg) => ({
    mode: seg.mode,
    code: seg.code || "",
    from_city: seg.from_city || "",
    to_city: seg.to_city || "",
    depart_at: toLocalInput(seg.depart_at),
    arrive_at: toLocalInput(seg.arrive_at),
    note: seg.note || "",
  }));
  form.linked_wish_ids = [...item.linked_wish_ids];
  formOpen.value = true;
  window.scrollTo({ top: 0, behavior: "smooth" });
}

async function remove(item) {
  if (!window.confirm(t("cottageMeetups.confirmDelete", { title: item.title }))) return;
  try {
    await deleteMeetup(item.rid);
    if (editingRid.value === item.rid) resetForm();
    await load();
    showMessage(t("cottageMeetups.deletedToast"));
  } catch (error) {
    showMessage(parseError(error));
  }
}

function segmentKey(item, index) {
  return `${item.rid}:${index}`;
}

async function createPickupReminder(item, segment, index) {
  const key = segmentKey(item, index);
  if (reminderBusy.has(key)) return;
  const arrive = new Date(segment.arrive_at);
  if (Number.isNaN(arrive.getTime())) return;
  reminderBusy.add(key);
  const remindAt = new Date(arrive.getTime() - 3600000);
  try {
    // The reminder API caps titles at 160 chars; a max-length meetup title
    // without a flight code would otherwise make this 422.
    const title = t("cottageMeetups.pickupReminderTitle", {
      code: segment.code || segment.to_city || item.title,
    }).slice(0, 160);
    await createCottageReminder({
      title,
      note: t("cottageMeetups.pickupReminderNote", { title: item.title }),
      remind_at: remindAt.toISOString(),
      audience: "both",
    });
    showMessage(t("cottageMeetups.pickupReminderCreated"));
  } catch (error) {
    showMessage(parseError(error));
  } finally {
    reminderBusy.delete(key);
  }
}

onMounted(() => {
  load();
  timer = setInterval(() => {
    now.value = Date.now();
  }, 1000);
});

onBeforeUnmount(() => {
  if (timer) clearInterval(timer);
});
</script>

<style scoped>
.meetups-header {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 1rem;
}
.meetups-header h2 {
  margin: 0 0 0.25rem;
}
.meetups-header p {
  margin: 0;
  color: var(--text-soft);
  font-size: 0.86rem;
}
.meetups-back {
  flex: 0 0 auto;
  font-size: 0.84rem;
  color: var(--brand-strong);
  text-decoration: none;
}

.meetup-hero {
  text-align: center;
  display: grid;
  gap: 0.4rem;
  justify-items: center;
}
.meetup-hero-label {
  margin: 0;
  font-size: 0.84rem;
  color: var(--text-soft);
}
.meetup-countdown {
  display: flex;
  align-items: baseline;
  justify-content: center;
  gap: 0.5rem;
  color: var(--brand-strong);
}
.meetup-countdown strong {
  font-size: 2.6rem;
  line-height: 1;
}
.meetup-countdown span {
  font-size: 0.9rem;
  color: var(--text-soft);
}
.meetup-countdown em {
  font-style: normal;
  font-variant-numeric: tabular-nums;
  font-size: 1.15rem;
  font-weight: 600;
}
.meetup-hero-title {
  margin: 0;
  font-size: 1.15rem;
}
.meetup-hero-meta {
  margin: 0;
  display: flex;
  flex-wrap: wrap;
  justify-content: center;
  gap: 0.75rem;
  font-size: 0.84rem;
  color: var(--text-soft);
}
.meetup-hero.is-empty {
  opacity: 0.92;
}

.meetup-toggle {
  width: 100%;
}
.meetup-form {
  display: grid;
  gap: 0.75rem;
  margin-top: 0.85rem;
}
.meetup-form-row {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 0.6rem;
}
.meetup-field {
  display: grid;
  gap: 0.25rem;
  font-size: 0.8rem;
  color: var(--text-soft);
}
.meetup-segments,
.meetup-wishes {
  display: grid;
  gap: 0.5rem;
}
.meetup-section-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
}
.meetup-section-head h4 {
  margin: 0;
  font-size: 0.9rem;
}
.meetup-segment-edit {
  display: grid;
  gap: 0.45rem;
  padding: 0.6rem;
  border: 1px dashed var(--border-subtle);
  border-radius: 12px;
  background: var(--surface-subtle);
}
.meetup-segment-foot {
  display: flex;
  align-items: center;
  gap: 0.5rem;
}
.meetup-hint {
  margin: 0;
  font-size: 0.8rem;
  color: var(--text-soft);
}
.meetup-wish-option {
  display: flex;
  align-items: center;
  gap: 0.5rem;
  font-size: 0.86rem;
}
.meetup-form-actions {
  display: flex;
  align-items: center;
  gap: 0.75rem;
}

.meetup-list {
  display: grid;
  gap: 0.75rem;
}
.meetup-card {
  display: grid;
  gap: 0.6rem;
}
.meetup-card.past {
  opacity: 0.75;
}
.meetup-card-head {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 0.75rem;
}
.meetup-card-head h3 {
  margin: 0 0 0.2rem;
  font-size: 1rem;
  display: flex;
  align-items: center;
  gap: 0.4rem;
  flex-wrap: wrap;
}
.meetup-card-meta {
  margin: 0;
  display: flex;
  flex-wrap: wrap;
  gap: 0.6rem;
  font-size: 0.78rem;
  color: var(--text-soft);
}
.meetup-card-actions {
  display: flex;
  align-items: center;
  gap: 0.5rem;
  flex: 0 0 auto;
}
.meetup-pill {
  font-size: 0.68rem;
  font-weight: 700;
  padding: 0.1rem 0.5rem;
  border-radius: 999px;
  background: var(--mint-soft);
  color: var(--mint);
}
.meetup-pill.past {
  background: var(--surface-subtle);
  color: var(--text-soft);
}
.meetup-note {
  margin: 0;
  font-size: 0.86rem;
  color: var(--text-main);
  white-space: pre-wrap;
}
.meetup-itinerary {
  display: grid;
  gap: 0.4rem;
}
.meetup-leg {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 0.55rem;
  padding: 0.5rem 0.65rem;
  border-radius: 10px;
  background: var(--surface-subtle);
  font-size: 0.82rem;
}
.meetup-leg-mode {
  font-weight: 700;
  color: var(--brand-strong);
}
.meetup-leg-code {
  font-variant-numeric: tabular-nums;
  font-weight: 600;
}
.meetup-leg-route {
  color: var(--text-main);
}
.meetup-leg-time {
  color: var(--text-soft);
  font-variant-numeric: tabular-nums;
}
.meetup-leg-reminder {
  margin-left: auto;
}
.meetup-wish-tags {
  display: flex;
  flex-wrap: wrap;
  gap: 0.4rem;
}
.meetup-wish-tag {
  font-size: 0.76rem;
  padding: 0.15rem 0.55rem;
  border-radius: 999px;
  border: 1px solid var(--border-subtle);
  color: var(--text-main);
  background: var(--surface-subtle);
}
.meetup-wish-tag.done {
  color: var(--mint);
  text-decoration: line-through;
}

@media (max-width: 768px) {
  .meetup-form-row {
    grid-template-columns: 1fr;
  }
  .meetup-card-head {
    flex-direction: column;
  }
  .meetup-card-actions {
    align-self: flex-end;
  }
}
</style>
