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

import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { ServerAddress } from '../core/Format';
import { ServerSettings } from '../app/ServerSettings';
import { CookieJar } from '../app/CookieJar';
import { Ids } from '../core/ChatCrypto';
import { ApiError } from '../core/Format';
import type { BusinessErrorLike } from '../core/Format';
import { UploadResult } from '../core/Format';

const USER_AGENT = 'LoveJournal-HarmonyOS/0.1.0';

export class QueryParam {
  key: string;
  value: string;

  constructor(key: string, value: string) {
    this.key = key;
    this.value = value;
  }
}

export class ApiOptions {
  query: QueryParam[] = [];
  body: Object | null = null;
  rawBody: string = '';
  idempotencyKey: string = '';
  bootstrapToken: string = '';
  ifMatch: string = '';
  contentType: string = 'application/json';
  readTimeoutMs: number = 30000;
}

type RequestHeaders = Record<string, string>;

class RawOutcome {
  status: number = 0;
  text: string = '';
  bytes: ArrayBuffer | null = null;
}

export class ApiClient {
  onSessionExpired: (() => void) | null = null;

  private methodOf(method: string): http.RequestMethod {
    const upper = method.toUpperCase();
    if (upper === 'POST') return http.RequestMethod.POST;
    if (upper === 'PUT') return http.RequestMethod.PUT;
    if (upper === 'DELETE') return http.RequestMethod.DELETE;
    // API 12's RequestMethod enum omits PATCH; the native HTTP engine still accepts the literal method.
    if (upper === 'PATCH') return 'PATCH' as http.RequestMethod;
    if (upper === 'HEAD') return http.RequestMethod.HEAD;
    if (upper === 'OPTIONS') return http.RequestMethod.OPTIONS;
    return http.RequestMethod.GET;
  }

  private isExempt(path: string): boolean {
    return path.startsWith('/auth/login') || path.startsWith('/auth/logout');
  }

  private notifyExpired(): void {
    const handler = this.onSessionExpired;
    if (handler !== null) {
      handler();
    }
  }

  private isCurrentSession(apiBase: string, cookieEpoch: number): boolean {
    return cookieEpoch >= 0 && ServerSettings.apiBase === apiBase &&
      CookieJar.epochFor(apiBase) === cookieEpoch;
  }

  private buildUrl(apiBase: string, path: string, query: QueryParam[]): string {
    if (apiBase.length === 0) {
      throw ApiError.serverNotConfigured();
    }
    const suffix = path.startsWith('/') ? path : '/' + path;
    let url = apiBase + suffix;
    if (query.length > 0) {
      const parts: string[] = [];
      for (const param of query) {
        parts.push(`${encodeURIComponent(param.key)}=${encodeURIComponent(param.value)}`);
      }
      url += '?' + parts.join('&');
    }
    return url;
  }

  private buildHeaders(
    cookie: string,
    contentType: string,
    idempotencyKey: string,
    bootstrapToken: string,
    ifMatch: string,
    accept: string = 'application/json'
  ): RequestHeaders {
    const headers: RequestHeaders = {
      'Accept': accept,
      'User-Agent': USER_AGENT
    };
    if (cookie.length > 0) {
      headers['Cookie'] = cookie;
    }
    if (contentType.length > 0) {
      headers['Content-Type'] = contentType;
    }
    if (idempotencyKey.length > 0) {
      headers['Idempotency-Key'] = idempotencyKey;
    }
    if (bootstrapToken.length > 0) {
      headers['X-Bootstrap-Token'] = bootstrapToken;
    }
    if (ifMatch.length > 0) {
      headers['If-Match'] = ifMatch;
    }
    return headers;
  }

  private async perform(
    method: string,
    url: string,
    headers: RequestHeaders,
    payload: string | ArrayBuffer | null,
    expectBinary: boolean,
    readTimeoutMs: number
  ): Promise<RawOutcome> {
    const client = http.createHttp();
    try {
      const httpOptions: http.HttpRequestOptions = {
        method: this.methodOf(method),
        header: headers,
        expectDataType: expectBinary ? http.HttpDataType.ARRAY_BUFFER : http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: readTimeoutMs,
        usingCache: false
      };
      if (payload !== null) {
        httpOptions.extraData = payload;
      }
      const response = await client.request(url, httpOptions);
      const outcome = new RawOutcome();
      outcome.status = Number(response.responseCode);
      if (typeof response.result === 'string') {
        outcome.text = response.result;
      } else if (response.result instanceof ArrayBuffer) {
        outcome.bytes = response.result;
      }
      return outcome;
    } catch (error) {
      if (error instanceof ApiError) {
        throw error;
      }
      throw ApiError.fromNetwork(error as BusinessErrorLike);
    } finally {
      client.destroy();
    }
  }

