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

// Has reports whether a secret exists WITHOUT decrypting it.
//
// This distinction is load-bearing. Looking up attributes does not touch the
// encrypted value, so it never triggers a Keychain authorization prompt.
// Adding -w decrypts, and decryption is what prompts.
//
// Everything on a polling path must use Has, never Get: the dashboard refreshes
// status every few seconds, so one decrypt per field per poll becomes an
// unclosable stream of system dialogs.
func Has(account string) bool {
	if !isKnown(account) {
		return false
	}
	// No -w: attributes only, no decryption, no prompt.
	return exec.Command("security", "find-generic-password",
		"-s", Service, "-a", account).Run() == nil
}

// Get returns the stored secret, or "" when the item does not exist.
//
// This DECRYPTS, so call it only when the value is actually needed — handing
// credentials to the bridge at launch. Never on a poll, never to render UI.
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
	// Delete-then-create, never `-U`.
	//
	// `add-generic-password -U -A` on an EXISTING item is an access-control
	// change, and macOS gates that behind a "security wants to change access
	// permissions" dialog every single time. Creating a fresh item with -A is
	// silent, and so is deleting one. Verified empirically.
	//
	// There is no data-loss window: the replacement value is already in hand,
	// and a failed create is reported to the caller.
	_ = exec.Command("security", "delete-generic-password",
		"-s", Service, "-a", account).Run()

	cmd := exec.Command("security", "add-generic-password",
		"-s", Service,
		"-a", account,
		"-w", value,
		// -A lets any process running as this user read the value without an
		// authorization prompt. That is a real weakening of the default, and it
		// is deliberate: the appliance reads these at boot with no logged-in
		// GUI able to answer a dialog, so ANY prompt on the read path means the
		// wall never starts after a power cut. A prompt here is not a security
		// control, it is a hang.
		//
		// The compensating controls are unchanged: the item lives in the user's
		// login keychain, encrypted at rest, on a single-user dedicated
		// appliance account (PRD V4 §10.1).
		//
		// Do NOT pass -T "": that builds an ACL trusting no application at all,
		// so every decrypt prompts forever.
		"-A",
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
		p[k] = Has(k) // attribute-only: never decrypts, never prompts
	}
	return p
}

// MissingRequired lists required secrets that are not yet stored.
func MissingRequired() []string {
	var missing []string
	for _, k := range Required {
		if !Has(k) { // attribute-only: never decrypts, never prompts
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
