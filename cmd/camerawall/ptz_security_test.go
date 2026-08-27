package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/jonathanowens/camerawall/internal/setup"
)

// newTestPTZServer builds a *server whose ptz handler can be exercised
// without a live go2rtc: the settings store is empty, so any request that
// clears the Content-Type/Origin guards falls through to the "unknown
// camera" 404 rather than ever touching go2rtc.
func newTestPTZServer(t *testing.T) *server {
	t.Helper()
	svc, err := setup.New(t.TempDir(), nil)
	if err != nil {
		t.Fatalf("setup.New: %v", err)
	}
	return &server{svc: svc}
}

// TestPTZGuards verifies the Content-Type and Origin checks added to defend
// the PTZ endpoint against CSRF: a cross-origin page can otherwise send a
// text/plain "simple request" that needs no preflight and silently re-aim
// the operator's cameras. These guards must reject that shape of request
// while still allowing the Swift display app through, which sends
// application/json and no Origin header at all.
func TestPTZGuards(t *testing.T) {
	tests := []struct {
		name        string
		contentType string
		origin      string
		wantReject  int // 0 means "should get past the guards"
	}{
		{
			name:        "correct content type, no origin",
			contentType: "application/json",
			origin:      "",
			wantReject:  0,
		},
		{
			name:        "text/plain rejected",
			contentType: "text/plain",
			origin:      "",
			wantReject:  http.StatusUnsupportedMediaType,
		},
		{
			name:        "json with charset accepted",
			contentType: "application/json; charset=utf-8",
			origin:      "",
			wantReject:  0,
		},
		{
			name:        "matching origin 127.0.0.1 accepted",
			contentType: "application/json",
			origin:      "http://127.0.0.1:5081",
			wantReject:  0,
		},
		{
			name:        "matching origin localhost accepted",
			contentType: "application/json",
			origin:      "http://localhost:5081",
			wantReject:  0,
		},
		{
			name:        "foreign origin rejected",
			contentType: "application/json",
			origin:      "https://evil.example",
			wantReject:  http.StatusForbidden,
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			s := newTestPTZServer(t)

			req := httptest.NewRequest(http.MethodPost, "/api/cameras/abc/ptz",
				strings.NewReader(`{"dir":"left"}`))
			req.SetPathValue("id", "abc")
			if tc.contentType != "" {
				req.Header.Set("Content-Type", tc.contentType)
			}
			if tc.origin != "" {
				req.Header.Set("Origin", tc.origin)
			}

			rec := httptest.NewRecorder()
			s.ptz(rec, req)

			switch tc.wantReject {
			case http.StatusUnsupportedMediaType, http.StatusForbidden:
				if rec.Code != tc.wantReject {
					t.Fatalf("got status %d, want %d", rec.Code, tc.wantReject)
				}
			default:
				if rec.Code == http.StatusUnsupportedMediaType || rec.Code == http.StatusForbidden {
					t.Fatalf("request was blocked by a guard (status %d), want it to pass through", rec.Code)
				}
			}
		})
	}
}
