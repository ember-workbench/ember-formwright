import type { Claim, IdempotencyStore, SavedResponse } from './store.ts'
import { headersOf, milliseconds, newToken, textOf } from './store-codec.ts'

/** The SQL dialect of a {@link SqlStore}. */
export type SqlDialect = 'postgres' | 'mysql'

/** A bound parameter of a statement of {@link SqlStore}. */
export type SqlParameter = string | number | Uint8Array | null

/**
 * A PostgreSQL client: a `Pool` or a `Client` of the `pg` package, or a client with the same
 * `query` (for example the `Pool` of `@neondatabase/serverless`). The store calls only this
 * method.
 */
export interface PgClientLike {
  /**
   * Runs one statement with bound parameters (`$1`, `$2` …).
   *
   * @param text - The statement.
   * @param values - The parameters.
   * @returns The rows and the number of rows that the statement changed.
   */
  query(
    text: string,
    values?: SqlParameter[],
  ): Promise<{ rows: unknown[]; rowCount: number | null }>
}

/**
 * A MySQL client: a `Pool` or a `Connection` of `mysql2/promise`, or a client with the same
 * `execute`. The store calls only this method.
 */
export interface MysqlClientLike {
  /**
   * Runs one prepared statement with bound parameters (`?`).
   *
   * @param sql - The statement.
   * @param values - The parameters.
   * @returns The rows, or a result header with `affectedRows`, and the fields.
   */
  execute(sql: string, values?: SqlParameter[]): Promise<[unknown, unknown]>
}

/** A client that {@link SqlStore} takes: `pg` or `mysql2/promise`. */
export type SqlClientLike = PgClientLike | MysqlClientLike

/** The options of {@link SqlStore}. */
export interface SqlStoreOptions {
  /**
   * The table. The default is `idempotency_records`, as in the Go, Ruby and C# stores. A name
   * with a schema, such as `app.idempotency_records`, is valid too.
   */
  readonly table?: string
  /**
   * The clock, in milliseconds since the epoch. Each app server must have a good clock. Tests
   * give a fake one. The default is `Date.now`.
   */
  readonly now?: () => number
}

const DEFAULT_TABLE = 'idempotency_records'
const TABLE_NAME = /^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)?$/

// A claim tries again when the row that stopped it goes away before the read.
const ATTEMPTS = 5

function checkTable(table: string): string {
  if (!TABLE_NAME.test(table)) throw new Error(`SqlStore: ${table} is not a table name.`)
  return table
}

/**
 * The SQL that makes the table of a {@link SqlStore} and its index on `expires_at`. Each
 * statement has `IF NOT EXISTS`. Put it in a migration, or call {@link SqlStore.createTable}.
 * The PostgreSQL table is the table of the Go, Ruby and C# stores. `expires_at` is in
 * milliseconds since the epoch: the end of the lock while a record is in flight, and the end
 * of the ttl when it is completed.
 *
 * @param dialect - `postgres` or `mysql`.
 * @param table - The table. The default is `idempotency_records`.
 * @returns The statements, each one ends with a semicolon.
 */
export function sqlSchema(dialect: SqlDialect, table: string = DEFAULT_TABLE): string {
  checkTable(table)
  const index = `${table.split('.').at(-1)}_expires_at`
  if (dialect === 'mysql') {
    return `CREATE TABLE IF NOT EXISTS ${table} (
  store_key   char(64)    NOT NULL PRIMARY KEY,
  fingerprint char(64)    NOT NULL,
  state       varchar(16) NOT NULL,
  token       varchar(64) NOT NULL,
  status      integer     NULL,
  headers     text        NOT NULL,
  body        longblob    NULL,
  expires_at  bigint      NOT NULL,
  INDEX ${index} (expires_at)
);
`
  }
  return `CREATE TABLE IF NOT EXISTS ${table} (
  store_key   char(64)    PRIMARY KEY,
  fingerprint char(64)    NOT NULL,
  state       varchar(16) NOT NULL,
  token       varchar(64) NOT NULL,
  status      integer     NULL,
  headers     text        NOT NULL DEFAULT '[]',
  body        bytea       NULL,
  expires_at  bigint      NOT NULL
);

CREATE INDEX IF NOT EXISTS ${index} ON ${table} (expires_at);
`
}

