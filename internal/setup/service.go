// Package setup is the appliance's control plane: it supervises go2rtc, runs
// the guided setup flow, and owns which cameras appear on the wall.
//
// It replaces the docker-wyze-bridge dependency entirely. Everything the
// bridge did for TUTK cameras — authenticate, discover, generate stream
// configuration — go2rtc does natively, so this is the thin layer that drives
// it and remembers the operator's choices.
package setup

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/jonathanowens/camerawall/internal/cameras"
	"github.com/jonathanowens/camerawall/internal/go2rtc"
	"github.com/jonathanowens/camerawall/internal/keychain"
)

// Stage is where the operator is in first-run setup. The UI walks these in
// order; a returning install resolves straight to StageReady.
type Stage string

const (
	StageCredentials Stage = "credentials" // no Wyze account stored yet
	StageCameras     Stage = "cameras"     // signed in, nothing selected
	StageDisplay     Stage = "display"     // cameras chosen, no display picked
	StageReady       Stage = "ready"       // wall can launch
)

// Settings is everything the appliance remembers. Credentials are NOT here —
// they live in the Keychain and in go2rtc's own config.
type Settings struct {
	Email     string                     `json:"email"`
	DisplayID uint32                     `json:"displayId"`
	Cameras   map[string]CameraSelection `json:"cameras"` // keyed by MAC
}

type CameraSelection struct {
	MAC        string `json:"mac"`
	StreamName string `json:"streamName"`
	Name       string `json:"name"`
	Model      string `json:"model"`
	Enabled    bool   `json:"enabled"`
	Order      int    `json:"order"`
	Aspect     string `json:"aspect"`
}

type Service struct {
	StateDir   string
	Supervisor *go2rtc.Supervisor
	Client     *go2rtc.Client

	mu       sync.RWMutex
	settings Settings
}

func New(stateDir string, sup *go2rtc.Supervisor) (*Service, error) {
	s := &Service{
		StateDir:   stateDir,
		Supervisor: sup,
		Client:     go2rtc.NewClient(),
		settings:   Settings{Cameras: map[string]CameraSelection{}},
	}
	return s, s.load()
}

// --- persistence -------------------------------------------------------------

func (s *Service) settingsPath() string { return filepath.Join(s.StateDir, "settings.json") }

func (s *Service) load() error {
	b, err := os.ReadFile(s.settingsPath())
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := json.Unmarshal(b, &s.settings); err != nil {
		return err
	}
	if s.settings.Cameras == nil {
		s.settings.Cameras = map[string]CameraSelection{}
	}
	return nil
}

func (s *Service) save() error {
	s.mu.RLock()
	b, err := json.MarshalIndent(s.settings, "", "  ")
	s.mu.RUnlock()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(s.StateDir, 0o700); err != nil {
		return err
	}
	// Write-and-rename so a power cut cannot leave a truncated file that
	// bricks the wall on next boot.
	tmp := s.settingsPath() + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, s.settingsPath())
}

func (s *Service) Settings() Settings {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.settings
}

// --- setup flow ---------------------------------------------------------------

// Stage resolves where setup currently stands.
func (s *Service) Stage(ctx context.Context) Stage {
	set := s.Settings()
	if set.Email == "" {
		return StageCredentials
	}
	anyEnabled := false
	for _, c := range set.Cameras {
		if c.Enabled {
			anyEnabled = true
			break
		}
	}
	if !anyEnabled {
		return StageCameras
	}
	if set.DisplayID == 0 {
		return StageDisplay
	}
	return StageReady
}

// SignIn authenticates with Wyze and returns the account's cameras.
//
// Credentials go to the Keychain as well as into go2rtc's config: go2rtc needs
// them to refresh its session, and we need them to be recoverable if its
// config is ever regenerated.
func (s *Service) SignIn(ctx context.Context, email, password, apiID, apiKey string) ([]go2rtc.Source, error) {
	if !s.Supervisor.WaitReady(ctx, 20*time.Second) {
		return nil, errors.New("go2rtc is not running")
	}

	sources, err := s.Client.Login(ctx, email, password, apiID, apiKey)
	if err != nil {
		return nil, err
	}

	for k, v := range map[string]string{
		"WYZE_EMAIL": email, "WYZE_PASSWORD": password,
		"WYZE_API_ID": apiID, "WYZE_API_KEY": apiKey,
	} {
		if err := keychain.Set(k, v); err != nil {
			return nil, fmt.Errorf("store %s: %w", k, err)
		}
	}

	s.mu.Lock()
	s.settings.Email = email
	s.mu.Unlock()
	return sources, s.save()
}

// DiscoveredCamera is a camera as the setup UI sees it: what go2rtc found,
// joined with whether we can actually reach it and what the operator chose.
type DiscoveredCamera struct {
	MAC        string `json:"mac"`
	Name       string `json:"name"`
	StreamName string `json:"streamName"`
	Model      string `json:"model"`
	IP         string `json:"ip"`
	Site       string `json:"site"`
	Selected   bool   `json:"selected"`
	Order      int    `json:"order"`
}

