import { emitKeypressEvents } from 'node:readline';
import { installColors, installDivider } from './install-output.mjs';

export class SetupCancelled extends Error {
  constructor() { super('配置已取消；已保存的配置会保留，稍后可运行 xon setup。'); }
}
export function terminalUI({ input = process.stdin, output = process.stdout, env = process.env } = {}) {
  const { blue, green, yellow } = installColors(env);
  const color = output.isTTY && env.TERM !== 'dumb' && !env.NO_COLOR;
  const paint = (code, text) => color ? `\x1b[${code}m${text}\x1b[0m` : text;
  const line = (text = '') => output.write(text + '\n');
  const width = () => Math.max(10, Math.min((output.columns ?? 80) - 1, 76));
  const wrapStyled = parts => {
    const rows = [''], limit = width();
    let used = 0;
    for (const [text, style] of parts) {
      let segment = '';
      const flush = () => {
        if (segment) rows[rows.length - 1] += style ? paint(style, segment) : segment;
        segment = '';
      };
      for (const character of text) {
        const code = character.codePointAt(0);
        const size = /\p{Mark}/u.test(character) ? 0 : code >= 0x1100 && (code <= 0x115f || code >= 0x2e80 && code <= 0xa4cf || code >= 0xac00 && code <= 0xd7af || code >= 0xf900 && code <= 0xfaff || code >= 0xfe10 && code <= 0xfe6f || code >= 0xff00 && code <= 0xff60 || code >= 0x1f300) ? 2 : 1;
        if (used + size > limit) { flush(); rows.push(''); used = 0; }
        segment += character; used += size;
      }
      flush();
    }
    return rows;
  };
  const wrap = text => wrapStyled([[text]]);
  const banner = (title, subtitle) => {
    const divider = paint(blue, installDivider(output, env));
    line();
    line(divider);
    line();
    line(`  ${paint(blue, 'XON')}  ${title}`);
    line(`  ${subtitle}`);
    line();
    line(divider);
  };
  const step = (number, title, hint) => {
    line();
    line(`${paint(blue, `[${number}]`)} ${title}`);
    if (hint) line(`  ${paint('2', hint)}`);
  };
  const status = (text, ok = true) => line(`  ${paint(ok ? green : yellow, ok ? '✓' : '○')} ${text}`);
  const detail = (text = '') => line(text ? `  ${text.startsWith('→ ') ? paint(blue, '→') + text.slice(1) : text}` : '');
  async function read({ label, choices, defaultValue = '', secret = false, selected = 0 }) {
    if (!input.isTTY) throw new Error('配置向导需要终端；自动化请提供 --host/--port/--no-voice。');
    let text = '', index = selected, rendered = 0, drawn = false;
    const plain = env.TERM === 'dumb';
    const compact = width() < 42;
    const draw = () => {
      if (plain && drawn) {
        if (choices) line(`  已选 ${index + 1}. ${choices[index].label}`);
        return;
      }
      if (drawn) output.write((rendered ? `\x1b[${rendered}A` : '') + '\r\x1b[J');
      drawn = true;
      if (!choices && !secret && defaultValue) {
        const rows = wrapStyled([
          ['  '], [label, '1'], ['  按 Enter 使用默认 ', '2'], [defaultValue, `1;${blue}`],
          [' · 输入可修改', '2'], ['  › ', blue], [text],
        ]);
        rows.slice(0, -1).forEach(line);
        output.write(rows.at(-1));
        rendered = rows.length - 1;
        return;
      }
      const labels = wrap(`  ${label}`); labels.forEach(row => line(paint('1', row)));
      if (choices) {
        const hints = wrap(compact ? '  编号 / ↑↓，Enter 确认；Esc 取消' : '  ↑↓ 选择 · Enter 确认 · Esc / Ctrl+C 退出');
        hints.forEach(row => line(paint('2', row)));
        rendered = labels.length + hints.length;
        choices.forEach((choice, i) => {
          const rows = wrap(`${i === index ? '  ›' : '   '} ${i + 1}. ${choice.label}`);
          rows.forEach(row => line(i === index ? paint(blue, row) : row)); rendered += rows.length;
        });
      } else {
        const value = secret ? '*'.repeat(Math.min([...text].length, 60)) : text;
        const rows = wrap(`  ${value}`);
        rows.slice(0, -1).forEach(row => line(row)); output.write(rows.at(-1));
        rendered = labels.length + rows.length - 1;
      }
    };
    emitKeypressEvents(input);
    const previousRaw = input.isRaw;
    input.setRawMode(true); input.resume();
    if (!plain) output.write(choices || secret ? '\x1b[?25l' : '\x1b[?25h');
    draw();
    return new Promise((resolve, reject) => {
      const done = (error, value) => {
        input.removeListener('keypress', keypress);
        input.setRawMode(previousRaw ?? false); input.pause();
        if (!plain) output.write('\x1b[?25h');
        if (!choices) line();
        if (error) { line(`  ${paint(yellow, '配置已取消。')}`); reject(error); }
        else { if (choices) status(`${label} ${choices[index].label}`); resolve(value); }
      };
      const keypress = (chunk, key = {}) => {
        if ((key.ctrl && key.name === 'c') || key.name === 'escape' || (key.ctrl && key.name === 'd')) return done(new SetupCancelled());
        if (key.name === 'return' || key.name === 'enter' || (choices && key.name === 'space')) return done(null, choices ? choices[index].value : text || defaultValue);
        if (choices) {
          if (key.name === 'up') index = (index + choices.length - 1) % choices.length;
          else if (key.name === 'down') index = (index + 1) % choices.length;
          else if (/^[1-9]$/.test(chunk ?? '') && Number(chunk) <= choices.length) index = Number(chunk) - 1;
          else return;
        } else if (key.name === 'backspace') { if (plain && text) output.write('\b \b'); text = [...text].slice(0, -1).join(''); }
        else if (chunk && !key.ctrl && !key.meta && !/[\x00-\x1f\x7f\x1b]/.test(chunk)) { text += chunk; if (plain) output.write(secret ? '*'.repeat([...chunk].length) : chunk); }
        else return;
        // Redraw only our current prompt; secrets never enter the output stream.
        draw();
      };
      input.on('keypress', keypress);
    });
  }
  return { banner, step, status, line: detail, ask: (label, defaultValue = '') => read({ label, defaultValue }), secret: label => read({ label, secret: true }), select: (label, choices, selected = 0) => read({ label, choices, selected }), close() { if (env.TERM !== 'dumb') output.write('\x1b[?25h'); } };
}
