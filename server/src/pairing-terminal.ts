import { emitKeypressEvents, type Key } from 'node:readline';
import { setTimeout as wait } from 'node:timers/promises';
import qrcode from 'qrcode-terminal';
import type { Store } from './storage/store.js';

type PairingStatus = ReturnType<Store['pairingStatus']>;

export async function showPairing(payload: object, statusOf: () => PairingStatus, jsonOnly: boolean) {
  const { stdin, stdout } = process;
  const text = JSON.stringify(payload, null, 2);
  if (jsonOnly || !stdin.isTTY || !stdout.isTTY || process.env.TERM === 'dumb') {
    console.log(text);
    if (!jsonOnly) qrcode.generate(JSON.stringify(payload), { small: true });
    return;
  }

  let code = '';
  qrcode.generate(JSON.stringify(payload), { small: true }, rendered => { code = rendered.trimEnd(); });
  const rows = code.split('\n');
  const codeWidth = Math.max(...rows.map(row => row.length));
  const transport = 'transport' in payload && payload.transport === 'relay' ? 'Xon 中继' : '局域网';
  const stop = new AbortController();
  const cancel = () => stop.abort();
  let copyMode = false;
  const draw = () => {
    const fits = stdout.rows >= rows.length + 2 && stdout.columns >= codeWidth;
    let hint = 'P 查看配对文本 · Esc 退出等待';
    if (copyMode) hint = 'P 返回二维码 · Esc 退出等待';
    else if (!fits) hint = '放大终端可扫码，或复制下方配对文本 · Esc 退出等待';
    stdout.write(`\x1b[H\x1b[2J等待手机扫码配对（${transport} · 5 分钟内有效）\n${hint}\n${copyMode || !fits ? text : code}`);
  };
  const keypress = (_text: string, key: Key = {}) => {
    if (key.name === 'escape' || (key.ctrl && (key.name === 'c' || key.name === 'd'))) cancel();
    else if (key.name === 'p' && !key.ctrl && !key.meta) { copyMode = !copyMode; draw(); }
  };

  // The alternate screen keeps the code and copyable payload together and clears both on exit.
  const raw = stdin.isRaw;
  emitKeypressEvents(stdin);
  stdin.setRawMode(true);
  stdin.on('keypress', keypress);
  stdin.resume();
  stdout.on('resize', draw);
  process.on('SIGINT', cancel);
  process.on('SIGTERM', cancel);
  let result: Exclude<PairingStatus, 'waiting'> | 'cancelled' = 'cancelled';
  try {
    stdout.write('\x1b[?1049h\x1b[?25l');
    draw();
    while (!stop.signal.aborted) {
      const status = statusOf();
      if (status !== 'waiting') { result = status; break; }
      await wait(250, undefined, { signal: stop.signal }).catch(error => {
        if (!stop.signal.aborted) throw error;
      });
    }
  } finally {
    process.off('SIGTERM', cancel);
    process.off('SIGINT', cancel);
    stdout.off('resize', draw);
    stdin.off('keypress', keypress);
    stdin.setRawMode(raw);
    stdin.pause();
    stdout.write('\x1b[?25h\x1b[?1049l');
  }
  console.log({ paired: '✓ 手机已配对。', expired: '配对码已过期，请重新生成。', replaced: '配对码已被新生成的配对码替换。', cancelled: '已退出配对等待。' }[result]);
}
