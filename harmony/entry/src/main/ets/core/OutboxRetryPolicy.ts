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

export type OutboxFailureKind = 'retryable' | 'permanent';

export interface OutboxFailure {
  kind: OutboxFailureKind;
  reason: string;
}

export interface RetryableErrorLike {
  kind: string;
  status?: number;
  message: string;
}

export class OutboxRetryPolicy {
  static readonly maxAttempts: number = 8;
  static readonly baseDelaySeconds: number = 60;
  static readonly maxDelaySeconds: number = 6 * 60 * 60;
  static readonly jitterRatio: number = 0.2;

  static classify(error: RetryableErrorLike | null | undefined): OutboxFailure {
    if (error === null || error === undefined) {
      return { kind: 'permanent', reason: '未知错误' };
    }
    if (error.kind === 'transport' || error.kind === 'serverNotConfigured') {
      return { kind: 'retryable', reason: error.message };
    }
    if (error.kind === 'http') {
      const status = error.status !== undefined ? error.status : 0;
      if (status === 408 || status === 429 || (status >= 500 && status <= 599)) {
        return { kind: 'retryable', reason: error.message };
      }
      if (status >= 400 && status <= 499) {
        return { kind: 'permanent', reason: error.message };
      }
      return { kind: 'retryable', reason: error.message };
    }
    if (error.kind === 'decoding') {
      return { kind: 'permanent', reason: error.message };
    }
    return { kind: 'permanent', reason: error.message.length > 0 ? error.message : '未知错误' };
  }

  static backoffSeconds(attemptsSoFar: number, randomValue?: number): number {
    const shift = Math.max(0, Math.min(16, attemptsSoFar - 1));
    const exponential = Math.min(OutboxRetryPolicy.baseDelaySeconds * Math.pow(2, shift), OutboxRetryPolicy.maxDelaySeconds);
    const r = randomValue !== undefined ? randomValue : Math.random();
    const normalized = Math.max(0, Math.min(1, r));
    const jitter = exponential * OutboxRetryPolicy.jitterRatio * (normalized * 2 - 1);
    return Math.max(exponential + jitter, OutboxRetryPolicy.baseDelaySeconds / 2);
  }
}
