const rgb = { blue: '38;2;121;169;255', green: '38;2;126;231;135', yellow: '38;2;240;195;109', red: '38;2;255;123;114' };
const indexed = { blue: '38;5;75', green: '38;5;114', yellow: '38;5;221', red: '38;5;209' };
const ansi = { blue: '34', green: '32', yellow: '33', red: '31' };

export function installColors(env = process.env) {
  const term = env.TERM ?? '';
  if (env.COLORTERM === 'truecolor' || env.COLORTERM === '24bit' || /(?:direct|truecolor|24bit)$/.test(term)) return rgb;
  return term.includes('256color') ? indexed : ansi;
}

export function installDivider(output = process.stdout, env = process.env) {
  const fallback = /^[1-9]\d{0,2}$/.test(env.COLUMNS ?? '') ? Number(env.COLUMNS) : 80;
  const columns = output.isTTY ? (output.columns || fallback) : 80;
  return '─'.repeat(Math.max(1, Math.min(72, columns - 2)));
}

const colors = process.stdout.isTTY && !process.env.NO_COLOR;
const palette = installColors();
const blue = colors ? `\x1b[${palette.blue}m` : '';
const green = colors ? `\x1b[${palette.green}m` : '';
const red = colors ? `\x1b[${palette.red}m` : '';
const reset = colors ? '\x1b[0m' : '';

export function installMessage(message) {
  const color = message.startsWith('✓') ? green : message.startsWith('→') ? blue : '';
  console.log(`  ${color}${message}${reset}`);
}
export function installRule() { console.log(`${blue}${installDivider()}${reset}`); }

export async function installItem(label, action) {
  const interactive = process.stdout.isTTY && process.env.TERM !== 'dumb';
  let count = '';
  const render = (state, symbol, color, finished = false) => {
    if (!interactive && !finished) return;
    process.stdout.write(`${interactive ? '\r\x1b[2K' : ''}  ${color}${symbol}${reset} ${label} · ${state}${count}${finished ? '\n' : ''}`);
  };
  render('下载 / 校验中', '→', blue);
  try {
    await action((done, total) => { count = ` · ${done}/${total}`; render('下载 / 校验中', '→', blue); });
    render('完成', '✓', green, true);
  } catch (error) { render('失败', '!', red, true); throw error; }
}
