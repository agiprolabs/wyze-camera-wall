package cameras

import "strings"

// Pannable reports whether a model has a pan/tilt motor.
//
// An allowlist, deliberately: an unknown model does nothing when the arrows
// are pressed, which is the safe failure on a screen nobody is standing at.
// Same heuristic-over-a-moving-target caveat as TransportFor — the
// authoritative answer is what the camera does, and docs/CAMERAS.md records
// what was actually observed.
func Pannable(model string) bool {
	m := strings.ToUpper(strings.TrimSpace(model))
	switch {
	case m == "":
		return false
	case strings.HasPrefix(m, "HL_PAN"): // Cam Pan v2, v3, Pan Pro
		return true
	case strings.HasPrefix(m, "WYZECP1"): // Cam Pan v1
		return true
	default:
		return false
	}
}
