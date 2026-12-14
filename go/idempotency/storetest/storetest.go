// Package storetest is the shared test suite of the idempotency stores (protocol FR-8). The
// memory, Redis and SQL stores run it, and so can a store of your own:
//
//	func TestMyStore(t *testing.T) {
//		storetest.Run(t, func(t *testing.T) storetest.Harness {
//			return storetest.Harness{Store: newMyStore(t), Advance: time.Sleep}
//		})
//	}
package storetest

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"reflect"
	"sync"
	"testing"
	"time"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
)

// Harness is one store under test, with a clock that the suite can move.
type Harness struct {
	// Store is a new store, or a store with no record of the keys that the suite makes.
	Store idempotency.Store
	// Advance moves the clock of the store forward. A store on a real clock sleeps.
	Advance func(d time.Duration)
	// ExactClock is true when Advance moves a fake clock. The suite then tests that a record
	// is live at its exact expiry time, and expires 1 ms later.
	ExactClock bool
}

// Unit is the lock timeout and the ttl of the suite. A store on a real clock waits about two
// units in the slowest case.
const Unit = 200 * time.Millisecond

// Concurrency is the number of claims that start at the same time in the concurrency case.
const Concurrency = 50

// Run runs each case of the suite. newHarness makes a harness for each case.
func Run(t *testing.T, newHarness func(t *testing.T) Harness) {
	t.Helper()
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			c.run(t, newHarness(t))
		})
	}
}

// NewKey returns a random store key: 64 hex characters, as the engine makes them.
func NewKey() string {
	var b [32]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic(err)
	}
	return hex.EncodeToString(b[:])
}

type testCase struct {
	name string
	run  func(t *testing.T, h Harness)
}

const (
	fingerprintA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	fingerprintB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
)

var ctx = context.Background()

func response() idempotency.SavedResponse {
	return idempotency.SavedResponse{
		Status: 201,
		Headers: []idempotency.Header{
			{Name: "content-type", Value: "application/json"},
			{Name: "location", Value: "/orders/41"},
			{Name: "link", Value: "</a>; rel=a"},
			{Name: "link", Value: "</b>; rel=b"},
		},
		Body: []byte{'{', '}', 0x00, 0xff, 0x80, '\n'},
	}
}

func claim(t *testing.T, h Harness, key, fingerprint string, lock time.Duration) idempotency.Claim {
	t.Helper()
	result, err := h.Store.Claim(ctx, key, fingerprint, lock)
	if err != nil {
		t.Fatalf("Claim: %v", err)
	}
	return result
}

func complete(t *testing.T, h Harness, key, token string, r idempotency.SavedResponse, ttl time.Duration) {
	t.Helper()
	if err := h.Store.Complete(ctx, key, token, r, ttl); err != nil {
		t.Fatalf("Complete: %v", err)
	}
}

func release(t *testing.T, h Harness, key, token string) {
	t.Helper()
	if err := h.Store.Release(ctx, key, token); err != nil {
		t.Fatalf("Release: %v", err)
	}
}

func mustClaim(t *testing.T, h Harness, key, fingerprint string, lock time.Duration) string {
	t.Helper()
	result := claim(t, h, key, fingerprint, lock)
	if result.Outcome != idempotency.Claimed {
		t.Fatalf("Claim: outcome %q, want claimed", result.Outcome)
	}
	if result.Token == "" {
		t.Fatal("Claim: a claimed record has no token")
	}
	return result.Token
}

func expectInFlight(t *testing.T, result idempotency.Claim, fingerprint string) {
	t.Helper()
	if result.Outcome != idempotency.InFlight {
		t.Fatalf("Claim: outcome %q, want in-flight", result.Outcome)
	}
	if result.Fingerprint != fingerprint {
		t.Fatalf("Claim: fingerprint %q, want %q", result.Fingerprint, fingerprint)
	}
}

