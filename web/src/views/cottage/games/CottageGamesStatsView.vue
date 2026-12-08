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
  <div class="content-section games-stats">
    <article class="glass-card section-block stats-head">
      <div class="head-row">
        <router-link to="/cottage/games" class="back-link">{{ t("cottageGames.common.backToGames") }}</router-link>
        <h2>{{ t("cottageGames.stats.title") }}</h2>
      </div>
      <p class="stats-desc">{{ t("cottageGames.stats.desc") }}</p>
    </article>

    <section v-if="loading" class="glass-card section-block loading">
      {{ t("cottageGames.stats.loading") }}
    </section>

    <template v-else>
      <section v-if="hasAnyMatch" class="glass-card section-block summary">
        <div class="stats-summary-grid">
          <div class="summary-card me">
            <p class="summary-label">{{ myName }}</p>
            <p class="summary-value">{{ myTotalWins }}<span class="unit"> {{ t("cottageGames.stats.winUnit") }}</span></p>
            <p class="summary-sub">{{ t("cottageGames.stats.winRate") }} {{ myWinRate }}%</p>
          </div>
          <div class="summary-card draw">
            <p class="summary-label">{{ t("cottageGames.stats.drawLabel") }}</p>
            <p class="summary-value">{{ totalDraws }}<span class="unit"> {{ t("cottageGames.stats.gameUnit") }}</span></p>
            <p class="summary-sub">{{ t("cottageGames.stats.totalGames", { n: totalGames }) }}</p>
          </div>
          <div class="summary-card partner">
            <p class="summary-label">{{ partnerName }}</p>
            <p class="summary-value">{{ partnerTotalWins }}<span class="unit"> {{ t("cottageGames.stats.winUnit") }}</span></p>
            <p class="summary-sub">{{ t("cottageGames.stats.winRate") }} {{ partnerWinRate }}%</p>
          </div>
        </div>
      </section>

      <section v-if="hasAnyMatch" class="glass-card section-block table-block">
        <h3 class="block-title">{{ t("cottageGames.stats.breakdown") }}</h3>
        <div class="table-scroll">
          <table class="stats-table">
            <thead>
              <tr>
                <th scope="col" class="col-game">{{ t("cottageGames.stats.colGame") }}</th>
                <th scope="col" class="col-num">{{ myName }}</th>
                <th scope="col" class="col-num">{{ partnerName }}</th>
                <th scope="col" class="col-num">{{ t("cottageGames.stats.colDraw") }}</th>
                <th scope="col" class="col-num">{{ t("cottageGames.stats.colTotal") }}</th>
                <th id="rate-col-head" scope="col" class="col-rate">{{ t("cottageGames.stats.colMyRate") }}</th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="row in rows" :key="row.key">
                <td :id="`game-${row.key}`" class="col-game">
                  <router-link :to="row.to" class="game-link">{{ gameName(row.key) }}</router-link>
                </td>
                <td class="col-num">{{ row.myWins }}</td>
                <td class="col-num">{{ row.partnerWins }}</td>
                <td class="col-num">{{ row.draws }}</td>
                <td class="col-num">{{ row.total }}</td>
                <td class="col-rate">
                  <div class="rate-cell">
                    <div
                      class="rate-bar"
                      role="progressbar"
                      :aria-labelledby="`game-${row.key} rate-col-head`"
                      :aria-valuenow="row.myRatePct"
                      aria-valuemin="0"
                      aria-valuemax="100"
                      :aria-valuetext="row.myRatePct + '%'"
                    >
                      <div class="rate-fill" :style="{ width: row.myRatePct + '%' }"></div>
                    </div>
                    <span class="rate-text">{{ row.myRatePct }}%</span>
                  </div>
                </td>
              </tr>
            </tbody>
            <tfoot>
              <tr>
                <td class="col-game">{{ t("cottageGames.stats.total") }}</td>
                <td class="col-num">{{ myTotalWins }}</td>
                <td class="col-num">{{ partnerTotalWins }}</td>
                <td class="col-num">{{ totalDraws }}</td>
                <td class="col-num">{{ totalGames }}</td>
                <td class="col-rate">{{ myWinRate }}%</td>
              </tr>
            </tfoot>
          </table>
        </div>
      </section>

      <section v-if="recent.length" class="glass-card section-block recent">
        <h3 class="block-title">{{ t("cottageGames.stats.recent") }}</h3>
        <ul class="recent-list">
          <li v-for="m in recent" :key="m.gmid" class="recent-item">
            <span class="recent-game">{{ gameName(m.game_key) }}</span>
            <span class="recent-result" :class="resultClass(m)">{{ resultText(m) }}</span>
            <span class="recent-time">{{ shortTime(m.created_at) }}</span>
          </li>
        </ul>
      </section>

      <section v-if="!hasAnyMatch" class="glass-card section-block empty">
        {{ t("cottageGames.stats.empty") }}
        <router-link to="/cottage/games" class="empty-link">{{ t("cottageGames.stats.backToGames") }}</router-link>
      </section>
    </template>
  </div>
