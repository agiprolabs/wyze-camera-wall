# Wyze credentials for the appliance

The bridge authenticates against Wyze's REST API with **email + password + API
ID + API Key**. It cannot use a third-party login. This document covers getting
from any Wyze account to a set of credentials that signs in unattended.

## If you sign in with Google (or Apple / Facebook / Amazon)

**Google Sign-In does not work with the bridge**, and cannot be made to. The
OAuth flow calls back to the Wyze app rather than returning a token an API
client can intercept, so there is nothing for the bridge to use.

The fix is not a second account or camera sharing. **Add a Wyze-native password
to the account you already have** — the two sign-in methods coexist, and Google
Sign-In keeps working in the app afterward.

### 1. Set a password on the existing account

Use the password *reset* flow even though you never had a password:

1. Go to `wyze.com/login` and choose **Forgot password?**
2. Enter **the same email address as your Google login** — this is the step that
   matters. A different address creates an unrelated account with no cameras.
3. Open the reset email, click **Reset Your Password**, set a password.

Wyze password rules: at least 10 characters, one uppercase, one lowercase, one
special character, no sequences (`ABCD`, `1234`), no spaces.

### 2. Switch 2FA to an authenticator app — before anything else

This is the step that decides whether the appliance can boot unattended, and
it is easy to get wrong.

Third-party-login accounts do not use Wyze 2FA at all — security is delegated to
Google. **The moment the account has an email/password login, Wyze 2FA applies,
and it is on by default.** Wyze offers three second factors:

| Method | Works unattended? |
|---|---|
| **Authenticator app (TOTP)** | **Yes** — the bridge generates codes itself from the shared secret |
| SMS | No — a human must read a text on every login |
| Email | No — a human must read an email on every login |

So: **Account → Two-Factor Authentication → Authenticator app.**

SMS or Email 2FA will appear to work when you set it up by hand and then fail
every unattended reboot, which is the worst possible failure mode for an
appliance — it passes acceptance testing and breaks during a power cut.

### 3. Capture the TOTP secret while pairing — you only get one chance

When Wyze shows the QR code, **do not just scan it.** Choose the *"can't scan"*
/ *"enter manually"* / *"set up manually"* option to reveal the underlying
**base32 secret** (a long string like `JBSWY3DPEHPK3PXP`), and save it.

That string is `WYZE_TOTP_KEY`. It is **not** a 6-digit code — the bridge uses
it to generate codes on demand, which is exactly how it logs in with nobody
present. Once pairing completes the secret is not shown again; recovering it
means unpairing and re-pairing 2FA.

Scan the QR with your authenticator as normal too, so you can still sign in to
the app yourself.

### 4. Generate API credentials

At the [Wyze Developer Console](https://developer-api-console.wyze.com/#/apikey/view),
create a Key. You get an **API ID** and an **API Key**. The Key is shown once.

### 5. Enter them

```bash
./.build/helpers/camerawall-config     # then open http://127.0.0.1:5081
```

Or headless: `./scripts/set-credentials.sh`.

Both write to the macOS Keychain. Nothing is stored on disk in plaintext.

---

## Recommended: a dedicated appliance account

Once the wall works, consider moving it off your personal account:

- The appliance holds a password, an API key **and** a TOTP secret with no 2FA
  friction — that is full account access sitting on a machine bolted to a TV.
- Wyze rate-limits cloud API calls per account. The bridge reports cloud call
  statistics on `/metrics`; watch this during burn-in.

Create a second Wyze account and share the cameras to it. Verify shared cameras
stream through the bridge **before** relying on it — shared-account access has
historically been more limited than owner access, and this has not been tested
in this project.

---

## Summary

| Value | Where it comes from | Required |
|---|---|---|
| `WYZE_EMAIL` | the account email — the same one as Google Sign-In | yes |
| `WYZE_PASSWORD` | set via the forgot-password flow | yes |
| `WYZE_API_ID` | Wyze Developer Console | yes |
| `WYZE_API_KEY` | Wyze Developer Console, shown once | yes |
| `WYZE_TOTP_KEY` | revealed during authenticator pairing, shown once | yes, once 2FA is on |

## Sources

- [mrlt8/docker-wyze-bridge #1055 — "Log In With Google?"](https://github.com/mrlt8/docker-wyze-bridge/discussions/1055)
- [Wyze — Two-Factor Authentication](https://support.wyze.com/hc/en-us/articles/360024402052-Two-Factor-Authentication)
- [Wyze — How do I reset my password?](https://support.wyze.com/hc/en-us/articles/360032065372-How-do-I-reset-my-password)
- [Wyze — Troubleshooting Common Login Issues](https://support.wyze.com/hc/en-us/articles/29740158814875-Troubleshooting-Common-Login-Issues)
- [Wyze Developer Console](https://developer-api-console.wyze.com/#/apikey/view)
