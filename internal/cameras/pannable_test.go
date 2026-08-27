package cameras

import "testing"

func TestPannable(t *testing.T) {
	tests := []struct {
		model string
		want  bool
	}{
		{"HL_PAN3", true},         // Cam Pan v3
		{"HL_PAN2", true},         // Cam Pan v2
		{"WYZECP1_JEF", true},     // Cam Pan v1
		{"HL_PANP", true},         // Cam Pan Pro
		{"hl_pan3", true},         // case-insensitive
		{"  HL_PAN3  ", true},     // whitespace-tolerant
		{"WYZE_CAKP2JFUS", false}, // Cam v3, fixed
		{"HL_CAM4", false},        // Cam v4, fixed
		{"HL_CFL2", false},        // Floodlight v2, fixed
		{"GW_BE1", false},         // doorbell
		{"", false},               // unknown
		{"SOMETHING_NEW", false},  // unknown models are not pannable
	}
	for _, tt := range tests {
		if got := Pannable(tt.model); got != tt.want {
			t.Errorf("Pannable(%q) = %v, want %v", tt.model, got, tt.want)
		}
	}
}
