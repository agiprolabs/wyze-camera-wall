// Package cameras owns the appliance-facing camera model and its persistence.
//
// The Camera type here is the abstraction boundary from PRD V3 §10, carried
// forward unchanged by V4: no Wyze-specific field, name, or protocol may
// appear above it. That is what lets Reolink / UniFi / ONVIF / generic RTSP
// become tiles later without touching the wall.
package cameras

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
)

type Status string

const (
	StatusOnline     Status = "online"
	StatusConnecting Status = "connecting"
	StatusOffline    Status = "offline"
)

type Transport string

const (
	TransportTUTK      Transport = "tutk"
	TransportGwell     Transport = "gwell"
	TransportWebRTCKVS Transport = "webrtc-kvs"
	TransportUnknown   Transport = "unknown"
)

// CloudDependent reports whether a transport needs the internet for every
// session. PRD V4 §5.2: TUTK and Gwell are LAN-direct and survive an outage;
// doorbell-lineage KVS dials Wyze's signaling server every time.
//
// The wall uses this to render an expected outage differently from a fault.
func (t Transport) CloudDependent() bool { return t == TransportWebRTCKVS }

// Camera is the normalized model. StreamName is bridge-side and must never be
// rendered — it is plumbing, not a display name.
type Camera struct {
	ID             string    `json:"id"`
	Name           string    `json:"name"`
	StreamName     string    `json:"streamName"`
	Status         Status    `json:"status"`
	Transport      Transport `json:"transport"`
	CloudDependent bool      `json:"cloudDependent"`
	Enabled        bool      `json:"enabled"`
	Order          int       `json:"order"`
	Aspect         string    `json:"aspect"` // "cover" | "contain"
	Audio          bool      `json:"audio"`
	Pannable       bool      `json:"pannable"`

	// Site says whether this camera shares a LAN with this appliance. Remote
	// cameras belong to another site's appliance and are not faults.
	Site  Site   `json:"site"`
	CamIP string `json:"camIp,omitempty"`

	// Chronic marks a camera parked behind a long backoff. Distinct from
	// "connecting", which it otherwise looks exactly like.
	Chronic bool `json:"chronic"`

	// RTSPPath is the loopback stream the display app consumes. Populated at
	// read time, never persisted — it is derived from StreamName.
	RTSPPath string `json:"rtspPath,omitempty"`
}

// Settings is the persisted, user-editable slice of a camera. Live state
// (status, transport) comes from the bridge on every read and is never stored,
// so a stale file can never make the wall lie about what is online.
type Settings struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Enabled bool   `json:"enabled"`
	Order   int    `json:"order"`
	Aspect  string `json:"aspect"`
	Audio   bool   `json:"audio"`
}

type file struct {
	Cameras []Settings `json:"cameras"`
}

type Store struct {
	path string
	mu   sync.RWMutex
	byID map[string]Settings
}

func NewStore(path string) (*Store, error) {
	s := &Store{path: path, byID: map[string]Settings{}}
	return s, s.load()
}

func (s *Store) load() error {
	b, err := os.ReadFile(s.path)
	if os.IsNotExist(err) {
		return nil // first run
	}
	if err != nil {
		return err
	}
	var f file
	if err := json.Unmarshal(b, &f); err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, c := range f.Cameras {
		s.byID[c.ID] = c
	}
	return nil
}

func (s *Store) save() error {
	s.mu.RLock()
	out := file{Cameras: make([]Settings, 0, len(s.byID))}
	for _, c := range s.byID {
		out.Cameras = append(out.Cameras, c)
	}
	s.mu.RUnlock()
	sort.Slice(out.Cameras, func(i, j int) bool { return out.Cameras[i].Order < out.Cameras[j].Order })

	b, err := json.MarshalIndent(out, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(s.path), 0o755); err != nil {
		return err
	}
	// Write-and-rename: a power cut mid-write must not leave a truncated
	// config that bricks the wall on next boot.
	tmp := s.path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, s.path)
}

