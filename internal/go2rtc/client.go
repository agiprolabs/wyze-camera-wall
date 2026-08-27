package go2rtc

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"
)

type Client struct {
	BaseURL string
	HTTP    *http.Client
}

func NewClient() *Client {
	return &Client{BaseURL: APIBaseURL, HTTP: &http.Client{Timeout: 30 * time.Second}}
}

// Source is one discovered camera as go2rtc reports it.
type Source struct {
	Name string `json:"name"` // the Wyze nickname
	Info string `json:"info"` // "MODEL | MAC | IP"
	URL  string `json:"url"`  // wyze://IP?uid=…&enr=…&mac=…&model=…&dtls=true
}

// Model, MAC and IP parsed out of Info, which go2rtc formats as
// "PRODUCT_MODEL | MAC | IP".
func (s Source) Parts() (model, mac, ip string) {
	bits := strings.Split(s.Info, "|")
	for i := range bits {
		bits[i] = strings.TrimSpace(bits[i])
	}
	if len(bits) > 0 {
		model = bits[0]
	}
	if len(bits) > 1 {
		mac = bits[1]
	}
	if len(bits) > 2 {
		ip = bits[2]
	}
	return
}

// AuthError is go2rtc's 401 body when Wyze demands a second factor.
type AuthError struct {
	Message  string `json:"error"`
	NeedsMFA bool   `json:"needs_mfa"`
	MFAType  string `json:"mfa_type"`
}

func (e *AuthError) Error() string {
	if e.NeedsMFA {
		return "Wyze requires two-factor authentication (" + e.MFAType + ")"
	}
	if e.Message != "" {
		return e.Message
	}
	return "authentication failed"
}

// ErrMFARequired reports whether login failed for want of a second factor.
//
// This deserves its own signal because there is nothing the software can do
// about it: go2rtc's Wyze client detects MFA and stops — it has no field for a
// TOTP code and no verification step. The only resolutions are turning 2FA off
// or using a different backend, and the UI has to say so plainly rather than
// implying a retry might help.
func ErrMFARequired(err error) bool {
	var authErr *AuthError
	return errors.As(err, &authErr) && authErr.NeedsMFA
}

// Ready reports whether go2rtc is answering.
func (c *Client) Ready(ctx context.Context) bool {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, c.BaseURL+"/api/streams", nil)
	if err != nil {
		return false
	}
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	return resp.StatusCode == http.StatusOK
}

// Accounts lists Wyze accounts go2rtc already holds credentials for.
func (c *Client) Accounts(ctx context.Context) ([]string, error) {
	var accounts []string
	if err := c.getJSON(ctx, "/api/wyze", &accounts); err != nil {
		return nil, err
	}
	return accounts, nil
}

// Login authenticates a Wyze account and persists it into go2rtc's config.
// It returns the account's cameras on success.
func (c *Client) Login(ctx context.Context, email, password, apiID, apiKey string) ([]Source, error) {
	form := url.Values{
		"email":    {email},
		"password": {password},
		"api_id":   {apiID},
		"api_key":  {apiKey},
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost,
		c.BaseURL+"/api/wyze", strings.NewReader(form.Encode()))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")

	resp, err := c.HTTP.Do(req)
	if err != nil {
		return nil, fmt.Errorf("go2rtc unreachable: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusUnauthorized {
		var authErr AuthError
		if err := json.NewDecoder(resp.Body).Decode(&authErr); err == nil {
			return nil, &authErr
		}
		return nil, &AuthError{Message: "authentication failed"}
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("%s", readError(resp))
	}
	return decodeSources(resp)
}

// Cameras lists an account's cameras using stored credentials.
func (c *Client) Cameras(ctx context.Context, email string) ([]Source, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet,
		c.BaseURL+"/api/wyze?id="+url.QueryEscape(email), nil)
	if err != nil {
		return nil, err
	}
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return nil, fmt.Errorf("go2rtc unreachable: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("%s", readError(resp))
	}
	return decodeSources(resp)
}

// Streams returns the configured stream names.
func (c *Client) Streams(ctx context.Context) (map[string]any, error) {
	streams := map[string]any{}
	if err := c.getJSON(ctx, "/api/streams", &streams); err != nil {
		return nil, err
	}
	return streams, nil
}

// AddStream registers a stream and persists it to go2rtc's config.
func (c *Client) AddStream(ctx context.Context, name, src string) error {
	q := url.Values{"name": {name}, "src": {src}}
	return c.do(ctx, http.MethodPut, "/api/streams?"+q.Encode())
}

// RemoveStream deletes a stream by name.
func (c *Client) RemoveStream(ctx context.Context, name string) error {
	q := url.Values{"src": {name}}
	return c.do(ctx, http.MethodDelete, "/api/streams?"+q.Encode())
}

// PTZ sends a one-step directional command to a camera. dir is
// left|right|up|down. The camera never acknowledges a rotate, so a nil error
// here means the command was sent, not that the camera moved.
func (c *Client) PTZ(ctx context.Context, stream, dir string) error {
	q := url.Values{"src": {stream}, "dir": {dir}}
	return c.do(ctx, http.MethodPost, "/api/wyze/ptz?"+q.Encode())
}

// --- helpers ---------------------------------------------------------------

func (c *Client) getJSON(ctx context.Context, path string, out any) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, c.BaseURL+path, nil)
	if err != nil {
		return err
	}
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return fmt.Errorf("go2rtc unreachable: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("%s", readError(resp))
	}
	return json.NewDecoder(resp.Body).Decode(out)
}

func (c *Client) do(ctx context.Context, method, path string) error {
	req, err := http.NewRequestWithContext(ctx, method, c.BaseURL+path, nil)
	if err != nil {
		return err
	}
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return fmt.Errorf("go2rtc unreachable: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode > 299 {
		return fmt.Errorf("%s", readError(resp))
	}
	return nil
}

func readError(resp *http.Response) string {
	buf := make([]byte, 512)
	n, _ := resp.Body.Read(buf)
	msg := strings.TrimSpace(string(buf[:n]))
	if msg == "" {
		return resp.Status
	}
	return fmt.Sprintf("%s: %s", resp.Status, msg)
}

// decodeSources tolerates both response shapes go2rtc uses: a bare array and
// an object with a "sources" key.
func decodeSources(resp *http.Response) ([]Source, error) {
	var raw json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
		return nil, err
	}
	var wrapper struct {
		Sources []Source `json:"sources"`
	}
	if err := json.Unmarshal(raw, &wrapper); err == nil && wrapper.Sources != nil {
		return wrapper.Sources, nil
	}
	var list []Source
	if err := json.Unmarshal(raw, &list); err != nil {
		return nil, fmt.Errorf("unexpected camera list format: %w", err)
	}
	return list, nil
}

var unsafeName = regexp.MustCompile(`[^a-z0-9]+`)

// StreamName converts a camera nickname into a stream identifier.
//
// Nicknames come from the Wyze app and are arbitrary user text — they arrive
// with spaces, punctuation, emoji and stray leading whitespace (one of the
// test fleet was literally " Valley Register"). They become part of an RTSP
// URL, so they have to be reduced to something safe and stable.
func StreamName(nickname string) string {
	s := unsafeName.ReplaceAllString(strings.ToLower(strings.TrimSpace(nickname)), "_")
	s = strings.Trim(s, "_")
	if s == "" {
		return "camera"
	}
	return s
}
