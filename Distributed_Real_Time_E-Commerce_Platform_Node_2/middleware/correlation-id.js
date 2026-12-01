const { randomUUID } = require('node:crypto');

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function correlationIdFromCall(call) {
  const incoming = call.metadata.get('x-correlation-id')[0];

  if (typeof incoming === 'string' && UUID_PATTERN.test(incoming)) {
    return incoming.toLowerCase();
  }

  return randomUUID();
}

module.exports = { correlationIdFromCall };
