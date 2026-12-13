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

// 见面计划 409 的接线检查。
//
// `saveConflict.test.js` 钉住的是纯决策（该不该给版本号、身份过期时给不给），
// 证不了这个视图真的把它接在保存失败之后：版本号写回的是刷新后的哪一条、重试是不是
// 在 `busy` 释放之后、取消时草稿是否原样留着，都得挂真组件才看得出来。
//
// 渲染器与 `DashboardView.test.js` 用的是同一套无 DOM 方案（仓库没有 jsdom/happy-dom，
// 新增测试依赖要同步按 npm 锁全量生成的第三方声明），断言落在模板绑定的 setupState 上。
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createRenderer, h } from "vue";

const api = vi.hoisted(() => ({
  fetchMeetups: vi.fn(),
  fetchWishes: vi.fn(),
  createMeetup: vi.fn(),
  updateMeetup: vi.fn(),
  deleteMeetup: vi.fn(),
  createCottageReminder: vi.fn(),
}));
vi.mock("../../../lib/api", () => api);

const dialogs = vi.hoisted(() => ({
  choiceDialog: vi.fn(),
  alertDialog: vi.fn(),
  confirmDialog: vi.fn(),
}));
vi.mock("../../../lib/dialog", () => dialogs);

// 视图在滚动/确认时碰 window，本仓库没有 DOM 环境，给两个最小替身。
globalThis.window = { scrollTo: () => {}, confirm: () => true };

const MeetupsView = (await import("./CottageMeetupsView.vue")).default;
const localesModule = await import("../../../locales");
const i18n = localesModule.default ?? localesModule.i18n;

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
  },
};

const { createApp } = createRenderer(nodeOps);

// 模板里的 <router-link> 在真应用里由路由插件全局注册，这里给个空壳即可。
const RouterLinkStub = { name: "RouterLink", render: () => null };

async function flush(rounds = 8) {
  for (let i = 0; i < rounds; i += 1) {
    await new Promise((resolve) => setTimeout(resolve, 0));
  }
}

const mounted = [];

function mountMeetups() {
  const root = makeNode("#root");
  const notices = [];
  let instance = null;
  const app = createApp({
    render: () => h(MeetupsView, { onVnodeMounted: (vnode) => (instance = vnode.component) }),
  });
  app.config.warnHandler = (message, _instance, trace) => {
    if (message.includes("missing template or render function")) return;
    globalThis.process?.emitWarning?.(`[Vue warn] ${message}\n${trace ?? ""}`);
  };
  app.provide(Symbol.for("v-scx"), { modules: new Set(), styles: [] });
  app.component("RouterLink", RouterLinkStub);
  app.use(i18n);
  app.provide("showMessage", (message, type) => notices.push({ message, type }));
  app.mount(root);
  mounted.push(app);
  return { app, notices, state: () => instance.setupState };
}

const FUTURE = "2037-05-01T10:00:00+00:00";

function meetup(overrides = {}) {
  return {
    rid: "meetup-1",
    title: "寒假上海见面",
    location: "上海虹桥站",
    meet_at: FUTURE,
    end_at: null,
    note: "",
    segments: [],
    linked_wish_ids: [],
    creator_uid: "uid-b",
    creator_nickname: "partner",
    is_past: false,
    created_at: FUTURE,
    updated_at: FUTURE,
    version: 1,
    ...overrides,
  };
}

async function openStaleDraft(state, latestVersion = 2) {
  api.fetchMeetups.mockResolvedValue({ items: [meetup({ version: latestVersion })] });
  state.startEdit(meetup({ version: 1 }));
  await flush();
  state.editingVersion = 1;
  state.form.title = "我改过的草稿";
}

beforeEach(() => {
  vi.clearAllMocks();
  api.fetchMeetups.mockResolvedValue({ items: [meetup()] });
  api.fetchWishes.mockResolvedValue({ items: [] });
  api.createMeetup.mockResolvedValue({});
  api.updateMeetup.mockResolvedValue({});
  api.deleteMeetup.mockResolvedValue({});
  api.createCottageReminder.mockResolvedValue({});
  dialogs.choiceDialog.mockResolvedValue(null);
  dialogs.alertDialog.mockResolvedValue(undefined);
  dialogs.confirmDialog.mockResolvedValue(false);
});

afterEach(() => {
  while (mounted.length) mounted.pop().unmount();
});

