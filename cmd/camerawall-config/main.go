// camerawall-config serves the setup and administration dashboard.
//
// See docs/AMENDMENT-01-setup-dashboard.md. It is deliberately a separate
// process from the display app so that setup works headless, before a TV is
// attached, and so that a crash-looping wall can still be fixed.
//
// Security posture (Amendment 01):
//   - binds 127.0.0.1 by default; LAN binding is opt-in
//   - when LAN-bound, a setup token is required
//   - secrets are write-only: the API reports presence, never values
//   - credentials go straight to the Keychain, never to disk or a log
package main

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io/fs"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/jonathanowens/camerawall/internal/bridge"
	"github.com/jonathanowens/camerawall/internal/cameras"
	"github.com/jonathanowens/camerawall/internal/keychain"
)

//go:embed all:dist
var dist embed.FS

var (
	flagListen = flag.String("listen", "127.0.0.1:5081",
		"listen address. Binding beyond 127.0.0.1 exposes a credential form on the LAN and forces token auth.")
	flagBridge = flag.String("bridge", bridge.DefaultURL, "wyze-bridge base URL")
	flagToken  = flag.String("token", "", "setup token for LAN access; generated when empty")
)

type server struct {
	bridge *bridge.Client
	store  *cameras.Store
	token  string // empty when loopback-only
}

func main() {
	flag.Parse()
	log.SetFlags(log.Ltime)

	support, err := os.UserHomeDir()
	if err != nil {
		log.Fatalf("home dir: %v", err)
	}
	support = filepath.Join(support, "Library", "Application Support", "CameraWall")

	store, err := cameras.NewStore(filepath.Join(support, "cameras.json"))
	if err != nil {
		log.Fatalf("camera store: %v", err)
	}

	s := &server{bridge: bridge.New(*flagBridge), store: store}

	// Token auth is required exactly when the listener is reachable from off
	// this machine. Loopback-only setup stays frictionless.
	if !isLoopback(*flagListen) {
		s.token = *flagToken
		if s.token == "" {
			b := make([]byte, 16)
			if _, err := rand.Read(b); err != nil {
				log.Fatalf("token: %v", err)
			}
			s.token = hex.EncodeToString(b)
		}
	}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/health", s.handleOwnHealth)
	mux.HandleFunc("GET /api/status", s.auth(s.handleStatus))
	mux.HandleFunc("GET /api/credentials", s.auth(s.handleCredentialsGet))
	mux.HandleFunc("POST /api/credentials", s.auth(s.handleCredentialsPost))
	mux.HandleFunc("DELETE /api/credentials", s.auth(s.handleCredentialsDelete))
	mux.HandleFunc("GET /api/cameras", s.auth(s.handleCamerasGet))
	mux.HandleFunc("PUT /api/cameras/{id}", s.auth(s.handleCameraPut))
	mux.Handle("/", s.static())

	srv := &http.Server{
		Addr:              *flagListen,
		Handler:           securityHeaders(mux),
		ReadHeaderTimeout: 10 * time.Second,
	}

	log.Printf("dashboard   http://%s", displayAddr(*flagListen))
	if s.token != "" {
		log.Printf("LAN-bound — setup token required:")
		log.Printf("  http://%s/?token=%s", displayAddr(*flagListen), s.token)
	}
	log.Printf("bridge      %s", *flagBridge)
	if missing := keychain.MissingRequired(); len(missing) > 0 {
		log.Printf("credentials missing: %s — open the dashboard to set them",
			strings.Join(missing, ", "))
	}

	if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Fatalf("listen: %v", err)
	}
}

func isLoopback(addr string) bool {
	host, _, err := net.SplitHostPort(addr)
	if err != nil {
		return false
	}
	if host == "" {
		return false // ":5081" binds all interfaces
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback() || host == "localhost"
}

func displayAddr(addr string) string {
	if strings.HasPrefix(addr, ":") {
		return "0.0.0.0" + addr
	}
	return addr
}

// auth enforces the setup token when LAN-bound. Constant-time compare so the
// token cannot be recovered by timing.
func (s *server) auth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if s.token != "" {
			got := r.Header.Get("X-Setup-Token")
			if got == "" {
				got = r.URL.Query().Get("token")
			}
			if subtle.ConstantTimeCompare([]byte(got), []byte(s.token)) != 1 {
				writeJSON(w, http.StatusUnauthorized, map[string]string{
					"error": "setup token required",
				})
				return
			}
		}
		next(w, r)
	}
}

func securityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// The dashboard is entirely self-contained; nothing should be loaded
		// from, or leak to, anywhere else.
		w.Header().Set("Content-Security-Policy",
			"default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		// A credential form must never be cached.
		if strings.HasPrefix(r.URL.Path, "/api/") {
			w.Header().Set("Cache-Control", "no-store")
		}
		next.ServeHTTP(w, r)
	})
}

func (s *server) static() http.Handler {
	sub, err := fs.Sub(dist, "dist")
	if err != nil {
		// The binary is built with the dashboard embedded; without it there is
		// nothing to serve but the API.
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			http.Error(w, "dashboard assets not built — run `npm run build` in web/", http.StatusNotFound)
		})
	}
	files := http.FileServer(http.FS(sub))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// SPA fallback: unknown non-asset paths render the app shell.
		if _, err := fs.Stat(sub, strings.TrimPrefix(r.URL.Path, "/")); err != nil && !strings.Contains(r.URL.Path, ".") {
			r = r.Clone(r.Context())
			r.URL.Path = "/"
		}
		files.ServeHTTP(w, r)
	})
}

