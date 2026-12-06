/*
 * Love Journal - a private journal + blog + real-time interaction platform for couples.
 * Copyright (C) 2026 Love Journal Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as published
 * by the Free Software Foundation, version 3 of the License.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Affero General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

// 这里挂载的是真实的 `DashboardView.vue`，不是它那份判据的副本。
//
// `auth.test.js` 只能证明 `shouldRefreshForNewIdentity` 这张真值表没错，证不了组件真的把它
// 接在了 `watch([authEpoch, logoutSettled])` 上：接线漏了、补看上限算错了、清空之后没人再拉
// 数据，纯函数测试全都照样绿。而用户看到的就是"会话过期后首页一片空白"这一件事。
//
// 不用 jsdom：本仓库没有 DOM 测试依赖（`web/package-lock.json` 里没有 jsdom/happy-dom，新增
// 还得同步 `THIRD_PARTY_LICENSES.md`——那份清单是按 npm 锁文件全量生成的，连 devDependencies
// 都算）。Vue 公开的 `createRenderer` 就够把组件跑起来：setup、`onMounted`、`watch` 都是
// 渲染器无关的，缺的只是把节点画出来。所以断言落在**模板直接绑定的那份状态**上
// （`setupState.dashboard` / `setupState.memories`，即 `<script setup>` 返回给渲染函数的对象），
// 加上可观察的副作用（请求次数、落盘的快照、墓碑）。
//
// 注意 vitest 走的是 Vite 的 SSR 转换，SFC 只带 `ssrRender` 没有客户端 `render`，因此挂载时
// Vue 会警告"missing template or render function"——`warnHandler` 里单独放行这一条，其余照打。
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createRenderer, h } from "vue";

function createStorage(initial = {}) {
  const values = new Map(Object.entries(initial));
  const storage = {
    getItem: (key) => (values.has(key) ? values.get(key) : null),
    setItem: (key, value) => {
      values.set(key, String(value));
      sync();
    },
    removeItem: (key) => {
      values.delete(key);
      sync();
    }
  };
  // auth store 用 `Object.keys(localStorage)` 扫账号草稿，所以键要真的挂在对象上。
  function sync() {
    for (const key of Object.keys(storage)) {
      if (["getItem", "setItem", "removeItem"].includes(key)) continue;
      delete storage[key];
    }
    for (const [key, value] of values) storage[key] = value;
  }
  sync();
  return storage;
}

// `stores/auth.js` 在模块顶层就读 localStorage（`love_logout_pending` / `love_is_auth`），
// 静态 import 会被提升到这行之前，所以被测模块一律用 await 动态导入。
globalThis.localStorage = createStorage({
  love_is_auth: "true",
  love_role: "PartnerA",
  love_uid: "uid-a",
  love_last_uid: "uid-a"
});

const api = vi.hoisted(() => ({
  fetchDashboard: vi.fn(),
  fetchMemories: vi.fn(),
  resolveAssetUrl: vi.fn((path) => path),
  fetchMe: vi.fn(async () => ({ uid: "uid-a", role: "PartnerA" })),
  logoutApi: vi.fn(),
  setUnauthorizedHandler: vi.fn()
}));

vi.mock("../lib/api", () => api);
vi.mock("../lib/offline/db", () => ({ wipeOfflineData: vi.fn(async () => {}) }));
const snapshots = vi.hoisted(() => ({ loadSnapshot: vi.fn(async () => null), saveSnapshot: vi.fn(async () => {}) }));
vi.mock("../lib/offline/snapshots", () => snapshots);
vi.mock("../stores/listenPlayer", () => ({ disposeListenPlayer: vi.fn() }));

// 首页上会自己发请求、会碰 DOM 的四块内容换成空壳：本用例要断言的是首页数据本身。
vi.mock("../components/CountdownCard.vue", () => ({ default: { name: "CountdownCard", render: () => null } }));
vi.mock("../components/EmptyState.vue", () => ({ default: { name: "EmptyState", render: () => null } }));
vi.mock("../components/LoveClockDisplay.vue", () => ({ default: { name: "LoveClockDisplay", render: () => null } }));
vi.mock("../components/MessageBoard.vue", () => ({ default: { name: "MessageBoard", render: () => null } }));

const DashboardView = (await import("./DashboardView.vue")).default;
const { useAuth } = await import("../stores/auth");
// 用项目真实的 i18n 实例：`utils/helpers.js` 顶层就 import 了 `src/locales`，而那里要
// `createI18n`，mock 掉 vue-i18n 反而更绕。断言的文本全部来自接口载荷，不受词条影响。
const localesModule = await import("../locales");
const i18n = localesModule.default ?? localesModule.i18n;

// 拦下 auth store 注册给 api 层的那个 401 回调（`useAuth()` 首次执行时绑定，只此一次）。
// 之后任何 mock 清理都抹不掉这个函数引用，`view.expire()` 就是拦截器收到真实 401 时走的那步。
useAuth();
const unauthorizedHandler = api.setUnauthorizedHandler.mock.calls.at(-1)[0];

/* ------------------------------ 极简无 DOM 渲染器 ------------------------------ */

