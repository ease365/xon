import { wireObject, wireText } from '../native-wire.js';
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
  consume(value: Record<string, unknown>): AgentEvent[] {
    if (value.parent_tool_use_id) return [];
    if (value.type === 'stream_event') {
      const event = wireObject(value.event);
      if (event.type === 'message_start') this.messageId = wireText(wireObject(event.message).id);
      const index = event.index;
      const key = this.messageId + ':' + index;
      if (this.messageId && event.type === 'content_block_start' &&
          typeof index === 'number' && Number.isSafeInteger(index) && index >= 0) {
        const content = wireObject(event.content_block ?? {});
        if (content.type === 'thinking') {
          const block = { messageId: this.messageId, index, text: typeof content.thinking === 'string' ? content.thinking : '', complete: false };
          this.thinking.set(key, block);
          return block.text ? [this.reasoning(block, false)] : [];
        }
      }
      const block = this.thinking.get(key);
      if (event.type === 'content_block_delta') {
        const delta = wireObject(event.delta);
        if (block && delta.type === 'thinking_delta' && typeof delta.thinking === 'string' && delta.thinking) {
          block.text += delta.thinking;
          return [this.reasoning(block, false, delta.thinking)];
        }
        if (delta.type === 'text_delta' && this.messageId) {
          return [{ type: 'message.delta', payload: { messageId: this.messageId, text: wireText(delta.text) } }];
        }
      }
      if (block && event?.type === 'content_block_stop' && !block.complete) {
        block.complete = true;
        return block.text ? [this.reasoning(block, true)] : [];
      }
    }
    if (value.type !== 'assistant' && value.type !== 'user') return [];
    const message = wireObject(value.message ?? {});
    if (!Array.isArray(message.content)) return [];
    const blocks = message.content.map(block => wireObject(block));
    if (value.type === 'assistant' && typeof message.id === 'string' && message.id) {
      const id = message.id;
      const events: AgentEvent[] = [];
      for (const [index, content] of blocks.entries()) {
        const text = content.thinking;
        if (content.type !== 'thinking' || typeof text !== 'string' || !text) continue;
        // CLI may emit one assistant envelope per block, so its array index can
        // differ from the streaming index. Match the existing public text first.
        const streamed = [...this.thinking.values()].find(block => block.messageId === id && block.text && (block.text === text || (!block.complete && text.startsWith(block.text))));
        const key = `${id}:${streamed?.index ?? index}`;
        const previous = this.thinking.get(key);
        if (previous?.complete && previous.text === text) continue;
        const block = { messageId: id, index: streamed?.index ?? index, text, complete: true };
        this.thinking.set(key, block);
        events.push(this.reasoning(block, true));
      }
      const text = blocks.filter(block => block.type === 'text').map(block => wireText(block.text)).join('');
      const previous = this.text.get(id) ?? '';
      if (text && text !== previous && !previous.startsWith(text)) {
        const complete = text.startsWith(previous) ? text : previous + text;
        this.text.set(id, complete);
        events.push({ type: 'message.completed', payload: { messageId: id, text: complete } });
      }
      for (const block of blocks) {
        if (block.type !== 'tool_use') continue;
        const toolUseId = wireText(block.id);
        if (this.seenTools.has(toolUseId)) continue;
        this.seenTools.add(toolUseId);
        events.push({ type: 'tool.started', payload: { toolUseId, toolName: wireText(block.name), input: block.input } });
      }
      return events;
    }
    if (value.type === 'user') {
      return blocks.filter(block => block.type === 'tool_result').map(block => ({
        type: 'tool.completed', payload: { toolUseId: wireText(block.tool_use_id), content: block.content, isError: block.is_error === true },
      }));
    }
    return [];
  }
}
