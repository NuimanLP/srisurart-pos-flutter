// What the fake camera sees: a white box with a real EAN-13 barcode, as a video file for Chromium.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const digits = [...'885099932001'].map(Number);
digits.push((10 - (digits.reduce((sum, d, i) => sum + d * (i % 2 ? 3 : 1), 0) % 10)) % 10);
export const BARCODE = digits.join('');

const L = ['0001101', '0011001', '0010011', '0111101', '0100011', '0110001', '0101111', '0111011', '0110111', '0001011'];
const flip = (bits) => [...bits].map((b) => (b === '1' ? '0' : '1')).join('');
const R = L.map(flip);
const G = R.map((bits) => [...bits].reverse().join(''));
const PARITY = ['LLLLLL', 'LLGLGG', 'LLGGLG', 'LLGGGL', 'LGLLGG', 'LGGLLG', 'LGGGLL', 'LGLGLG', 'LGLGGL', 'LGGLGL'];
const [first, ...rest] = digits;
const left = rest.slice(0, 6).map((d, i) => (PARITY[first][i] === 'L' ? L : G)[d]);
const bars = `101${left.join('')}01010${rest.slice(6).map((d) => R[d]).join('')}101`;

const W = 1280, H = 720, BAR = 8;
const x0 = (W - bars.length * BAR) / 2;
const frame = Buffer.alloc((W * H * 3) / 2, 128); // grey, and no colour
for (let y = 60; y < H - 60; y++) {
  frame.fill(235, y * W + 140, (y + 1) * W - 140); // the box
  if (y < 200 || y >= 520) continue;
  for (let i = 0; i < bars.length; i++) if (bars[i] === '1') frame.fill(16, y * W + x0 + i * BAR, y * W + x0 + (i + 1) * BAR);
}

/** The video file; written for each worker. */
export function boxVideo() {
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'box-')), 'box.y4m');
  const one = Buffer.concat([Buffer.from('FRAME\n'), frame]);
  fs.writeFileSync(file, Buffer.concat([Buffer.from(`YUV4MPEG2 W${W} H${H} F10:1 Ip A1:1 C420\n`), one, one]));
  return file;
}
