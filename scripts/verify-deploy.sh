#!/usr/bin/env bash
# scripts/verify-deploy.sh — WEB-024 live gate: run the nginx example for real.
#
# Needs: nginx, openssl, curl, python3. Runs everything under a temp prefix on
# high ports, so it never touches a system nginx or port 80/443.
#
# What it proves: syntax loads, :80 redirects, TLS terminates, X-Forwarded-Proto
# reaches the upstream as https, TLS 1.2 is accepted and TLS 1.1 is refused, and
# client_max_body_size actually answers 413 before the upstream sees the body.
#
# Only four deployment-specific fields are rewritten (listen ports, certificate
# paths, server_name, proxy_pass port). Directives, headers, timeouts and TLS
# policy come verbatim from examples/deploy/nginx/tllweb.conf.
set -u

repo="$(cd "$(dirname "$0")/.." && pwd)"
src="$repo/examples/deploy/nginx/tllweb.conf"
prefix="$(mktemp -d)"
http_port="${HTTP_PORT:-28080}"
https_port="${HTTPS_PORT:-28443}"
up_port="${UP_PORT:-28081}"
fail=0
pass=0

ok()   { pass=$((pass + 1)); echo "  PASS: $1"; }
bad()  { fail=$((fail + 1)); echo "  FAIL: $1"; }
note() { echo "  note: $1"; }

cleanup() {
    [ -f "$prefix/nginx.pid" ] && nginx -c "$prefix/nginx.conf" -p "$prefix" -s quit 2>/dev/null
    [ -n "${up_pid:-}" ] && kill "$up_pid" 2>/dev/null
    rm -rf "$prefix"
}
trap cleanup EXIT

if [ ! -f "$src" ]; then echo "missing $src"; exit 1; fi

for tool in nginx openssl curl python3; do
    command -v "$tool" >/dev/null 2>&1 || { echo "SKIP: $tool not available"; exit 0; }
done

mkdir -p "$prefix/conf" "$prefix/logs" "$prefix/up"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=localhost" \
    -keyout "$prefix/key.pem" -out "$prefix/cert.pem" >/dev/null 2>&1 || { echo "FAIL: could not create a test certificate"; exit 1; }

# --- rewrite only the deployment-specific fields -----------------------------
sed -e "s#listen 80;#listen $http_port;#" \
    -e "s#listen \[::\]:80;#listen [::]:$http_port;#" \
    -e "s#listen 443 ssl;#listen $https_port ssl;#" \
    -e "s#listen \[::\]:443 ssl;#listen [::]:$https_port ssl;#" \
    -e "s#/etc/letsencrypt/live/example.com/fullchain.pem#$prefix/cert.pem#" \
    -e "s#/etc/letsencrypt/live/example.com/privkey.pem#$prefix/key.pem#" \
    -e "s#server_name example.com;#server_name localhost;#" \
    -e "s#proxy_pass http://127.0.0.1:8080;#proxy_pass http://127.0.0.1:$up_port;#" \
    "$src" > "$prefix/conf/tllweb.conf"

# Comment lines may name example.com on purpose (the header tells the operator
# what to replace); only directives count as a leftover.
if grep -v '^[[:space:]]*#' "$prefix/conf/tllweb.conf" | grep -q 'example\.com'; then
    bad "the rewrite left an example.com reference behind"
fi
if ! grep -q "listen $https_port ssl;" "$prefix/conf/tllweb.conf"; then
    bad "the rewritten config has no TLS listener"
fi

cat > "$prefix/nginx.conf" <<EOF
worker_processes 1;
error_log $prefix/logs/error.log warn;
pid $prefix/nginx.pid;
events { worker_connections 64; }
http {
    access_log $prefix/logs/access.log;
    client_body_temp_path $prefix/client_body;
    proxy_temp_path $prefix/proxy;
    include $prefix/conf/tllweb.conf;
}
EOF

# --- 1. syntax ---------------------------------------------------------------
if nginx -t -c "$prefix/nginx.conf" -p "$prefix" >"$prefix/logs/t.log" 2>&1; then
    ok "nginx -t accepts the example config (spec 4, row 1)"
else
    bad "nginx -t rejected the example config: $(tail -3 "$prefix/logs/t.log" | tr '\n' ' ')"
    echo "TESTS: $pass passed, $fail failed"; exit 1
fi

