// Package keychain stores appliance secrets in the macOS Keychain.
//
// PRD V4 §4.1: secrets never touch disk in plaintext. Keychain items are
// encrypted at rest even with FileVault off, which is the compensating
// control the appliance needs when unattended auto-login forces FileVault
// to be disabled.
//
// We shell out to security(1) rather than binding the Security framework so
// the whole project stays CGO_ENABLED=0, matching how the upstream bridge
// binaries are built (see docs/NATIVE-PORT-NOTES.md).
package keychain

import (
	"fmt"
	"os/exec"
	"strings"
)

// Service is the Keychain service name all appliance secrets live under.
const Service = "CameraWall"

// Known secret account names. Order is the order the setup UI presents them.
var Known = []string{
	"WYZE_EMAIL",
	"WYZE_PASSWORD",
	"WYZE_API_ID",
	"WYZE_API_KEY",
	"WYZE_TOTP_KEY",
}

// Required lists the secrets without which the bridge cannot authenticate.
// WYZE_TOTP_KEY is deliberately absent: it is required only for 2FA accounts,
// and we cannot know whether an account has 2FA until a login is attempted.
var Required = []string{
	"WYZE_EMAIL",
	"WYZE_PASSWORD",
	"WYZE_API_ID",
	"WYZE_API_KEY",
}

func isKnown(account string) bool {
	for _, k := range Known {
		if k == account {
			return true
		}
	}
	return false
}

// Get returns the stored secret, or "" when the item does not exist.
//
// Callers must never log, echo, or return the result over HTTP. The API layer
// reports presence only — see Presence.
func Get(account string) (string, error) {
	if !isKnown(account) {
		return "", fmt.Errorf("unknown secret %q", account)
	}
	out, err := exec.Command("security", "find-generic-password",
		"-s", Service, "-a", account, "-w").Output()
	if err != nil {
		// security(1) exits non-zero when the item is simply absent, which is
		// a normal state during first-run setup, not an error worth surfacing.
		return "", nil
	}
	return strings.TrimRight(string(out), "\n"), nil
}

// Set stores (or replaces) a secret. An empty value deletes the item, which is
// how the UI clears an optional secret such as WYZE_TOTP_KEY.
//
// Caveat: security(1) takes the value as an argv element, so it is briefly
// visible to `ps` for other users on this machine. Accepted deliberately —
// the appliance is single-user, and the alternative (linking the Security
// framework) would require cgo and break the CGO_ENABLED=0 build. Revisit if
// this ever runs somewhere multi-tenant.
func Set(account, value string) error {
	if !isKnown(account) {
		return fmt.Errorf("unknown secret %q", account)
	}
	if value == "" {
		return Delete(account)
	}
	cmd := exec.Command("security", "add-generic-password",
		"-U", // update in place if it already exists
		"-s", Service,
		"-a", account,
		"-w", value,
		"-T", "", // no application is pre-trusted to read it without prompting
	)
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("store %s: %s", account, strings.TrimSpace(string(out)))
	}
	return nil
}

// Delete removes a secret. Absent items are not an error.
func Delete(account string) error {
	if !isKnown(account) {
		return fmt.Errorf("unknown secret %q", account)
	}
	_ = exec.Command("security", "delete-generic-password",
		"-s", Service, "-a", account).Run()
	return nil
}

// DeleteAll clears every known secret.
func DeleteAll() error {
	for _, k := range Known {
		if err := Delete(k); err != nil {
			return err
		}
	}
	return nil
}

// Presence reports which secrets are set, WITHOUT revealing any value.
//
// Deliberately not masked: a mask like "ab••••yz" leaks length and prefix,
// which is a meaningful hint for an API key. Presence is a boolean.
func Presence() map[string]bool {
	p := make(map[string]bool, len(Known))
	for _, k := range Known {
		v, _ := Get(k)
		p[k] = v != ""
	}
	return p
}

// MissingRequired lists required secrets that are not yet stored.
func MissingRequired() []string {
	var missing []string
	for _, k := range Required {
		if v, _ := Get(k); v == "" {
			missing = append(missing, k)
		}
	}
	return missing
}

// Environ returns the stored secrets as KEY=VALUE strings, for handing to a
// child process. The result contains live secrets: never log it.
func Environ() []string {
	env := make([]string, 0, len(Known))
	for _, k := range Known {
		if v, _ := Get(k); v != "" {
			env = append(env, k+"="+v)
		}
	}
	return env
}
