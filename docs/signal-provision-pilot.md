# Migrate the registered Signal AVD from Fedora to Alzirr

Use this runbook after independent review and deployment approval. The source
is the registered `signal-test-v2` AVD on Fedora. A clean AVD is optional for
future infrastructure experiments in a separate state directory.

## 1. Prepare the change window

- Identify the Fedora operator, the authorized Alzirr SSH login (`admin`),
  and the operator responsible for the cutover and recovery decisions.
- Agree on how to check the registered account, a known old message, the
  linked-device baseline and a new test message without recording account
  identifiers, message contents, provisioning URIs or keys.
- Reserve a linking slot and an approved test client. Pause competing link
  and unlink operations. Note existing Runner and Swampwalk workload health.
- Keep the source AVD, encrypted archive and age identity under approved
  private retention through acceptance. Once the source shuts down for
  migration, keep it offline while the target may be running.

The operator reported that the previous deployment succeeded, that the
Vault provider and token watcher were active, and that Android and the
API were inactive. The token file was root:root, 0400 and 65 bytes, and
`df -h` showed 201 GiB free. Repeat the checks at the change window.

## 2. Verify the source on Fedora

From the existing Signal Provision checkout on Fedora, verify the revision
and the already running source guest. Set `serial` to the exact emulator
serial after matching its AVD name. Use the existing source ADB server.

```bash
test "$(git rev-parse HEAD)" = 8a8c2a311f1e930761f974cdc772dc6d202422a6
test -z "$(git status --porcelain)"
src_ini="$HOME/.android/avd/signal-test-v2.ini"
src_avd="$HOME/.android/avd/signal-test-v2.avd"
src_sdk="$HOME/Android/Sdk"
adb="$src_sdk/platform-tools/adb"
test -r "$src_ini" && test -r "$src_avd/config.ini"
test "$(sed -n 's/^path=//p' "$src_ini")" = "$src_avd"
grep '^image.sysdir.1=' "$src_avd/config.ini"
grep '^Pkg.Revision=' "$src_sdk/emulator/source.properties" \
  "$src_sdk/platform-tools/source.properties" \
  "$src_sdk/system-images/android-36.1/google_apis_playstore/x86_64/source.properties"
"$adb" devices
serial=emulator-5554  # Replace if needed after matching the source AVD.
"$adb" -s "$serial" emu avd name
"$adb" -s "$serial" shell getprop ro.build.version.sdk
"$adb" -s "$serial" shell 'dumpsys package org.thoughtcrime.securesms | grep -m1 versionCode='
"$adb" -s "$serial" shell 'dumpsys package org.thoughtcrime.securesms | grep -m1 versionName='
"$adb" -s "$serial" shell wm size
"$adb" -s "$serial" shell wm density
```

Expect Emulator 37.3.10, platform-tools 36.0.0, Android 36.1 Google Play
x86_64 image revision 3, guest SDK level 36, Signal 8.38.5 with
versionCode 179102, effective size 1080x1920 and density 420. In Signal
verify the existing registration, readable history and linked devices.
Record pass/fail and aggregate counts only. Pause on a mismatch. The
exporter checks the installed SDK metadata and image compatibility.

## 3. Verify and deploy the destination configuration

From the administrative workstation, confirm SSH access and non-interactive
sudo. On Alzirr run the following checks before deployment and again
where applicable before import.

```bash
ssh -p 17788 "$admin@alzirr.gemini.serokell.team" 'sudo -n true'
ssh -p 17788 "$admin@alzirr.gemini.serokell.team"
```

On Alzirr:

```bash
df -h /nix/store /var/lib
df -i /nix/store /var/lib
test -c /dev/kvm
sudo -n systemctl cat nix-gc.service nix-gc.timer
sudo -n journalctl -u nix-gc.service --since '3 days ago' --no-pager
systemctl --failed
systemctl is-active gitlab-runner.service nginx.service oauth2-proxy.service swampwalk2.service
systemctl is-active vault-signal-provision-secrets.service
systemctl show -p SubState -p Result -p ExecMainStatus vault-signal-provision-secrets.service
sudo -n stat -c '%U:%G %a %s' /run/secrets/signal-provision-api \
  /run/secrets/signal-provision-api/token
sudo -n grep -aEq '^[0-9a-f]{64}$' /run/secrets/signal-provision-api/token
systemctl is-active signal-provision-token.path
systemctl is-active signal-android.service signal-provision.service
ss -H -ltn 'sport = :8085'
```

