import type { AgentEvent } from '../../domain/types.js';

interface ThinkingBlock { messageId: string; index: number; text: string; complete: boolean }
// Provider JSON stays inside the adapter. Unknown message types are ignored.
export class ClaudeNormalizer {
  private messageId = '';
  private text = new Map<string, string>();
  private seenTools = new Set<string>();
  private thinking = new Map<string, ThinkingBlock>();
  private reasoning(block: ThinkingBlock, completed: boolean, text = block.text): AgentEvent {
    return { type: completed ? 'reasoning.completed' : 'reasoning.delta', payload: { messageId: block.messageId, blockIndex: block.index, text } };
  }
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  consume(value: Record<string, any>): AgentEvent[] {
    if (value.parent_tool_use_id) return [];
    if (value.type === 'stream_event') {
      const event = value.event;
      if (event?.type === 'message_start') this.messageId = event.message.id;
      const key = `${this.messageId}:${event?.index}`;
      if (this.messageId && event?.type === 'content_block_start' && event.content_block?.type === 'thinking' && Number.isSafeInteger(event.index) && event.index >= 0) {
        const block = { messageId: this.messageId, index: event.index, text: typeof event.content_block.thinking === 'string' ? event.content_block.thinking : '', complete: false };
        this.thinking.set(key, block);
        return block.text ? [this.reasoning(block, false)] : [];
      }
      const block = this.thinking.get(key);
      if (block && event?.type === 'content_block_delta' && event.delta?.type === 'thinking_delta' && typeof event.delta.thinking === 'string' && event.delta.thinking) {
        block.text += event.delta.thinking;
        return [this.reasoning(block, false, event.delta.thinking)];
      }
      if (block && event?.type === 'content_block_stop' && !block.complete) {
        block.complete = true;
        return block.text ? [this.reasoning(block, true)] : [];
      }
      if (event?.type === 'content_block_delta' && event.delta?.type === 'text_delta' && this.messageId) {
        return [{ type: 'message.delta', payload: { messageId: this.messageId, text: event.delta.text } }];
      }
    }
    if (value.type === 'assistant' && value.message?.id && Array.isArray(value.message.content)) {
      const id = value.message.id as string;
      const events: AgentEvent[] = [];
      for (const [index, content] of value.message.content.entries()) {
        if (content.type !== 'thinking' || typeof content.thinking !== 'string' || !content.thinking) continue;
        // CLI may emit one assistant envelope per block, so its array index can
        // differ from the streaming index. Match the existing public text first.
        const streamed = [...this.thinking.values()].find(block => block.messageId === id && block.text && (block.text === content.thinking || (!block.complete && content.thinking.startsWith(block.text))));
        const key = `${id}:${streamed?.index ?? index}`;
        const previous = this.thinking.get(key);
        if (previous?.complete && previous.text === content.thinking) continue;
        const block = { messageId: id, index: streamed?.index ?? index, text: content.thinking, complete: true };
        this.thinking.set(key, block);
        events.push(this.reasoning(block, true));
      }
      const text = value.message.content.filter((b: { type: string }) => b.type === 'text').map((b: { text: string }) => b.text).join('');
      const previous = this.text.get(id) ?? '';
      if (text && text !== previous && !previous.startsWith(text)) {
        const complete = text.startsWith(previous) ? text : previous + text;
        this.text.set(id, complete);
        events.push({ type: 'message.completed', payload: { messageId: id, text: complete } });
      }
      for (const block of value.message.content) {
        if (block.type === 'tool_use' && !this.seenTools.has(block.id)) {
          this.seenTools.add(block.id);
          events.push({ type: 'tool.started', payload: { toolUseId: block.id, toolName: block.name, input: block.input } });
        }
      }
      return events;
    }
    if (value.type === 'user' && Array.isArray(value.message?.content)) {
      return value.message.content.filter((b: { type: string }) => b.type === 'tool_result').map((block: { tool_use_id: string; content: unknown; is_error?: boolean }) => ({
        type: 'tool.completed', payload: { toolUseId: block.tool_use_id, content: block.content, isError: block.is_error ?? false },
      }));
    }
    return [];
  }
}
