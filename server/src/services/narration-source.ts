// Consume committed source text once; keep incomplete Markdown structures whole.
export class NarrationSource {
  private messages = new Map<string, { text: string; consumed: string; complete: boolean; correction: boolean }>();
  finish() { for (const message of this.messages.values()) message.complete = true; }
  update(id: string, text: string, complete: boolean) {
    const entry = this.messages.get(id) ?? { text: '', consumed: '', complete: false, correction: false };
    entry.text = complete ? text : entry.text + text;
    entry.complete = complete;
    if (!entry.text.startsWith(entry.consumed)) { entry.consumed = ''; entry.correction = true; }
    this.messages.set(id, entry);
  }
  take(): string {
    const parts: string[] = [];
    let total = 0;
    for (const entry of this.messages.values()) {
      const tail = entry.text.slice(entry.consumed.length);
      if (!tail) continue;
      const end = entry.complete ? tail.length : stableBoundary(tail);
      if (!end) break;
      let part = tail.slice(0,end);
      entry.consumed += part;
      if (part.length > 16000) part = part.slice(0,16000) + '\n（本段过长，详细代码或表格请在屏幕查看，不推测省略内容。）';
      parts.push((entry.correction ? '【原文更正：明确更正此前讲解】\n' : '') + part);
      entry.correction = false;
      total += part.length;
      if (total >= 6000) break;
    }
    return parts.join('\n\n').trim();
  }
}

export function stableBoundary(text: string) {
  let position = 0, boundary = 0, fence = '', table = false;
  for (const match of text.matchAll(/[^\n]*\n|[^\n]+$/g)) {
    const line = match[0], trimmed = line.trimStart();
    const marker = trimmed.match(/^(`{3,}|~{3,})/);
    if (fence) {
      if (marker && marker[1]![0] === fence[0] && marker[1]!.length >= fence.length && line.endsWith('\n')) { fence = ''; boundary = position + line.length; }
    } else if (marker) {
      boundary = position; fence = marker[1]!;
    } else if (trimmed.includes('|')) {
      if (!table) boundary = position;
      table = true;
    } else {
      if (table) { if (!line.endsWith('\n') && !trimmed.trim()) break; table = false; boundary = position; }
      if (line.endsWith('\n')) boundary = position + line.length;
      else for (const punctuation of line.matchAll(/[。！？!?；;][”」’"]?/g)) boundary = position + punctuation.index! + punctuation[0].length;
    }
    position += line.length;
  }
  return boundary;
}
