#!/usr/bin/env bash
#
# repair-keychain.sh — one-time fix for items stored with a broken ACL.
#
# Early builds stored secrets with `-T ""`, which creates an access-control
# list trusting NO application. Every decrypt then demands authorization, and
# because the dashboard polls status, that became an endless stream of system
# dialogs. Worse for the appliance: any prompt on the read path means the wall
# cannot start unattended after a power cut.
#
# This reads each affected item once (macOS will ask you to authorize — click
# Allow) and immediately rewrites it with `-A`, so nothing prompts again.
#
# Safe to re-run. It never deletes an item it could not first read back.

set -uo pipefail

SERVICE="CameraWall"
KEYS=(WYZE_EMAIL WYZE_PASSWORD WYZE_API_ID WYZE_API_KEY WYZE_TOTP_KEY)

echo "Repairing Keychain ACLs for service '$SERVICE'."
echo
echo "macOS will ask you to authorize access, once per stored secret."
echo "Click Allow. This is the last time it will ask."
echo

repaired=0 skipped=0 failed=0

for key in "${KEYS[@]}"; do
  # Attribute-only probe: no decryption, so no prompt. Absent is fine.
  if ! security find-generic-password -s "$SERVICE" -a "$key" >/dev/null 2>&1; then
    printf '  %-16s not set — skipping\n' "$key"
    skipped=$((skipped + 1))
    continue
  fi

  # This decrypts, and is what prompts.
  if ! value=$(security find-generic-password -s "$SERVICE" -a "$key" -w 2>/dev/null); then
    printf '  %-16s could not read (cancelled?) — LEFT UNCHANGED\n' "$key"
    failed=$((failed + 1))
    continue
  fi

  if [[ -z "$value" ]]; then
    printf '  %-16s read back empty — LEFT UNCHANGED\n' "$key"
    failed=$((failed + 1))
    continue
  fi

  # Only now is it safe to overwrite. -U replaces in place, so there is no
  # window where the secret is deleted and not yet re-stored.
  if security add-generic-password -U -A -s "$SERVICE" -a "$key" -w "$value" 2>/dev/null; then
    printf '  %-16s repaired\n' "$key"
    repaired=$((repaired + 1))
  else
    printf '  %-16s rewrite FAILED — original left in place\n' "$key"
    failed=$((failed + 1))
  fi
  unset value
done

echo
echo "repaired=$repaired  skipped=$skipped  failed=$failed"

if [[ $failed -gt 0 ]]; then
  echo
  echo "Some items could not be repaired. Re-run this script, or clear them in"
  echo "the dashboard and enter them again."
  exit 1
fi

echo "Done. The dashboard will no longer trigger Keychain prompts."