function makeNode(type) {
  return { type, props: {}, children: [], parent: null, text: "" };
}

function detach(node) {
  const parent = node.parent;
  if (!parent) return;
  const index = parent.children.indexOf(node);
  if (index >= 0) parent.children.splice(index, 1);
  node.parent = null;
}

const nodeOps = {
  createElement: (type) => makeNode(type),
  createText: (text) => Object.assign(makeNode("#text"), { text }),
  createComment: (text) => Object.assign(makeNode("#comment"), { text }),
  setText: (node, text) => {
    node.text = text;
  },
  setElementText: (node, text) => {
    node.children.forEach((child) => {
      child.parent = null;
    });
    const textNode = nodeOps.createText(text);
    textNode.parent = node;
    node.children = [textNode];
  },
  insert: (node, parent, anchor = null) => {
    detach(node);
    node.parent = parent;
    const index = anchor ? parent.children.indexOf(anchor) : -1;
    if (index >= 0) parent.children.splice(index, 0, node);
    else parent.children.push(node);
  },
  remove: (node) => detach(node),
  parentNode: (node) => node.parent ?? null,
  nextSibling: (node) => {
    const parent = node.parent;
    if (!parent) return null;
    return parent.children[parent.children.indexOf(node) + 1] ?? null;
  },
  patchProp: (el, key, _prev, next) => {
    el.props[key] = next;
  },
  querySelector: () => null,
  setScopeId: () => {},
  insertStaticContent: (content, parent, anchor) => {
    const first = nodeOps.createText(content);
    nodeOps.insert(first, parent, anchor);
    return [first, first, null];
  }
};

const { createApp } = createRenderer(nodeOps);

async function flush(rounds = 8) {
  for (let i = 0; i < rounds; i += 1) {
    await new Promise((resolve) => setTimeout(resolve, 0));
  }
}

const mounted = [];

function mountDashboard() {
  const root = makeNode("#root");
  const notices = [];
  let instance = null;
  // `onVnodeMounted` 是公开的 vnode 钩子：借它拿到真实组件实例，再读模板绑定的那份状态。
  const app = createApp({ render: () => h(DashboardView, { onVnodeMounted: (vnode) => (instance = vnode.component) }) });
  // SSR 转换下 SFC 没有客户端 `render`，这条警告与本用例无关，单独放行；其余警告照旧打出来
  // （走 `process.emitWarning`，仓库的 `no-console` 规则不让在测试里直接写 console）。
  app.config.warnHandler = (message, _instance, trace) => {
    if (message.includes("missing template or render function")) return;
    globalThis.process?.emitWarning?.(`[Vue warn] ${message}\n${trace ?? ""}`);
  };
  // vitest 走 Vite 的 SSR 转换，`@vitejs/plugin-vue` 会在这个模式下给带 `<style>` 的组件套
  // 一层 `useSSRContext().modules.add(...)`；没有真 SSR 上下文时 setup 第一行就崩，补个替身。
  app.provide(Symbol.for("v-scx"), { modules: new Set(), styles: [] });
  app.use(i18n);
  app.provide("showMessage", (message, type) => notices.push({ message, type }));
  app.mount(root);
  mounted.push(app);
  return {
    app,
    notices,
    state: () => instance.setupState,
    titles: () => instance.setupState.dashboard.latest_articles.map((item) => item.title),
    // 拦截器收到 401 时执行的就是这个回调（`clearAuthState({ wipeOffline: false })`）。
    expire: () => unauthorizedHandler()
  };
}

const privateHome = {
  love_clock: { days: 1234, hours: 3, minutes: 4, seconds: 5 },
  stats: { article_count: 9, album_count: 2, event_count: 1, message_count: 7 },
  couple: { partner_a: { nickname: "登录者昵称" }, partner_b: null },
  recent_events: [{ title: "只有登录才看得到的纪念日", date: "2030-01-01", is_yearly_repeat: true }],
  latest_articles: [{ aid: "private-1", title: "只有登录才看得到的文章" }],
  latest_albums: [{ alb_id: "private-2", title: "只有登录才看得到的相册" }]
};

const publicHome = {
  love_clock: { days: 1234, hours: 3, minutes: 4, seconds: 5 },
  stats: { article_count: 1, album_count: 0, event_count: 0, message_count: 0 },
  couple: { partner_a: null, partner_b: null },
  recent_events: [],
  latest_articles: [{ aid: "public-1", title: "过期后仍然公开的首页文章" }],
  latest_albums: []
};

/* -------------------------------- 用例 -------------------------------- */

beforeEach(() => {
  vi.clearAllMocks();
  globalThis.localStorage = createStorage({
    love_is_auth: "true",
    love_role: "PartnerA",
    love_uid: "uid-a",
    love_last_uid: "uid-a"
  });
  api.fetchDashboard.mockResolvedValue(publicHome);
  api.fetchMemories.mockResolvedValue([]);
  api.logoutApi.mockResolvedValue({});
  snapshots.loadSnapshot.mockResolvedValue(null);
  snapshots.saveSnapshot.mockResolvedValue(undefined);
});

