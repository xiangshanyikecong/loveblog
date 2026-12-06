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

import { describe, expect, it } from "vitest";

import enUS from "../locales/en-US.json";
import jaJP from "../locales/ja-JP.json";
import zhCN from "../locales/zh-CN.json";
import { parseError } from "./helpers";

describe("parseError", () => {
  it("returns a translated notice for writes queued into the offline outbox", () => {
    const error = new Error("queued");
    error.name = "OutboxQueuedError";

    const message = parseError(error);

    // Must resolve to a real message instead of echoing the key path.
    expect(message).toBe(zhCN.errors.outboxQueued);
    expect(message).not.toBe("errors.outboxQueued");
  });

  it("defines errors.outboxQueued in every locale with identical key paths", () => {
    expect(typeof zhCN.errors.outboxQueued).toBe("string");
    expect(typeof enUS.errors.outboxQueued).toBe("string");
    expect(typeof jaJP.errors.outboxQueued).toBe("string");
  });
});