  private absorbFromResponse(apiBase: string, cookieEpoch: number, response: http.HttpResponse): void {
    if (apiBase.length === 0 || cookieEpoch < 0) {
      return;
    }
    const headerText = JSON.stringify(response.header ?? {});
    const rawCookies = response.cookies ?? '';
    CookieJar.absorb(apiBase, cookieEpoch, headerText, rawCookies);
  }

  private async executeRequest(method: string, path: string, options: ApiOptions): Promise<RawOutcome> {
    const apiBase = ServerSettings.apiBase;
    const cookieEpoch = CookieJar.epochFor(apiBase);
    const cookieHeader = CookieJar.headerFor(apiBase);
    const url = this.buildUrl(apiBase, path, options.query);
    const hasBody = options.body !== null || options.rawBody.length > 0;
    let payload: string | null = null;
    if (options.rawBody.length > 0) {
      payload = options.rawBody;
    } else if (options.body !== null) {
      payload = JSON.stringify(options.body);
    }
    const headers = this.buildHeaders(
      cookieHeader,
      hasBody ? options.contentType : '',
      options.idempotencyKey,
      options.bootstrapToken,
      options.ifMatch
    );
    const client = http.createHttp();
    try {
      const httpOptions: http.HttpRequestOptions = {
        method: this.methodOf(method),
        header: headers,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: options.readTimeoutMs,
        usingCache: false
      };
      if (payload !== null) {
        httpOptions.extraData = payload;
      }
      const response = await client.request(url, httpOptions);
      this.absorbFromResponse(apiBase, cookieEpoch, response);
      const outcome = new RawOutcome();
      outcome.status = Number(response.responseCode);
      outcome.text = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
      if (outcome.status < 200 || outcome.status >= 300) {
        const detail = ApiError.extractDetail(outcome.text);
        if (outcome.status === 401 && !this.isExempt(path) &&
          this.isCurrentSession(apiBase, cookieEpoch)) {
          this.notifyExpired();
        }
        throw ApiError.http(outcome.status, detail);
      }
      return outcome;
    } catch (error) {
      if (error instanceof ApiError) {
        throw error;
      }
      throw ApiError.fromNetwork(error as BusinessErrorLike);
    } finally {
      client.destroy();
    }
  }

  async request<T>(method: string, path: string, options?: ApiOptions): Promise<T> {
    const effective = options !== undefined ? options : new ApiOptions();
    const outcome = await this.executeRequest(method, path, effective);
    if (outcome.text.length === 0) {
      throw ApiError.decoding('empty response');
    }
    try {
      return JSON.parse(outcome.text) as T;
    } catch (error) {
      throw ApiError.decoding(outcome.text.slice(0, 200));
    }
  }

  async requestVoid(method: string, path: string, options?: ApiOptions): Promise<void> {
    const effective = options !== undefined ? options : new ApiOptions();
    await this.executeRequest(method, path, effective);
  }

  async get<T>(path: string, query: QueryParam[] = []): Promise<T> {
    const options = new ApiOptions();
    options.query = query;
    return this.request<T>('GET', path, options);
  }

  async getVoid(path: string, query: QueryParam[] = []): Promise<void> {
    const options = new ApiOptions();
    options.query = query;
    await this.requestVoid('GET', path, options);
  }

  async post<T>(path: string, body: Object | null = null, idempotencyKey: string = '', bootstrapToken: string = ''): Promise<T> {
    const options = new ApiOptions();
    options.body = body;
    options.idempotencyKey = idempotencyKey;
    options.bootstrapToken = bootstrapToken;
    return this.request<T>('POST', path, options);
  }

  async postVoid(path: string, body: Object | null = null, idempotencyKey: string = '', bootstrapToken: string = ''): Promise<void> {
    const options = new ApiOptions();
    options.body = body;
    options.idempotencyKey = idempotencyKey;
    options.bootstrapToken = bootstrapToken;
    await this.requestVoid('POST', path, options);
  }

  async put<T>(path: string, body: Object | null = null, ifMatch: string = ''): Promise<T> {
    const options = new ApiOptions();
    options.body = body;
    options.ifMatch = ifMatch;
    return this.request<T>('PUT', path, options);
  }

  async putVoid(path: string, body: Object | null = null): Promise<void> {
    const options = new ApiOptions();
    options.body = body;
    await this.requestVoid('PUT', path, options);
  }

  async patch<T>(path: string, body: Object): Promise<T> {
    const options = new ApiOptions();
    options.body = body;
    return this.request<T>('PATCH', path, options);
  }

  async patchVoid(path: string, body: Object): Promise<void> {
    const options = new ApiOptions();
    options.body = body;
    await this.requestVoid('PATCH', path, options);
  }

  async del<T>(path: string): Promise<T> {
    return this.request<T>('DELETE', path);
  }

