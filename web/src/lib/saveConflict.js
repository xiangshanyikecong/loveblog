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

// 409 版本冲突的用户选择，在对话框返回之后仍有一串易错判断：编辑身份是否已过期、
// 该不该改写 baseVersion、该用哪一条文案。原先这些都散在 ArticleEditorView 的
// try/catch 里，只能靠代码审查保证顺序，一旦有人把复查挪到改状态之后就不会有测试
// 拦下来。这里把它抽成纯函数：只吃选择、身份是否仍然有效、服务端最新版本号，
// 输出一个「要做的事」描述，由调用方去动状态。
//
// 关键不变量（saveConflict.test.js 逐条钉住）：
// 1. 身份已过期时绝不返回带 version 的结果——否则调用方会把这次冲突响应里的
//    服务端版本号写到别的文章缓冲上。
// 2. 过期分支不能说「已重新载入」：reloadStaleAborted 与 reloadAborted 是两条
//    语义相反的文案，复用等于对用户撒谎。
// 3. 对话框关闭（choice 为 null）走取消，不能落到覆盖或重载任何一侧。

export const CONFLICT_OUTCOME = {
  STALE: "stale",
  OVERWRITE: "overwrite",
  RELOAD: "reload",
  CANCEL: "cancel",
};

/**
 * @param {object} input
 * @param {string|null} input.choice 冲突对话框返回值：'overwrite' | 'reload' | null
 * @param {boolean} input.stillCurrent 发起保存的那次编辑身份是否仍然有效
 * @param {number|string|undefined} input.currentVersion 服务端当前版本号
 * @param {string} [input.serverMessage] 冲突错误自带的说明文字
 * @returns {{kind: string, messageKey?: string, version?: number|string|null, inForm?: boolean, message?: string|null}}
 */
export function decideConflictOutcome({
  choice = null,
  stillCurrent = false,
  currentVersion = undefined,
  serverMessage = "",
} = {}) {
  if (choice === "overwrite") {
    if (!stillCurrent) {
      return {
        kind: CONFLICT_OUTCOME.STALE,
        messageKey: "articleEditor.conflictStaleRetry",
        // 过期时表单里仍要留一条可见的错误，覆盖动作确实没有执行。
        inForm: true,
      };
    }
    return { kind: CONFLICT_OUTCOME.OVERWRITE, version: currentVersion || null };
  }

  if (choice === "reload") {
    if (!stillCurrent) {
      return {
        kind: CONFLICT_OUTCOME.STALE,
        messageKey: "articleEditor.reloadStaleAborted",
        // 这条只弹提示：它描述的是「什么都没做」，写进表单错误区会和真正的保存
        // 失败混在一起。
        inForm: false,
      };
    }
    return { kind: CONFLICT_OUTCOME.RELOAD, messageKey: "articleEditor.reloadAborted" };
  }

  return {
    kind: CONFLICT_OUTCOME.CANCEL,
    message: serverMessage || null,
    messageKey: "articleEditor.conflictCancelled",
  };
}
