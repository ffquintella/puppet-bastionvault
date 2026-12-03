#!/bin/sh
# Behavioural tests for templates/rustion-master-bootstrap-wrapper.sh.epp.
# Same approach as bvault_wrapper_test.sh: the EPP is rendered with sed, sudo
# is a stub printing its arguments one per line, hostname is stubbed.
# Run: sh spec/wrapper/rustion_bootstrap_wrapper_test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
tpl="$here/../../templates/rustion-master-bootstrap-wrapper.sh.epp"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
TLS_NAME=${TLS_NAME:-}

# shellcheck disable=SC2016  # the EPP markers are literal text for sed
render() {
  sed -e '1,/^| -%>/d' \
      -e 's|<%= \$service_port %>|4200|g' \
      -e 's|<%= \$user %>|bastionvault|g' \
      -e 's|<%= \$in_container_script %>|/usr/local/bin/rustion-master-bootstrap.sh|g' \
      -e "s|<%= \\\$tls_server_name %>|$TLS_NAME|g" \
      -e "s|<%= \\\$tls_cert_path %>|$work/server.crt|g" \
      -e "s|/usr/bin/sudo|$work/sudo|g" "$tpl" > "$work/wrapper"
  chmod +x "$work/wrapper"
}
cat > "$work/sudo" <<'STUB'
#!/bin/sh
for a in "$@"; do printf '%s\n' "$a"; done
STUB
cat > "$work/hostname" <<'STUB'
#!/bin/sh
echo NODE.FQDN.TEST
STUB
chmod +x "$work/sudo" "$work/hostname"

pass=0; fail=0
t() { # t <name> <expected verify name>
  got=$(printf '%s\n' "$out" | sed -n 's/^VAULT_TLS_SERVER_NAME=//p')
  if [ "$got" = "$2" ] && printf '%s\n' "$out" | grep -qx 'VAULT_CACERT=/etc/bvault/tls/server.crt' \
     && ! printf '%s\n' "$out" | grep -q 'SKIP_VERIFY'; then
    pass=$((pass + 1)); printf 'ok   - %s\n' "$1"
  else
    fail=$((fail + 1)); printf 'FAIL - %s (got %s)\n' "$1" "$got"
  fi
}
run() { render; out=$(env -u VAULT_TLS_SERVER_NAME PATH="$work:$PATH" "$@" 2>&1); }
mkcert() { # mkcert <subjectAltName value>
  cat > "$work/cert.cnf" <<CNF
[req]
distinguished_name=dn
x509_extensions=v3
prompt=no
[dn]
CN=localhost
[v3]
subjectAltName=$1
CNF
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout "$work/server.key" \
    -out "$work/server.crt" -config "$work/cert.cnf" >/dev/null 2>&1
}

run "$work/wrapper"
t 'no readable cert: lowercase FQDN' node.fqdn.test

if command -v openssl >/dev/null 2>&1; then
  mkcert 'DNS:node.fqdn.test,DNS:localhost,IP:127.0.0.1'
  run "$work/wrapper"
  t 'FQDN is a SAN -> FQDN' node.fqdn.test

  mkcert 'DNS:localhost,DNS:SEGBO1FPR0004,IP:10.20.124.62'
  run "$work/wrapper"
  t 'no FQDN SAN but localhost -> localhost' localhost

  mkcert 'DNS:other.test'
  run "$work/wrapper"
  t 'neither FQDN nor localhost -> FQDN' node.fqdn.test

  mkcert 'DNS:localhost'
  TLS_NAME='puppet.test'
  run "$work/wrapper"
  t 'cli_tls_server_name beats the default' puppet.test
  render
  out=$(VAULT_TLS_SERVER_NAME=env.test PATH="$work:$PATH" "$work/wrapper" 2>&1)
  t 'VAULT_TLS_SERVER_NAME beats cli_tls_server_name' env.test
  TLS_NAME=''
else
  printf 'skip - certificate cases need openssl\n'
fi

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
