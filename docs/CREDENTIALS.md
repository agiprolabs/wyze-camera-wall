# Wyze credentials for the appliance

The appliance authenticates against Wyze's REST API with **email + password +
API ID + API Key**. It cannot use a third-party login. This document covers
getting from any Wyze account to credentials that sign in unattended.

## If you sign in with Google (or Apple / Facebook / Amazon)

**Google Sign-In cannot work here**, and cannot be made to. The OAuth flow
calls back to the Wyze app rather than returning a token an API client can
intercept, so there is nothing usable to hand the appliance.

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

### 2. Turn two-factor authentication OFF

**The appliance cannot sign in to an account with 2FA enabled.** go2rtc detects
the challenge and stops — there is no field for a code and no verification step,
so retrying will never succeed.

Third-party-login accounts do not use Wyze 2FA at all, because security is
delegated to Google. **The moment the account has an email/password login, Wyze
2FA applies and is on by default** — so this step is easy to miss.

In the Wyze app: **Account → Two-Factor Authentication → turn off.**

Storing a TOTP secret on the appliance would not really be a second factor
anyway: anything able to read the secret can also read the password sitting
beside it. The meaningful protection is the next section.

### 3. Generate API credentials

At the [Wyze Developer Console](https://developer-api-console.wyze.com/#/apikey/view),
create a Key. You get an **API ID** and an **API Key**. The Key is shown once.

### 4. Enter them

Open **http://127.0.0.1:5081** and follow the setup steps.

Credentials go to the macOS Keychain. Nothing is stored on disk in plaintext.

---

## Strongly recommended: a dedicated appliance account

Because 2FA has to be off, do not point the appliance at your personal account:

- It holds a password and an API key with no second factor — full account access
  sitting on a machine bolted to a TV.
- Wyze rate-limits cloud API calls per account, and the appliance re-authenticates
  on every restart.

Create a second Wyze account and share the cameras to it. Verify shared cameras
stream **before** relying on it — shared-account access has historically been
more limited than owner access, and this has not been tested in this project.

---

## Summary

| Value | Where it comes from | Required |
|---|---|---|
| `WYZE_EMAIL` | the account email — the same one as Google Sign-In | yes |
| `WYZE_PASSWORD` | set via the forgot-password flow | yes |
| `WYZE_API_ID` | Wyze Developer Console | yes |
| `WYZE_API_KEY` | Wyze Developer Console, shown once | yes |

## Sources

- [Wyze — Two-Factor Authentication](https://support.wyze.com/hc/en-us/articles/360024402052-Two-Factor-Authentication)
- [Wyze — How do I reset my password?](https://support.wyze.com/hc/en-us/articles/360032065372-How-do-I-reset-my-password)
- [Wyze — Troubleshooting Common Login Issues](https://support.wyze.com/hc/en-us/articles/29740158814875-Troubleshooting-Common-Login-Issues)
- [Wyze Developer Console](https://developer-api-console.wyze.com/#/apikey/view)
