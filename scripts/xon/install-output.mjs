const colors = process.stdout.isTTY && !process.env.NO_COLOR;
const blue = colors ? '\x1b[94m' : '', green = colors ? '\x1b[92m' : '', red = colors ? '\x1b[91m' : '', reset = colors ? '\x1b[0m' : '';

export function installMessage(message) {
  const color = message.startsWith('✓') ? green : message.startsWith('→') ? blue : '';
  console.log(`  ${color}${message}${reset}`);
}
export function installRule() { console.log(`${blue}${'─'.repeat(36)}${reset}`); }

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
