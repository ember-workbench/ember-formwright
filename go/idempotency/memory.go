package idempotency

import (
	"context"
	"sync"
	"time"
)

type memoryRecord struct {
	state       Outcome
	fingerprint string
	token       string
	response    SavedResponse
	expires     int64
}

const sweepEvery = int64(1000)

// MemoryStore keeps the records in the memory of one process. A mutex makes each claim
// atomic. Use it for tests and for an app with one process. Each app server keeps its own
// records, so an app with more processes needs the Redis store or the SQL store.
type MemoryStore struct {
	mu        sync.Mutex
	records   map[string]*memoryRecord
	now       func() time.Time
	lastSweep int64
}

// MemoryOption changes a [MemoryStore].
type MemoryOption func(*MemoryStore)

// WithClock sets the clock of a [MemoryStore]. Tests give a fake clock. The default is
// [time.Now].
func WithClock(now func() time.Time) MemoryOption {
	return func(s *MemoryStore) { s.now = now }
}

// NewMemoryStore returns an empty store.
func NewMemoryStore(options ...MemoryOption) *MemoryStore {
	s := &MemoryStore{records: map[string]*memoryRecord{}, now: time.Now}
	for _, option := range options {
		option(s)
	}
	s.lastSweep = s.now().UnixMilli()
	return s
}

// Len returns the number of records, with the expired records that a sweep did not drop yet.
func (s *MemoryStore) Len() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.records)
}

// Claim implements [Store]. If ctx is done when the store takes the lock,
// Claim returns ctx.Err() without changing any records.
func (s *MemoryStore) Claim(ctx context.Context, storeKey, fingerprint string, lockTimeout time.Duration) (Claim, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return Claim{}, err
	}
	now := s.now().UnixMilli()
	s.sweep(now)
	if record, ok := s.records[storeKey]; ok && record.expires >= now {
		if record.state == InFlight {
			return Claim{Outcome: InFlight, Fingerprint: record.fingerprint}, nil
		}
		response := CopyResponse(record.response)
		return Claim{Outcome: Completed, Fingerprint: record.fingerprint, Response: &response}, nil
	}
	token := NewToken()
	s.records[storeKey] = &memoryRecord{
		state:       InFlight,
		fingerprint: fingerprint,
		token:       token,
		expires:     now + lockTimeout.Milliseconds(),
	}
	return Claim{Outcome: Claimed, Token: token}, nil
}

// Complete implements [Store].
func (s *MemoryStore) Complete(_ context.Context, storeKey, token string, response SavedResponse, ttl time.Duration) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	record, ok := s.records[storeKey]
	if !ok || record.state != InFlight || record.token != token {
		return nil
	}
	record.state = Completed
	record.response = CopyResponse(response)
	record.expires = s.now().UnixMilli() + ttl.Milliseconds()
	return nil
}

// Release implements [Store].
func (s *MemoryStore) Release(_ context.Context, storeKey, token string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if record, ok := s.records[storeKey]; ok && record.state == InFlight && record.token == token {
		delete(s.records, storeKey)
	}
	return nil
}

func (s *MemoryStore) sweep(now int64) {
	if now-s.lastSweep < sweepEvery {
		return
	}
	s.lastSweep = now
	for key, record := range s.records {
		if record.expires < now {
			delete(s.records, key)
		}
	}
}
