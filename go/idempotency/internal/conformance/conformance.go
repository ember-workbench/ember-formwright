// Package conformance is the shared part of the conformance apps (protocol FR-10): the
// profiles, the stores and the handler. Each app in the folders below it runs one framework.
// The reference app is conformanceHandler in packages/idempotency-conformance/src/app.ts.
package conformance

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	_ "github.com/jackc/pgx/v5/stdlib" // The Postgres driver of the SQL store.
	"github.com/redis/go-redis/v9"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	"github.com/ember-workbench/ember-formwright/go/idempotency/redisstore"
	"github.com/ember-workbench/ember-formwright/go/idempotency/sqlstore"
)

// Profile returns the options of the profile in FW_IDEM_PROFILE, with no store and no scope.
// "default" keeps each default and requires a key on /required only. "custom" changes each
// option.
func Profile() (idempotency.Options, error) {
	switch value := os.Getenv("FW_IDEM_PROFILE"); value {
	case "", "default":
		return idempotency.Options{Required: idempotency.RequirePaths("/required")}, nil
	case "custom":
		return idempotency.Options{
			Methods:          []string{"POST", "PATCH", "PUT"},
			Required:         idempotency.RequireAll(),
			TTL:              2 * time.Second,
			LockTimeout:      2 * time.Second,
			SaveServerErrors: true,
			MaxBodyBytes:     2048,
			MaxResponseBytes: 1024,
			SaveHeaders:      []string{"X-Saved"},
		}, nil
	default:
		return idempotency.Options{}, fmt.Errorf("FW_IDEM_PROFILE must be default or custom, not %s", value)
	}
}

// Store returns the store of an app: "memory", "redis" (FW_IDEM_REDIS_URL) or "sql"
// (FW_IDEM_POSTGRES_URL). The Redis store uses a random key prefix, so that two runs share no
// key. The SQL store creates its table when it is missing.
func Store(ctx context.Context, kind string) (idempotency.Store, error) {
	switch kind {
	case "memory":
		return idempotency.NewMemoryStore(), nil
	case "redis":
		url := os.Getenv("FW_IDEM_REDIS_URL")
		if url == "" {
			return nil, errors.New("set FW_IDEM_REDIS_URL")
		}
		options, err := redis.ParseURL(url)
		if err != nil {
			return nil, err
		}
		client := redis.NewClient(options)
		if err := client.Ping(ctx).Err(); err != nil {
			return nil, err
		}
		return redisstore.New(client, redisstore.Options{Prefix: "idempotency:go-conformance:" + randomHex(8) + ":"}), nil
	case "sql":
		url := os.Getenv("FW_IDEM_POSTGRES_URL")
		if url == "" {
			return nil, errors.New("set FW_IDEM_POSTGRES_URL")
		}
		db, err := sql.Open("pgx", url)
		if err != nil {
			return nil, err
		}
		store := sqlstore.New(db, sqlstore.Options{Dialect: sqlstore.Postgres})
		if err := store.Migrate(ctx); err != nil {
			return nil, err
		}
		return store, nil
	default:
		return nil, fmt.Errorf("the store must be memory, redis or sql, not %s", kind)
	}
}

func randomHex(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return hex.EncodeToString(b)
}

// User is the scope hook of each conformance app: the X-User header is the user.
func User(r *http.Request) string {
	return r.Header.Get("X-User")
}

// Counts counts the calls of the handler for each path. It is safe for concurrent use.
type Counts struct {
	mu     sync.Mutex
	counts map[string]int
}

// Add adds 1 to the count of a path, and returns the new count.
func (c *Counts) Add(path string) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.counts == nil {
		c.counts = map[string]int{}
	}
	c.counts[path]++
	return c.counts[path]
}

// Get returns the count of a path.
func (c *Counts) Get(path string) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.counts[path]
}

// Answer is the work of the handler for one request, with no framework: it counts the call,
// reads the body, waits X-Respond-Delay milliseconds, then returns the status, the headers and
// the JSON body. throw is true for X-Respond-Throw: the app then fails as its framework does.
func (c *Counts) Answer(r *http.Request) (status int, headers http.Header, body []byte, throw bool, err error) {
	path, _ := idempotency.PathAndTarget(r)
	count := c.Add(path)
	data, err := io.ReadAll(r.Body)
	if err != nil {
		return 0, nil, nil, false, err
	}
	if delay, _ := strconv.Atoi(r.Header.Get("X-Respond-Delay")); delay > 0 {
		time.Sleep(time.Duration(delay) * time.Millisecond)
	}
	if r.Header.Get("X-Respond-Throw") != "" {
		return 0, nil, nil, true, nil
	}
	status = http.StatusCreated
	if value := r.Header.Get("X-Respond-Status"); value != "" {
		if status, err = strconv.Atoi(value); err != nil {
			return 0, nil, nil, false, err
		}
	}
	size, _ := strconv.Atoi(r.Header.Get("X-Respond-Size"))
	n := strconv.Itoa(count)
	headers = http.Header{}
	headers.Set("Content-Type", "application/json")
	headers.Set("Location", path+"/"+n)
	headers.Set("ETag", `"`+n+`"`)
	headers.Set("X-Saved", n)
	headers.Set("X-Request-Id", n)
	headers.Add("Set-Cookie", "session="+n)
	body, err = json.Marshal(struct {
		Count      int    `json:"count"`
		Method     string `json:"method"`
		Path       string `json:"path"`
		BodySha256 string `json:"bodySha256"`
		BodyBytes  int    `json:"bodyBytes"`
		Padding    string `json:"padding"`
	}{count, r.Method, path, idempotency.SHA256Hex(data), len(data), strings.Repeat("x", size)})
	return status, headers, body, false, err
}

// CountOf answers GET /_conformance/count?path=<path>.
func (c *Counts) CountOf(r *http.Request) []byte {
	body, _ := json.Marshal(map[string]int{"count": c.Get(r.URL.Query().Get("path"))})
	return body
}

// Setup reads the flags -port and -store, and FW_IDEM_PROFILE. It returns the address to
// listen on and the options of the profile, with the store and no scope.
func Setup(defaultPort int) (string, idempotency.Options, error) {
	port := flag.Int("port", defaultPort, "the port to listen on")
	kind := flag.String("store", "memory", "the store: memory, redis (FW_IDEM_REDIS_URL) or sql (FW_IDEM_POSTGRES_URL)")
	flag.Parse()
	options, err := Profile()
	if err != nil {
		return "", options, err
	}
	options.Store, err = Store(context.Background(), *kind)
	return "127.0.0.1:" + strconv.Itoa(*port), options, err
}

// Serve serves a handler on an address. The net/http server runs each request in its own
// goroutine, so a slow request does not stop the others.
func Serve(name, address string, handler http.Handler) error {
	fmt.Printf("The %s conformance app listens on http://%s (profile %q)\n", name, address, os.Getenv("FW_IDEM_PROFILE"))
	server := &http.Server{Addr: address, Handler: handler, ReadHeaderTimeout: 10 * time.Second}
	return server.ListenAndServe()
}

// HealthPath and CountPath are the two routes of the runner.
const (
	HealthPath = "/_conformance/health"
	CountPath  = "/_conformance/count"
)
