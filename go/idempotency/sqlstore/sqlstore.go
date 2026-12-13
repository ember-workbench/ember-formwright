// Package sqlstore is an idempotency store on database/sql, for Postgres (with the pgx
// driver, github.com/jackc/pgx/v5/stdlib) and SQLite (for example modernc.org/sqlite).
//
// Each record is one row of the table idempotency_records. schema/postgres.sql and
// schema/sqlite.sql create it; [Store.Migrate] runs the same statements. A claim is an
// INSERT ... ON CONFLICT DO UPDATE ... WHERE expires_at < now, then a read of the row. Each
// statement uses bound parameters only.
package sqlstore

import (
	"context"
	"database/sql"
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
)

// Dialect is the SQL dialect of the database.
type Dialect int

// The dialects of the store.
const (
	// Postgres, with the pgx driver or another driver that takes $1 placeholders.
	Postgres Dialect = iota
	// SQLite 3.24 or later.
	SQLite
)

// String returns the name of the dialect.
func (d Dialect) String() string {
	switch d {
	case Postgres:
		return "postgres"
	case SQLite:
		return "sqlite"
	default:
		return "dialect(" + strconv.Itoa(int(d)) + ")"
	}
}

//go:embed schema/*.sql
var schemas embed.FS

// Schema returns the SQL that creates the table and its index.
func Schema(dialect Dialect) string {
	data, err := schemas.ReadFile("schema/" + dialect.String() + ".sql")
	if err != nil {
		panic(fmt.Sprintf("sqlstore: no schema for %v", dialect))
	}
	return string(data)
}

// Options are the options of [New].
type Options struct {
	// Dialect is the SQL dialect. The default is Postgres.
	Dialect Dialect
	// Now is the clock of the store. Each app server must have a good clock. Tests give a
	// fake one. The default is [time.Now].
	Now func() time.Time
}

// Store is an [idempotency.Store] on database/sql. It is safe for concurrent use.
type Store struct {
	db       *sql.DB
	dialect  Dialect
	now      func() time.Time
	claim    string
	read     string
	complete string
	release  string
	expired  string
}

var _ idempotency.Store = (*Store)(nil)

// New returns a store on a database. Create the table first: see [Schema] and [Store.Migrate].
func New(db *sql.DB, options Options) *Store {
	now := options.Now
	if now == nil {
		now = time.Now
	}
	s := &Store{db: db, dialect: options.Dialect, now: now}
	s.claim = s.bind(`INSERT INTO idempotency_records
  (store_key, fingerprint, state, token, status, headers, body, expires_at)
VALUES (?, ?, 'in-flight', ?, NULL, '[]', NULL, ?)
ON CONFLICT (store_key) DO UPDATE SET
  fingerprint = excluded.fingerprint, state = excluded.state, token = excluded.token,
  status = NULL, headers = '[]', body = NULL, expires_at = excluded.expires_at
WHERE idempotency_records.expires_at < ?`)
	s.read = s.bind(`SELECT fingerprint, state, status, headers, body, expires_at
FROM idempotency_records WHERE store_key = ?`)
	s.complete = s.bind(`UPDATE idempotency_records
SET state = 'completed', status = ?, headers = ?, body = ?, expires_at = ?
WHERE store_key = ? AND state = 'in-flight' AND token = ?`)
	s.release = s.bind(`DELETE FROM idempotency_records
WHERE store_key = ? AND state = 'in-flight' AND token = ?`)
	s.expired = s.bind(`DELETE FROM idempotency_records WHERE expires_at < ?`)
	return s
}

// bind writes the placeholders of the dialect: $1, $2 … for Postgres, ? for SQLite.
func (s *Store) bind(query string) string {
	if s.dialect != Postgres {
		return query
	}
	var out strings.Builder
	n := 0
	for _, r := range query {
		if r == '?' {
			n++
			out.WriteString("$" + strconv.Itoa(n))
			continue
		}
		out.WriteRune(r)
	}
	return out.String()
}

// Migrate creates the table and its index when they are missing.
func (s *Store) Migrate(ctx context.Context) error {
	for _, statement := range strings.Split(Schema(s.dialect), ";") {
		if !hasSQL(statement) {
			continue
		}
		if _, err := s.db.ExecContext(ctx, statement); err != nil {
			return fmt.Errorf("sqlstore: migrate: %w", err)
		}
	}
	return nil
}

func hasSQL(statement string) bool {
	for _, line := range strings.Split(statement, "\n") {
		line = strings.TrimSpace(line)
		if line != "" && !strings.HasPrefix(line, "--") {
			return true
		}
	}
	return false
}

