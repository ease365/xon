import { once } from 'node:events';
import { lstat, rmdir } from 'node:fs/promises';
import { createServer, type Socket } from 'node:net';
import { dirname } from 'node:path';
import type { Coordinator } from '../domain/coordinator.js';

/** The private socket connection holds the reservation until the manager exits. */
export async function listenForIdleShutdown(path: string, coordinator: Coordinator) {
  const directory = dirname(path);
  const info = await lstat(directory);
  if (!info.isDirectory() || info.uid !== process.getuid?.() || (info.mode & 0o077) !== 0) {
    throw new Error('Invalid managed service socket directory');
  }
  const clients = new Set<Socket>();
  const server = createServer(socket => {
    clients.add(socket);
    socket.once('close', () => clients.delete(socket));
    socket.on('error', () => socket.destroy());
    socket.on('data', () => socket.destroy());
    let release: (() => void) | undefined;
    try { release = coordinator.reserveIdleShutdown(); }
    catch { socket.end('e'); return; }
    if (!release) { socket.end('b'); return; }
    socket.once('close', release);
    socket.write('r');
  });
  server.listen(path);
  await once(server, 'listening');
  // The management listener must not keep a closed application alive.
  server.unref();
  const close = () => {
    for (const socket of clients) socket.destroy();
    server.close(() => { void rmdir(directory).catch(() => {}); });
  };
  server.on('error', close);
  return close;
}