interface Result {
  readonly rows: readonly Row[]
  readonly affected: number
}

interface Row {
  readonly state?: unknown
  readonly fingerprint?: unknown
  readonly status?: unknown
  readonly headers?: unknown
  readonly body?: unknown
  readonly expires_at?: unknown
}

function runnerOf(client: SqlClientLike): {
  dialect: SqlDialect
  run: (sql: string, values: SqlParameter[]) => Promise<Result>
} {
  if ('execute' in client && client.execute instanceof Function) {
    return {
      dialect: 'mysql',
      run: async (sql, values) => {
        const [result] = await client.execute(sql, values)
        if (Array.isArray(result)) return { rows: result as Row[], affected: 0 }
        return {
          rows: [],
          affected: Number((result as { affectedRows?: number }).affectedRows ?? 0),
        }
      },
    }
  }
  if ('query' in client && client.query instanceof Function) {
    return {
      dialect: 'postgres',
      run: async (sql, values) => {
        const result = await client.query(sql, values)
        return { rows: result.rows as Row[], affected: result.rowCount ?? 0 }
      },
    }
  }
  throw new TypeError('SqlStore needs a pg or a mysql2/promise client.')
}

function claimValues(dialect: SqlDialect, values: SqlParameter[], now: number): SqlParameter[] {
  return dialect === 'postgres' ? [...values, now] : values
}

function statements(t: string, dialect: SqlDialect) {
  const columns = 'store_key, fingerprint, state, token, status, headers, body, expires_at'
  return {
    claim:
      dialect === 'postgres'
        ? `INSERT INTO ${t} AS r (${columns}) VALUES (?, ?, 'in-flight', ?, NULL, '[]', NULL, ?) ` +
          'ON CONFLICT (store_key) DO UPDATE SET fingerprint = excluded.fingerprint, ' +
          'state = excluded.state, token = excluded.token, status = NULL, headers = excluded.headers, ' +
          'body = NULL, expires_at = excluded.expires_at WHERE r.expires_at < ?'
        : `INSERT IGNORE INTO ${t} (${columns}) VALUES (?, ?, 'in-flight', ?, NULL, '[]', NULL, ?)`,
    takeOver:
      `UPDATE ${t} SET fingerprint = ?, state = 'in-flight', token = ?, status = NULL, ` +
      "headers = '[]', body = NULL, expires_at = ? WHERE store_key = ? AND expires_at < ?",
    read: `SELECT state, fingerprint, status, headers, body, expires_at FROM ${t} WHERE store_key = ?`,
    complete:
      `UPDATE ${t} SET state = 'completed', status = ?, headers = ?, body = ?, expires_at = ? ` +
      "WHERE store_key = ? AND state = 'in-flight' AND token = ?",
    release: `DELETE FROM ${t} WHERE store_key = ? AND state = 'in-flight' AND token = ?`,
    expired: `DELETE FROM ${t} WHERE expires_at < ?`,
  }
}

/**
 * A store in a SQL database, for an app with more than one process: PostgreSQL with `pg`, or
 * MySQL with `mysql2/promise`. It takes a client or a pool that you make. The package has no
 * dependency on either.
 *
 * Each record is one row of the table `idempotency_records`, with the store key as its primary
 * key. Make the table with {@link sqlSchema} in a migration, or with
 * {@link SqlStore.createTable}. Each statement uses bound parameters only.
 *
 * A claim on PostgreSQL is one `INSERT … ON CONFLICT DO UPDATE … WHERE expires_at < now`. On
 * MySQL it is an `INSERT IGNORE`, then one conditional `UPDATE` that takes over an expired
 * row. When another request holds the key, the claim reads its row. `complete` and `release`
 * compare the token. An expired row stays until a claim takes it over, or until
 * {@link SqlStore.deleteExpired} deletes it.
 */
export class SqlStore implements IdempotencyStore {
  /** The dialect, from the client: `postgres` for `pg`, `mysql` for `mysql2`. */
  readonly dialect: SqlDialect
  /** The table. */
  readonly table: string
  readonly #run: (sql: string, values: SqlParameter[]) => Promise<Result>
  readonly #now: () => number
  readonly #sql: Readonly<
    Record<'claim' | 'takeOver' | 'read' | 'complete' | 'release' | 'expired', string>
  >

