import sql from 'mssql';
import { OrderError } from './order.mjs';

export function sqlPoolConfig({ server, database, clientId }) {
  if (!server || !database || !clientId) {
    throw new Error('SQL server, database, and managed identity client ID are required.');
  }
  return {
    server,
    database,
    authentication: {
      type: 'azure-active-directory-msi-vm',
      options: { clientId }
    },
    options: { encrypt: true, trustServerCertificate: false },
    pool: { max: 12, min: 0, idleTimeoutMillis: 15000 },
    connectionTimeout: 5500,
    requestTimeout: 4200
  };
}

function receipt(row) {
  if (!row) return null;
  const items = row.items_json ? JSON.parse(row.items_json) : [{ sku: row.sku, quantity: row.quantity }];
  const order = {
    id: row.order_id.toLowerCase(),
    items,
    region: row.accepted_region,
    recordedAt: row.recorded_at.toISOString()
  };
  if (items.length === 1) Object.assign(order, items[0]);
  return order;
}

export function sqlStore(config, region) {
  let current;

  function connect() {
    if (current) return current;
    const pool = new sql.ConnectionPool(sqlPoolConfig(config));
    const slot = { pool, ready: null };
    pool.on('error', () => reset(slot));
    slot.ready = pool.connect().catch(error => {
      reset(slot);
      throw error;
    });
    current = slot;
    return slot;
  }

  function reset(slot) {
    if (current !== slot) return;
    current = undefined;
    void slot.pool.close().catch(() => {});
  }

  async function execute(proc, parameters = []) {
    const slot = connect();
    try {
      const pool = await slot.ready;
      const request = pool.request();
      for (const [name, type, value] of parameters) request.input(name, type, value);
      return (await request.execute(proc)).recordset?.[0];
    } catch (error) {
      if (error.number === 51001) {
        throw new OrderError(409, 'order_conflict', 'This order ID belongs to a different checkout.');
      }
      if (error.number === 51002) {
        throw new OrderError(409, 'out_of_stock', 'One or more items are out of stock in that quantity.');
      }
      // Release connections to a previous writer. A fresh connection resolves the SQL listener again.
      if (error.number !== 1205 && error.number !== 51003) reset(slot);
      throw error;
    }
  }

  return {
    async ready() {
      const state = await execute('dbo.CheckoutReady');
      return state?.write_ready === true;
    },
    async get(id) {
      return receipt(await execute('dbo.GetOrder', [['order_id', sql.UniqueIdentifier, id]]));
    },
    async place(input) {
      const row = await execute('dbo.PlaceCart', [
        ['order_id', sql.UniqueIdentifier, input.id],
        ['items_json', sql.NVarChar(2048), JSON.stringify(input.items)],
        ['accepted_region', sql.VarChar(32), region]
      ]);
      return { order: receipt(row), replay: row.replayed };
    }
  };
}
