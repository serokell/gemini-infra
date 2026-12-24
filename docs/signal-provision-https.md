# Signal Provision public HTTPS on Alzirr

The API is available at `https://signal-provision.serokell.team` after the DNS
record and Alzirr configuration are deployed. Developers connect directly from
their workstations. Device operations use the existing shared Bearer token.

## DNS and TLS

In the public Route 53 zone `serokell.team`, Terraform manages this record.

| Name | Type | Target | TTL |
| --- | --- | --- | --- |
| `signal-provision.serokell.team.` | CNAME | `alzirr.gemini.serokell.team.` | 60 seconds |

The target has IPv4 and IPv6 records. Both addresses need to reach Alzirr on
TCP ports 80 and 443. The existing NixOS ACME integration issues and renews the
certificate using HTTP-01. The HTTP vhost serves the ACME challenge and returns
a 308 redirect for canonical paths. Use HTTPS directly when sending credentials
or a provisioning URI.

## Routes and limits

| Method | Path | Purpose |
| --- | --- | --- |
| GET | `/health` | Check API availability without authentication |
| GET | `/v1/devices` | List linked devices and available slots |
| POST | `/v1/devices` | Link a device and transfer history using a JSON body with a `uri` field |
| DELETE | `/v1/devices/{id}` | Unlink a managed device by its canonical lowercase v4 UUID |

Other API paths return 404. Unsupported methods on recognized paths return 405.
Use canonical paths without query strings. The backend remains on
`127.0.0.1:8085`. The vhost is the only new entry point.

- **Request body** 4 KiB, matching the pinned backend's 4,096-byte cap. Nginx
  buffers the body before forwarding it. Header and body read timeouts are
  15 seconds. The backend separately enforces a 16 KiB request metadata cap
  and a 5-second body deadline.
- **Request rate** 30 per minute per source IP, with 10 excess requests
  admitted immediately when burst capacity is available. The allowance
  covers health checks, listing and occasional mutations without queueing
  requests inside Nginx. Rate and concurrency limits return 429.
- **Concurrency** 10 in-flight requests per source IP and 24 across the vhost,
  below the backend's 32-active-request cap. HTTP/2 streams count individually.
  Workstations sharing an egress IP share its limits. Avoid tight polling and
  coordinate mutations since the backend serializes Android UI operations.
- **Upstream timeouts** 5 seconds to connect, 15 seconds between writes and
  240 seconds between reads. The read allowance covers 30 seconds for lock
  acquisition, the 180-second operation deadline (including history transfer),
  and backend request and cleanup time. The examples allow 255 seconds
  end to end.
- **Privacy** Nginx forwards Authorization to the backend and disables API
  caching and upstream retries. Responses carry `Cache-Control: no-store`.
  Access and error logs are suppressed for both vhosts. The backend retains
  its structured operation audit. Use operation stages and status codes for
  troubleshooting and keep request details out of shared logs.

## Developer Vault access

The administrator should confirm authorized developers can authenticate to
`https://vault.serokell.org:8200` using the existing developer login and have
the existing `chatfusion-signal-provision-read` policy. The policy needs read
access to KV v2 mount `passwords`, secret `chatfusion/signal-provision`
(API path `passwords/data/chatfusion/signal-provision`), field `token`.
Alzirr continues to use its existing Vault provider. Keep the shared token in
Vault and use the developer's Vault session to retrieve it.

Run these examples from an interactive Bash session on a trusted workstation
with Vault CLI, curl and Python 3 installed. Complete the approved Vault login
first. Keep terminal recording off. The helper retrieves the token into a
non-exported shell variable and passes the header to curl over stdin. Curl
configuration files, redirects and retries are disabled for the examples.

```bash
signal_url=https://signal-provision.serokell.team

signal_api() (
  set +x
  unset signal_token SSLKEYLOGFILE
  signal_token=$(VAULT_ADDR=https://vault.serokell.org:8200 vault kv get \
    -mount=passwords -field=token chatfusion/signal-provision) || exit 1
  test -n "$signal_token" || exit 1
  printf 'Authorization: Bearer %s\n' "$signal_token" |
    curl -q --proto '=https' --silent --show-error --fail-with-body \
      --retry 0 --max-time 255 --header @- "$@"
)

curl -q --silent --show-error --fail "$signal_url/health"
signal_api "$signal_url/v1/devices"
```

Link from a terminal. Paste the URI at the hidden prompt. The example creates a
private temporary JSON file and removes it when the subshell exits. Close the
terminal prompt before leaving the workstation and clear the clipboard after
pasting the URI.

```bash
(
  set +x
  umask 077
  link_json=$(mktemp) || exit 1
  trap 'rm -f -- "$link_json"' EXIT
  trap 'exit 1' HUP INT TERM
  python3 -c '
import getpass, json, warnings
warnings.simplefilter("error", getpass.GetPassWarning)
with open("/dev/tty", "r+") as tty:
    uri = getpass.getpass("Signal provisioning URI: ", stream=tty)
    if not uri:
        raise SystemExit("Empty provisioning URI")
    print(json.dumps({"uri": uri}))
' > "$link_json" || exit 1
  signal_api --request POST --header 'Content-Type: application/json' \
    --data-binary "@$link_json" "$signal_url/v1/devices"
)
```

To unlink, select the managed device from the current list and substitute its
ID for the example UUID.

```bash
device_id=3f2b8c1e-5d4a-4e6b-9c7d-0a1b2c3d4e5f
signal_api --request DELETE "$signal_url/v1/devices/$device_id"
```

### Recover from an uncertain operation

Treat `502 operation_uncertain`, a proxy timeout, or a connection loss during
POST or DELETE as a possible completed mutation. Avoid resubmission. Wait for
the operation to settle, then list devices and check the target client. A link
that completed before the rename may appear as an unmanaged device. If the
list and client cannot confirm the outcome, ask the operator to reconcile the
device state using the backend audit and approved admin access before deciding
whether to attempt a new operation with a fresh URI. For an unlink, confirm the
specific device is absent before considering any follow-up.

## Deploy and roll back

1. Record the currently deployed Alzirr system generation and the reviewed
   source revision. Check the existing Signal Provision and Alzirr services.
2. Use the existing Terraform workflow and review the plan. Apply only when
   the plan shows the intended CNAME and the change is approved. Verify it
   resolves to Alzirr over both address families. Leave port 80 reachable for
   HTTP-01 and confirm no CAA policy blocks the existing issuer.
3. From the approved checkout, enter `nix develop` and run
   `deploy --remote-build --ssh-user "$admin" .#alzirr.system` with the authorized
   SSH login. Confirm Nginx and ACME are healthy and the certificate covers the
   public hostname. Confirm the HTTP redirect, HTTPS health response, 401
   without a token and 200 for an authenticated listing. Check rejection of
   unsupported methods and routes. Verify the backend remains loopback-only
   and existing vhosts still work. With a reserved slot and an approved test
   client, perform a single link, verify history, and unlink that test device.
4. To roll back, restore the recorded Alzirr generation using the existing
   deploy-rs or NixOS rollback procedure, or redeploy the previous reviewed
   Alzirr revision. Revert the CNAME in Terraform with a reviewed plan. Allow
   DNS caches to expire. Recheck the existing vhosts and loopback API. Leave
   the AVD, Vault configuration and linked-device state in place.
