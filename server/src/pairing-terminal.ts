import { emitKeypressEvents, type Key } from 'node:readline';
import { setTimeout as wait } from 'node:timers/promises';
import qrcode from 'qrcode-terminal';
import type { Store } from './storage/store.js';

type PairingStatus = ReturnType<Store['pairingStatus']>;

export async function showPairing(payload: object, statusOf: () => PairingStatus) {
  const { stdin, stdout } = process;
  const encoded = JSON.stringify(payload);
  if (!stdin.isTTY || !stdout.isTTY || process.env.TERM === 'dumb') {
    qrcode.generate(encoded, { small: true });
    return;
  }

  let code = '';
  qrcode.generate(encoded, { small: true }, rendered => { code = rendered.trimEnd(); });
  const rows = code.split('\n');
  const codeWidth = Math.max(...rows.map(row => row.length));
  const requiredRows = rows.length + 2;
  const transport = 'transport' in payload && payload.transport === 'relay' ? 'Xon 中继' : '局域网';
  const stop = new AbortController();
  const cancel = () => stop.abort();
  const draw = () => {
    const fits = stdout.rows >= requiredRows && stdout.columns >= codeWidth;
    const hint = fits
      ? '用手机 Xon 扫描下方二维码'
      : `请放大终端以显示二维码（至少 ${codeWidth} 列 × ${requiredRows} 行）`;
    stdout.write(`\x1b[H\x1b[2J等待手机扫码配对（${transport} · 5 分钟内有效）\n${hint} · Esc 退出等待${fits ? `\n${code}` : ''}`);
  };
  const keypress = (_text: string, key: Key = {}) => {
    if (key.name === 'escape' || (key.ctrl && (key.name === 'c' || key.name === 'd'))) cancel();
  };

  // The alternate screen clears the pairing code when the command exits.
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
