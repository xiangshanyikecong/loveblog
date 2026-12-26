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

export class ApiError extends Error {
  kind: string;
  status: number;
  detail: string;
  isSessionExpired: boolean;
  isTransport: boolean;

  constructor(kind: string, message: string, status: number = 0, detail: string = '') {
    super(message);
    this.name = 'ApiError';
    this.kind = kind;
    this.status = status;
    this.detail = detail;
    this.isSessionExpired = kind === 'http' && status === 401;
    this.isTransport = kind === 'transport';
  }

  static serverNotConfigured(): ApiError {
    return new ApiError('serverNotConfigured', '请先填写服务器地址');
  }

  static transport(kind: string, rawMessage: string = ''): ApiError {
    if (kind === 'offline') {
      return new ApiError('transport', '网络未连接，请检查网络后重试', 0, kind);
    }
    if (kind === 'timedOut') {
      return new ApiError('transport', '连接超时，请检查服务器地址与网络', 0, kind);
    }
    if (kind === 'cannotReachHost') {
      return new ApiError('transport', '无法连接到服务器，请检查地址是否正确（直连后端需带端口 :8000）', 0, kind);
    }
    if (kind === 'insecureConnection') {
      return new ApiError('transport', '安全连接失败，请确认服务器证书有效', 0, kind);
    }
    const suffix = rawMessage.length > 0 ? `：${rawMessage}` : '';
    return new ApiError('transport', `网络错误${suffix}`, 0, kind);
  }

  static http(status: number, detail: string): ApiError {
    let message = detail;
    if (message.length === 0) {
      if (status === 401) {
        message = '未授权，请检查用户名与密码';
      } else if (status === 403) {
        message = '访问被拒绝';
      } else if (status === 404) {
        message = '服务器可达，但未找到接口（请确认地址含端口 :8000）';
      } else if (status === 413) {
        message = '内容过大，请压缩后重试';
      } else if (status === 429) {
        message = '操作过于频繁，请稍后再试';
      } else {
        message = `服务器返回错误 (${status})`;
      }
    }
    return new ApiError('http', message, status, detail);
  }

  static decoding(detail: string): ApiError {
    return new ApiError('decoding', '服务器响应格式异常，请确认客户端与服务端版本匹配', 0, detail);
  }

  static describe(error: Error | Object | null | undefined): string {
    if (error instanceof ApiError) {
      return error.message;
    }
    if (error instanceof Error && error.message.length > 0) {
      return error.message;
    }
    return '操作失败，请稍后重试';
  }

  static extractDetail(bodyText: string): string {
    if (bodyText.length === 0) {
      return '';
    }
    try {
      const envelope = JSON.parse(bodyText) as DetailEnvelope;
      if (envelope === null || envelope.detail === undefined || envelope.detail === null) {
        return '';
      }
      if (typeof envelope.detail === 'string') {
        return envelope.detail;
      }
      const items = envelope.detail as ValidationItem[];
      const parts: string[] = [];
      for (const item of items) {
        if (item.msg !== undefined && item.msg.length > 0) {
          const loc = item.loc ?? [];
          const pathParts: string[] = [];
          for (const entry of loc) {
            pathParts.push(String(entry));
          }
          parts.push(pathParts.length > 0 ? `${pathParts.join('.')}: ${item.msg}` : item.msg);
        }
      }
      return parts.join('；');
    } catch (error) {
      return '';
    }
  }

  static fromNetwork(error: BusinessErrorLike | null | undefined): ApiError {
    if (error === null || error === undefined) {
      return ApiError.transport('other', '');
    }
    const code = error.code ?? 0;
    const message = error.message ?? '';
    if (code === 2300028) {
      return ApiError.transport('timedOut', message);
    }
    if (code === 2300006 || code === 2300007) {
      return ApiError.transport('cannotReachHost', message);
    }
    if (code === 2300060 || code === 2300077 || code === 2300087) {
      return ApiError.transport('insecureConnection', message);
    }
    const lowered = message.toLowerCase();
    if (lowered.includes('timeout') || lowered.includes('timed out')) {
      return ApiError.transport('timedOut', message);
    }
    if (lowered.includes('resolve') || lowered.includes('connect') || lowered.includes('refused')) {
      return ApiError.transport('cannotReachHost', message);
    }
    if (lowered.includes('certificate') || lowered.includes('ssl') || lowered.includes('tls')) {
      return ApiError.transport('insecureConnection', message);
    }
    if (lowered.includes('offline') || lowered.includes('network is unreachable') || lowered.includes('no route')) {
      return ApiError.transport('offline', message);
    }
    return ApiError.transport('other', message);
  }
}

export interface BusinessErrorLike {
  code?: number;
  message?: string;
}

interface DetailEnvelope {
  detail?: string | ValidationItem[] | null;
}

interface ValidationItem {
  msg?: string;
  loc?: Array<string | number>;
}
