const http = require('node:http');

const buckets = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10];
const requests = new Map();

function beginGrpcRequest(method) {
  const startedAt = process.hrtime.bigint();
  let recorded = false;

  return (error) => {
    if (recorded) return;
    recorded = true;

    const duration = Number(process.hrtime.bigint() - startedAt) / 1e9;
    const stats = requests.get(method) || {
      count: 0,
      errors: 0,
      duration: 0,
      buckets: Object.fromEntries(buckets.map((bucket) => [String(bucket), 0])),
      errorCodes: new Map(),
    };

    stats.count += 1;
    stats.duration += duration;
    if (error) {
      stats.errors += 1;
      const code = Number.isInteger(error.code) ? error.code : 'unknown';
      stats.errorCodes.set(code, (stats.errorCodes.get(code) || 0) + 1);
    }
    for (const bucket of buckets) {
      if (duration <= bucket) stats.buckets[String(bucket)] += 1;
    }
    requests.set(method, stats);
  };
}

function renderMetrics() {
  const lines = [
    '# HELP inventory_grpc_requests_total Total gRPC requests handled by Inventory.',
    '# TYPE inventory_grpc_requests_total counter',
  ];

  for (const [method, stats] of requests) {
    lines.push(`inventory_grpc_requests_total{method="${method}",status="success"} ${stats.count - stats.errors}`);
    lines.push(`inventory_grpc_requests_total{method="${method}",status="error"} ${stats.errors}`);
  }

  lines.push(
    '# HELP inventory_grpc_errors_total Total failed gRPC requests.',
    '# TYPE inventory_grpc_errors_total counter',
  );
  for (const [method, stats] of requests) {
    for (const [code, count] of stats.errorCodes) {
      lines.push(`inventory_grpc_errors_total{method="${method}",code="${code}"} ${count}`);
    }
  }

  lines.push(
    '# HELP inventory_grpc_request_duration_seconds gRPC request duration in seconds.',
    '# TYPE inventory_grpc_request_duration_seconds histogram',
  );
  for (const [method, stats] of requests) {
    for (const bucket of buckets) {
      const label = String(bucket);
      lines.push(
        `inventory_grpc_request_duration_seconds_bucket{method="${method}",le="${label}"} ${stats.buckets[label]}`,
      );
    }
    lines.push(
      `inventory_grpc_request_duration_seconds_bucket{method="${method}",le="+Inf"} ${stats.count}`,
    );
    lines.push(`inventory_grpc_request_duration_seconds_sum{method="${method}"} ${stats.duration}`);
    lines.push(`inventory_grpc_request_duration_seconds_count{method="${method}"} ${stats.count}`);
  }

  return `${lines.join('\n')}\n`;
}

function createMetricsServer() {
  return http.createServer((request, response) => {
    if (request.method !== 'GET' || request.url !== '/metrics') {
      response.writeHead(404).end();
      return;
    }

    response.writeHead(200, {
      'Content-Type': 'text/plain; version=0.0.4; charset=utf-8',
    });
    response.end(renderMetrics());
  });
}

module.exports = { beginGrpcRequest, createMetricsServer };