Expect provider `active/exited`, success and exit status 0, root:root
0700 on the directory, and root:root 0400 and 65 bytes on the file.
Expect the watcher active, both application units inactive and no
listener on 8085. Confirm the SecretID issue time from the authorized
operator record. Its 72-hour lifetime starts at issuance. A valid
published file does not establish that the credential will still work
at the next refresh. Resolve expiration or revocation before the window
using the renewal procedure below. Budget the incoming closure, encrypted
archive, import staging, published AVD and writable-image growth, plus
the workload reserve. Keep the 300 GiB GC policy and record the
current system generation for recovery.

From the reviewed Gemini checkout, verify the staged destination:

```bash
nix eval --raw .#nixosConfigurations.alzirr.config.services.signal-provision.avdName
nix eval --raw .#nixosConfigurations.alzirr.config.services.signal-provision.stateDir
nix develop
deploy --remote-build --ssh-user "$admin" .#alzirr.system
```

Expect `signal-test-v2` and `/var/lib/signal-provision`. The operator
confirmed that the previous deployment succeeded with the same flags.
Use the existing profile user root, SSH port 17788 and deploy-rs
autoRollback and magicRollback. Confirm the remote builder can still
resolve the pinned private input through the existing access setup.

After activation, repeat service health, provider and port checks. On
Alzirr, verify the actual unit configuration and match the permanent
marker and paths. Verify that the destination does not already contain
an imported or partially imported AVD **before shutting down Fedora**.

```bash
systemctl show -p ConditionResult -p WorkingDirectory \
  signal-android.service signal-provision.service
systemctl cat signal-android.service signal-provision.service |
  grep -E '^(ConditionPathExists|WorkingDirectory)='
sudo -n bash -eu -c '
  cd /var/lib/signal-provision/avd
  shopt -s nullglob
  for path in signal-test-v2.ini signal-test-v2.avd signal-test-v2.imported .avd-import-*; do
    if [[ -e "$path" || -L "$path" ]]; then
      printf "%s\n" "Destination already has AVD state. Stop and investigate." >&2
      exit 1
    fi
  done
'
```

Expect `/var/lib/signal-provision/avd/signal-test-v2.imported` as the
import guard. The persistent state is outside the Nix store. Keep
any old pilot directory intact. If either unit is already active,
any destination state exists, or free space is insufficient, pause.

## 4. Prepare encryption and transfer storage

On a trusted workstation in the pinned Signal Provision checkout, use
a private directory outside the repository. Generate an age identity
and deliver only its public recipient to the Fedora exporter through an
authenticated channel. The private key remains under operator control.

```bash
umask 077
key_dir=$(mktemp -d "$HOME/signal-migration-key.XXXXXXXX")
identity="$key_dir/migration.agekey"
nix develop -c age-keygen -o "$identity"
nix develop -c age-keygen -y "$identity"
```

On Alzirr, create a private transfer directory for the agreed migration
window. If it already exists, confirm ownership and provenance of its
contents before proceeding.

```bash
sudo -n install -d -o root -g root -m 0700 /root/signal-migration
```

Deliver the private identity separately over the authenticated
administrative channel. This example streams it directly to the
root-only directory and refuses to overwrite an existing file.

```bash
ssh -p 17788 "$admin@alzirr.gemini.serokell.team" \
  'sudo -n sh -c "umask 077; set -C; cat > /root/signal-migration/migration.agekey"' <"$identity"
```

