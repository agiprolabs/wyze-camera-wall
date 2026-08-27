// camerawall — the appliance control plane.
//
// One binary: supervises go2rtc, serves the setup wizard, and tells the
// display app what to render. There is no docker-wyze-bridge and no container
// runtime; go2rtc speaks Wyze's P2P protocol natively.
//
// Security posture:
//   - binds 127.0.0.1 by default; LAN binding is opt-in and requires a token
//   - go2rtc's own API is always loopback: GET /api/config on it returns
//     stored Wyze credentials in plaintext
//   - credentials go to the Keychain, never to our disk or logs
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
	"io/fs"
	"log"
	"mime"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/jonathanowens/camerawall/internal/cameras"
	"github.com/jonathanowens/camerawall/internal/go2rtc"
	"github.com/jonathanowens/camerawall/internal/keychain"
	"github.com/jonathanowens/camerawall/internal/ptz"
	"github.com/jonathanowens/camerawall/internal/setup"
)

//go:embed all:dist
var dist embed.FS

var (
	flagListen = flag.String("listen", "127.0.0.1:5081",
		"listen address; binding beyond loopback exposes a credential form and forces token auth")
	flagToken = flag.String("token", "", "setup token for LAN access; generated when empty")
)

type server struct {
	svc   *setup.Service
	token string
}

func main() {
	flag.Parse()
	log.SetFlags(log.Ltime)

	home, err := os.UserHomeDir()
	if err != nil {
		log.Fatalf("home dir: %v", err)
	}
	stateDir := filepath.Join(home, "Library", "Application Support", "CameraWall", "state")

	sup, err := go2rtc.NewSupervisor(stateDir, log.Default())
	if err != nil {
		log.Fatalf("go2rtc: %v", err)
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	sup.Start(ctx)

	svc, err := setup.New(stateDir, sup)
	if err != nil {
		log.Fatalf("setup service: %v", err)
	}

	s := &server{svc: svc}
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
	mux.HandleFunc("GET /api/health", s.health)
	mux.HandleFunc("GET /api/status", s.auth(s.status))
	mux.HandleFunc("POST /api/signin", s.auth(s.signIn))
	mux.HandleFunc("GET /api/cameras", s.auth(s.discover))
	mux.HandleFunc("POST /api/cameras", s.auth(s.selectCameras))
	mux.HandleFunc("GET /api/displays", s.auth(s.displays))
	mux.HandleFunc("POST /api/displays", s.auth(s.selectDisplay))
	mux.HandleFunc("GET /api/wall", s.wall)             // consumed by the display app
	mux.HandleFunc("POST /api/cameras/{id}/ptz", s.ptz) // consumed by the display app
	mux.Handle("/", s.static())

	srv := &http.Server{
		Addr:              *flagListen,
		Handler:           securityHeaders(mux),
		ReadHeaderTimeout: 10 * time.Second,
	}

	log.Printf("setup       http://%s", displayAddr(*flagListen))
	if s.token != "" {
		log.Printf("LAN-bound — open http://%s/?token=%s", displayAddr(*flagListen), s.token)
	}
	log.Printf("go2rtc      %s", sup.BinaryPath)
	if sup.WaitReady(ctx, 15*time.Second) {
		log.Printf("go2rtc ready")
	} else {
		log.Printf("go2rtc not ready yet — the wizard will wait")
	}
	log.Printf("stage       %s", svc.Stage(ctx))

	go func() {
		<-ctx.Done()
		shutdown, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(shutdown)
	}()

	if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Fatalf("listen: %v", err)
	}
}

// --- handlers -----------------------------------------------------------------

