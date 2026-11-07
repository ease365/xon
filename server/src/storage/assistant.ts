import { randomUUID } from 'node:crypto';
import type { DatabaseSync } from 'node:sqlite';
import { DomainError } from '../domain/types.js';
import { assistantBusyStatuses } from '../domain/assistant.js';
import type { AssistantAnswer, AssistantCall, AssistantSession, AssistantTask, AssistantTurn } from '../domain/assistant.js';

const parse = <T>(row: { data?: unknown } | undefined): T | undefined =>
  row ? JSON.parse(String(row.data)) as T : undefined;

export class AssistantRepository {
  constructor(private db: DatabaseSync) {}

  session(conversationId: string, deviceId: string): AssistantSession {
    this.db.prepare('INSERT OR IGNORE INTO assistant_sessions VALUES(?,?,?)').run(randomUUID(), conversationId, deviceId);
    return this.findSession(conversationId, deviceId)!;
  }
  findSession(conversationId: string, deviceId: string) {
    return this.db.prepare('SELECT * FROM assistant_sessions WHERE conversationId=? AND deviceId=?')
      .get(conversationId, deviceId) as unknown as AssistantSession | undefined;
  }
  ownedSession(id: string, deviceId: string): AssistantSession {
    const value = this.db.prepare('SELECT * FROM assistant_sessions WHERE id=? AND deviceId=?').get(id, deviceId);
    if (!value) throw new DomainError('assistant_session_not_found', 404);
    return value as unknown as AssistantSession;
  }
  turn(sessionId: string, id: string) {
    return parse<AssistantTurn>(this.db.prepare('SELECT data FROM assistant_turns WHERE sessionId=? AND id=?').get(sessionId, id));
  }
  saveTurn(turn: AssistantTurn) {
    this.db.prepare('INSERT INTO assistant_turns VALUES(?,?,?) ON CONFLICT(sessionId,id) DO UPDATE SET data=excluded.data')
      .run(turn.sessionId, turn.id, JSON.stringify(turn));
  }
  turns(sessionId: string, limit: number) {
    return this.db.prepare('SELECT data FROM assistant_turns WHERE sessionId=? ORDER BY rowid DESC LIMIT ?')
      .all(sessionId, limit).reverse().map(row => parse<AssistantTurn>(row)!);
  }
  task(id: string) {
    return parse<AssistantTask>(this.db.prepare('SELECT data FROM assistant_tasks WHERE id=?').get(id));
  }
  taskForRun(runId: string) {
    return parse<AssistantTask>(this.db.prepare('SELECT t.data FROM assistant_tasks t JOIN assistant_runs r ON r.taskId=t.id WHERE r.runId=?').get(runId));
  }
  saveTask(task: AssistantTask) {
    this.db.prepare('INSERT INTO assistant_tasks VALUES(?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET status=excluded.status,data=excluded.data')
      .run(task.id, task.sessionId, task.deviceId, task.status, JSON.stringify(task));
  }
  bindRun(taskId: string, runId: string, requestId: string, conversationId: string) {
    const task = this.task(taskId);
    if (!task || task.status !== 'queued' || task.requestId !== requestId || task.conversationId !== conversationId) {
      throw new DomainError('assistant_task_changed', 409);
    }
    this.linkRun(task.id, runId);
    this.saveTask({ ...task, status: 'running', runIds: [...task.runIds, runId] });
    this.changed(task.deviceId);
  }
  linkRun(taskId: string, runId: string) {
    this.db.prepare('INSERT INTO assistant_runs VALUES(?,?)').run(runId, taskId);
  }
  tasks(deviceId: string, conversationId?: string) {
    return this.db.prepare(`SELECT t.data FROM assistant_tasks t JOIN assistant_sessions s ON s.id=t.sessionId
      WHERE t.deviceId=? ${conversationId ? 'AND s.conversationId=?' : ''} ORDER BY t.rowid DESC LIMIT 100`)
      .all(deviceId, ...(conversationId ? [conversationId] : [])).map(row => parse<AssistantTask>(row)!);
  }
  queued() {
    return this.db.prepare("SELECT data FROM assistant_tasks WHERE status='queued' ORDER BY rowid")
      .all().map(row => parse<AssistantTask>(row)!);
  }
  busy(conversationId?: string, workspaceId?: string) {
    return !!this.db.prepare(`SELECT 1 FROM assistant_sessions s JOIN conversations c ON c.id=s.conversationId
      WHERE ${conversationId ? 'c.id=? AND' : ''} ${workspaceId ? 'c.workspaceId=? AND' : ''} (
        EXISTS (SELECT 1 FROM assistant_tasks t WHERE t.sessionId=s.id AND t.status IN ('queued','running','waiting','reviewing'))
        OR EXISTS (SELECT 1 FROM assistant_turns u WHERE u.sessionId=s.id AND json_extract(u.data,'$.status')='received')
      ) LIMIT 1`).get(...(conversationId ? [conversationId] : []), ...(workspaceId ? [workspaceId] : []));
  }
  call(id: string) {
    return parse<AssistantCall>(this.db.prepare('SELECT data FROM assistant_calls WHERE id=?').get(id));
  }
  callForSource(taskId: string, source: string) {
    return parse<AssistantCall>(this.db.prepare('SELECT data FROM assistant_calls WHERE taskId=? AND source=?').get(taskId, source));
  }
  saveCall(call: AssistantCall) {
    this.db.prepare('INSERT INTO assistant_calls VALUES(?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data')
      .run(call.id, call.taskId, call.deviceId, call.source, JSON.stringify(call));
  }
  callsForTask(taskId: string) {
    return this.db.prepare('SELECT data FROM assistant_calls WHERE taskId=? ORDER BY rowid DESC')
      .all(taskId).map(row => parse<AssistantCall>(row)!);
  }
  calls(deviceId: string) {
    return this.db.prepare('SELECT data FROM assistant_calls WHERE deviceId=? ORDER BY rowid DESC LIMIT 100')
      .all(deviceId).map(row => parse<AssistantCall>(row)!);
  }
  saveAnswer(answer: AssistantAnswer) {
    this.db.prepare('INSERT INTO assistant_answers VALUES(?,?,?)').run(answer.interactionId, answer.taskId, JSON.stringify(answer));
  }
  answers(taskId: string) {
    return this.db.prepare('SELECT data FROM assistant_answers WHERE taskId=? ORDER BY rowid')
      .all(taskId).map(row => parse<AssistantAnswer>(row)!);
  }
  changed(deviceId: string) {
    this.db.prepare('INSERT INTO assistant_events(deviceId) VALUES(?)').run(deviceId);
    this.db.prepare('DELETE FROM assistant_events WHERE deviceId=? AND seq <= COALESCE((SELECT seq FROM assistant_events WHERE deviceId=? ORDER BY seq DESC LIMIT 1 OFFSET 1000),0)')
      .run(deviceId, deviceId);
  }
  cursor(deviceId: string) {
    return Number(this.db.prepare('SELECT COALESCE(MAX(seq),0) AS seq FROM assistant_events WHERE deviceId=?').get(deviceId)?.seq ?? 0);
  }
  events(deviceId: string, after: number) {
    return this.db.prepare('SELECT seq FROM assistant_events WHERE deviceId=? AND seq>? ORDER BY seq').all(deviceId, after);
  }
  recover() {
    const devices = new Set<string>();
    for (const row of this.db.prepare(`SELECT data FROM assistant_tasks WHERE status IN (${assistantBusyStatuses.map(() => '?').join(',')})`).all(...assistantBusyStatuses)) {
      const task = parse<AssistantTask>(row)!;
      this.saveTask({ ...task, status: 'interrupted', summary: '电脑端服务已重启，等待你确认续办。' });
      devices.add(task.deviceId);
    }
    for (const row of this.db.prepare("SELECT u.data,s.deviceId FROM assistant_turns u JOIN assistant_sessions s ON s.id=u.sessionId WHERE json_extract(u.data,'$.status')='received'").all()) {
      this.saveTurn({ ...parse<AssistantTurn>(row)!, status: 'interrupted' });
      devices.add(String(row.deviceId));
    }
    for (const row of this.db.prepare("SELECT data FROM assistant_calls WHERE json_extract(data,'$.status') IN ('offered','accepted')").all()) {
      const call = parse<AssistantCall>(row)!;
      this.saveCall({ ...call, status: 'declined' });
      devices.add(call.deviceId);
    }
    for (const device of devices) this.changed(device);
  }
}