// claimAttempts bounds the loop of INSERT and SELECT: a row can go between the two
// statements, after a release or at its expiry.
const claimAttempts = 5

// Claim implements [idempotency.Store].
func (s *Store) Claim(ctx context.Context, storeKey, fingerprint string, lockTimeout time.Duration) (idempotency.Claim, error) {
	for range claimAttempts {
		now := s.now().UnixMilli()
		token := idempotency.NewToken()
		result, err := s.db.ExecContext(ctx, s.claim, storeKey, fingerprint, token, now+lockTimeout.Milliseconds(), now)
		if err != nil {
			return idempotency.Claim{}, fmt.Errorf("sqlstore: claim: %w", err)
		}
		rows, err := result.RowsAffected()
		if err != nil {
			return idempotency.Claim{}, fmt.Errorf("sqlstore: claim: %w", err)
		}
		if rows == 1 {
			return idempotency.Claim{Outcome: idempotency.Claimed, Token: token}, nil
		}
		claim, found, err := s.readRecord(ctx, storeKey, now)
		if err != nil {
			return idempotency.Claim{}, err
		}
		if found {
			return claim, nil
		}
	}
	return idempotency.Claim{}, fmt.Errorf("sqlstore: the record of %s changed %d times during the claim", storeKey, claimAttempts)
}

func (s *Store) readRecord(ctx context.Context, storeKey string, now int64) (idempotency.Claim, bool, error) {
	var (
		fingerprint, state string
		status             sql.NullInt64
		headers            sql.NullString
		body               []byte
		expires            int64
	)
	err := s.db.QueryRowContext(ctx, s.read, storeKey).Scan(&fingerprint, &state, &status, &headers, &body, &expires)
	if errors.Is(err, sql.ErrNoRows) {
		return idempotency.Claim{}, false, nil
	}
	if err != nil {
		return idempotency.Claim{}, false, fmt.Errorf("sqlstore: read: %w", err)
	}
	if expires < now {
		return idempotency.Claim{}, false, nil
	}
	fingerprint = strings.TrimRight(fingerprint, " ")
	switch idempotency.Outcome(state) {
	case idempotency.InFlight:
		return idempotency.Claim{Outcome: idempotency.InFlight, Fingerprint: fingerprint}, true, nil
	case idempotency.Completed:
		response := idempotency.SavedResponse{Status: int(status.Int64), Headers: []idempotency.Header{}, Body: []byte{}}
		if headers.Valid && headers.String != "" {
			if err := json.Unmarshal([]byte(headers.String), &response.Headers); err != nil {
				return idempotency.Claim{}, false, fmt.Errorf("sqlstore: the headers of a record: %w", err)
			}
		}
		if body != nil {
			response.Body = body
		}
		return idempotency.Claim{Outcome: idempotency.Completed, Fingerprint: fingerprint, Response: &response}, true, nil
	default:
		return idempotency.Claim{}, false, fmt.Errorf("sqlstore: a record has the state %q", state)
	}
}

// Complete implements [idempotency.Store].
func (s *Store) Complete(ctx context.Context, storeKey, token string, response idempotency.SavedResponse, ttl time.Duration) error {
	headers := response.Headers
	if headers == nil {
		headers = []idempotency.Header{}
	}
	encoded, err := json.Marshal(headers)
	if err != nil {
		return err
	}
	body := response.Body
	if body == nil {
		body = []byte{}
	}
	expires := s.now().UnixMilli() + ttl.Milliseconds()
	if _, err := s.db.ExecContext(ctx, s.complete, response.Status, string(encoded), body, expires, storeKey, token); err != nil {
		return fmt.Errorf("sqlstore: complete: %w", err)
	}
	return nil
}

// Release implements [idempotency.Store].
func (s *Store) Release(ctx context.Context, storeKey, token string) error {
	if _, err := s.db.ExecContext(ctx, s.release, storeKey, token); err != nil {
		return fmt.Errorf("sqlstore: release: %w", err)
	}
	return nil
}

// DeleteExpired deletes each expired record, and returns the number of deleted rows. A claim
// reuses an expired row, so the table works without it; run it on a schedule to keep the
// table small.
func (s *Store) DeleteExpired(ctx context.Context) (int64, error) {
	result, err := s.db.ExecContext(ctx, s.expired, s.now().UnixMilli())
	if err != nil {
		return 0, fmt.Errorf("sqlstore: delete expired: %w", err)
	}
	return result.RowsAffected()
}