Keep the archive and identity outside Git and the Nix store. Confirm
their provenance, especially if using an existing identity. Follow
[the pinned Stage 3.2 migration guide](https://github.com/serokell/signal-provision/blob/8a8c2a311f1e930761f974cdc772dc6d202422a6/docs/AVD-MIGRATION.md).

## 5. Shut down and export on Fedora

Close anything that can restart the source. With the verified
`serial` and `adb` variables from step 2:

```bash
"$adb" -s "$serial" shell sync
"$adb" -s "$serial" shell reboot -p
```

Wait for the guest to power off and the actual emulator process to
exit. Confirm its serial disappears from `adb devices`, and confirm no
emulator, snapshot tool or other process holds its images or locks.
The disappearance of the serial alone is insufficient. Leave the
source offline and its files intact. Set `recipient` to the verified
public recipient. Export from the pinned Signal Provision checkout:

```bash
umask 077
transfer_dir=$(mktemp -d "$HOME/signal-migration-transfer.XXXXXXXX")
archive="$transfer_dir/signal-test-v2.tar.zst.age"
nix run .#avd-export -- --avd-ini "$src_ini" --sdk "$src_sdk" \
  --archive "$archive" --recipient "$recipient"
sha256sum "$archive"
ssh -p 17788 "$admin@alzirr.gemini.serokell.team" \
  'sudo -n sh -c "umask 077; set -C; cat > /root/signal-migration/signal-test-v2.tar.zst.age"' <"$archive"
```

If transfer is interrupted, investigate and quarantine the partial
destination file before retrying. Keep the encrypted source archive.
Compare the exporter's reported allocated and apparent data sizes with
space on the destination and preserve a reserve for QCOW2 growth.

## 6. Verify transfer and import on Alzirr

In a root shell, compare the SHA-256 with the authenticated digest
from Fedora. Verify modes and free space. Re-run the empty-destination
checks from step 3. Coordinate exclusive access so nobody starts a
service, activates a generation or reboots during import.

```bash
archive=/root/signal-migration/signal-test-v2.tar.zst.age
identity=/root/signal-migration/migration.agekey
stat -c '%U:%G %a' "$archive" "$identity"
sha256sum "$archive"
df -h /var/lib /root/signal-migration

systemctl stop signal-provision-token.path signal-provision-token.target \
  signal-provision.service signal-android.service signal-adb-proxy.socket \
  signal-adb-proxy.service signal-adb.service signal-netns.service \
  signal-netns-create.service
systemctl list-jobs

avd-import --archive "$archive" --identity "$identity" \
  --state-dir /var/lib/signal-provision --avd-name signal-test-v2
```

The importer verifies the archive, checks the destination, rewrites the
descriptor and creates the marker as its final publication step.
Do not create the marker manually. Stop and investigate existing or
ambiguous state, including stray descriptors, directories, markers or
`.avd-import-*` staging. Quarantine confirmed interrupted import output
only with the stack stopped, after reviewing the upstream recovery
procedure. With successful publication the image is
`/var/lib/signal-provision/avd/signal-test-v2.avd`.

## 7. Start Android and verify the registered account

Keep the Fedora source offline. Starting Android on Alzirr may let this
copy connect to Signal. Keep the watcher and API stopped during initial
Android checks.

```bash
systemctl start signal-android.service
sdk=$(systemctl show -p Environment --value signal-android.service |
  tr ' ' '\n' | sed -n 's/^ANDROID_SDK_ROOT=//p')
adb="$sdk/platform-tools/adb"
test -x "$adb"
export ADB_SERVER_SOCKET=localfilesystem:/run/signal-provision-adb/adb.sock
"$adb" -s emulator-5554 get-state
"$adb" -s emulator-5554 shell getprop sys.boot_completed
"$adb" -s emulator-5554 shell getprop ro.build.version.sdk
"$adb" -s emulator-5554 shell 'dumpsys package org.thoughtcrime.securesms | grep -m1 versionCode='
"$adb" -s emulator-5554 shell 'dumpsys package org.thoughtcrime.securesms | grep -m1 versionName='
"$adb" -s emulator-5554 shell wm size
"$adb" -s emulator-5554 shell wm density
```

Expect boot completed (`1`), SDK 36 and the same Signal and display
versions as on Fedora. If ADB reports `unauthorized`, use the pinned
guide's **If the destination reports ADB unauthorized** procedure.
Keep any temporary token-authenticated emulator controls exclusively
inside the existing namespace. Use a private UI, match the guest dialog
fingerprint to the new service-owned ADB public key, and grant persistent
consent only after matching. Remove temporary settings and screenshots,
preserve the new service ADB key, and recheck consent after a graceful
restart. Pause if the dialog, key or guest identity is ambiguous.

In the private Signal UI confirm the existing registration, readable
history and linked-device baseline. Verify app connectivity by receiving
an agreed new message. Keep messages, account identifiers and screenshots
out of the report. On a registration prompt or unexpected account state,
pause for operator review. Do not re-register automatically.

```bash
systemctl start signal-provision.service
systemctl start signal-provision-token.path
systemctl is-active signal-android.service signal-provision.service signal-provision-token.path
ss -lntup
ip netns exec signal-provision ss -lntup
stat -c '%U:%G %a' /run/signal-provision-adb /run/signal-provision-adb/adb.sock
```

Verify the API on `127.0.0.1:8085`, the mode-0600 service-owned ADB
socket, and that Android/ADB TCP listeners are confined to the namespace.
Verify existing workload health. Keep the API, ADB, console, gRPC and
netsimd off the host's public interfaces.

## 8. Accept the API and history transfer

From the authorized operator workstation, tunnel only the API:

```bash
ssh -p 17788 -o ExitOnForwardFailure=yes -N \
  -L 127.0.0.1:18085:127.0.0.1:8085 "$admin@alzirr.gemini.serokell.team"
```

In a second terminal disable tracing, set `client_token_file` to the
approved private token file, and use private temporary output. Verify
`GET /health` returns 200 with `status: ok` and unauthenticated
`GET /v1/devices` returns 401.

```bash
set +x
umask 077
work=$(mktemp -d)
base=http://127.0.0.1:18085
api() {
  printf 'Authorization: Bearer %s\n' "$(cat "$client_token_file")" |
    curl -sS --fail-with-body --header @- "$@"
}
curl -fsS "$base/health" | jq -e '.status == "ok"'
test "$(curl -sS -o /dev/null -w '%{http_code}' "$base/v1/devices")" = 401
api --output "$work/before.json" "$base/v1/devices"
jq -e '.free_slots > 0' "$work/before.json"
```

Obtain a fresh provisioning URI from the approved test client and submit
it without echo. Use this Bash sequence and stop if a command fails.
Keep raw API responses, identifiers and client data private.

```bash
python3 -c 'import getpass,json; print(json.dumps({"uri":getpass.getpass("Provisioning URI: ")}))' \
  >"$work/link.json"
api --max-time 240 --request POST --header 'Content-Type: application/json' \
  --data-binary "@$work/link.json" --output "$work/linked.json" "$base/v1/devices"
rm -f -- "$work/link.json"
jq -e '.history_transfer == "archive_published"' "$work/linked.json"
id=$(jq -er '.device.id | select(test("^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"))' "$work/linked.json")
api --output "$work/after-link.json" "$base/v1/devices"
jq -e --arg id "$id" 'any(.devices[]; .id == $id and .managed)' "$work/after-link.json"
```

Record `archive_published` separately from confirmed history import.
On the linked client, wait for history import and verify a known older
message is readable. Verify delivery of a new agreed message to the
linked client and the primary. Do not accept the migration if only the
archive publication check passes. If a link operation returns an uncertain
result or times out, list devices and reconcile the state before any
retry. Use a fresh URI for a retry.

After confirming client-side acceptance, unlink only the test device and
compare the linked-device list and free slots to the baseline.

```bash
api --max-time 120 --request DELETE --output "$work/unlinked.json" "$base/v1/devices/$id"
api --output "$work/after-unlink.json" "$base/v1/devices"
jq -es '.[0].free_slots == .[1].free_slots and
        (.[0].devices | sort_by([.id, .name])) == (.[1].devices | sort_by([.id, .name]))' \
  "$work/before.json" "$work/after-unlink.json"
rm -f -- "$work/"{before,linked,after-link,unlinked,after-unlink}.json
rmdir "$work"
```

On Alzirr, test a graceful stop and restart in the approved window:
stop the watcher and target first, then the API and Android. Verify the
shutdown log records a normal guest power-off and no emulator process
remains.

```bash
systemctl stop signal-provision-token.path signal-provision-token.target
systemctl stop signal-provision.service
systemctl stop signal-android.service
journalctl -u signal-android.service -n 40 --no-pager
systemctl start signal-android.service
```

Verify the same registration, history and linked devices, then start
`signal-provision.service` and `signal-provision-token.path` and repeat
the health check through SSH. Confirm steady state disk, RAM, CPU and
Runner/Swampwalk health. Record only pass/fail and aggregate observations.

## 9. Stop or roll back

On unexpected registration, lost history, unsafe listener exposure,
sustained workload regression or repeated service failures, stop the
cutover and escalate. Close SSH forwarding and stop the server stack in
the order from step 6, with the watcher stopped before Android. Preserve
the source, archive, identity and target state privately.

**System rollback** uses the existing deploy-rs autoRollback and
magicRollback on activation failure. Verify the restored generation
and service health. If an operator rollback is needed after a successful
activation, first stop the stack, then redeploy the recorded known-good
configuration with the normal deploy-rs workflow and confirm the GC
policy and workload health. The usual workflow does not require adding
GC roots.

**Registered AVD rollback** requires a separate decision. Changing
NixOS generations does not restore mutable AVD data. Once the Alzirr
copy interacts with Signal the two copies can diverge. Confirm the
target has stopped and obtain operator approval before considering any
restart of Fedora or restoration from an older archive. Do not start
both copies, overwrite ambiguous target state or re-register Signal
automatically. Retain recovery material through acceptance.

## Vault operations after initial provisioning

The operator confirmed the existing secret and AppRole are operational.
Initial provisioning below is for future deployments. The logical secret
path is `passwords/chatfusion/signal-provision`. Its KV v2 path is
`passwords/data/chatfusion/signal-provision`. The record contains one
field `token`, a 64-character lowercase hex string with no whitespace.

For a future deployment, have a Vault administrator create or reuse the
shared exact-path policy and assign a host-specific AppRole.

```bash
policy=chatfusion-signal-provision-read
role=gemini-alzirr-signal-provision
vault policy write "$policy" - <<'HCL'
path "passwords/data/chatfusion/signal-provision" {
  capabilities = ["read"]
}
HCL
vault write "auth/approle/role/$role" \
  bind_secret_id=true token_policies="$policy" token_no_default_policy=true \
  token_ttl=300s token_max_ttl=600s secret_id_ttl=259200s secret_id_num_uses=0
```

Creating the initial secret or rotating its token is an authorized Vault
operation. For rotation, coordinate the client handoff through the
approved secret manager and write the new 32-byte random hexadecimal
token through stdin with tracing off.

```bash
set -o pipefail
od -An -v -tx1 -N32 /dev/urandom | tr -d ' \n' |
  vault kv put -mount=passwords chatfusion/signal-provision token=-
```

For initial AppRole delivery or an expired credential, retrieve its RoleID
and issue a SecretID through the approved Vault administration workflow.
Keep the SecretID accessor in the approved admin record. Use a private
file holding only `VAULT_ROLE_ID=...` and `VAULT_SECRET_ID=...` with
mode 0600. Stream it to the authorized host over SSH and install it
atomically. The example uses an established non-interactive sudo session.

```bash
set +x
umask 077
credential_dir=$(mktemp -d)
credential_file="$credential_dir/approle.env"
vault read -field=role_id "auth/approle/role/$role/role-id" > "$credential_dir/role-id"
vault write -f -format=json "auth/approle/role/$role/secret-id" > "$credential_dir/issued.json"
jq -er '.data.secret_id_accessor' "$credential_dir/issued.json" > "$credential_dir/accessor"
{
  printf 'VAULT_ROLE_ID=%s\n' "$(cat "$credential_dir/role-id")"
  jq -er '"VAULT_SECRET_ID=" + .data.secret_id' "$credential_dir/issued.json"
} > "$credential_file"

ssh -p 17788 "$admin@alzirr.gemini.serokell.team" 'sudo -n bash -c '"'"'
  set -eu
  umask 077
  dir=/root/vault-secrets.env.d
  install -d -o root -g root -m 0700 "$dir"
  tmp=$(mktemp "$dir/.signal-provision.XXXXXXXX")
  cleanup() { rm -f -- "$tmp"; }
  trap cleanup EXIT
  cat > "$tmp"
  mv -fT -- "$tmp" "$dir/gemini-alzirr-signal-provision"
'"'"'' <"$credential_file"
```

Verify owner and mode without displaying contents. Save the accessor
in the approved admin record and remove the temporary credential
directory. Confirm a successful
provider refresh with the new SecretID before revoking a previous valid
one via `vault write "auth/approle/role/$role/secret-id-accessor/destroy" secret_id_accessor="$accessor"`.
For API token rotation, record the published file inode and unit
InvocationIDs. Restart `vault-signal-provision-secrets.service`, check
successful publication and the new inode, then restart only
`signal-provision.service`. Verify old/new bearer rejection/acceptance
and stable Android, ADB and namespace InvocationIDs. On a refresh failure,
the prior file remains available. Resolve the cause before rotating the
API. Inspect `journalctl -u signal-provision-secrets.service` for the
sanitized failure stage. Check credential expiry, policy, endpoint and
schema without printing secret contents.

Before permanent operation, decide who owns SecretID renewal and
emergency revocation, how expiry is tracked and what lifetime production
requires. The current credential expires 72 hours after issuance and
allows unlimited uses during that window. On a future host move, create
a separate host AppRole with the same shared policy, verify it, and
revoke the retired host's SecretIDs and active scoped Vault tokens.
Remove the retired host's credential file under its retirement plan.
Keep the shared policy as long as another AppRole uses it.