</template>

<script setup>
import { computed, onMounted, ref } from "vue";
import { fetchDrawMatches, fetchGameMatches, fetchMe } from "../../../lib/api";
import { t, getLocale } from "../../../locales";

const GAMES = [
  { key: "gomoku", to: "/cottage/games/gomoku", kind: "game" },
  { key: "tictactoe", to: "/cottage/games/tictactoe", kind: "game" },
  { key: "reversi", to: "/cottage/games/reversi", kind: "game" },
  { key: "memory", to: "/cottage/games/memory", kind: "game" },
  { key: "linklink", to: "/cottage/games/linklink", kind: "game" },
  { key: "draw", to: "/cottage/games/draw", kind: "draw" }
];

const myUid = ref("");
const myNickname = ref("");
const partnerNickname = ref("");
// 兜底名走 computed，不是 `ref(t(...))`：这个页面在挂载后把数据填进 rows 就再也不
// 重新挂载了，`ref(t(...))` 会把挂载那一刻的译文冻进初始值，切换语言后表头仍是旧
// 语言。昵称本身来自服务端、与界面语言无关，所以只有「拿不到昵称」这条兜底路径需要
// 在渲染时重新取文案。
const myName = computed(() => myNickname.value || t("cottageGames.common.me"));
const partnerName = computed(() => partnerNickname.value || t("cottageGames.common.partner"));
const loading = ref(true);
const rows = ref([]);
const recent = ref([]);

const hasAnyMatch = computed(() => rows.value.some((r) => r.total > 0));

const myTotalWins = computed(() => rows.value.reduce((s, r) => s + r.myWins, 0));
const partnerTotalWins = computed(() => rows.value.reduce((s, r) => s + r.partnerWins, 0));
const totalDraws = computed(() => rows.value.reduce((s, r) => s + r.draws, 0));
const totalGames = computed(() => rows.value.reduce((s, r) => s + r.total, 0));
const myWinRate = computed(() => ratePct(myTotalWins.value, totalGames.value));
const partnerWinRate = computed(() => ratePct(partnerTotalWins.value, totalGames.value));

function ratePct(wins, total) {
  if (!total) return 0;
  return Math.round((wins / total) * 100);
}

function gameName(key) {
  return t(`cottageGames.gameNames.${key}`) || t("cottageGames.common.fallbackGameName");
}

function resultText(m) {
  if (m.is_draw) return t("cottageGames.common.drawResult");
  const winnerIsMe = m.winner_uid && m.winner_uid === myUid.value;
  const reason = m.end_reason === "surrender" ? t("cottageGames.common.surrenderSuffix") : "";
  return winnerIsMe ? t("cottageGames.common.youWon") + reason : t("cottageGames.common.partnerWon", { name: partnerName.value }) + reason;
}

function resultClass(m) {
  if (m.is_draw) return "draw";
  return m.winner_uid === myUid.value ? "win" : "lose";
}

function shortTime(iso) {
  try {
    const d = new Date(iso);
    return d.toLocaleDateString(getLocale(), { month: "numeric", day: "numeric" }) +
      " " + d.toLocaleTimeString(getLocale(), { hour: "2-digit", minute: "2-digit" });
  } catch (_) {
    return "";
  }
}