func (s *server) health(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

func (s *server) status(w http.ResponseWriter, r *http.Request) {
	set := s.svc.Settings()
	enabled := 0
	for _, c := range set.Cameras {
		if c.Enabled {
			enabled++
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"stage":          string(s.svc.Stage(r.Context())),
		"go2rtcRunning":  s.svc.Supervisor.Running(),
		"go2rtcReady":    s.svc.Client.Ready(r.Context()),
		"email":          set.Email,
		"credentialsSet": keychain.Has("WYZE_API_KEY"),
		"camerasEnabled": enabled,
		"displayId":      set.DisplayID,
	})
}

func (s *server) signIn(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Email    string `json:"email"`
		Password string `json:"password"`
		APIID    string `json:"apiId"`
		APIKey   string `json:"apiKey"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid JSON"})
		return
	}
	missing := []string{}
	for name, v := range map[string]string{
		"email": body.Email, "password": body.Password,
		"apiId": body.APIID, "apiKey": body.APIKey,
	} {
		if strings.TrimSpace(v) == "" {
			missing = append(missing, name)
		}
	}
	if len(missing) > 0 {
		writeJSON(w, http.StatusBadRequest, map[string]any{
			"error": "all four values are required", "missing": missing,
		})
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
	defer cancel()

	sources, err := s.svc.SignIn(ctx, body.Email, body.Password, body.APIID, body.APIKey)
	if err != nil {
		// MFA gets its own shape so the UI can explain the one thing that
		// actually resolves it. go2rtc cannot complete a second factor: it has
		// no field for a code, so retrying will never succeed.
		if go2rtc.ErrMFARequired(err) {
			writeJSON(w, http.StatusUnauthorized, map[string]any{
				"error":    "Two-factor authentication is enabled on this Wyze account.",
				"needsMfa": true,
				"remedy": "Turn 2FA off in the Wyze app under Account > Two-Factor " +
					"Authentication, then sign in again. This appliance cannot answer a 2FA " +
					"challenge, so it must be off on the account it uses.",
			})
			return
		}
		writeJSON(w, http.StatusUnauthorized, map[string]any{"error": err.Error()})
		return
	}
	log.Printf("signed in; %d cameras discovered", len(sources))
	writeJSON(w, http.StatusOK, map[string]any{"cameras": len(sources)})
}

func (s *server) discover(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 45*time.Second)
	defer cancel()
	cams, err := s.svc.Discover(ctx)
	if err != nil {
		writeJSON(w, http.StatusOK, map[string]any{"cameras": []any{}, "error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"cameras": cams})
}

func (s *server) selectCameras(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Selected map[string]bool `json:"selected"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid JSON"})
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
	defer cancel()
	if err := s.svc.SelectCameras(ctx, body.Selected); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "saved"})
}

func (s *server) displays(w http.ResponseWriter, r *http.Request) {
	list, err := s.svc.Displays(r.Context())
	if err != nil {
		writeJSON(w, http.StatusOK, map[string]any{"displays": []any{}, "error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"displays": list})
}

func (s *server) selectDisplay(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID uint32 `json:"id"`
	}
	if err := decodeBody(w, r, &body); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid JSON"})
		return
	}
	if err := s.svc.SelectDisplay(body.ID); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "saved"})
}

// wall is what the display app polls. Deliberately unauthenticated: it is
// loopback-only in practice and contains no secrets, and requiring a token
// would mean the wall could not start without one being provisioned.
func (s *server) wall(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{
		"cameras":   s.svc.WallCameras(),
		"displayId": s.svc.Settings().DisplayID,
		"ready":     s.svc.Stage(r.Context()) == setup.StageReady,
	})
}

// ptzRateLimit is the minimum spacing between PTZ commands to the same
// camera. It debounces macOS key repeat — 10-15 events/sec while an arrow is
// held — and, with the in-flight guard in ptz.Limiter, keeps at most one
// command on the TUTK control channel at a time. That is all it is for.
//
// It deliberately does NOT match the camera's travel time. The camera ignores
// any command arriving while it is still moving, so at this spacing most of a
// held key is dropped by the hardware. That was a considered choice: a limiter
// tuned to travel time (4s) made the control feel broken and made re-aiming
// impractical, and the official Wyze app drops rapid presses the same way.
// Responsiveness beats delivery guarantees here — a 204 has always meant
// "sent", never "moved", so nothing is being promised that is now untrue.
const ptzRateLimit = 250 * time.Millisecond

// ptzLimiter is process-wide: one appliance, one set of cameras.
var ptzLimiter = ptz.NewLimiter(ptzRateLimit)

