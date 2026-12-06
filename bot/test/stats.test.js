import { test } from 'node:test';
import assert from 'node:assert/strict';
import { STATS_MAX_BYTES, STATS_URL, parsePlayers, readPlayers } from '../src/stats.js';

test('the player count is read from a CRCON public info page', () => {
  assert.equal(parsePlayers({ result: { player_count: 37, player_count_by_team: { allied: 18, axis: 19 } }, failed: false }), 37);
  assert.equal(parsePlayers({ result: { player_count: '0' }, failed: false }), 0);
});

test('a failed or odd page throws', () => {
  for (const payload of [null, 'text', {}, { failed: true, result: { player_count: 3 } }, { result: {} },
    { result: { player_count: -1 } }, { result: { player_count: 3.5 } }, { result: { player_count: 5000 } }, { result: { player_count: '12a' } }]) {
    assert.throws(() => parsePlayers(payload), undefined, JSON.stringify(payload));
  }
});

test('the page is asked once, without following redirects, and with a time limit', async () => {
  const seen = [];
  const players = await readPlayers(async (url, options) => {
    seen.push({ url, options });
    return new Response(JSON.stringify({ result: { player_count: 21 }, failed: false }));
  });
  assert.equal(players, 21);
  assert.equal(seen.length, 1);
  assert.equal(seen[0].url, STATS_URL);
  assert.equal(seen[0].options.redirect, 'manual');
  assert.ok(seen[0].options.signal instanceof AbortSignal);
});

test('an error page or a slow page throws', async () => {
  await assert.rejects(readPlayers(async () => new Response('busy', { status: 503 })));
  await assert.rejects(readPlayers(async () => new Response('<html>')));
  await assert.rejects(readPlayers(async () => new Response(null, { status: 302, headers: { Location: 'https://example.com/' } })));
  // Node doesn't wait for AbortSignal.timeout's timer, so a plain timer keeps the test alive.
  const keepAlive = setTimeout(() => {}, 5000);
  try {
    await assert.rejects(readPlayers((url, options) => new Promise((resolve, reject) => {
      options.signal.addEventListener('abort', () => reject(options.signal.reason));
    }), 20), { name: 'TimeoutError' });
  } finally {
    clearTimeout(keepAlive);
  }
});

// A page sent in ``chunk``-byte pieces for as long as it's read. ``sent`` counts the pieces.
function endlessBody(chunk = 64 * 1024) {
  const body = { sent: 0, cancelled: false };
  body.stream = new ReadableStream({
    pull(controller) {
      body.sent++;
      controller.enqueue(new Uint8Array(chunk).fill(0x20));
    },
    cancel() {
      body.cancelled = true;
    },
  }, { highWaterMark: 0 });
  return body;
}

test('a page that turns out too big is dropped as soon as it passes the limit', async () => {
  const body = endlessBody();  // and it says nothing of its length
  await assert.rejects(readPlayers(async () => new Response(body.stream)), /sent too much/);
  assert.ok(body.cancelled, 'the rest of the page was left unread');
  assert.ok(body.sent <= STATS_MAX_BYTES / (64 * 1024) + 2, `${body.sent} pieces were read`);
});

test('a page that says it is too big is refused without being read', async () => {
  const body = endlessBody();
  const response = new Response(body.stream, { headers: { 'Content-Length': String(STATS_MAX_BYTES + 1) } });
  await assert.rejects(readPlayers(async () => response), /sent too much/);
  assert.equal(body.sent, 0);
  assert.ok(body.cancelled, 'the connection was kept');
});

test('the limit counts bytes, not characters', async () => {
  // é is one character but two bytes, so these pages have far fewer characters than bytes.
  const page = pad => JSON.stringify({ result: { player_count: 7 }, failed: false, pad });
  const room = STATS_MAX_BYTES - new TextEncoder().encode(page('')).length;
  const atLimit = page('x'.repeat(room % 2) + 'é'.repeat(Math.floor(room / 2)));
  assert.equal(new TextEncoder().encode(atLimit).length, STATS_MAX_BYTES);
  assert.ok(atLimit.length < STATS_MAX_BYTES * 0.6, `${atLimit.length} characters`);
  assert.equal(await readPlayers(async () => new Response(atLimit)), 7);
  await assert.rejects(readPlayers(async () => new Response(atLimit.replace('"pad":"', '"pad":"x'))), /sent too much/);
});
