import { connect, isIP } from 'node:net';
import type { WebSocket } from 'ws';
import type { RTCDataChannel, RTCPeerConnection } from 'werift';

type Target = { host: string; port: number };
type Policy = { enabled: boolean; stun?: string };
const channelLabel = 'xon-tls-v1';
const frameSize = 16 * 1024;
const windowSize = 256 * 1024;
const [dataFrame, creditFrame, finFrame] = [1, 2, 3];

function streamTls(channel: RTCDataChannel, target: Target, release: () => void) {
  const local = connect({ ...target, allowHalfOpen: true });
  let closed = false, ready = false, localEnded = false, remoteEnded = false, finSent = false;
  let outgoingCredit = 0, incomingCredit = 0;
  let pending: Buffer | undefined;
  const timeout = setTimeout(() => close(), 3000);
  const close = () => {
    if (closed) return;
    closed = true;
    clearTimeout(timeout);
    local.destroy();
    channel.close();
    release();
  };
  const send = (bytes: Buffer) => {
    if (closed || channel.readyState !== 'open' || channel.bufferedAmount > windowSize * 2) { close(); return; }
    try { channel.send(bytes); } catch { close(); }
  };
  const grant = (count: number) => {
    incomingCredit += count;
    const bytes = Buffer.alloc(5);
    bytes[0] = creditFrame;
    bytes.writeUInt32BE(count, 1);
    send(bytes);
  };
  const start = () => {
    if (ready || local.connecting || channel.readyState !== 'open') return;
    ready = true;
    clearTimeout(timeout);
    grant(windowSize);
  };
  const flush = () => {
    while (!closed && pending?.length && outgoingCredit > 0) {
      const n = Math.min(pending.length, outgoingCredit, frameSize);
      outgoingCredit -= n;
      send(Buffer.concat([Buffer.from([dataFrame]), pending.subarray(0, n)]));
      pending = pending.subarray(n);
    }
    if (!closed && !pending?.length) {
      pending = undefined;
      if (!localEnded) local.resume();
      else if (!finSent) { finSent = true; send(Buffer.from([finFrame])); }
    }
  };

  channel.stateChanged.subscribe(state => {
    if (state === 'open') start();
    if (state === 'closing' || state === 'closed') close();
  });
  channel.error.subscribe(close);
  channel.onMessage.subscribe(frame => {
    if (closed) return;
    if (!Buffer.isBuffer(frame) || !frame.length) { close(); return; }
    if (frame[0] === creditFrame && frame.length === 5) {
      const count = frame.readUInt32BE(1);
      if (!count || outgoingCredit + count > windowSize) { close(); return; }
      outgoingCredit += count;
      flush();
    } else if (frame[0] === dataFrame && ready && !remoteEnded && frame.length > 1 && frame.length <= frameSize + 1 && frame.length - 1 <= incomingCredit) {
      const bytes = frame.subarray(1);
      incomingCredit -= bytes.length;
      local.write(bytes, error => {
        if (error) close();
        else if (!closed && !remoteEnded) grant(bytes.length);
      });
    } else if (frame[0] === finFrame && frame.length === 1 && ready && !remoteEnded) {
      remoteEnded = true;
      local.end();
    } else close();
  });
  local.on('connect', start);
  local.on('error', close);
  local.on('close', () => { if (!localEnded || !remoteEnded) close(); });
  local.on('data', bytes => {
    local.pause();
    pending = Buffer.isBuffer(bytes) ? bytes : Buffer.from(bytes);
    flush();
  });
  local.on('end', () => {
    localEnded = true;
    flush();
  });
  return close;
}

