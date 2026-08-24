// Package bridge is a thin client for the wyze-bridge REST API.
//
// PRD V4 §10: the bridge already tracks camera state, so we aggregate rather
// than duplicate. Nothing here caches camera state; the bridge is the source
// of truth and we are a projection of it.
package bridge

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"time"
)

// DefaultURL is the bridge's loopback address. Never LAN-exposed.
const DefaultURL = "http://127.0.0.1:5080"

type Client struct {
	BaseURL string
	HTTP    *http.Client
}

func New(baseURL string) *Client {
	if baseURL == "" {
		baseURL = DefaultURL
	}
	return &Client{
		BaseURL: baseURL,
		// Short timeout: this sits behind a UI request, and a hung bridge
		// should render as "bridge unreachable", not a spinning dashboard.
		HTTP: &http.Client{Timeout: 5 * time.Second},
	}
}

// Issue is a bridge-reported problem.
//
// Per docs/NATIVE-PORT-NOTES.md §4, match on Scope, not ID: ID is namespaced
// ("wyzeapi/auth") and the namespace is not part of any documented contract,
// whereas Scope is the stable un-namespaced classifier. Camera is populated
// for per-camera issues such as chronic connection failure.
type Issue struct {
	ID       string `json:"ID"`
	Severity string `json:"Severity"`
	Scope    string `json:"Scope"`
	Camera   string `json:"Camera"`
	Message  string `json:"Message"`
	Detail   string `json:"Detail"`
}

type Health struct {
	Status       string  `json:"status"`
	Version      string  `json:"version"`
	Uptime       string  `json:"uptime"`
	ConfigErrors int     `json:"config_errors"`
	Issues       []Issue `json:"issues"`
}

// AuthFailed reports whether the bridge cannot talk to Wyze.
//
// This is the single most important signal during setup: it is how the
// dashboard knows the credentials just entered are wrong.
func (h *Health) AuthFailed() bool {
	for _, i := range h.Issues {
		if i.Scope == "auth" {
			return true
		}
	}
	return false
}

// AuthMessage returns a human-usable reason for an auth failure.
//
// Upstream appends "Wyze cloud internal error; usually transient. Retry." to
// genuine credential rejections (code=1000). Surfacing that verbatim tells the
// operator to wait when they actually need to fix their API key, so we
// classify instead. See docs/NATIVE-PORT-NOTES.md §5.
func (h *Health) AuthMessage() string {
	for _, i := range h.Issues {
		if i.Scope != "auth" {
			continue
		}
		if containsAny(i.Detail, "code=1000", "Invalid credentials") {
			return "Wyze rejected these credentials. Check the email, password, " +
				"API ID and API Key — and if the account has 2FA, the TOTP secret."
		}
		if i.Message != "" {
			return i.Message
		}
		return "Wyze authentication failed."
	}
	return ""
}

func containsAny(s string, subs ...string) bool {
	for _, sub := range subs {
		if len(sub) > 0 && len(s) >= len(sub) && indexOf(s, sub) >= 0 {
			return true
		}
	}
	return false
}

func indexOf(s, sub string) int {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return i
		}
	}
	return -1
}

// Camera is the bridge's view of a camera. Field names follow the bridge's
// actual JSON, verified against a live bridge — there is no published schema,
// and the obvious guesses (product_model, connected, status) are all wrong.
// The normalized appliance-facing model lives in internal/cameras.
type Camera struct {
	Name        string `json:"name"`     // stream name, e.g. "midtown_kitchen"
	NickName    string `json:"nickname"` // display name from the Wyze app
	MAC         string `json:"mac"`
	Model       string `json:"model"`      // e.g. "HL_PAN3"
	ModelName   string `json:"model_name"` // e.g. "Pan V3"
	IP          string `json:"ip"`         // the camera's IP on ITS OWN LAN
	State       string `json:"state"`
	ErrorCount  int    `json:"error_count"`
	Quality     string `json:"quality"`
	Audio       bool   `json:"audio"`
	Record      bool   `json:"record"`
	FWVersion   string `json:"fw_version"`
	LastSeen    string `json:"last_seen"`
	ConnectedAt string `json:"connected_at"`
}

// Bridge camera states, from internal/camera.State upstream.
const (
	StateOffline     = "offline"
	StateDiscovering = "discovering"
	StateConnecting  = "connecting"
	StateStreaming   = "streaming"
	StateError       = "error"
)

// Streaming reports the bridge's belief that a camera is up.
//
// NECESSARY BUT NOT SUFFICIENT — do not treat this as liveness. Verified
// against a live bridge: all four cameras report state "streaming", including
// two at a different physical site whose media path does not exist and whose
// RTSP producers fail with "discovery timeout". The state tracks the Wyze
// cloud session, not whether bytes can reach us.
//
// The authority on liveness is the wall's own decoded-frame progress
// (PRD V4 §9.2). This value is useful for explaining *why* a tile is dark —
// "the bridge also thinks this is down" versus "the bridge thinks it is fine,
// so the problem is between us and the camera" — and for nothing more.
func (c *Camera) Streaming() bool { return c.State == StateStreaming }

// Chronic reports whether a camera is stuck in the long-backoff state.
//
// Upstream backs off min(5s * 2^errorCount, 5min), so a camera with a high
// error count may sit idle for minutes between attempts. On a wall that looks
// identical to a camera reconnecting normally and means something quite
// different, so it is surfaced separately (PRD V4 §9.1).
func (c *Camera) Chronic() bool { return c.ErrorCount >= 10 }

func (c *Client) get(ctx context.Context, path string, out any) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, c.BaseURL+path, nil)
	if err != nil {
		return err
	}
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return fmt.Errorf("bridge unreachable: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("bridge %s: HTTP %d", path, resp.StatusCode)
	}
	return json.NewDecoder(resp.Body).Decode(out)
}

func (c *Client) Health(ctx context.Context) (*Health, error) {
	var h Health
	if err := c.get(ctx, "/api/health", &h); err != nil {
		return nil, err
	}
	return &h, nil
}

func (c *Client) Cameras(ctx context.Context) ([]Camera, error) {
	var cams []Camera
	if err := c.get(ctx, "/api/cameras", &cams); err != nil {
		return nil, err
	}
	return cams, nil
}

// Reachable reports whether the bridge is answering at all — distinct from
// whether it is healthy. "Not running" and "running but unauthenticated" are
// different problems with different fixes, and the UI must not conflate them.
func (c *Client) Reachable(ctx context.Context) bool {
	_, err := c.Health(ctx)
	return err == nil
}
