// Package ptz rate-limits camera movement commands.
//
// macOS key repeat fires 10-15 events/sec while an arrow is held, and every
// PTZ command rides the same TUTK control channel as the video. Commands are
// dropped rather than queued: a queue turns a stuck key into minutes of drift
// on a camera nobody is watching.
package ptz

import (
	"sync"
	"time"
)

type state struct {
	inFlight bool
	last     time.Time
}

type Limiter struct {
	interval time.Duration
	mu       sync.Mutex
	cams     map[string]*state
}

func NewLimiter(interval time.Duration) *Limiter {
	return &Limiter{interval: interval, cams: map[string]*state{}}
}

// Begin reports whether a command for id may be sent now. When it returns
// true the caller MUST call End when the command completes.
func (l *Limiter) Begin(id string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()

	st, ok := l.cams[id]
	if !ok {
		st = &state{}
		l.cams[id] = st
	}
	if st.inFlight {
		return false
	}
	if !st.last.IsZero() && time.Since(st.last) < l.interval {
		return false
	}
	st.inFlight = true
	return true
}

// End releases the in-flight guard and starts the interval clock.
func (l *Limiter) End(id string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if st, ok := l.cams[id]; ok {
		st.inFlight = false
		st.last = time.Now()
	}
}
