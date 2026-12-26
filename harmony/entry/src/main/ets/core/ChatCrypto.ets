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

import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { Base64 } from './Base64';

export class CipherEnvelope {
  iv: string;
  ciphertext: string;

  constructor(iv: string, ciphertext: string) {
    this.iv = iv;
    this.ciphertext = ciphertext;
  }
}

export class VerifierBundle {
  iv: string;
  cipher: string;
  hash: string;

  constructor(iv: string, cipher: string, hash: string) {
    this.iv = iv;
    this.cipher = cipher;
    this.hash = hash;
  }
}

function encodeUtf8(value: string): Uint8Array {
  const encoder = new util.TextEncoder();
  return encoder.encodeInto(value);
}

function decodeUtf8(value: Uint8Array): string {
  const decoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  return decoder.decodeToString(value, { stream: false });
}

function concatBytes(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out = new Uint8Array(a.length + b.length);
  out.set(a, 0);
  out.set(b, a.length);
  return out;
}

export class ChatCrypto {
  static readonly verifierToken: string = 'cottage-chat::verify::v1';
  static readonly vaultVerifierToken: string = 'cottage-vault::verify::v1';
  static readonly defaultIterations: number = 210000;

  static randomBytes(length: number): Uint8Array {
    const random = cryptoFramework.createRandom();
    const blob: cryptoFramework.DataBlob = random.generateRandomSync(length);
    return blob.data;
  }

  static randomSaltBase64(): string {
    return Base64.encode(ChatCrypto.randomBytes(16));
  }

  static async deriveKey(passphrase: string, saltBase64: string, iterations: number = ChatCrypto.defaultIterations): Promise<cryptoFramework.SymKey> {
    const salt = Base64.decode(saltBase64);
    if (salt.length === 0) {
      throw new Error('invalid salt');
    }
    const spec: cryptoFramework.PBKDF2Spec = {
      algName: 'PBKDF2',
      password: passphrase,
      salt: salt,
      iterations: iterations,
      keySize: 32
    };
    const kdf = cryptoFramework.createKdf('PBKDF2|SHA256');
    const secret = await kdf.generateSecret(spec);
    const generator = cryptoFramework.createSymKeyGenerator('AES256');
    const keyBlob: cryptoFramework.DataBlob = { data: secret.data };
    return generator.convertKey(keyBlob);
  }

  static async encryptString(key: cryptoFramework.SymKey, plaintext: string, ivBase64?: string): Promise<CipherEnvelope> {
    let iv: Uint8Array;
    if (ivBase64 !== undefined && ivBase64.length > 0) {
      iv = Base64.decode(ivBase64);
    } else {
      iv = ChatCrypto.randomBytes(12);
    }
    if (iv.length !== 12) {
      throw new Error('invalid iv');
    }
    const plainBytes = encodeUtf8(plaintext);
    const cipher = cryptoFramework.createCipher('AES256|GCM|PKCS7');
    const params: cryptoFramework.GcmParamsSpec = {
      iv: { data: iv },
      aad: { data: new Uint8Array(0) },
      authTag: { data: new Uint8Array(16) },
      algName: 'GcmParamsSpec'
    };
    await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, key, params);
    const ciphertext = await cipher.update({ data: plainBytes });
    const authTag = await cipher.doFinal(null);
    if (authTag === null) {
      throw new Error('missing auth tag');
    }
    const combined = concatBytes(ciphertext.data, authTag.data);
    return new CipherEnvelope(Base64.encode(iv), Base64.encode(combined));
  }

  static async decryptString(key: cryptoFramework.SymKey, ivBase64: string, ciphertextBase64: string): Promise<string> {
    const iv = Base64.decode(ivBase64);
    const blob = Base64.decode(ciphertextBase64);
    if (iv.length !== 12 || blob.length <= 16) {
      throw new Error('invalid ciphertext envelope');
    }
    const ciphertext = blob.slice(0, blob.length - 16);
    const authTag = blob.slice(blob.length - 16);
    const cipher = cryptoFramework.createCipher('AES256|GCM|PKCS7');
    const params: cryptoFramework.GcmParamsSpec = {
      iv: { data: iv },
      aad: { data: new Uint8Array(0) },
      authTag: { data: authTag },
      algName: 'GcmParamsSpec'
    };
    await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, key, params);
    const plain = await cipher.update({ data: ciphertext });
    await cipher.doFinal(null);
    return decodeUtf8(plain.data);
  }

  static async sha256Hex(value: string): Promise<string> {
    const md = cryptoFramework.createMd('SHA256');
    await md.update({ data: encodeUtf8(value) });
    const digest = await md.digest();
    return Base64.hexOf(digest.data);
  }

  static async makeVerifier(key: cryptoFramework.SymKey, token: string = ChatCrypto.verifierToken): Promise<VerifierBundle> {
    const sealed = await ChatCrypto.encryptString(key, token);
    const hash = await ChatCrypto.sha256Hex(sealed.ciphertext);
    return new VerifierBundle(sealed.iv, sealed.ciphertext, hash);
  }

  static async makeProof(key: cryptoFramework.SymKey, token: string = ChatCrypto.verifierToken): Promise<CipherEnvelope> {
    const proofText = `${token}::proof::${Date.now()}`;
    return ChatCrypto.encryptString(key, proofText);
  }

  static async verifierMatches(
    key: cryptoFramework.SymKey,
    verifierIvBase64: string,
    verifierCipherBase64: string,
    token: string = ChatCrypto.verifierToken
  ): Promise<boolean> {
    try {
      const plain = await ChatCrypto.decryptString(key, verifierIvBase64, verifierCipherBase64);
      return plain === token;
    } catch (error) {
      return false;
    }
  }
}

export class Ids {
  static next(): string {
    return util.generateRandomUUID(true);
  }
}
