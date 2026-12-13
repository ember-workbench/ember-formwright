package redisstore_test

import (
	"context"
	"encoding/json"
	"os"
	"testing"
	"time"

	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	"github.com/ember-workbench/ember-formwright/go/idempotency/redisstore"
	"github.com/ember-workbench/ember-formwright/go/idempotency/storetest"
)

// TestRedisStoreOnMiniredis runs the store suite on an in-process Redis, so it needs no
// server.
func TestRedisStoreOnMiniredis(t *testing.T) {
	storetest.Run(t, func(t *testing.T) storetest.Harness {
		server := miniredis.RunT(t)
		client := redis.NewClient(&redis.Options{Addr: server.Addr()})
		t.Cleanup(func() { _ = client.Close() })
		return storetest.Harness{Store: redisstore.New(client, redisstore.Options{}), Advance: server.FastForward}
	})
}

// TestRedisStoreOnRedis runs the store suite on the server of FW_IDEM_REDIS_URL, with a random
// key prefix. CI sets the variable.
func TestRedisStoreOnRedis(t *testing.T) {
	client := realRedis(t)
	storetest.Run(t, func(t *testing.T) storetest.Harness {
		return storetest.Harness{Store: redisstore.New(client, redisstore.Options{Prefix: prefix(t)}), Advance: time.Sleep}
	})
}

func realRedis(t *testing.T) *redis.Client {
	t.Helper()
	url := os.Getenv("FW_IDEM_REDIS_URL")
	if url == "" {
		t.Skip("FW_IDEM_REDIS_URL is not set")
	}
	options, err := redis.ParseURL(url)
	if err != nil {
		t.Fatal(err)
	}
	client := redis.NewClient(options)
	t.Cleanup(func() { _ = client.Close() })
	return client
}

func prefix(t *testing.T) string {
	return "idempotency:go-test:" + storetest.NewKey()[:16] + ":"
}

// TestTheRecordHasTheSharedShape checks the JSON of a record, so that two languages can share
// one Redis store.
func TestTheRecordHasTheSharedShape(t *testing.T) {
	server := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: server.Addr()})
	defer client.Close()
	store := redisstore.New(client, redisstore.Options{})
	ctx := context.Background()
	key := storetest.NewKey()
	fingerprint := storetest.NewKey()

	claim, err := store.Claim(ctx, key, fingerprint, time.Minute)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := server.Get("idempotency:" + key)
	if err != nil {
		t.Fatal(err)
	}
	want := `{"v":1,"state":"in-flight","fingerprint":"` + fingerprint + `","token":"` + claim.Token + `"}`
	if raw != want {
		t.Fatalf("in-flight record\n%s\nwant\n%s", raw, want)
	}
	if ttl := server.TTL("idempotency:" + key); ttl != time.Minute {
		t.Fatalf("lock expiry %v, want 1m", ttl)
	}

	response := idempotency.SavedResponse{
		Status:  201,
		Headers: []idempotency.Header{{Name: "location", Value: "/orders/41"}},
		Body:    []byte(`{"id":41}`),
	}
	if err := store.Complete(ctx, key, claim.Token, response, time.Hour); err != nil {
		t.Fatal(err)
	}
	raw, _ = server.Get("idempotency:" + key)
	var record map[string]any
	if err := json.Unmarshal([]byte(raw), &record); err != nil {
		t.Fatal(err)
	}
	wantRecord := map[string]any{
		"v":           float64(1),
		"state":       "completed",
		"fingerprint": fingerprint,
		"token":       claim.Token,
		"response": map[string]any{
			"status":  float64(201),
			"headers": []any{[]any{"location", "/orders/41"}},
			"body":    "eyJpZCI6NDF9",
		},
	}
	if got, _ := json.Marshal(record); string(got) != mustJSON(wantRecord) {
		t.Fatalf("completed record\n%s\nwant\n%s", got, mustJSON(wantRecord))
	}
	if ttl := server.TTL("idempotency:" + key); ttl != time.Hour {
		t.Fatalf("record expiry %v, want 1h", ttl)
	}
}

func mustJSON(v any) string {
	data, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return string(data)
}

// TestAStoreReadsARecordOfAnotherLanguage reads a record that another engine wrote, with the
// keys in another order and an empty header list.
func TestAStoreReadsARecordOfAnotherLanguage(t *testing.T) {
	server := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: server.Addr()})
	defer client.Close()
	key := storetest.NewKey()
	if err := server.Set("idempotency:"+key, `{"response":{"body":"","headers":[],"status":204},"token":"t","fingerprint":"f","state":"completed","v":1}`); err != nil {
		t.Fatal(err)
	}
	claim, err := redisstore.New(client, redisstore.Options{}).Claim(context.Background(), key, "f", time.Minute)
	if err != nil {
		t.Fatal(err)
	}
	if claim.Outcome != idempotency.Completed || claim.Fingerprint != "f" || claim.Response.Status != 204 ||
		len(claim.Response.Headers) != 0 || len(claim.Response.Body) != 0 {
		t.Fatalf("claim %+v", claim)
	}
}

func TestAPrefixOption(t *testing.T) {
	server := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: server.Addr()})
	defer client.Close()
	key := storetest.NewKey()
	if _, err := redisstore.New(client, redisstore.Options{Prefix: "app:"}).Claim(context.Background(), key, "f", time.Minute); err != nil {
		t.Fatal(err)
	}
	if !server.Exists("app:" + key) {
		t.Fatalf("keys %v, want app:%s", server.Keys(), key)
	}
}

func TestAnUnknownRecordVersionIsAnError(t *testing.T) {
	server := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: server.Addr()})
	defer client.Close()
	key := storetest.NewKey()
	_ = server.Set("idempotency:"+key, `{"v":2,"state":"in-flight","fingerprint":"f","token":"t"}`)
	if _, err := redisstore.New(client, redisstore.Options{}).Claim(context.Background(), key, "f", time.Minute); err == nil {
		t.Fatal("a record of version 2 gave no error")
	}
}