afterEach(() => {
  // 组件实例的 `watch` 是跟着 store 的模块级代次走的：不卸载，上一个用例的首页还会替它补看，
  // 请求次数就串了。
  while (mounted.length) mounted.pop().unmount();
});

describe("DashboardView 身份切换后的自愈", () => {
  it("memories 先 200 后 401：清空旧账号内容，并为当前身份重新拉回公开首页", async () => {
    let refill;
    api.fetchDashboard
      .mockResolvedValueOnce(privateHome)
      // 第二次请求故意悬着，好把"清空"和"恢复"拆成两个能分别观察的时刻。
      .mockImplementationOnce(() => new Promise((resolve) => (refill = resolve)));
    const view = mountDashboard();
    await flush();

    // 挂载时拿到的是登录态数据，首页确实显示了它。
    expect(view.titles()).toEqual(["只有登录才看得到的文章"]);
    expect(view.state().dashboard.couple.partner_a.nickname).toBe("登录者昵称");
    expect(api.fetchDashboard).toHaveBeenCalledTimes(1);

    // 真实顺序：dashboard 与 memories 并行发出，首页先落屏，memories 随后才回 401。
    view.expire();
    await flush();

    // 补看的请求还在途，页面上旧账号的内容已经被清空（共享电脑上的登出语义）。
    expect(view.state().dashboard.latest_articles).toEqual([]);
    expect(view.state().dashboard.recent_events).toEqual([]);
    expect(view.state().dashboard.couple.partner_a).toBeNull();
    expect(view.state().memories).toEqual([]);
    // 清空不等于放弃：组件确实又发了一次"为当前身份"的请求。
    expect(api.fetchDashboard).toHaveBeenCalledTimes(2);

    refill(publicHome);
    await flush();
    expect(view.titles()).toEqual(["过期后仍然公开的首页文章"]);
    // 补看请求不该把"会话已过期"当失败弹出来：数据已经重新显示，弹窗只会误导。
    expect(view.notices).toHaveLength(0);
    // 落盘的也是公开那份，旧账号的首页不会以匿名作用域留在快照里。
    const dashboards = snapshots.saveSnapshot.mock.calls
      .filter(([key]) => key === "dashboard")
      .map(([, payload]) => payload.latest_articles[0]?.aid);
    expect(dashboards).toEqual(["private-1", "public-1"]);
  });

  it("连续 401 只补看两次就停手，不与后端互相触发", async () => {
    api.fetchDashboard.mockResolvedValue(publicHome);
    const view = mountDashboard();
    await flush();
    const initial = api.fetchDashboard.mock.calls.length;
    expect(initial).toBe(1);

    // 每个 401 都会抬一次代次，补看请求自己也可能再撞一个 401。
    for (let i = 0; i < 2; i += 1) {
      view.expire();
      await flush();
    }
    // MAX_IDENTITY_REFRESHES = 2：两次足够把"过期后首页空着"这个真实场景救回来。
    expect(api.fetchDashboard).toHaveBeenCalledTimes(initial + 2);
    expect(view.titles()).toEqual(["过期后仍然公开的首页文章"]);

    // 再往后继续撞 401：只清不补。清空是隐私要求，不再补是"不与后端互相打转"的代价，
    // 这一刻起交给用户手动刷新（组件已挂载，重挂载才会重新拿到额度）。
    for (let i = 0; i < 3; i += 1) {
      view.expire();
      await flush();
    }
    expect(api.fetchDashboard).toHaveBeenCalledTimes(initial + 2);
    expect(view.state().dashboard.latest_articles).toEqual([]);
  });

  it("待登出窗口里不补看，墓碑清掉后才为下一个访客补一次", async () => {
    let settleLogout;
    api.logoutApi.mockImplementation(() => new Promise((resolve) => (settleLogout = resolve)));
    api.fetchDashboard.mockResolvedValueOnce(privateHome).mockResolvedValueOnce(publicHome);
    const view = mountDashboard();
    await flush();
    expect(view.titles()).toEqual(["只有登录才看得到的文章"]);

    const auth = useAuth();
    const logoutDone = auth.logout();
    await flush();

    // 服务端会话此刻往往还活着，补看会带着旧 Cookie 把上一个账号的首页拉回来。
    expect(globalThis.localStorage.getItem("love_logout_pending")).toBe("true");
    expect(api.fetchDashboard).toHaveBeenCalledTimes(1);
    expect(view.state().dashboard.latest_articles).toEqual([]);

    settleLogout({});
    await logoutDone;
    await flush();

    // 墓碑清掉（`logoutSettled` 抬一代）之后才补，公开首页重新可见。
    expect(globalThis.localStorage.getItem("love_logout_pending")).toBeNull();
    expect(api.fetchDashboard).toHaveBeenCalledTimes(2);
    expect(view.titles()).toEqual(["过期后仍然公开的首页文章"]);
  });
});
