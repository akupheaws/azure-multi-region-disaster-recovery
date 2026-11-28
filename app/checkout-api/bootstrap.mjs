import { readFile } from 'node:fs/promises';
import { setTimeout } from 'node:timers/promises';
import sql from 'mssql';
import { sqlPoolConfig } from './sql-store.mjs';

const managedIdentities = JSON.parse(process.env.RUNTIME_CLIENT_IDS ?? '{}');
const config = sqlPoolConfig({
  server: process.env.CHECKOUT_DB_HOST,
  database: process.env.CHECKOUT_DB_NAME,
  clientId: process.env.CHECKOUT_IDENTITY_CLIENT_ID
});

async function waitForSql() {
  for (let attempt = 1; attempt <= 24; attempt++) {
    const pool = new sql.ConnectionPool(config);
    pool.on('error', error => console.error(error.code ?? 'pool_error'));
    try {
      await pool.connect();
      return pool;
    } catch (error) {
      await pool.close().catch(() => {});
      if (attempt === 24) throw error;
      console.log('Waiting for private SQL and Entra authentication (' + attempt + '/24).');
      await setTimeout(5000);
    }
  }
}

const pool = await waitForSql();
try {
  const schema = await readFile(new URL('./schema.sql', import.meta.url), 'utf8');
  for (const batch of schema.split(/^\s*GO\s*$/im).filter(value => value.trim())) {
    const request = pool.request();
    request.timeout = 30000;
    await request.batch(batch);
  }
  for (const [region, clientId] of Object.entries(managedIdentities)) {
    await pool.request()
      .input('alias', sql.NVarChar(128), 'checkout_' + region)
      .input('client_id', sql.UniqueIdentifier, clientId)
      .query([
        'DECLARE @sid binary(16) = CONVERT(binary(16), @client_id);',
        'IF EXISTS (SELECT 1 FROM sys.database_principals WHERE name = @alias AND sid <> @sid)',
        "    THROW 51004, 'Runtime database user already exists with a different identity.', 1;",
        'IF DATABASE_PRINCIPAL_ID(@alias) IS NULL',
        "    EXEC(N'CREATE USER ' + QUOTENAME(@alias) + N' WITH SID = ' + CONVERT(varchar(34), @sid, 1) + N', TYPE = E;');",
        "IF NOT EXISTS (SELECT 1 FROM sys.database_role_members WHERE role_principal_id = DATABASE_PRINCIPAL_ID(N'checkout_runtime') AND member_principal_id = DATABASE_PRINCIPAL_ID(@alias))",
        "    EXEC(N'ALTER ROLE checkout_runtime ADD MEMBER ' + QUOTENAME(@alias) + N';');"
      ].join('\n'));
  }
  console.log('SQL schema and least-privilege runtime users are ready.');
} finally {
  await pool.close();
}
