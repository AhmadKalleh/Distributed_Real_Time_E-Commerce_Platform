require('dotenv').config();

const path = require('node:path');
const grpc = require('@grpc/grpc-js');
const protoLoader = require('@grpc/proto-loader');
const { beginGrpcRequest, createMetricsServer } = require('../monitoring/metrics');
const { correlationIdFromCall } = require('../middleware/correlation-id');
const logger = require('../logging/logger');
const { createPool } = require('./database');
const { InventoryRepository } = require('./inventory-repository');
const { createInventoryHandlers } = require('./inventory-service');

async function main() {
  const pool = createPool();
  await pool.query('SELECT 1');

  const protoPath = path.join(__dirname, '..', 'proto', 'inventory.proto');
  const packageDefinition = protoLoader.loadSync(protoPath, {
    keepCase: true,
    longs: Number,
    enums: String,
    defaults: true,
    oneofs: true,
  });

  const inventoryProto = grpc.loadPackageDefinition(packageDefinition).inventory.v1;
  const repository = new InventoryRepository(pool);
  const server = new grpc.Server();

  server.addService(
    inventoryProto.InventoryService.service,
    instrumentHandlers(createInventoryHandlers(repository)),
  );

  const host = process.env.GRPC_HOST || '0.0.0.0';
  const port = Number(process.env.GRPC_PORT || 50051);
  const address = `${host}:${port}`;
  const metricsServer = createMetricsServer();

  server.bindAsync(address, grpc.ServerCredentials.createInsecure(), (error, boundPort) => {
    if (error) {
      logger.error('Could not bind gRPC server.', { address });
      process.exitCode = 1;
      return;
    }

    server.start();
    logger.info('gRPC server listening.', { address: `${host}:${boundPort}` });
  });

  metricsServer.on('error', () => {
    logger.error('Could not start metrics endpoint.');
    process.exitCode = 1;
    server.tryShutdown(() => pool.end());
  });
  metricsServer.listen(Number(process.env.METRICS_PORT || 9102), '0.0.0.0', () => {
    logger.info('Metrics endpoint listening.', {
      address: `0.0.0.0:${metricsServer.address().port}`,
    });
  });

  const shutdown = () => {
    logger.info('Inventory service shutting down.');
    metricsServer.close();
    server.tryShutdown(async () => {
      await pool.end();
      process.exit(0);
    });
  };

  process.once('SIGINT', shutdown);
  process.once('SIGTERM', shutdown);
}

main().catch((error) => {
  logger.error('Inventory service startup failed.', { error_name: error.name || 'Error' });
  process.exit(1);
});

function instrumentHandlers(handlers) {
  return Object.fromEntries(Object.entries(handlers).map(([method, handler]) => [
    method,
    (call, callback) => {
      call.correlationId = correlationIdFromCall(call);
      const finish = beginGrpcRequest(method);
      let completed = false;

      const complete = (error, response) => {
        if (completed) return;
        completed = true;
        finish(error);
        logger.info('gRPC request completed.', {
          correlation_id: call.correlationId,
          method,
          status: error ? 'error' : 'ok',
        });
        callback(error, response);
      };

      try {
        handler(call, complete);
      } catch (error) {
        complete(error);
      }
    },
  ]));
}
