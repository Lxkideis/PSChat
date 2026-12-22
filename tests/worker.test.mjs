// Offline smoke test, Node 22+. No tokens or credentials from a deployment.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { randomBytes, createHash } from 'node:crypto'

const source = readFileSync(new URL('../relay/worker.mjs', import.meta.url), 'utf8')
const mock = source.replace("import { DurableObject } from 'cloudflare:workers'", 'class DurableObject {}')
const { default: worker, Room } = await import('data:text/javascript;base64,' + Buffer.from(mock).toString('base64'))
const key = randomBytes(32).toString('base64url')
const fp = createHash('sha256').update(key).digest('hex')
const door = '/pschat-door-v1-000001'
const request = (path, token, more = {}) => new Request('https://example.invalid' + path, {
  headers: { Upgrade: 'websocket', ...(token ? { 'X-PSChat-Key': token } : {}), ...more }
})

test('fail closed before object creation, no raw ticket forwarded', async () => {
  let opened = 0
  const env = { ALLOWED: [fp], ROOMS: {
    idFromName(path) { opened++; return path },
    get(path) {
      assert.equal(path, door)
      return { fetch(url, options) {
        assert.equal(options.headers['X-Member'], fp)
        assert.ok(!JSON.stringify(options).includes(key))
        return new Response('ok')
      } }
    }
  } }
  for (const req of [request(door), request(door, 'z'.repeat(43)), request(door, key, { Origin: 'https://example.invalid' })]) {
    assert.equal((await worker.fetch(req, env)).status, 403)
  }
  assert.equal((await worker.fetch(request(door, key), {})).status, 403)
  assert.equal((await worker.fetch(request('/unknown', key), env)).status, 404)
  assert.equal((await worker.fetch(request('/verify', key), env)).status, 204)
  assert.equal(opened, 0)
  assert.equal((await worker.fetch(request(door, key), env)).status, 200)
  assert.equal(opened, 1)
})

test('reject invalid frames, disconnect revoked users, no echo', () => {
  const room = new Room()
  const socket = member => ({
    state: { member, time: Date.now(), count: 0 }, received: [],
    deserializeAttachment() { return this.state },
    serializeAttachment(v) { this.state = v },
    close(code) { this.closed = code },
    send(event) { this.received.push(JSON.parse(event).message) }
  })
  const [sender, other, revoked] = [fp, fp, 'revoked'].map(socket)
  room.env = { ALLOWED: [fp] }
  room.ctx = { getWebSockets: () => [sender, other, revoked] }
  const frame = randomBytes(128).toString('base64')
  room.webSocketMessage(sender, frame)
  assert.deepEqual(other.received, [frame])
  assert.equal(sender.received.length + revoked.received.length, 0)
  assert.equal(revoked.closed, 1008)
  room.webSocketMessage(sender, 'bad packet')
  assert.equal(sender.closed, 1008)
  room.env.ALLOWED = []
  room.webSocketMessage(other, frame)
  assert.equal(other.closed, 1008)
})