function offerSdp(sdp: unknown) {
  if (typeof sdp !== 'string' || Buffer.byteLength(sdp) > 32_000) throw new Error('invalid_p2p_offer');
  const lines = sdp.split(/\r?\n/);
  const media = lines.filter(line => line.startsWith('m='));
  if (media.length !== 1 || !/^m=application \d+ UDP\/DTLS\/SCTP webrtc-datachannel$/.test(media[0] ?? '')) throw new Error('invalid_p2p_offer');
  const candidates = lines.filter(line => line.startsWith('a=candidate:'));
  if (candidates.length > 32) throw new Error('invalid_p2p_offer');
  return lines.filter(line => {
    if (!line.startsWith('a=candidate:')) return true;
    const [, , protocol, , address = '', port, , kind = ''] = line.split(' ');
    return protocol?.toLowerCase() === 'udp' && ['host', 'srflx', 'prflx'].includes(kind) &&
      isIP(address) && Number(port) > 0 && Number(port) <= 65535 &&
      !/^(127\.|0\.|169\.254\.|22[4-9]\.|23\d\.|24\d\.|25\d\.|::|fe[89ab]|ff)/i.test(address);
  }).join('\r\n');
}

export class P2pService {
  private readonly sessions = new Map<string, () => void>();
  constructor(private readonly target: Target, private readonly policy: () => Policy, private readonly directOrigin?: string) {}

  info() {
    const { enabled, stun } = this.policy();
    return enabled ? { v: 1, ...(stun ? { stun } : {}), ...(this.directOrigin ? { directOrigin: this.directOrigin } : {}) } : undefined;
  }

  close() {
    for (const close of this.sessions.values()) close();
  }

  signal(ws: WebSocket, device: string, authorized: () => boolean) {
    const policy = this.info();
    const previous = this.sessions.get(device);
    if (!policy || !authorized() || (!previous && this.sessions.size >= 8)) {
      ws.close(1008, 'p2p_unavailable');
      return;
    }
    // A device can move networks before its old UDP association times out.
    previous?.();
    let peer: RTCPeerConnection | undefined;
    let closed = false, established = false, bootstrap = false;
    const streams = new Set<() => void>();
    const deadline = setTimeout(() => close(), 10_000);
    const authorization = setInterval(() => { if (!authorized()) close(); }, 1000);
    authorization.unref();
    const close = () => {
      if (closed) return;
      closed = true;
      clearTimeout(deadline);
      clearInterval(authorization);
      this.sessions.delete(device);
      ws.terminate();
      for (const stream of streams) stream();
      void peer?.close().catch(() => {});
    };
    this.sessions.set(device, close);
    ws.on('error', close);
    ws.on('close', () => { if (!established) close(); });
    ws.once('message', (raw, binary) => {
      void (async () => {
        if (binary || raw.toString().length > 36_000 || !this.info()) throw new Error('invalid_p2p_offer');
        const offer = JSON.parse(raw.toString());
        if (offer.type !== 'offer' || offer.v !== 1) throw new Error('invalid_p2p_offer');
        const sdp = offerSdp(offer.sdp);
        const { RTCPeerConnection } = await import('werift');
        if (closed) return;
        const connection = peer = new RTCPeerConnection({
          iceServers: policy.stun ? [{ urls: policy.stun }] : [],
          iceUseDefaultStunServer: false, iceUseIpv6: true, iceUseLinkLocalAddress: false,
          certificateScope: 'peerConnection', dtlsHandshakeValidation: 'standard',
        });
        connection.connectionStateChange.subscribe(state => {
          if (state === 'failed' || state === 'closed' || state === 'disconnected') close();
        });
        connection.iceConnectionStateChange.subscribe(state => {
          if (state === 'failed' || state === 'closed' || state === 'disconnected') close();
        });
        connection.onDataChannel.subscribe(channel => {
          if (closed || !authorized() ||
            !channel.ordered || channel.maxRetransmits != null || channel.maxPacketLifeTime != null) {
            channel.close();
            return;
          }
          if (channel.label === 'xon-bootstrap-v1' && !bootstrap) {
            bootstrap = true;
            channel.onMessage.subscribe(close);
            return;
          }
          if (channel.label !== channelLabel || streams.size >= 16) { channel.close(); return; }
          established = true;
          clearTimeout(deadline);
          const stream = streamTls(channel, this.target, () => streams.delete(stream));
          streams.add(stream);
        });
        await connection.setRemoteDescription({ type: 'offer', sdp });
        await connection.setLocalDescription(await connection.createAnswer());
        if (!closed && ws.readyState === ws.OPEN) {
          ws.send(JSON.stringify({ v: 1, type: 'answer', sdp: connection.localDescription?.sdp }), error => { if (error) close(); });
        }
      })().catch(close);
    });
  }
}
