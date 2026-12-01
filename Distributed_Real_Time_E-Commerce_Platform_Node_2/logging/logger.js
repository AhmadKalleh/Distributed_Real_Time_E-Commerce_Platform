const SENSITIVE_KEY = /password|passwd|token|secret|api[_-]?key|credential|authorization/i;
const SENSITIVE_VALUE = /\b(password|passwd|token|secret|api[_-]?key|credentials?|authorization)\b(\s*[:=]\s*|\s+)(?:"[^"]*"|'[^']*'|[^\s,;]+)/gi;

function redact(value) {
  if (Array.isArray(value)) return value.map(redact);
  if (value && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value).map(([key, item]) => [
      key,
      SENSITIVE_KEY.test(key) ? '[REDACTED]' : redact(item),
    ]));
  }
  if (typeof value === 'string') {
    return value.replace(SENSITIVE_VALUE, '$1$2[REDACTED]');
  }
  return value;
}

function log(level, message, fields = {}) {
  const safeFields = redact(fields);
  const entry = {
    timestamp: new Date().toISOString(),
    level,
    service: 'inventory-service',
    message: redact(message),
    correlation_id: safeFields.correlation_id || null,
    ...safeFields,
  };
  const output = `${JSON.stringify(entry)}\n`;
  (level === 'error' ? process.stderr : process.stdout).write(output);
}

module.exports = {
  info: (message, fields) => log('info', message, fields),
  warn: (message, fields) => log('warning', message, fields),
  error: (message, fields) => log('error', message, fields),
};