// --- handlers ---------------------------------------------------------------

func (s *server) handleOwnHealth(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{"status": "ok"})
}

type statusResponse struct {
	BridgeReachable bool            `json:"bridgeReachable"`
	BridgeStatus    string          `json:"bridgeStatus,omitempty"`
	BridgeVersion   string          `json:"bridgeVersion,omitempty"`
	AuthFailed      bool            `json:"authFailed"`
	AuthMessage     string          `json:"authMessage,omitempty"`
	Issues          []bridge.Issue  `json:"issues,omitempty"`
	Credentials     map[string]bool `json:"credentials"`
	MissingRequired []string        `json:"missingRequired,omitempty"`
	CameraCount     int             `json:"cameraCount"`
	OnlineCount     int             `json:"onlineCount"`
}

func (s *server) handleStatus(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 6*time.Second)
	defer cancel()

	resp := statusResponse{
		Credentials:     keychain.Presence(),
		MissingRequired: keychain.MissingRequired(),
	}

	h, err := s.bridge.Health(ctx)
	if err == nil {
		resp.BridgeReachable = true
		resp.BridgeStatus = h.Status
		resp.BridgeVersion = h.Version
		resp.AuthFailed = h.AuthFailed()
		resp.AuthMessage = h.AuthMessage()
		resp.Issues = h.Issues
	}

	if cams, err := s.bridge.Cameras(ctx); err == nil {
		resp.CameraCount = len(cams)
		for _, c := range cams {
			if c.Streaming() {
				resp.OnlineCount++
			}
		}
	}
	writeJSON(w, http.StatusOK, resp)
}

func (s *server) handleCredentialsGet(w http.ResponseWriter, r *http.Request) {
	// Presence only. Never values, never masks — see keychain.Presence.
	writeJSON(w, http.StatusOK, map[string]any{
		"credentials":     keychain.Presence(),
		"missingRequired": keychain.MissingRequired(),
	})
}

func (s *server) handleCredentialsPost(w http.ResponseWriter, r *http.Request) {
	var body map[string]string
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 8<<10)).Decode(&body); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid JSON"})
		return
	}

	var stored []string
	for _, k := range keychain.Known {
		v, present := body[k]
		if !present {
			continue // absent key means "leave unchanged"
		}
		if err := keychain.Set(k, strings.TrimSpace(v)); err != nil {
			// Deliberately does not echo the value back in the error.
			writeJSON(w, http.StatusInternalServerError, map[string]string{
				"error": fmt.Sprintf("could not store %s", k),
			})
			return
		}
		stored = append(stored, k)
	}
	log.Printf("credentials updated: %s", strings.Join(stored, ", ")) // names only

	writeJSON(w, http.StatusOK, map[string]any{
		"stored":          stored,
		"credentials":     keychain.Presence(),
		"missingRequired": keychain.MissingRequired(),
		"note":            "restart the bridge for new credentials to take effect",
	})
}

func (s *server) handleCredentialsDelete(w http.ResponseWriter, r *http.Request) {
	if err := keychain.DeleteAll(); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "could not clear credentials"})
		return
	}
	log.Printf("credentials cleared")
	writeJSON(w, http.StatusOK, map[string]any{"credentials": keychain.Presence()})
}

func (s *server) handleCamerasGet(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 6*time.Second)
	defer cancel()

	live, err := s.bridge.Cameras(ctx)
	if err != nil {
		// An unreachable bridge is a normal state during setup, not a 500.
		writeJSON(w, http.StatusOK, map[string]any{
			"cameras":         []cameras.Camera{},
			"bridgeReachable": false,
		})
		return
	}

	bc := make([]cameras.BridgeCamera, 0, len(live))
	for _, c := range live {
		bc = append(bc, cameras.BridgeCamera{
			StreamName: c.Name, Nickname: c.NickName, MAC: c.MAC,
			Model: c.Model, Status: c.State, ErrorCount: c.ErrorCount, IP: c.IP,
		})
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"cameras":         s.store.Merge(bc),
		"bridgeReachable": true,
	})
}

func (s *server) handleCameraPut(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var body struct {
		Name    *string `json:"name"`
		Enabled *bool   `json:"enabled"`
		Order   *int    `json:"order"`
		Aspect  *string `json:"aspect"`
		Audio   *bool   `json:"audio"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 8<<10)).Decode(&body); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid JSON"})
		return
	}
	err := s.store.Update(id, func(c *cameras.Settings) {
		if body.Name != nil {
			c.Name = strings.TrimSpace(*body.Name)
		}
		if body.Enabled != nil {
			c.Enabled = *body.Enabled
		}
		if body.Order != nil {
			c.Order = *body.Order
		}
		if body.Aspect != nil {
			c.Aspect = *body.Aspect
		}
		if body.Audio != nil {
			c.Audio = *body.Audio
		}
	})
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "could not save"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "saved"})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}