async function loadOne(g) {
  try {
    const data = g.kind === "draw"
      ? await fetchDrawMatches(50)
      : await fetchGameMatches(g.key, 50);
    const stats = data.stats || [];
    const myStat = stats.find((s) => s.uid === myUid.value) || { wins: 0 };
    const partnerStat = stats.find((s) => s.uid !== myUid.value) || { wins: 0 };
    const draws = data.draws || 0;
    const items = data.items || [];

    // 伴侣昵称先看 stats，再用最近一局里「不是我」的那一方。判定走 uid 而不是昵称
    // 文本：界面兜底名是我自己翻译出来的字符串，切语言后拿它比对身份会错认成人。
    if (partnerStat.nickname) {
      partnerNickname.value = partnerStat.nickname;
    }
    if (items.length) {
      const first = items[0];
      const mine = first.black_uid === myUid.value;
      const other = mine ? first.white_nickname : first.black_nickname;
      if (other) partnerNickname.value = other;
    }

    const myWins = myStat.wins || 0;
    const partnerWins = partnerStat.wins || 0;
    const total = myWins + partnerWins + draws;
    return {
      key: g.key,
      to: g.to,
      // 行名不在这里算：切语言不会重新挂载本页，存下来的译文会停在旧语言。模板里
      // 直接 gameName(row.key)，与「最近对局」共用同一份 gameNames 文案来源，
      // 进度条的可访问名称也经 td 的 id 一起跟着变。
      myWins,
      partnerWins,
      draws,
      total,
      myRatePct: ratePct(myWins, total),
      items
    };
  } catch (_) {
    return {
      key: g.key, to: g.to,
      myWins: 0, partnerWins: 0, draws: 0, total: 0, myRatePct: 0, items: []
    };
  }
}

onMounted(async () => {
  loading.value = true;
  try {
    const me = await fetchMe();
    myUid.value = me.uid;
    myNickname.value = me.nickname || "";
  } catch (_) {
    /* ignore - stats will be anonymous */
  }
  const results = await Promise.all(GAMES.map(loadOne));
  rows.value = results;
  recent.value = results
    .flatMap((r) => r.items)
    .sort((a, b) => new Date(b.created_at) - new Date(a.created_at))
    .slice(0, 20);
  loading.value = false;
});
</script>

<style scoped>
.games-stats { display: grid; gap: 1rem; }
.stats-head { padding: 1.2rem 1.4rem; }
.head-row {
  display: flex;
  align-items: center;
  gap: 0.8rem;
  flex-wrap: wrap;
}
.back-link {
  color: var(--text-soft);
  text-decoration: none;
  font-size: 0.85rem;
}
.back-link:hover { color: var(--brand); }
.stats-head h2 { margin: 0; font-size: 1.2rem; color: var(--text-main); }
.stats-desc { margin: 0.4rem 0 0; color: var(--text-soft); font-size: 0.85rem; }

.loading { padding: 2rem; text-align: center; color: var(--text-soft); }

.summary { padding: 1.2rem 1.4rem; }
/* 这里原本是 .summary-grid，与 styles.css 里的全局同名规则重复（列写法与 gap 都不一样，
   全局那份在 ≤1080px 就折成单列，本卡片希望在 ≤560px 才折）。scoped 规则的选择器多一个
   属性选择器、特异性更高，于是「谁生效」要靠顺序和特异性推断。改名成本更低：模板里只有
   一处引用，全局那份与本组件再无关系。列写法换成 minmax(0, 1fr)，长数字不再撑破列。 */
.stats-summary-grid {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 0.8rem;
}
.summary-card {
  border-radius: 14px;
  padding: 0.9rem 1rem;
  text-align: center;
  background: rgba(255, 255, 255, 0.55);
}
.summary-card.me { background: rgb(var(--mint-rgb) / 0.12); }
.summary-card.partner { background: rgba(226, 105, 143, 0.12); }
.summary-card.draw { background: var(--surface-subtle); }
.summary-label { margin: 0; font-size: 0.8rem; color: var(--text-soft); }
.summary-value {
  margin: 0.3rem 0 0.1rem;
  font-size: 1.5rem;
  font-weight: 700;
  color: var(--text-main);
}
.summary-card.me .summary-value { color: var(--mint-deep); }
.summary-card.partner .summary-value { color: var(--brand); }
.summary-value .unit { font-size: 0.85rem; font-weight: 500; color: var(--text-soft); }
.summary-sub { margin: 0; font-size: 0.74rem; color: var(--text-soft); }