describe("CottageMeetupsView 版本冲突恢复", () => {
  it("选「用我的草稿覆盖」：按刷新后的版本号重试，草稿字段不丢", async () => {
    const { state: setupState } = mountMeetups();
    await flush();
    const state = setupState();
    await openStaleDraft(state);

    api.updateMeetup
      .mockRejectedValueOnce({ response: { status: 409 }, message: "conflict" })
      .mockResolvedValueOnce({});
    dialogs.choiceDialog.mockResolvedValueOnce("overwrite");

    await state.submitForm();
    await flush();

    expect(api.updateMeetup).toHaveBeenCalledTimes(2);
    const [rid, retried] = api.updateMeetup.mock.calls[1];
    expect(rid).toBe("meetup-1");
    expect(retried.version).toBe(2);
    expect(retried.title).toBe("我改过的草稿");
    // 覆盖成功后表单归属本次提交，理应被清空。
    expect(state.form.title).toBe("");
  });

  it("选「载入对方版本」：草稿换成对方最新记录，版本号跟着走", async () => {
    const { state: setupState } = mountMeetups();
    await flush();
    const state = setupState();
    await openStaleDraft(state);

    api.updateMeetup.mockRejectedValueOnce({ response: { status: 409 }, message: "conflict" });
    dialogs.choiceDialog.mockResolvedValueOnce("reload");

    await state.submitForm();
    await flush();

    expect(api.updateMeetup).toHaveBeenCalledTimes(1);
    expect(state.form.title).toBe("寒假上海见面");
    expect(state.editingVersion).toBe(2);
  });

  it("取消：不再提交，草稿与旧版本号原样留着", async () => {
    const { notices, state: setupState } = mountMeetups();
    await flush();
    const state = setupState();
    await openStaleDraft(state);

    api.updateMeetup.mockRejectedValueOnce({ response: { status: 409 }, message: "conflict" });

    await state.submitForm();
    await flush();

    expect(api.updateMeetup).toHaveBeenCalledTimes(1);
    expect(state.editingVersion).toBe(1);
    expect(state.form.title).toBe("我改过的草稿");
    expect(notices.length).toBe(1);
  });

  it("冲突框打开期间切走编辑：既不重试也不改版本号", async () => {
    const { state: setupState } = mountMeetups();
    await flush();
    const state = setupState();
    await openStaleDraft(state);

    api.updateMeetup.mockRejectedValueOnce({ response: { status: 409 }, message: "conflict" });
    dialogs.choiceDialog.mockImplementationOnce(async () => {
      // 用户在模态框里做决定之前已经点了另一条计划的编辑。
      state.editingRid = "meetup-2";
      return "overwrite";
    });

    await state.submitForm();
    await flush();

    expect(api.updateMeetup).toHaveBeenCalledTimes(1);
    expect(state.editingVersion).toBe(1);
    expect(state.form.title).toBe("我改过的草稿");
  });

  it("刷新失败时不进入冲突恢复：草稿与旧版本号原样留着", async () => {
    const { notices, state: setupState } = mountMeetups();
    await flush();
    const state = setupState();
    await openStaleDraft(state);

    api.updateMeetup.mockRejectedValueOnce({ response: { status: 409 }, message: "conflict" });
    // 重载失败时 items 还是冲突前的缓存，拿它当「对方最新版本」会把草稿换成旧记录。
    api.fetchMeetups.mockRejectedValueOnce({ response: { status: 503 }, message: "offline" });

    await state.submitForm();
    await flush();

    expect(dialogs.choiceDialog).not.toHaveBeenCalled();
    expect(api.updateMeetup).toHaveBeenCalledTimes(1);
    expect(state.editingVersion).toBe(1);
    expect(state.form.title).toBe("我改过的草稿");
    expect(notices.length).toBe(2);
  });

  it("对方已删除该计划：保留草稿并说明，不会静默新建", async () => {
    const { notices, state: setupState } = mountMeetups();
    await flush();
    const state = setupState();
    await openStaleDraft(state);

    api.updateMeetup.mockRejectedValueOnce({ response: { status: 409 }, message: "conflict" });
    api.fetchMeetups.mockResolvedValue({ items: [] });

    await state.submitForm();
    await flush();

    expect(api.updateMeetup).toHaveBeenCalledTimes(1);
    expect(api.createMeetup).not.toHaveBeenCalled();
    expect(state.editingRid).toBe("meetup-1");
    expect(state.form.title).toBe("我改过的草稿");
    expect(notices.length).toBe(2);
  });
});
