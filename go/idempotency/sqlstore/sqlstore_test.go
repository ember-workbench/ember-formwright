package sqlstore_test

import (
	"context"
	"database/sql"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	_ "github.com/jackc/pgx/v5/stdlib"
	_ "modernc.org/sqlite"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	"github.com/ember-workbench/ember-formwright/go/idempotency/sqlstore"
	"github.com/ember-workbench/ember-formwright/go/idempotency/storetest"
)

type fakeClock struct {
	mu  sync.Mutex
	now time.Time
}

func (c *fakeClock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

func (c *fakeClock) Advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.now = c.now.Add(d)
}

func openSQLite(t *testing.T) *sql.DB {
	t.Helper()
	path := filepath.Join(t.TempDir(), "idempotency.db")
	// With synchronous(NORMAL), a commit in WAL mode does not wait for an fsync. On a CI runner
	// one fsync can take 100 ms, and the suite on the real clock has margins of 100 ms.
	db, err := sql.Open("sqlite",
		"file:"+path+"?_pragma=busy_timeout(10000)&_pragma=journal_mode(WAL)&_pragma=synchronous(NORMAL)")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	return db
}

func openPostgres(t *testing.T) *sql.DB {
	t.Helper()
	url := os.Getenv("FW_IDEM_POSTGRES_URL")
	if url == "" {
		t.Skip("FW_IDEM_POSTGRES_URL is not set")
	}
	db, err := sql.Open("pgx", url)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		// The suite on a fake clock leaves rows that expired in real time.
		if _, err := sqlstore.New(db, sqlstore.Options{}).DeleteExpired(context.Background()); err != nil {
			t.Error(err)
		}
		_ = db.Close()
	})
	return db
}

func migrated(t *testing.T, db *sql.DB, options sqlstore.Options) *sqlstore.Store {
	t.Helper()
	store := sqlstore.New(db, options)
	if err := store.Migrate(context.Background()); err != nil {
		t.Fatalf("Migrate: %v", err)
	}
	return store
}

func TestSQLiteStore(t *testing.T) {
	db := openSQLite(t)
	storetest.Run(t, func(t *testing.T) storetest.Harness {
		clock := &fakeClock{now: time.UnixMilli(1_700_000_000_000)}
		store := migrated(t, db, sqlstore.Options{Dialect: sqlstore.SQLite, Now: clock.Now})
		return storetest.Harness{Store: store, Advance: clock.Advance, ExactClock: true}
	})
}

func TestSQLiteStoreOnTheRealClock(t *testing.T) {
	db := openSQLite(t)
	storetest.Run(t, func(t *testing.T) storetest.Harness {
		return storetest.Harness{Store: migrated(t, db, sqlstore.Options{Dialect: sqlstore.SQLite}), Advance: time.Sleep}
	})
}

func TestPostgresStore(t *testing.T) {
	db := openPostgres(t)
	storetest.Run(t, func(t *testing.T) storetest.Harness {
		clock := &fakeClock{now: time.UnixMilli(1_700_000_000_000)}
		store := migrated(t, db, sqlstore.Options{Dialect: sqlstore.Postgres, Now: clock.Now})
		return storetest.Harness{Store: store, Advance: clock.Advance, ExactClock: true}
	})
}

func TestPostgresStoreOnTheRealClock(t *testing.T) {
	db := openPostgres(t)
	storetest.Run(t, func(t *testing.T) storetest.Harness {
		return storetest.Harness{Store: migrated(t, db, sqlstore.Options{Dialect: sqlstore.Postgres}), Advance: time.Sleep}
	})
}

func TestMigrateTwiceIsSafe(t *testing.T) {
	db := openSQLite(t)
	migrated(t, db, sqlstore.Options{Dialect: sqlstore.SQLite})
	migrated(t, db, sqlstore.Options{Dialect: sqlstore.SQLite})
}

func TestTheRowHasTheColumnsOfThePlan(t *testing.T) {
	db := openSQLite(t)
	clock := &fakeClock{now: time.UnixMilli(1_700_000_000_000)}
	store := migrated(t, db, sqlstore.Options{Dialect: sqlstore.SQLite, Now: clock.Now})
	ctx := context.Background()
	key, fingerprint := storetest.NewKey(), storetest.NewKey()
	claim, err := store.Claim(ctx, key, fingerprint, time.Minute)
	if err != nil {
		t.Fatal(err)
	}
	var state, token, headers string
	var status sql.NullInt64
	var body []byte
	var expires int64
	row := db.QueryRow(`SELECT state, token, status, headers, body, expires_at FROM idempotency_records WHERE store_key = ?`, key)
	if err := row.Scan(&state, &token, &status, &headers, &body, &expires); err != nil {
		t.Fatal(err)
	}
	if state != "in-flight" || token != claim.Token || status.Valid || body != nil || expires != 1_700_000_060_000 {
		t.Fatalf("in-flight row: %s %s %v %q %v %d", state, token, status, headers, body, expires)
	}
	response := idempotency.SavedResponse{
		Status:  201,
		Headers: []idempotency.Header{{Name: "location", Value: "/orders/41"}},
		Body:    []byte(`{"id":41}`),
	}
	if err := store.Complete(ctx, key, claim.Token, response, time.Hour); err != nil {
		t.Fatal(err)
	}
	row = db.QueryRow(`SELECT state, status, headers, body, expires_at FROM idempotency_records WHERE store_key = ?`, key)
	if err := row.Scan(&state, &status, &headers, &body, &expires); err != nil {
		t.Fatal(err)
	}
	if state != "completed" || status.Int64 != 201 || headers != `[["location","/orders/41"]]` ||
		string(body) != `{"id":41}` || expires != 1_700_003_600_000 {
		t.Fatalf("completed row: %s %v %q %q %d", state, status, headers, body, expires)
	}
}

func TestDeleteExpiredDropsOnlyExpiredRecords(t *testing.T) {
	db := openSQLite(t)
	clock := &fakeClock{now: time.UnixMilli(1_700_000_000_000)}
	store := migrated(t, db, sqlstore.Options{Dialect: sqlstore.SQLite, Now: clock.Now})
	ctx := context.Background()
	for _, lock := range []time.Duration{time.Second, time.Second, time.Hour} {
		if _, err := store.Claim(ctx, storetest.NewKey(), storetest.NewKey(), lock); err != nil {
			t.Fatal(err)
		}
	}
	clock.Advance(2 * time.Second)
	deleted, err := store.DeleteExpired(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if deleted != 2 {
		t.Fatalf("DeleteExpired deleted %d rows, want 2", deleted)
	}
}

func TestTheSchemaFilesHaveTheTable(t *testing.T) {
	for _, dialect := range []sqlstore.Dialect{sqlstore.Postgres, sqlstore.SQLite} {
		schema := sqlstore.Schema(dialect)
		for _, column := range []string{"store_key", "fingerprint", "state", "token", "status", "headers", "body", "expires_at"} {
			if !strings.Contains(schema, column) {
				t.Fatalf("the schema of %v has no %s:\n%s", dialect, column, schema)
			}
		}
	}
}
