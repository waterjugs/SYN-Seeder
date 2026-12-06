// Reading a body that might be far bigger than it should be.

// A request's or response's body as text, or null if it's longer than
// ``maxBytes``. One that says it's too long isn't read at all, and one that
// turns out to be is dropped as soon as it passes the limit, so it's never
// all taken into memory.
export async function readBody(message, maxBytes) {
  if (Number(message.headers.get('Content-Length')) > maxBytes) {
    await message.body?.cancel().catch(() => {});  // lets go of the connection
    return null;
  }
  if (!message.body) return '';
  const reader = message.body.getReader();
  const chunks = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > maxBytes) {
      await reader.cancel().catch(() => {});
      return null;
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(size);
  let at = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, at);
    at += chunk.byteLength;
  }
  return new TextDecoder().decode(bytes);
}
