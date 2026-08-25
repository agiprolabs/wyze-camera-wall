package go2rtc

import (
	"bufio"
	"context"
	"fmt"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"sync"
	"time"
)

// Supervisor runs go2rtc as a child process and keeps it alive.
//
// go2rtc is supervised here rather than by launchd because it is an
// implementation detail of this service: it is started with a config we
// generate, it must die when we die, and nothing else should be able to see or
// restart it independently.
type Supervisor struct {
	BinaryPath string
	ConfigPath string
	Logger     *log.Logger

	mu      sync.Mutex
	cmd     *exec.Cmd
	running bool
}

// NewSupervisor locates the go2rtc binary next to the running executable, then
// falls back to PATH.
func NewSupervisor(stateDir string, logger *log.Logger) (*Supervisor, error) {
	configPath, err := EnsureConfig(stateDir)
	if err != nil {
		return nil, err
	}

	binary, err := findBinary()
	if err != nil {
		return nil, err
	}
	return &Supervisor{BinaryPath: binary, ConfigPath: configPath, Logger: logger}, nil
}

func findBinary() (string, error) {
	if env := os.Getenv("GO2RTC_BINARY"); env != "" {
		if _, err := os.Stat(env); err == nil {
			return env, nil
		}
		return "", fmt.Errorf("GO2RTC_BINARY=%s does not exist", env)
	}
	if exe, err := os.Executable(); err == nil {
		dir := filepath.Dir(exe)
		for _, candidate := range []string{
			filepath.Join(dir, "go2rtc"),                  // alongside us
			filepath.Join(dir, "..", "Helpers", "go2rtc"), // inside an .app bundle
		} {
			if _, err := os.Stat(candidate); err == nil {
				return filepath.Abs(candidate)
			}
		}
	}
	if p, err := exec.LookPath("go2rtc"); err == nil {
		return p, nil
	}
	return "", fmt.Errorf("go2rtc binary not found (set GO2RTC_BINARY)")
}

// Start launches go2rtc and restarts it if it exits, until ctx is cancelled.
func (s *Supervisor) Start(ctx context.Context) {
	go func() {
		backoff := time.Second
		for ctx.Err() == nil {
			if err := s.runOnce(ctx); err != nil && ctx.Err() == nil {
				s.logf("go2rtc exited: %v (restarting in %s)", err, backoff)
			}
			select {
			case <-ctx.Done():
				return
			case <-time.After(backoff):
			}
			// Cap the backoff so a persistently broken config does not spin,
			// but stay responsive enough that a transient failure recovers fast.
			if backoff < 15*time.Second {
				backoff *= 2
			}
		}
	}()
}

func (s *Supervisor) runOnce(ctx context.Context) error {
	cmd := exec.CommandContext(ctx, s.BinaryPath, "-config", s.ConfigPath)
	// Run from the config's directory so any relative paths go2rtc writes stay
	// contained in our state directory.
	cmd.Dir = filepath.Dir(s.ConfigPath)

	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	cmd.Stderr = cmd.Stdout

	if err := cmd.Start(); err != nil {
		return fmt.Errorf("start go2rtc: %w", err)
	}

	s.mu.Lock()
	s.cmd, s.running = cmd, true
	s.mu.Unlock()

	go func() {
		scanner := bufio.NewScanner(stdout)
		for scanner.Scan() {
			s.logf("go2rtc | %s", scanner.Text())
		}
	}()

	err = cmd.Wait()

	s.mu.Lock()
	s.running = false
	s.mu.Unlock()
	return err
}

// WaitReady blocks until go2rtc answers its API or the timeout elapses.
func (s *Supervisor) WaitReady(ctx context.Context, timeout time.Duration) bool {
	client := NewClient()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if ctx.Err() != nil {
			return false
		}
		if client.Ready(ctx) {
			return true
		}
		time.Sleep(250 * time.Millisecond)
	}
	return false
}

func (s *Supervisor) Running() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.running
}

// Restart kills the current process; the supervise loop starts a fresh one.
//
// Needed after credential changes: go2rtc reads the `wyze:` block at startup,
// so a newly added account is not active until it restarts.
func (s *Supervisor) Restart() {
	s.mu.Lock()
	cmd := s.cmd
	s.mu.Unlock()
	if cmd != nil && cmd.Process != nil {
		_ = cmd.Process.Kill()
	}
}

func (s *Supervisor) logf(format string, args ...any) {
	if s.Logger != nil {
		s.Logger.Printf(format, args...)
	}
}