# --- upstream that echoes what the proxy forwarded ---------------------------
cat > "$prefix/up/server.py" <<EOF
import http.server, json
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps({"path": self.path, "host": self.headers.get("Host"),
                           "xfp": self.headers.get("X-Forwarded-Proto"),
                           "xff": self.headers.get("X-Forwarded-For"),
                           "xrh": self.headers.get("X-Forwarded-Host")}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers()
        self.wfile.write(body)
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        self.rfile.read(n)
        body = json.dumps({"got": n}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers()
        self.wfile.write(body)
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", $up_port), H).serve_forever()
EOF
python3 "$prefix/up/server.py" >"$prefix/logs/up.log" 2>&1 &
up_pid=$!
sleep 1

if ! nginx -c "$prefix/nginx.conf" -p "$prefix" 2>"$prefix/logs/boot.log"; then
    bad "nginx refused to start: $(tail -3 "$prefix/logs/boot.log" | tr '\n' ' ')"
    echo "TESTS: $pass passed, $fail failed"; exit 1
fi
sleep 1

# --- 2. plaintext entry redirects -------------------------------------------
code=$(curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:$http_port/health" 2>/dev/null)
loc=$(curl -sS -o /dev/null -D- "http://127.0.0.1:$http_port/health" 2>/dev/null | tr -d '\r' | awk 'tolower($1)=="location:"{print $2}')
if [ "$code" = "301" ] && printf '%s' "$loc" | grep -q '^https://'; then
    ok "port $http_port answers 301 to https (spec 4, row 2)"
else
    bad "plaintext entry expected 301 to https, got $code location='$loc'"
fi

# --- 3. TLS terminates and forwards the right proto header -------------------
body=$(curl -k -sS "https://127.0.0.1:$https_port/health" 2>/dev/null)
if printf '%s' "$body" | grep -q '"xfp": "https"'; then
    ok "https request reaches the upstream with X-Forwarded-Proto=https (spec 3, row 3)"
else
    bad "upstream did not see X-Forwarded-Proto=https: $body"
fi
if printf '%s' "$body" | grep -q '"xff": "127.0.0.1"'; then
    ok "X-Forwarded-For carries the client address (spec 3, row 4)"
else
    bad "upstream did not see X-Forwarded-For: $body"
fi
if printf '%s' "$body" | grep -q '"path": "/health"'; then
    ok "path is forwarded unchanged (spec 3)"
else
    bad "path was rewritten on the way: $body"
fi

# --- 4. TLS versions ---------------------------------------------------------
p12=$(openssl s_client -connect "127.0.0.1:$https_port" -tls1_2 -servername localhost </dev/null 2>/dev/null | grep -i 'Protocol *:' | head -1)
if printf '%s' "$p12" | grep -q 'TLSv1.2'; then
    ok "TLS 1.2 handshake succeeds (spec 3, row 2)"
else
    bad "TLS 1.2 handshake did not report TLSv1.2: $p12"
fi
p11=$(openssl s_client -connect "127.0.0.1:$https_port" -tls1_1 -cipher 'DEFAULT@SECLEVEL=0' -servername localhost </dev/null 2>&1)
if printf '%s' "$p11" | grep -qi 'alert protocol version'; then
    ok "TLS 1.1 handshake is refused with a protocol-version alert (spec 3, row 2)"
else
    bad "TLS 1.1 was not cleanly refused: $(printf '%s' "$p11" | head -2 | tr '\n' ' ')"
fi

# --- 5. body limit is the proxy's, and it is the documented one --------------
dd if=/dev/zero of="$prefix/big.bin" bs=1024 count=2048 >/dev/null 2>&1
dd if=/dev/zero of="$prefix/ok.bin" bs=512 count=1 >/dev/null 2>&1
big=$(curl -k -sS -o /dev/null -w '%{http_code}' --data-binary @"$prefix/big.bin" \
    -H 'Content-Type: application/octet-stream' "https://127.0.0.1:$https_port/health" 2>/dev/null)
if [ "$big" = "413" ]; then
    ok "a 2 MiB POST is refused by the proxy with 413 (spec 3, row 5)"
else
    bad "a 2 MiB POST should be 413 from client_max_body_size, got $big"
fi
small=$(curl -k -sS -o /dev/null -w '%{http_code}' --data-binary @"$prefix/ok.bin" \
    -H 'Content-Type: application/octet-stream' "https://127.0.0.1:$https_port/health" 2>/dev/null)
if [ "$small" = "200" ]; then
    ok "a 512 B POST reaches the upstream (spec 4, row 7)"
else
    bad "a 512 B POST should reach the upstream, got $small"
fi

echo "ASSERT $pass pass"
if [ "$fail" -gt 0 ]; then
    echo "TESTS: $pass passed, $fail failed"
    echo "DEPLOY PROXY GATE FAILED"
    exit 1
fi
echo "TESTS: $pass/$((pass + fail)) passed"
echo "DEPLOY PROXY GATE PASSED"
