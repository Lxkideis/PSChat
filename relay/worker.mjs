import { DurableObject } from 'cloudflare:workers'

// Check the private allowlist before touching the Durable Objects namespace.
// Configuration contains only SHA-256 fingerprints of random 256-bit tickets.
async function authenticate(request, env) {
  const key = request.headers.get('X-PSChat-Key') ?? ''
  if (!/^[A-Za-z0-9_-]{43}$/.test(key)) return null
  const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(key))
  const fp = Array.from(new Uint8Array(hash), b => b.toString(16).padStart(2, '0')).join('')
  return Array.isArray(env.ALLOWED) && env.ALLOWED.includes(fp) ? fp : null
}

const reject = (status = 403) => new Response(null, { status, headers: { 'Cache-Control': 'no-store' } })

export default {
  async fetch(request, env) {
    const url = new URL(request.url)
    if (request.method !== 'GET' || url.search || request.headers.has('Origin')) return reject()
    const fp = await authenticate(request, env)
    if (!fp) return reject()
    if (url.pathname === '/verify') return reject(204)
    if (!/^\/(pschat-door-v1-[0-9]{6}|psc1-[a-zA-Z0-9_-]{26})$/.test(url.pathname)) return reject(404)
    if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') return reject(426)
    const id = env.ROOMS.idFromName(url.pathname)
    // No credential, network address or external headers go to the room.
    return env.ROOMS.get(id).fetch('https://internal' + url.pathname, {
      headers: { Upgrade: 'websocket', 'X-Member': fp }
    })
  }
}

export class Room extends DurableObject {
  fetch(request) {
    const member = request.headers.get('X-Member')
    if (!this.env.ALLOWED?.includes(member)) return reject()
    if (this.ctx.getWebSockets().length >= 64) return reject(429)
    const [client, server] = Object.values(new WebSocketPair())
    this.ctx.acceptWebSocket(server)
    const door = new URL(request.url).pathname.startsWith('/pschat-door-')
    server.serializeAttachment({ member, door, time: Date.now(), count: 0 })
    server.send('{"event":"open"}')
    return new Response(null, { status: 101, webSocket: client })
  }

  webSocketMessage(ws, data) {
    const state = ws.deserializeAttachment()
    if (!this.env.ALLOWED?.includes(state.member)) return ws.close(1008, 'revoked')
    if (typeof data !== 'string' || data.length > 4096) return ws.close(1009, 'size')
    const valid = state.door
      ? /^(ask1\.[\w+/]{342}==|wait1\.[0-9A-F]{8}|give1\.[0-9A-F]{8}\.[\w+/]{342}==)$/.test(data)
      : /^[A-Za-z0-9+/]{64,4096}={0,2}$/.test(data)
    if (!valid) return ws.close(1008, 'frame')
    const now = Date.now()
    if (now - state.time >= 10000) { state.time = now; state.count = 0 }
    if (++state.count > 60) return ws.close(1008, 'rate')
    ws.serializeAttachment(state)
    const frame = JSON.stringify({ event: 'message', message: data })
    for (const peer of this.ctx.getWebSockets()) {
      if (peer === ws) continue
      if (!this.env.ALLOWED.includes(peer.deserializeAttachment()?.member)) {
        peer.close(1008, 'revoked')
        continue
      }
      try { peer.send(frame) } catch { peer.close(1011, 'disconnected') }
    }
  }

  webSocketClose(ws, code) { ws.close(code === 1000 ? 1000 : 1001, '') }
  webSocketError(ws) { ws.close(1011, 'socket') }
}
