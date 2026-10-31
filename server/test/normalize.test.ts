import test from 'node:test';
import assert from 'node:assert/strict';
import { ClaudeNormalizer } from '../src/adapters/claude/normalize.js';

test('normalization correlates deltas and complete messages without displaying result twice', () => {
  const parser = new ClaudeNormalizer();
  assert.deepEqual(parser.consume({ type: 'stream_event', event: { type: 'message_start', message: { id: 'm1' } } }), []);
  assert.deepEqual(parser.consume({ type: 'stream_event', event: { type: 'content_block_delta', delta: { type: 'text_delta', text: 'Hello' } } }), [{ type: 'message.delta', payload: { messageId: 'm1', text: 'Hello' } }]);
  const message = { type: 'assistant', message: { id: 'm1', content: [{ type: 'text', text: 'Hello' }, { type: 'tool_use', id: 't1', name: 'Read', input: { file_path: 'a.txt' } }] } };
  assert.deepEqual(parser.consume(message).map(event => event.type), ['message.completed', 'tool.started']);
  assert.deepEqual(parser.consume(message), []);
  assert.deepEqual(parser.consume({ type: 'assistant', message: { id: 'm1', content: [{ type: 'tool_use', id: 't2', name: 'Write', input: {} }] } }).map(event => event.type), ['tool.started']);
  assert.deepEqual(parser.consume({ type: 'result', result: 'Hello' }), []);
  assert.deepEqual(parser.consume({ type: 'unknown' }), []);
  assert.deepEqual(parser.consume({ ...message, parent_tool_use_id: 'subagent' }), []);
});

test('public thinking summaries stream independently, reconcile CLI block envelopes and exclude opaque fields', () => {
  const parser = new ClaudeNormalizer();
  const stream = (event: unknown) => parser.consume({ type: 'stream_event', event });
  stream({ type: 'message_start', message: { id: 'm1' } });
  assert.deepEqual(stream({ type: 'content_block_start', index: 7, content_block: { type: 'thinking', thinking: '' } }), []);
  assert.equal(stream({ type: 'content_block_delta', index: 7, delta: { type: 'thinking_delta', thinking: '检查边界。' } })[0]!.type, 'reasoning.delta');
  assert.deepEqual(stream({ type: 'content_block_delta', index: 7, delta: { type: 'signature_delta', signature: 'DO_NOT_STORE' } }), []);
  const completed = stream({ type: 'content_block_stop', index: 7 });
  assert.deepEqual(completed, [{ type: 'reasoning.completed', payload: { messageId: 'm1', blockIndex: 7, text: '检查边界。' } }]);
  const full = { type: 'assistant', message: { id: 'm1', content: [{ type: 'thinking', thinking: '检查边界。', signature: 'DO_NOT_STORE' }] } };
  assert.deepEqual(parser.consume(full), []);
  assert.deepEqual(parser.consume({ type: 'assistant', message: { id: 'm1', content: [{ type: 'text', text: '最终回复' }] } }).map(e => e.type), ['message.completed']);
  assert.deepEqual(stream({ type: 'content_block_start', index: 8, content_block: { type: 'redacted_thinking', data: 'DO_NOT_STORE' } }), []);
  assert.deepEqual(stream({ type: 'content_block_stop', index: 8 }), []);
  assert.deepEqual(parser.consume({ type: 'assistant', message: { id: 'm1', content: [{ type: 'redacted_thinking', data: 'DO_NOT_STORE' }] } }), []);
  const fallback = parser.consume({ type: 'assistant', message: { id: 'm2', content: [{ type: 'thinking', thinking: '可见摘要', signature: 'DO_NOT_STORE' }] } });
  assert.deepEqual(fallback, [{ type: 'reasoning.completed', payload: { messageId: 'm2', blockIndex: 0, text: '可见摘要' } }]);
  assert.ok(!JSON.stringify([...completed, ...fallback]).includes('DO_NOT_STORE'));
  assert.deepEqual(parser.consume({ ...full, parent_tool_use_id: 'subagent' }), []);
});