func expectCompleted(t *testing.T, result idempotency.Claim, fingerprint string, want idempotency.SavedResponse) {
	t.Helper()
	if result.Outcome != idempotency.Completed {
		t.Fatalf("Claim: outcome %q, want completed", result.Outcome)
	}
	if result.Fingerprint != fingerprint {
		t.Fatalf("Claim: fingerprint %q, want %q", result.Fingerprint, fingerprint)
	}
	if result.Response == nil {
		t.Fatal("Claim: a completed record has no response")
	}
	got := *result.Response
	if got.Status != want.Status {
		t.Fatalf("response status %d, want %d", got.Status, want.Status)
	}
	if len(got.Headers) != len(want.Headers) || (len(want.Headers) > 0 && !reflect.DeepEqual(got.Headers, want.Headers)) {
		t.Fatalf("response headers %v, want %v", got.Headers, want.Headers)
	}
	if string(got.Body) != string(want.Body) {
		t.Fatalf("response body %q, want %q", got.Body, want.Body)
	}
}

var cases = []testCase{
	{
		name: "the first claim wins, and a second claim sees the record in flight",
		run: func(t *testing.T, h Harness) {
			key := NewKey()
			mustClaim(t, h, key, fingerprintA, Unit)
			expectInFlight(t, claim(t, h, key, fingerprintB, Unit), fingerprintA)
		},
	},
	{
		name: "each claim gets a new token",
		run: func(t *testing.T, h Harness) {
			one := mustClaim(t, h, NewKey(), fingerprintA, Unit)
			two := mustClaim(t, h, NewKey(), fingerprintA, Unit)
			if one == two {
				t.Fatalf("two claims got the same token %q", one)
			}
		},
	},
	{
		name: "a completed record gives its response and its fingerprint",
		run: func(t *testing.T, h Harness) {
			key := NewKey()
			token := mustClaim(t, h, key, fingerprintA, Unit)
			complete(t, h, key, token, response(), Unit)
			expectCompleted(t, claim(t, h, key, fingerprintB, Unit), fingerprintA, response())
		},
	},
	{
		name: "a response with no headers and an empty body stays so",
		run: func(t *testing.T, h Harness) {
			key := NewKey()
			token := mustClaim(t, h, key, fingerprintA, Unit)
			empty := idempotency.SavedResponse{Status: 204, Headers: []idempotency.Header{}, Body: []byte{}}
			complete(t, h, key, token, empty, Unit)
			expectCompleted(t, claim(t, h, key, fingerprintA, Unit), fingerprintA, empty)
		},
	},
	{
		name: "the saved response is a copy",
		run: func(t *testing.T, h Harness) {
			key := NewKey()
			token := mustClaim(t, h, key, fingerprintA, Unit)
			r := response()
			complete(t, h, key, token, r, Unit)
			r.Body[0] = 'X'
			r.Headers[0].Value = "text/plain"
			expectCompleted(t, claim(t, h, key, fingerprintA, Unit), fingerprintA, response())
		},
	},
	{
		name: "a release lets the next request claim the key",
		run: func(t *testing.T, h Harness) {
			key := NewKey()
			token := mustClaim(t, h, key, fingerprintA, Unit)
			release(t, h, key, token)
			if next := mustClaim(t, h, key, fingerprintB, Unit); next == token {
				t.Fatal("the next claim got the old token")
			}
		},
	},
	{
		name: "a lock expires after the lock timeout, and is live until then",
		run: func(t *testing.T, h Harness) {
			key := NewKey()
			mustClaim(t, h, key, fingerprintA, Unit)
			if h.ExactClock {
				h.Advance(Unit)
				expectInFlight(t, claim(t, h, key, fingerprintB, Unit), fingerprintA)
				h.Advance(time.Millisecond)
			} else {
				h.Advance(Unit / 2)
				expectInFlight(t, claim(t, h, key, fingerprintB, Unit), fingerprintA)
				h.Advance(Unit)
			}
			mustClaim(t, h, key, fingerprintB, Unit)
		},
	},
	{
		name: "a record expires after the ttl, and is live until then",
		run: func(t *testing.T, h Harness) {
			key := NewKey()
			token := mustClaim(t, h, key, fingerprintA, Unit)
			complete(t, h, key, token, response(), 2*Unit)
			if h.ExactClock {
				h.Advance(2 * Unit)
				expectCompleted(t, claim(t, h, key, fingerprintA, Unit), fingerprintA, response())
				h.Advance(time.Millisecond)
			} else {
				h.Advance(Unit)
				expectCompleted(t, claim(t, h, key, fingerprintA, Unit), fingerprintA, response())
				h.Advance(Unit + Unit/2)
			}
			mustClaim(t, h, key, fingerprintA, Unit)
		},
	},
	{
		name: "the ttl starts when the record completes",
		run: func(t *testing.T, h Harness) {
			// A ttl from the claim ends before the last claim. A slow runner only adds time
			// between the steps, so the ttl from the completion has a margin of 1.5 units.
			key := NewKey()
			token := mustClaim(t, h, key, fingerprintA, 4*Unit)
			h.Advance(2 * Unit)
			complete(t, h, key, token, response(), 2*Unit)
			h.Advance(Unit / 2)
			expectCompleted(t, claim(t, h, key, fingerprintA, Unit), fingerprintA, response())
		},
	},
	{
		name: "an old token cannot complete or release a newer claim",
		run: func(t *testing.T, h Harness) {
			key := NewKey()
			old := mustClaim(t, h, key, fingerprintA, Unit)
			h.Advance(Unit + Unit/2)
			newer := mustClaim(t, h, key, fingerprintB, 5*Unit)
			complete(t, h, key, old, response(), 5*Unit)
			expectInFlight(t, claim(t, h, key, fingerprintA, Unit), fingerprintB)
			release(t, h, key, old)
			expectInFlight(t, claim(t, h, key, fingerprintA, Unit), fingerprintB)
			complete(t, h, key, newer, response(), 5*Unit)
			expectCompleted(t, claim(t, h, key, fingerprintA, Unit), fingerprintB, response())
		},
	},
	{
		name: "a wrong token cannot complete or release a record",
		run: func(t *testing.T, h Harness) {
			key := NewKey()
			mustClaim(t, h, key, fingerprintA, Unit)
			complete(t, h, key, idempotency.NewToken(), response(), Unit)
			expectInFlight(t, claim(t, h, key, fingerprintA, Unit), fingerprintA)
			release(t, h, key, idempotency.NewToken())
			expectInFlight(t, claim(t, h, key, fingerprintA, Unit), fingerprintA)
		},
	},
	{
		name: "a completed record does not change",
		run: func(t *testing.T, h Harness) {
			key := NewKey()
			token := mustClaim(t, h, key, fingerprintA, Unit)
			complete(t, h, key, token, response(), 5*Unit)
			other := idempotency.SavedResponse{Status: 500, Headers: []idempotency.Header{}, Body: []byte("x")}
			complete(t, h, key, token, other, 5*Unit)
			release(t, h, key, token)
			expectCompleted(t, claim(t, h, key, fingerprintA, Unit), fingerprintA, response())
		},
	},
	{
		name: "complete and release of a key with no record do nothing",
		run: func(t *testing.T, h Harness) {
			key := NewKey()
			complete(t, h, key, idempotency.NewToken(), response(), Unit)
			release(t, h, key, idempotency.NewToken())
			mustClaim(t, h, key, fingerprintA, Unit)
		},
	},
	{
		name: "two store keys are two records",
		run: func(t *testing.T, h Harness) {
			one, two := NewKey(), NewKey()
			mustClaim(t, h, one, fingerprintA, Unit)
			mustClaim(t, h, two, fingerprintA, Unit)
		},
	},
	{
		name: "50 concurrent claims of one key give exactly one claimed",
		run: func(t *testing.T, h Harness) {
			key := NewKey()
			start := make(chan struct{})
			results := make([]idempotency.Claim, Concurrency)
			errs := make([]error, Concurrency)
			var wg sync.WaitGroup
			for i := range Concurrency {
				wg.Add(1)
				go func() {
					defer wg.Done()
					<-start
					results[i], errs[i] = h.Store.Claim(ctx, key, fingerprintA, 10*Unit)
				}()
			}
			close(start)
			wg.Wait()
			claimed := 0
			for i, result := range results {
				if errs[i] != nil {
					t.Fatalf("claim %d: %v", i, errs[i])
				}
				switch result.Outcome {
				case idempotency.Claimed:
					claimed++
				case idempotency.InFlight:
					if result.Fingerprint != fingerprintA {
						t.Fatalf("claim %d: fingerprint %q", i, result.Fingerprint)
					}
				default:
					t.Fatalf("claim %d: outcome %q", i, result.Outcome)
				}
			}
			if claimed != 1 {
				t.Fatalf("%d claims got claimed, want exactly 1", claimed)
			}
		},
	},
}
