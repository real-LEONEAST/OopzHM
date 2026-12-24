// 本地二维码生成：QR Code Model 2、Version 5、纠错等级 L、字节模式、掩码 0。
// 容量 106 字节，足以容纳 Oopz 登录二维码（https://m.oopz.cn/login/auth?code=...，约 70 字节）。
// 不依赖扫码 SDK 或网络服务。

import { util } from '@kit.ArkTS';

export const QR_SIZE: number = 37;
const QR_DATA_CODEWORDS: number = 108;
const QR_ECC_CODEWORDS: number = 26;
const QR_MASK_PATTERN: number = 0;

function buildExp(): Uint8Array {
  const exp = new Uint8Array(512);
  let x = 1;
  for (let i = 0; i < 255; i++) {
    exp[i] = x;
    x = (x << 1) ^ ((x & 0x80) !== 0 ? 0x11D : 0);
    x &= 0xFF;
  }
  for (let i = 255; i < 512; i++) {
    exp[i] = exp[i - 255];
  }
  return exp;
}

function buildLog(): Uint8Array {
  const log = new Uint8Array(256);
  let x = 1;
  for (let i = 0; i < 255; i++) {
    log[x] = i;
    x = (x << 1) ^ ((x & 0x80) !== 0 ? 0x11D : 0);
    x &= 0xFF;
  }
  return log;
}

const GF_EXP: Uint8Array = buildExp();
const GF_LOG: Uint8Array = buildLog();

function gfMul(a: number, b: number): number {
  if (a === 0 || b === 0) {
    return 0;
  }
  return GF_EXP[GF_LOG[a] + GF_LOG[b]];
}

// 生成多项式 ∏(x - α^i)，系数按高次到低次排列。
function rsGenerator(degree: number): number[] {
  let gen: number[] = [1];
  for (let i = 0; i < degree; i++) {
    const next: number[] = [];
    for (let j = 0; j <= gen.length; j++) {
      next.push(0);
    }
    const factor = GF_EXP[i];
    for (let j = 0; j < gen.length; j++) {
      next[j] ^= gen[j];
      next[j + 1] ^= gfMul(gen[j], factor);
    }
    gen = next;
  }
  return gen;
}

function rsRemainder(data: Uint8Array): Uint8Array {
  const degree = QR_ECC_CODEWORDS;
  const gen = rsGenerator(degree);
  const rem: number[] = [];
  for (let i = 0; i < degree; i++) {
    rem.push(0);
  }
  for (let i = 0; i < data.length; i++) {
    const factor = data[i] ^ rem[0];
    for (let j = 0; j < degree - 1; j++) {
      rem[j] = rem[j + 1] ^ gfMul(gen[j + 1], factor);
    }
    rem[degree - 1] = gfMul(gen[degree], factor);
  }
  const out = new Uint8Array(degree);
  for (let i = 0; i < degree; i++) {
    out[i] = rem[i];
  }
  return out;
}

function appendBits(bits: number[], value: number, length: number): void {
  for (let i = length - 1; i >= 0; i--) {
    bits.push((value >>> i) & 1);
  }
}

function buildCodewords(payload: Uint8Array): Uint8Array {
  const capacityBits = QR_DATA_CODEWORDS * 8;
  const bits: number[] = [];
  appendBits(bits, 0b0100, 4); // 字节模式
  appendBits(bits, payload.length, 8); // Version 1–9 的字符计数为 8 位
  for (let i = 0; i < payload.length; i++) {
    appendBits(bits, payload[i], 8);
  }
  const terminator = Math.min(4, capacityBits - bits.length);
  for (let i = 0; i < terminator; i++) {
    bits.push(0);
  }
  while (bits.length % 8 !== 0) {
    bits.push(0);
  }
  const data: number[] = [];
  for (let i = 0; i < bits.length; i += 8) {
    let value = 0;
    for (let j = 0; j < 8; j++) {
      value = (value << 1) | bits[i + j];
    }
    data.push(value);
  }
  let pad = 0;
  while (data.length < QR_DATA_CODEWORDS) {
    data.push(pad % 2 === 0 ? 0xEC : 0x11);
    pad++;
  }
  const dataBytes = new Uint8Array(QR_DATA_CODEWORDS);
  for (let i = 0; i < QR_DATA_CODEWORDS; i++) {
    dataBytes[i] = data[i];
  }
  const ecc = rsRemainder(dataBytes);
  const out = new Uint8Array(QR_DATA_CODEWORDS + QR_ECC_CODEWORDS);
  out.set(dataBytes, 0);
  out.set(ecc, QR_DATA_CODEWORDS);
  return out;
}