  async delVoid(path: string): Promise<void> {
    await this.requestVoid('DELETE', path);
  }

  async requestVoidRaw(method: string, path: string, rawBody: string, idempotencyKey: string): Promise<void> {
    const options = new ApiOptions();
    options.rawBody = rawBody;
    options.idempotencyKey = idempotencyKey;
    await this.requestVoid(method, path, options);
  }

  async getBinaryAbsolute(absoluteUrl: string, withAuth: boolean): Promise<ArrayBuffer> {
    const apiBase = ServerSettings.apiBase;
    const sameServer = ServerAddress.origin(absoluteUrl) === ServerAddress.origin(apiBase);
    const cookie = withAuth && sameServer ? CookieJar.headerFor(apiBase) : '';
    const headers = this.buildHeaders(cookie, '', '', '', '', '*/*');
    const outcome = await this.perform('GET', absoluteUrl, headers, null, true, 60000);
    if (outcome.status < 200 || outcome.status >= 300) {
      throw ApiError.http(outcome.status, '');
    }
    if (outcome.bytes === null) {
      throw ApiError.decoding('empty binary response');
    }
    return outcome.bytes;
  }

  async checkHealth(candidateAddress: string): Promise<string> {
    const base = ServerAddress.healthBase(candidateAddress);
    if (base.length === 0) {
      throw ApiError.serverNotConfigured();
    }
    const headers = this.buildHeaders('', '', '', '', '', '*/*');
    const outcome = await this.perform('GET', base + '/health', headers, null, false, 15000);
    if (outcome.status === 404) {
      throw new ApiError('http', '服务器可达，但未找到健康检查接口（请确认端口为 :8000）', 404, '');
    }
    if (outcome.status < 200 || outcome.status >= 300) {
      throw ApiError.http(outcome.status, ApiError.extractDetail(outcome.text));
    }
    return '连接成功，后端运行正常';
  }

  async upload(path: string, bytes: ArrayBuffer, fileName: string, mimeType: string): Promise<UploadResult> {
    const text = await this.uploadRequest(path, bytes, fileName, mimeType, 300000);
    try {
      return JSON.parse(text) as UploadResult;
    } catch (error) {
      throw ApiError.decoding(text.slice(0, 200));
    }
  }

  async uploadMultipartVoid(path: string, bytes: ArrayBuffer, fileName: string, mimeType: string, timeoutMs: number = 3600000): Promise<void> {
    await this.uploadRequest(path, bytes, fileName, mimeType, timeoutMs);
  }

  private async uploadRequest(path: string, bytes: ArrayBuffer, fileName: string, mimeType: string, timeoutMs: number): Promise<string> {
    if (!/^[A-Za-z0-9!#$&^_.+-]+\/[A-Za-z0-9!#$&^_.+-]+$/.test(mimeType)) {
      throw ApiError.decoding('unsupported upload mime type');
    }
    const apiBase = ServerSettings.apiBase;
    const cookieEpoch = CookieJar.epochFor(apiBase);
    const cookieHeader = CookieJar.headerFor(apiBase);
    const url = this.buildUrl(apiBase, path, []);
    const boundary = `LoveJournal-${Ids.next()}`;
    const safeName = fileName.replace(/[\r\n"]/g, '_');
    const encoder = new util.TextEncoder();
    const head = encoder.encodeInto(
      `--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="${safeName}"\r\nContent-Type: ${mimeType}\r\n\r\n`
    );
    const tail = encoder.encodeInto(`\r\n--${boundary}--\r\n`);
    const bodyBytes = new Uint8Array(bytes);
    const combined = new Uint8Array(head.length + bodyBytes.length + tail.length);
    combined.set(head, 0);
    combined.set(bodyBytes, head.length);
    combined.set(tail, head.length + bodyBytes.length);
    const headers = this.buildHeaders(
      cookieHeader,
      `multipart/form-data; boundary=${boundary}`,
      '',
      '',
      ''
    );
    const client = http.createHttp();
    try {
      const httpOptions: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: combined.buffer,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: timeoutMs,
        usingCache: false
      };
      const response = await client.request(url, httpOptions);
      this.absorbFromResponse(apiBase, cookieEpoch, response);
      const status = Number(response.responseCode);
      const text = typeof response.result === 'string' ? response.result : '';
      if (status < 200 || status >= 300) {
        const detail = ApiError.extractDetail(text);
        if (status === 401 && this.isCurrentSession(apiBase, cookieEpoch)) {
          this.notifyExpired();
        }
        throw ApiError.http(status, detail);
      }
      return text;
    } catch (error) {
      if (error instanceof ApiError) {
        throw error;
      }
      throw ApiError.fromNetwork(error as BusinessErrorLike);
    } finally {
      client.destroy();
    }
  }
}
