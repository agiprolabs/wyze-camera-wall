package ptz

import (
	"testing"
	"time"
)

func TestLimiterAllowsFirstCommand(t *testing.T) {
	l := NewLimiter(150 * time.Millisecond)
	if !l.Begin("aa:bb") {
		t.Fatal("first command should be allowed")
	}
}

func TestLimiterDropsWhileInFlight(t *testing.T) {
	l := NewLimiter(150 * time.Millisecond)
	if !l.Begin("aa:bb") {
		t.Fatal("first command should be allowed")
	}
	if l.Begin("aa:bb") {
		t.Error("second command should be dropped while the first is in flight")
	}
}

func TestLimiterDropsInsideInterval(t *testing.T) {
	l := NewLimiter(time.Hour) // long interval: the rate limit, not the in-flight guard
	l.Begin("aa:bb")
	l.End("aa:bb")
	if l.Begin("aa:bb") {
		t.Error("command inside the interval should be dropped")
	}
}

func TestLimiterAllowsAfterInterval(t *testing.T) {
	l := NewLimiter(time.Millisecond)
	l.Begin("aa:bb")
	l.End("aa:bb")
	time.Sleep(5 * time.Millisecond)
	if !l.Begin("aa:bb") {
		t.Error("command after the interval should be allowed")
	}
}

func TestLimiterIsPerCamera(t *testing.T) {
	l := NewLimiter(time.Hour)
	if !l.Begin("aa:bb") {
		t.Fatal("camera A should be allowed")
	}
	if !l.Begin("cc:dd") {
		t.Error("camera B must not be throttled by camera A")
	}
}

// A stuck arrow key must not queue: 20 rapid presses send one command.
func TestLimiterBurstSendsOnce(t *testing.T) {
	l := NewLimiter(time.Hour)
	sent := 0
	for i := 0; i < 20; i++ {
		if l.Begin("aa:bb") {
			sent++
			l.End("aa:bb")
		}
	}
	if sent != 1 {
		t.Errorf("burst of 20 sent %d commands, want 1", sent)
	}
}