.table-block { padding: 1rem 1.2rem; }
.block-title { margin: 0 0 0.7rem; font-size: 0.95rem; color: var(--text-main); }
.table-scroll { overflow-x: auto; }
.stats-table {
  width: 100%;
  border-collapse: collapse;
  font-size: 0.84rem;
}
.stats-table th,
.stats-table td {
  padding: 0.55rem 0.6rem;
  text-align: center;
  border-bottom: 1px solid var(--border-subtle);
}
.stats-table th {
  color: var(--text-soft);
  font-weight: 600;
  font-size: 0.76rem;
  background: var(--surface-subtle);
}
.stats-table tfoot td {
  font-weight: 700;
  color: var(--text-main);
  border-top: 2px solid var(--border-subtle);
  border-bottom: none;
}
.col-game { text-align: left; }
.col-num, .col-rate { text-align: center; }
.game-link { color: var(--mint-deep); text-decoration: none; font-weight: 600; }
.game-link:hover { color: var(--brand); }

.rate-bar {
  position: relative;
  flex: 1 1 auto;
  min-width: 64px;
  max-width: 140px;
  height: 18px;
  background: var(--surface-subtle);
  border-radius: 9px;
  overflow: hidden;
}
.rate-cell {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 0.45rem;
}
.rate-fill {
  position: absolute;
  left: 0; top: 0; bottom: 0;
  /* 百分比数字挪到进度条外面之后，填充色只需要满足 SC 1.4.11（图形对相邻颜色 3:1）。
     之前是 linear-gradient(90deg, var(--mint), var(--mint))（两端同色 = 纯色），
     再改成 rgb(var(--mint-rgb) / 0.55) 想兼顾文字可读性，但填充叠轨道只有 1.98:1。
     两者不可能同时成立：轨道对 --text-main 是 10.97:1，要让「文字对填充 ≥4.5」和
     「填充对轨道 ≥3」都成立，需要轨道对文字 ≥13.5:1。所以这里直接实色 --mint，
     叠 #eef4f1 是 3.79:1，数字与同列其它数字共用同一个底色，对比度不受影响。 */
  background: var(--mint);
  border-radius: 9px;
  transition: width 0.3s ease;
}
.rate-text {
  flex: none;
  font-size: 0.72rem;
  font-weight: 600;
  color: var(--text-main);
}

.recent { padding: 1rem 1.2rem; }
.recent-list { list-style: none; margin: 0; padding: 0; display: grid; gap: 0.4rem; }
.recent-item {
  display: flex;
  align-items: center;
  gap: 0.6rem;
  font-size: 0.84rem;
  padding: 0.4rem 0.1rem;
  border-bottom: 1px dashed var(--border-subtle);
}
.recent-item:last-child { border-bottom: none; }
.recent-game {
  font-size: 0.7rem;
  color: var(--mint-deep);
  background: rgb(var(--mint-rgb) / 0.12);
  border-radius: 6px;
  padding: 0.1rem 0.4rem;
  white-space: nowrap;
}
.recent-result { flex: 1; color: var(--text-main); }
.recent-result.win { color: var(--success); }
.recent-result.lose { color: #d6455f; }
.recent-result.draw { color: var(--text-soft); }
.recent-time { color: var(--text-soft); font-size: 0.76rem; white-space: nowrap; }

.empty {
  padding: 2rem 1.4rem;
  text-align: center;
  color: var(--text-soft);
  display: grid;
  gap: 0.6rem;
  justify-items: center;
}
.empty-link { color: var(--brand); text-decoration: none; font-weight: 600; }

@media (max-width: 560px) {
  .stats-summary-grid { grid-template-columns: 1fr; }
}
</style>
