#!/usr/bin/env bash
set +x
set -euo pipefail
umask 077

vaultPath=$1
tokenFile=$2
retries=$3
validator=$4
tokenDir=${tokenFile%/*}

fail() {
  printf 'Signal Provision Vault provider: %s\n' "$1" >&2
  exit 1
}

[[ -n "${VAULT_ROLE_ID:-}" && -n "${VAULT_SECRET_ID:-}" ]] ||
  fail 'AppRole credentials are missing'

# Send both AppRole fields on stdin. Keep CLI and parser diagnostics
# private because they may include response or request contents.
unset VAULT_TOKEN
for ((attempt = 0; ; attempt++)); do
  if authToken=$(
    jq -n '{role_id: env.VAULT_ROLE_ID, secret_id: env.VAULT_SECRET_ID}' 2>/dev/null |
      vault write -format=json auth/approle/login - 2>/dev/null |
      jq -ers 'select(length == 1) | .[0].auth.client_token |
               strings | select(test("\\A[!-~]+\\z"))' 2>/dev/null
  ); then
    break
  fi
  ((attempt < retries)) || fail 'AppRole login failed after all attempts'
  sleep 5
done
unset VAULT_ROLE_ID VAULT_SECRET_ID

# Read the exact KV v2 endpoint directly with the issued Vault token.
# Only the validated token leaves the pipeline.
if token=$(
  if VAULT_TOKEN="$authToken" vault read -format=json \
    "$vaultPath" 2>/dev/null |
    python3 "$validator" 2>/dev/null
  then
    exit 0
  else
    statuses=("${PIPESTATUS[@]}")
    if ((statuses[0] != 0)); then
      exit 2
    fi
    exit 1
  fi
); then
  unset authToken
elif [[ $? -eq 2 ]]; then
  fail 'KV read failed'
else
  fail 'KV response must contain exactly one 64-character lowercase hex token'
fi

temp=
cleanup() {
  if [[ -n "$temp" ]]; then
    rm -f -- "$temp"
  fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

[[ ! -L "$tokenDir" ]] || fail 'Token directory is a symbolic link'
install -d -o root -g root -m 0700 "$tokenDir" ||
  fail 'Could not prepare the token directory'
temp=$(mktemp "$tokenDir/.token.XXXXXXXX") ||
  fail 'Could not create the temporary token file'
printf '%s\n' "$token" > "$temp" || fail 'Could not write the temporary token file'
unset token
chown root:root "$temp" || fail 'Could not set token ownership'
chmod 0400 "$temp" || fail 'Could not set token permissions'
mv -fT -- "$temp" "$tokenFile" || fail 'Could not publish the token'
temp=