// Discover lists the account's cameras, classified by site.
func (s *Service) Discover(ctx context.Context) ([]DiscoveredCamera, error) {
	set := s.Settings()
	if set.Email == "" {
		return nil, errors.New("not signed in")
	}
	sources, err := s.Client.Cameras(ctx, set.Email)
	if err != nil {
		return nil, err
	}

	nets := cameras.LocalNets()
	out := make([]DiscoveredCamera, 0, len(sources))
	for i, src := range sources {
		model, mac, ip := src.Parts()
		site := string(cameras.ClassifySite(ip, nets))
		sel, configured := set.Cameras[mac]

		cam := DiscoveredCamera{
			MAC:        mac,
			Name:       strings.TrimSpace(src.Name),
			StreamName: go2rtc.StreamName(src.Name),
			Model:      model,
			IP:         ip,
			Site:       site,
			Order:      i,
		}
		if configured {
			cam.Selected = sel.Enabled
			cam.Order = sel.Order
			if sel.Name != "" {
				cam.Name = sel.Name
			}
		} else {
			// Default to the cameras this appliance can actually stream. A
			// remote camera belongs to another site's install; showing it here
			// would only ever produce a permanently dark tile.
			cam.Selected = site == string(cameras.SiteLocal)
		}
		out = append(out, cam)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Order < out[j].Order })

	// Backfill the model for installs configured before Pannable existed.
	// Those settings.json entries have no model, so those cameras would never
	// pan until the operator re-runs setup. Silent because it costs nothing to
	// get right and nothing to notice if skipped.
	s.mu.Lock()
	for _, src := range sources {
		model, mac, _ := src.Parts()
		if sel, ok := s.settings.Cameras[mac]; ok && sel.Model == "" && model != "" {
			sel.Model = model
			s.settings.Cameras[mac] = sel
		}
	}
	s.mu.Unlock()
	_ = s.save() // best-effort: a failed backfill costs pannability, not correctness

	return out, nil
}

// SelectCameras records the operator's choice and reconciles go2rtc's streams.
func (s *Service) SelectCameras(ctx context.Context, selected map[string]bool) error {
	set := s.Settings()
	sources, err := s.Client.Cameras(ctx, set.Email)
	if err != nil {
		return err
	}

	existing, err := s.Client.Streams(ctx)
	if err != nil {
		return err
	}

	s.mu.Lock()
	order := 0
	wanted := map[string]bool{}
	for _, src := range sources {
		model, mac, _ := src.Parts()
		name := go2rtc.StreamName(src.Name)
		on := selected[mac]

		s.settings.Cameras[mac] = CameraSelection{
			MAC: mac, StreamName: name, Name: strings.TrimSpace(src.Name),
			Model:   model,
			Enabled: on, Order: order, Aspect: "cover",
		}
		if on {
			wanted[name] = true
			order++
		}
	}
	s.mu.Unlock()

	// Add what should exist.
	for _, src := range sources {
		_, mac, _ := src.Parts()
		if !selected[mac] {
			continue
		}
		name := go2rtc.StreamName(src.Name)
		if _, ok := existing[name]; ok {
			continue
		}
		if err := s.Client.AddStream(ctx, name, src.URL); err != nil {
			return fmt.Errorf("add stream %s: %w", name, err)
		}
	}
	// Remove what should not. Leaving a deselected camera configured would keep
	// go2rtc dialling a camera nobody is watching.
	for name := range existing {
		if !wanted[name] {
			_ = s.Client.RemoveStream(ctx, name)
		}
	}
	return s.save()
}

// --- displays -----------------------------------------------------------------

type Display struct {
	ID        uint32 `json:"id"`
	Name      string `json:"name"`
	Width     int    `json:"width"`
	Height    int    `json:"height"`
	RefreshHz int    `json:"refreshHz"`
	IsBuiltin bool   `json:"isBuiltin"`
	IsMain    bool   `json:"isMain"`
	Selected  bool   `json:"selected"`
}

// Displays enumerates attached screens via the display-tool helper.
func (s *Service) Displays(ctx context.Context) ([]Display, error) {
	tool, err := helperPath("display-tool")
	if err != nil {
		return nil, err
	}
	out, err := exec.CommandContext(ctx, tool).Output()
	if err != nil {
		return nil, fmt.Errorf("enumerate displays: %w", err)
	}
	var displays []Display
	if err := json.Unmarshal(out, &displays); err != nil {
		return nil, err
	}
	chosen := s.Settings().DisplayID
	for i := range displays {
		displays[i].Selected = displays[i].ID == chosen
	}
	return displays, nil
}

func (s *Service) SelectDisplay(id uint32) error {
	s.mu.Lock()
	s.settings.DisplayID = id
	s.mu.Unlock()
	return s.save()
}

func helperPath(name string) (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	dir := filepath.Dir(exe)
	for _, candidate := range []string{
		filepath.Join(dir, name),
		filepath.Join(dir, "..", "Helpers", name),
	} {
		if _, err := os.Stat(candidate); err == nil {
			return filepath.Abs(candidate)
		}
	}
	if p, err := exec.LookPath(name); err == nil {
		return p, nil
	}
	return "", fmt.Errorf("%s not found", name)
}

// --- wall ----------------------------------------------------------------------

// WallCameras is what the display app consumes: enabled cameras, in order,
// with their loopback stream URLs.
func (s *Service) WallCameras() []cameras.Camera {
	set := s.Settings()
	out := make([]cameras.Camera, 0, len(set.Cameras))
	for _, c := range set.Cameras {
		if !c.Enabled {
			continue
		}
		out = append(out, cameras.Camera{
			ID:         c.MAC,
			Name:       c.Name,
			StreamName: c.StreamName,
			Enabled:    true,
			Order:      c.Order,
			Aspect:     orDefault(c.Aspect, "cover"),
			RTSPPath:   go2rtc.StreamURL(c.StreamName),
			// Derived on every read, never stored — an allowlist change takes
			// effect on the next /api/wall fetch without re-running setup.
			Pannable: cameras.Pannable(c.Model),
		})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Order < out[j].Order })
	return out
}

func orDefault(v, fallback string) string {
	if v == "" {
		return fallback
	}
	return v
}