  /**
   * @param client - A `pg` pool or client, or a `mysql2/promise` pool or connection.
   * @param options - The table and the clock.
   */
  constructor(client: SqlClientLike, options: SqlStoreOptions = {}) {
    const { dialect, run } = runnerOf(client)
    this.dialect = dialect
    this.#run = run
    this.table = checkTable(options.table ?? DEFAULT_TABLE)
    this.#now = options.now ?? Date.now
    const sql = statements(this.table, this.dialect)
    this.#sql = this.dialect === 'postgres' ? bindAll(sql) : sql
  }

  /** {@inheritDoc IdempotencyStore.claim} */
  async claim(storeKey: string, fingerprint: string, lockTimeout: number): Promise<Claim> {
    for (let attempt = 0; attempt < ATTEMPTS; attempt++) {
      const now = this.#now()
      const expires = now + milliseconds(lockTimeout)
      const token = newToken()
      // PostgreSQL inserts or takes over in one statement. MySQL inserts here, and takes over
      // below, only when the row that it reads is expired.
      const values = claimValues(this.dialect, [storeKey, fingerprint, token, expires], now)
      if ((await this.#run(this.#sql.claim, values)).affected === 1) {
        return { outcome: 'claimed', token }
      }
      const row = (await this.#run(this.#sql.read, [storeKey])).rows[0]
      if (row && Number(row.expires_at) >= now) return claimOf(row)
      if (row && this.dialect === 'mysql') {
        const takeOver = [fingerprint, token, expires, storeKey, now]
        if ((await this.#run(this.#sql.takeOver, takeOver)).affected === 1) {
          return { outcome: 'claimed', token }
        }
      }
    }
    throw new Error(`SqlStore: the record of ${storeKey} changed ${ATTEMPTS} times in one claim.`)
  }

  /** {@inheritDoc IdempotencyStore.complete} */
  async complete(
    storeKey: string,
    token: string,
    response: SavedResponse,
    ttl: number,
  ): Promise<void> {
    const headers = JSON.stringify(response.headers.map(([name, value]) => [name, value]))
    const expires = this.#now() + milliseconds(ttl)
    await this.#run(this.#sql.complete, [
      response.status,
      headers,
      response.body,
      expires,
      storeKey,
      token,
    ])
  }

  /** {@inheritDoc IdempotencyStore.release} */
  async release(storeKey: string, token: string): Promise<void> {
    await this.#run(this.#sql.release, [storeKey, token])
  }

  /**
   * Makes the table and its index when they are missing: the statements of {@link sqlSchema}.
   * Call it at start, or put {@link sqlSchema} in a migration.
   */
  async createTable(): Promise<void> {
    for (const statement of sqlSchema(this.dialect, this.table).split(';')) {
      if (statement.trim().length > 0) await this.#run(statement.trim(), [])
    }
  }

  /**
   * Deletes each expired row. A claim takes over an expired row of its own key, so the store
   * works without this call. Run it from a job, for example one time each hour, to keep the
   * table small.
   *
   * @returns The number of deleted rows.
   */
  async deleteExpired(): Promise<number> {
    return (await this.#run(this.#sql.expired, [this.#now()])).affected
  }
}

/** Writes the placeholders of PostgreSQL: `$1`, `$2` … for each `?`. */
function bindAll<T extends Record<string, string>>(statements: T): T {
  const bound: Record<string, string> = {}
  for (const [name, sql] of Object.entries(statements)) {
    let n = 0
    bound[name] = sql.replaceAll('?', () => `$${++n}`)
  }
  return bound as T
}

function claimOf(row: Row): Claim {
  // A char(64) column of PostgreSQL pads a shorter value with spaces.
  const fingerprint = String(row.fingerprint).trimEnd()
  if (row.state === 'in-flight') return { outcome: 'in-flight', fingerprint }
  const headers = row.state === 'completed' ? headersOf(JSON.parse(textOf(row.headers))) : undefined
  if (!headers) throw new Error(`SqlStore: a row has the state ${String(row.state)}.`)
  const body = row.body instanceof Uint8Array ? new Uint8Array(row.body) : new Uint8Array(0)
  return {
    outcome: 'completed',
    fingerprint,
    response: { status: Number(row.status), headers, body },
  }
}
