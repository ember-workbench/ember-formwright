package idempotency_test

import (
	"context"
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	"github.com/ember-workbench/ember-formwright/go/idempotency/storetest"
)

// fakeClock is a clock that a test moves by hand. It is safe for concurrent use.
type fakeClock struct {
	mu  sync.Mutex
	now time.Time
}

func newFakeClock() *fakeClock {
	return &fakeClock{now: time.UnixMilli(1_700_000_000_000)}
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

func TestMemoryStore(t *testing.T) {
	storetest.Run(t, func(t *testing.T) storetest.Harness {
		clock := newFakeClock()
		return storetest.Harness{
			Store:      idempotency.NewMemoryStore(idempotency.WithClock(clock.Now)),
			Advance:    clock.Advance,
			ExactClock: true,
		}
	})
}

func TestMemoryStoreOnTheRealClock(t *testing.T) {
	storetest.Run(t, func(t *testing.T) storetest.Harness {
		return storetest.Harness{Store: idempotency.NewMemoryStore(), Advance: time.Sleep}
	})
}

func TestMemoryStoreClaimRejectsCanceledContext(t *testing.T) {
	store := idempotency.NewMemoryStore()
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	if _, err := store.Claim(ctx, storetest.NewKey(), "f", time.Minute); !errors.Is(err, context.Canceled) {
		t.Errorf("Claim error = %v, want %v", err, context.Canceled)
	}
	if got := store.Len(); got != 0 {
		t.Errorf("Len = %d, want 0", got)
	}
}

func TestMemoryStoreDropsExpiredRecords(t *testing.T) {
	clock := newFakeClock()
	store := idempotency.NewMemoryStore(idempotency.WithClock(clock.Now))
	ctx := context.Background()
	for range 3 {
		if _, err := store.Claim(ctx, storetest.NewKey(), "f", time.Second); err != nil {
			t.Fatal(err)
		}
	}
	if store.Len() != 3 {
		t.Fatalf("Len = %d, want 3", store.Len())
	}
	clock.Advance(2 * time.Second)
	if _, err := store.Claim(ctx, storetest.NewKey(), "f", time.Second); err != nil {
		t.Fatal(err)
	}
	if store.Len() != 1 {
		t.Fatalf("Len after the sweep = %d, want 1", store.Len())
	}
}