// Update applies a partial edit and persists it.
func (s *Store) Update(id string, apply func(*Settings)) error {
	s.mu.Lock()
	c, ok := s.byID[id]
	if !ok {
		c = Settings{ID: id, Enabled: true, Aspect: "cover", Order: len(s.byID)}
	}
	apply(&c)
	if c.Aspect != "cover" && c.Aspect != "contain" {
		c.Aspect = "cover"
	}
	s.byID[id] = c
	s.mu.Unlock()
	return s.save()
}

// settingsFor returns the persisted settings for a camera and whether the
// operator has ever configured it. That second value matters: it separates
// "explicitly disabled" from "never seen", which is what lets a remote camera
// default to hidden without overriding a deliberate choice.
//
// Unconfigured cameras default to enabled, so a fresh install shows everything
// it can stream rather than an empty wall.
func (s *Store) settingsFor(id string, fallbackName string, order int) (Settings, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if c, ok := s.byID[id]; ok {
		return c, true
	}
	return Settings{ID: id, Name: fallbackName, Enabled: true, Order: order, Aspect: "cover"}, false
}

// BridgeCamera is the subset of bridge state needed to build a Camera.
type BridgeCamera struct {
	StreamName string
	Nickname   string
	MAC        string
	Model      string
	Status     string // bridge state: offline|discovering|connecting|streaming|error
	ErrorCount int
	IP         string
}

// TransportFor classifies a camera by model.
//
// PRD V4 §5: model prefixes determine which protocol the bridge uses, and
// therefore whether the camera survives an internet outage. GW_BE1 / GW_DBD
// are doorbell lineage (cloud-signaled KVS); GW_GC1 / GW_GC2 / GW_WC are
// Gwell P2P; everything else is TUTK.
//
// This is a heuristic over a moving target — the authoritative per-camera
// transport is what the bridge logs at discovery, and docs/CAMERAS.md records
// what was actually observed.
func TransportFor(model string) Transport {
	m := strings.ToUpper(strings.TrimSpace(model))
	switch {
	case m == "":
		return TransportUnknown
	case strings.HasPrefix(m, "GW_BE"), strings.HasPrefix(m, "GW_DBD"):
		return TransportWebRTCKVS
	case strings.HasPrefix(m, "GW_GC"), strings.HasPrefix(m, "GW_WC"):
		return TransportGwell
	default:
		return TransportTUTK
	}
}

// Merge joins persisted settings with live bridge state into the normalized
// model the API and the wall consume.
func (s *Store) Merge(live []BridgeCamera) []Camera {
	nets := LocalNets() // resolved once per call, not per camera
	out := make([]Camera, 0, len(live))
	for i, b := range live {
		id := b.MAC
		if id == "" {
			id = b.StreamName
		}
		name := b.Nickname
		if name == "" {
			name = b.StreamName
		}
		site := ClassifySite(b.IP, nets)

		set, configured := s.settingsFor(id, name, i)
		if set.Name == "" {
			set.Name = name
		}
		// A camera at another site defaults to hidden, so a fresh install at
		// either location shows only what it can actually stream. An explicit
		// operator choice always wins — someone who later adds a VPN can turn
		// a remote camera on and keep it on.
		if !configured && site == SiteRemote {
			set.Enabled = false
		}

		// Map the bridge's five states onto the three the wall renders.
		// "discovering" is folded into connecting: for TUTK it is a genuine
		// multi-second phase, and it is progress, not failure.
		status := StatusOffline
		switch b.Status {
		case "streaming":
			status = StatusOnline
		case "connecting", "discovering":
			status = StatusConnecting
		}

		tr := TransportFor(b.Model)
		out = append(out, Camera{
			ID:             id,
			Name:           set.Name,
			StreamName:     b.StreamName,
			Status:         status,
			Transport:      tr,
			CloudDependent: tr.CloudDependent(),
			Enabled:        set.Enabled,
			Order:          set.Order,
			Aspect:         set.Aspect,
			Audio:          set.Audio,
			Site:           site,
			CamIP:          b.IP,
			Chronic:        b.ErrorCount >= 10,
			RTSPPath:       "rtsp://127.0.0.1:8554/" + b.StreamName,
		})
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Order != out[j].Order {
			return out[i].Order < out[j].Order
		}
		return out[i].Name < out[j].Name
	})
	return out
}
