// Package redisstore is an idempotency store on Redis, with go-redis.
//
// Each record is one key, "idempotency:<store key>", with a JSON value of a fixed shape, so
// that the engines of other languages can share the store:
//
//	{"v":1,"state":"in-flight","fingerprint":"<hex>","token":"<random>"}
//	{"v":1,"state":"completed","fingerprint":"<hex>","token":"<random>",
//	 "response":{"status":201,"headers":[["location","/orders/41"]],"body":"<base64>"}}
//
// A claim is SET key value NX PX lockTimeout, else GET. Complete and Release are Lua scripts
// that check the state and the token, then SET ... PX ttl or DEL. Redis drops a record at its
// expiry.
package redisstore

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"github.com/redis/go-redis/v9"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
)

// DefaultPrefix is the default prefix of each Redis key.
const DefaultPrefix = "idempotency:"

// Options are the options of [New].
type Options struct {
	// Prefix is put before each store key. The default is "idempotency:".
	Prefix string
}

// Store is an [idempotency.Store] on Redis. It is safe for concurrent use.
type Store struct {
	client redis.UniversalClient
	prefix string
}

var _ idempotency.Store = (*Store)(nil)

// New returns a store on a go-redis client: a *redis.Client, a *redis.ClusterClient or a
// *redis.Ring.
func New(client redis.UniversalClient, options Options) *Store {
	prefix := options.Prefix
	if prefix == "" {
		prefix = DefaultPrefix
	}
	return &Store{client: client, prefix: prefix}
}

type record struct {
	V           int                        `json:"v"`
	State       string                     `json:"state"`
	Fingerprint string                     `json:"fingerprint"`
	Token       string                     `json:"token"`
	Response    *idempotency.SavedResponse `json:"response,omitempty"`
}

const version = 1

// The scripts read the record with cjson, and write the completed record as text, so that an
// empty header list stays an array.
var (
	completeScript = redis.NewScript(`
local value = redis.call('GET', KEYS[1])
if not value then return 0 end
local record = cjson.decode(value)
if record.state ~= 'in-flight' or record.token ~= ARGV[1] then return 0 end
redis.call('SET', KEYS[1], '{"v":1,"state":"completed","fingerprint":' .. cjson.encode(record.fingerprint) ..
  ',"token":' .. cjson.encode(record.token) .. ',"response":' .. ARGV[2] .. '}', 'PX', ARGV[3])
return 1
`)
	releaseScript = redis.NewScript(`
local value = redis.call('GET', KEYS[1])
if not value then return 0 end
local record = cjson.decode(value)
if record.state ~= 'in-flight' or record.token ~= ARGV[1] then return 0 end
return redis.call('DEL', KEYS[1])
`)
)

// claimAttempts bounds the loop of SET NX and GET: a record can expire between the two calls.
const claimAttempts = 5

func milliseconds(d time.Duration) int64 {
	return max(1, d.Milliseconds())
}

// Claim implements [idempotency.Store].
func (s *Store) Claim(ctx context.Context, storeKey, fingerprint string, lockTimeout time.Duration) (idempotency.Claim, error) {
	key := s.prefix + storeKey
	for range claimAttempts {
		token := idempotency.NewToken()
		value, err := json.Marshal(record{V: version, State: string(idempotency.InFlight), Fingerprint: fingerprint, Token: token})
		if err != nil {
			return idempotency.Claim{}, err
		}
		err = s.client.Do(ctx, "SET", key, value, "NX", "PX", milliseconds(lockTimeout)).Err()
		if err == nil {
			return idempotency.Claim{Outcome: idempotency.Claimed, Token: token}, nil
		}
		if !errors.Is(err, redis.Nil) {
			return idempotency.Claim{}, err
		}
		existing, err := s.client.Get(ctx, key).Bytes()
		if errors.Is(err, redis.Nil) {
			continue
		}
		if err != nil {
			return idempotency.Claim{}, err
		}
		return decode(existing)
	}
	return idempotency.Claim{}, fmt.Errorf("redisstore: the record of %s changed %d times during the claim", storeKey, claimAttempts)
}

func decode(data []byte) (idempotency.Claim, error) {
	var r record
	if err := json.Unmarshal(data, &r); err != nil {
		return idempotency.Claim{}, fmt.Errorf("redisstore: a record is not valid JSON: %w", err)
	}
	if r.V != version {
		return idempotency.Claim{}, fmt.Errorf("redisstore: a record has version %d, not %d", r.V, version)
	}
	switch idempotency.Outcome(r.State) {
	case idempotency.InFlight:
		return idempotency.Claim{Outcome: idempotency.InFlight, Fingerprint: r.Fingerprint}, nil
	case idempotency.Completed:
		if r.Response == nil {
			return idempotency.Claim{}, errors.New("redisstore: a completed record has no response")
		}
		response := normalize(*r.Response)
		return idempotency.Claim{Outcome: idempotency.Completed, Fingerprint: r.Fingerprint, Response: &response}, nil
	default:
		return idempotency.Claim{}, fmt.Errorf("redisstore: a record has the state %q", r.State)
	}
}

func normalize(response idempotency.SavedResponse) idempotency.SavedResponse {
	if response.Headers == nil {
		response.Headers = []idempotency.Header{}
	}
	if response.Body == nil {
		response.Body = []byte{}
	}
	return response
}

// Complete implements [idempotency.Store].
func (s *Store) Complete(ctx context.Context, storeKey, token string, response idempotency.SavedResponse, ttl time.Duration) error {
	value, err := json.Marshal(normalize(response))
	if err != nil {
		return err
	}
	return completeScript.Run(ctx, s.client, []string{s.prefix + storeKey}, token, value, milliseconds(ttl)).Err()
}

// Release implements [idempotency.Store].
func (s *Store) Release(ctx context.Context, storeKey, token string) error {
	return releaseScript.Run(ctx, s.client, []string{s.prefix + storeKey}, token).Err()
}