function drawFinder(modules: boolean[][], func: boolean[][], top: number, left: number): void {
  for (let dr = -1; dr <= 7; dr++) {
    for (let dc = -1; dc <= 7; dc++) {
      const r = top + dr;
      const c = left + dc;
      if (r < 0 || r >= QR_SIZE || c < 0 || c >= QR_SIZE) {
        continue;
      }
      func[r][c] = true;
      const inCore = dr >= 0 && dr <= 6 && dc >= 0 && dc <= 6;
      const ring = dr === 0 || dr === 6 || dc === 0 || dc === 6;
      const center = dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4;
      modules[r][c] = inCore && (ring || center);
    }
  }
}

function drawAlignment(modules: boolean[][], func: boolean[][], centerRow: number, centerCol: number): void {
  for (let dr = -2; dr <= 2; dr++) {
    for (let dc = -2; dc <= 2; dc++) {
      const r = centerRow + dr;
      const c = centerCol + dc;
      func[r][c] = true;
      const distance = Math.max(Math.abs(dr), Math.abs(dc));
      modules[r][c] = distance !== 1;
    }
  }
}

function reserveFormat(modules: boolean[][], func: boolean[][]): void {
  for (let i = 0; i < 15; i++) {
    let r = 0;
    if (i < 6) {
      r = i;
    } else if (i < 8) {
      r = i + 1;
    } else {
      r = QR_SIZE - 15 + i;
    }
    func[r][8] = true;
    let c = 0;
    if (i < 8) {
      c = QR_SIZE - i - 1;
    } else if (i === 8) {
      c = 7;
    } else {
      c = 14 - i;
    }
    func[8][c] = true;
  }
  // 固定深色模块
  func[QR_SIZE - 8][8] = true;
  modules[QR_SIZE - 8][8] = true;
}

function formatBits(): number {
  // 纠错等级 L = 01，掩码 000
  const data = (0b01 << 3) | QR_MASK_PATTERN;
  let rem = data;
  for (let i = 0; i < 10; i++) {
    rem = (rem << 1) ^ (((rem >>> 9) & 1) !== 0 ? 0x537 : 0);
  }
  return ((data << 10) | rem) ^ 0x5412;
}

function placeFormat(modules: boolean[][]): void {
  const bits = formatBits();
  for (let i = 0; i < 15; i++) {
    const dark = ((bits >>> i) & 1) === 1;
    let r = 0;
    if (i < 6) {
      r = i;
    } else if (i < 8) {
      r = i + 1;
    } else {
      r = QR_SIZE - 15 + i;
    }
    modules[r][8] = dark;
    let c = 0;
    if (i < 8) {
      c = QR_SIZE - i - 1;
    } else if (i === 8) {
      c = 7;
    } else {
      c = 14 - i;
    }
    modules[8][c] = dark;
  }
}

/**
 * 将文本编码为二维码模块矩阵。true 表示深色模块；矩阵不含四周静区。
 * 文本超过 Version 5-L 的 106 字节容量时抛出错误。
 */
export function encodeQrCode(text: string): boolean[][] {
  const payload = new util.TextEncoder().encodeInto(text);
  if (payload.length > 106) {
    throw new Error('二维码内容超过容量');
  }
  const modules: boolean[][] = [];
  const func: boolean[][] = [];
  for (let r = 0; r < QR_SIZE; r++) {
    const moduleRow: boolean[] = [];
    const funcRow: boolean[] = [];
    for (let c = 0; c < QR_SIZE; c++) {
      moduleRow.push(false);
      funcRow.push(false);
    }
    modules.push(moduleRow);
    func.push(funcRow);
  }

  drawFinder(modules, func, 0, 0);
  drawFinder(modules, func, 0, QR_SIZE - 7);
  drawFinder(modules, func, QR_SIZE - 7, 0);
  drawAlignment(modules, func, 30, 30);

  for (let i = 0; i < QR_SIZE; i++) {
    if (!func[6][i]) {
      func[6][i] = true;
      modules[6][i] = i % 2 === 0;
    }
    if (!func[i][6]) {
      func[i][6] = true;
      modules[i][6] = i % 2 === 0;
    }
  }
  reserveFormat(modules, func);

  const codewords = buildCodewords(payload);
  const totalBits = codewords.length * 8;
  let bitIndex = 0;
  let upward = true;
  let right = QR_SIZE - 1;
  while (right >= 1) {
    if (right === 6) {
      right = 5;
    }
    for (let step = 0; step < QR_SIZE; step++) {
      const row = upward ? QR_SIZE - 1 - step : step;
      for (let offset = 0; offset < 2; offset++) {
        const col = right - offset;
        if (func[row][col]) {
          continue;
        }
        let dark = false;
        if (bitIndex < totalBits) {
          const cw = codewords[bitIndex >>> 3];
          dark = ((cw >>> (7 - (bitIndex & 7))) & 1) === 1;
        }
        bitIndex++;
        if (QR_MASK_PATTERN === 0 && (row + col) % 2 === 0) {
          dark = !dark;
        }
        modules[row][col] = dark;
      }
    }
    upward = !upward;
    right -= 2;
  }
  placeFormat(modules);
  return modules;
}
