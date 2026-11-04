import { readFile, mkdir, appendFile, access } from 'node:fs/promises';
import { join, dirname, basename } from 'node:path';
import { homedir } from 'node:os';

export const shellQuote = value => "'" + value.replaceAll("'", "'\\''") + "'";
export async function configureShellPath(bin, { home = homedir(), shell = process.env.SHELL ?? '/bin/sh', config = process.env.XDG_CONFIG_HOME ?? join(home, '.config'), zdot = process.env.ZDOTDIR ?? home } = {}) {
  if (/[\r\n\0]/.test(bin)) throw new Error('命令路径不能包含换行。');
  let targets, line;
  switch (basename(shell)) {
    case 'zsh': targets = [join(zdot, '.zshenv')]; break;
    case 'bash': {
      let login = join(home, '.profile');
      for (const name of ['.bash_profile', '.bash_login', '.profile']) { try { await access(join(home, name)); login = join(home, name); break; } catch (e) { if (e.code !== 'ENOENT') throw e; } }
      targets = [join(home, '.bashrc'), login]; break;
    }
    case 'fish': targets = [join(config, 'fish/conf.d/xon.fish')]; line = `fish_add_path --path --move ${shellQuote(bin)}`; break;
    default: targets = [join(home, '.profile')];
  }
  line ??= `case ":$PATH:" in *:${shellQuote(bin)}:*) ;; *) export PATH=${shellQuote(bin)}:"$PATH" ;; esac`;
  const block = `# Added by Xon installer\n${line}\n`;
  for (const path of targets) {
    let text = ''; try { text = await readFile(path, 'utf8'); } catch (e) { if (e.code !== 'ENOENT') throw e; }
    if (text.includes(block)) continue;
    await mkdir(dirname(path), { recursive: true }); await appendFile(path, `\n${block}`, { mode: 0o600 });
  }
}