// ptz relays a directional nudge to go2rtc for one camera.
//
// This is fire-and-forget: go2rtc's PTZ call returns in a few milliseconds
// and the camera never acknowledges a rotate, so a 204 here means "sent",
// never "moved". A dropped or failed command must not surface as an error on
// the wall or disturb the stream — it is logged and swallowed.
//
// Unlike /api/wall, this endpoint actuates physical hardware, so it stays
// unauthenticated (the display app holds no setup token) but is not left
// wide open: without a Content-Type/Origin check, {"dir":"left"} sent as
// text/plain is a CORS "simple request" that needs no preflight, so any web
// page the operator's browser visits could silently re-aim their cameras.
// Requiring application/json forces a preflight for cross-origin callers,
// and the Origin check below closes the rest of the gap. The Swift app sends
// no Origin header at all, so an absent Origin must stay allowed.
func (s *server) ptz(w http.ResponseWriter, r *http.Request) {
	if mediaType, _, err := mime.ParseMediaType(r.Header.Get("Content-Type")); err != nil || mediaType != "application/json" {
		http.Error(w, "unsupported media type", http.StatusUnsupportedMediaType)
		return
	}
	if origin := r.Header.Get("Origin"); origin != "" && origin != "http://127.0.0.1:5081" && origin != "http://localhost:5081" {
		http.Error(w, "forbidden origin", http.StatusForbidden)
		return
	}

	id := r.PathValue("id")

	var body struct {
		Dir string `json:"dir"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<10)).Decode(&body); err != nil {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	switch body.Dir {
	case "left", "right", "up", "down":
	default:
		http.Error(w, "bad direction", http.StatusBadRequest)
		return
	}

	var cam *cameras.Camera
	for _, c := range s.svc.WallCameras() {
		if c.ID == id {
			cc := c
			cam = &cc
			break
		}
	}
	if cam == nil {
		http.Error(w, "unknown camera", http.StatusNotFound)
		return
	}
	if !cam.Pannable {
		http.Error(w, "camera does not pan", http.StatusNotImplemented)
		return
	}

	if !ptzLimiter.Begin(id) {
		w.WriteHeader(http.StatusConflict) // dropped, deliberately not queued
		return
	}
	defer ptzLimiter.End(id)

	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()

	if err := s.svc.Client.PTZ(ctx, cam.StreamName, body.Dir); err != nil {
		// Logged and dropped. A failed pan must never disturb the stream.
		log.Printf("ptz %s %s: %v", id, body.Dir, err)
		http.Error(w, "camera command failed", http.StatusBadGateway)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// --- plumbing -------------------------------------------------------------------

func (s *server) auth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if s.token != "" {
			got := r.Header.Get("X-Setup-Token")
			if got == "" {
				got = r.URL.Query().Get("token")
			}
			if subtle.ConstantTimeCompare([]byte(got), []byte(s.token)) != 1 {
				writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "setup token required"})
				return
			}
		}
		next(w, r)
	}
}

func securityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Security-Policy",
			"default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		if strings.HasPrefix(r.URL.Path, "/api/") {
			w.Header().Set("Cache-Control", "no-store")
		}
		next.ServeHTTP(w, r)
	})
}

func (s *server) static() http.Handler {
	sub, err := fs.Sub(dist, "dist")
	if err != nil {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			http.Error(w, "dashboard not built — run npm run build in web/", http.StatusNotFound)
		})
	}
	files := http.FileServer(http.FS(sub))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if _, err := fs.Stat(sub, strings.TrimPrefix(r.URL.Path, "/")); err != nil &&
			!strings.Contains(r.URL.Path, ".") {
			r = r.Clone(r.Context())
			r.URL.Path = "/"
		}
		files.ServeHTTP(w, r)
	})
}

func decodeBody(w http.ResponseWriter, r *http.Request, out any) error {
	return json.NewDecoder(http.MaxBytesReader(w, r.Body, 32<<10)).Decode(out)
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func isLoopback(addr string) bool {
	host, _, err := net.SplitHostPort(addr)
	if err != nil || host == "" {
		return false
	}
	if host == "localhost" {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

func displayAddr(addr string) string {
	if strings.HasPrefix(addr, ":") {
		return "0.0.0.0" + addr
	}
	return addr
}
