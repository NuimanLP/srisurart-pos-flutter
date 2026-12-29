#!/usr/bin/env bash
# Functional test of server/docker/nginx/nginx.conf's product-image and import locations
# (contract §2/§4) against the real nginx image: /img/ serves exactly
# /img/<tenant uuid>/<32 hex>_{t,p}.webp from the volume with the immutable headers, refuses
# everything else, and the import locations — only they — take a body past 10m.
# Needs docker, openssl, curl. Usage: deploy/scripts/test/nginx-img.test.sh
# NGINX_IMAGE overrides the image (keep it the docker-compose.yml one).
set -uo pipefail
# The Windows MSYS shell rewrites anything that looks like a path (`/CN=…`, container paths);
# host paths for `docker -v` go through `host_path` instead. No effect elsewhere.
export MSYS_NO_PATHCONV=1
host_path() { if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
IMAGE="${NGINX_IMAGE:-nginx:1.30.9-alpine@sha256:83cc137be6094da4a311e2882a048eb15d463ff06250f4c05dd611d27468bdce}"
WORK="$(mktemp -d "$ROOT/.tmp-nginx-img.XXXXXX")"
NAME="nginx-img-test-$$"
cleanup() {
  docker rm -f "$NAME" >/dev/null 2>&1
  rm -rf "$WORK"
}
trap cleanup EXIT

TENANT="0192f000-0000-7000-8000-000000000001"
KEY="aaaaaaaabbbbbbbbccccccccdddddddd"
mkdir -p "$WORK/certs" "$WORK/auth" "$WORK/images/$TENANT"
# Relative paths: a native openssl on Windows cannot open an MSYS-style /d/… path.
(cd "$WORK/certs" && openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=localhost" \
  -keyout server.key -out server.crt >/dev/null 2>&1) || { echo "FAIL - openssl"; exit 1; }
printf 'dummy:%s\n' "$(openssl passwd -apr1 dummy)" > "$WORK/auth/k6-remote-write.htpasswd"
printf 'thumb-bytes' > "$WORK/images/$TENANT/${KEY}_t.webp"
printf 'preview-bytes' > "$WORK/images/$TENANT/${KEY}_p.webp"
# A sale-photo file (10_SALE_PHOTO_EVIDENCE.md §5.3) of the exact /img/ shape, outside the
# product-images mount: /img/ must never reach it, even with it mounted elsewhere in the container.
SALE_KEY="eeeeeeeeffffffff0000000011111111"
mkdir -p "$WORK/sale-photos/$TENANT"
printf 'sale-photo-bytes' > "$WORK/sale-photos/$TENANT/${SALE_KEY}_t.webp"
# A stand-in web build for the gzip checks: each file is past gzip_min_length (1024).
mkdir -p "$WORK/html/canvaskit" "$WORK/html/assets/fonts"
filler() { head -c 4096 /dev/zero | tr '\0' 'a'; }
{ printf '<!doctype html><title>pos</title>'; filler; } > "$WORK/html/index.html"
filler > "$WORK/html/canvaskit/canvaskit.wasm"
filler > "$WORK/html/main.abc123.dart.js"
filler > "$WORK/html/flutter_bootstrap.js"
filler > "$WORK/html/sw.js"
filler > "$WORK/html/assets/fonts/MaterialIcons-Regular.otf"
filler > "$WORK/html/icon.png"
# A stand-in API: nginx.conf's own upstream addresses exist only on the compose network, so this
# copy points them at a server inside the same nginx. Every body is past gzip_min_length, so a
# location that compresses shows it. The weak ETag is what Express sends.
cat > "$WORK/api-stub.conf" <<EOF
server {
  listen 127.0.0.1:3000;
  default_type application/json;
  add_header ETag 'W/"list"' always;
  if (\$http_if_none_match = 'W/"list"') { return 304; }
  if (\$request_method = POST) { return 201 "$(filler | head -c 2000)"; }
  return 200 "$(filler | head -c 2000)";
}
EOF
sed -e 's/172\.30\.0\.1[123]:3000/127.0.0.1:3000/' \
  -e 's|^http {$|&\n  include /etc/nginx/api-stub.conf;|' \
  "$ROOT/server/docker/nginx/nginx.conf" > "$WORK/nginx.conf"
chmod -R a+rX "$WORK"

docker run -d --name "$NAME" -p 127.0.0.1::443 \
  -v "$(host_path "$WORK/nginx.conf"):/etc/nginx/nginx.conf:ro" \
  -v "$(host_path "$WORK/api-stub.conf"):/etc/nginx/api-stub.conf:ro" \
  -v "$(host_path "$WORK/certs"):/etc/nginx/certs:ro" \
  -v "$(host_path "$WORK/auth"):/etc/nginx/auth:ro" \
  -v "$(host_path "$WORK/images"):/srv/product-images:ro" \
  -v "$(host_path "$WORK/sale-photos"):/srv/sale-photos:ro" \
  -v "$(host_path "$WORK/html"):/usr/share/nginx/html:ro" \
  "$IMAGE" >/dev/null || { echo "FAIL - nginx container did not start"; exit 1; }

PORT=""
for _ in $(seq 1 50); do
  PORT="$(docker port "$NAME" 443/tcp 2>/dev/null | head -1 | sed 's/.*://')"
  [[ -n "$PORT" ]] && curl -sk -o /dev/null "https://127.0.0.1:$PORT/" && break
  sleep 0.2
done
if [[ -z "$PORT" ]]; then
  docker logs "$NAME"
  echo "FAIL - nginx never answered"
  exit 1
fi
BASE="https://127.0.0.1:$PORT"

fails=0
check() { # description, command...
  local d="$1"
  shift
  if "$@"; then echo "ok   - $d"; else echo "FAIL - $d"; fails=$((fails + 1)); fi
}
status() { curl -sk --path-as-is -o /dev/null -w '%{http_code}' "$@"; }
header() { curl -sk --path-as-is -D - -o /dev/null "$1" | tr -d '\r' | grep -i "^$2:" | head -1 | cut -d' ' -f2-; }

T="$BASE/img/$TENANT/${KEY}_t.webp"
check "thumbnail: 200" test "$(status "$T")" = 200
check "thumbnail: the file's bytes" test "$(curl -sk "$T")" = thumb-bytes
check "preview: 200 with its bytes" test "$(curl -sk "$BASE/img/$TENANT/${KEY}_p.webp")" = preview-bytes
check "Content-Type image/webp" test "$(header "$T" Content-Type)" = image/webp
check "Cache-Control immutable for a year" test "$(header "$T" Cache-Control)" = "public, max-age=31536000, immutable"
check "X-Content-Type-Options nosniff" test "$(header "$T" X-Content-Type-Options)" = nosniff
check "HEAD: 200" test "$(status -I "$T")" = 200
check "POST: refused (403)" test "$(status -X POST "$T")" = 403
check "PUT: refused (403)" test "$(status -X PUT --data x "$T")" = 403

MISSING="$BASE/img/$TENANT/ffffffffffffffffffffffffffffffff_t.webp"
check "missing file: 404" test "$(status "$MISSING")" = 404
check "missing file: no long-cache header" test -z "$(header "$MISSING" Cache-Control | grep immutable)"
SALE="$BASE/img/$TENANT/${SALE_KEY}_t.webp"
check "sale-photo file outside the product-images mount: 404" test "$(status "$SALE")" = 404
no_sale_bytes() { ! curl -sk --path-as-is "$1" | grep -q 'sale-photo-bytes'; }
check "sale-photo file: its bytes never served" no_sale_bytes "$SALE"
check "sale-photo file via traversal: not served" no_sale_bytes "$BASE/img/../srv/sale-photos/$TENANT/${SALE_KEY}_t.webp"
check "tenant directory: 404 (no listing)" test "$(status "$BASE/img/$TENANT/")" = 404
check "volume root: 404" test "$(status "$BASE/img/")" = 404
check "non-uuid tenant: 404" test "$(status "$BASE/img/not-a-tenant/${KEY}_t.webp")" = 404
check "upper-case key: 404" test "$(status "$BASE/img/$TENANT/${KEY^^}_t.webp")" = 404
check "unknown variant: 404" test "$(status "$BASE/img/$TENANT/${KEY}_x.webp")" = 404
check "other extension: 404" test "$(status "$BASE/img/$TENANT/${KEY}_t.png")" = 404
# nginx normalises `..` before matching, so a traversal can only land on another /img/ path of
# the same shape — or leave /img/ entirely, where no volume file is reachable.
no_passwd() { ! curl -sk --path-as-is "$1" | grep -q 'root:'; }
check "traversal out of the volume: no host file" no_passwd "$BASE/img/$TENANT/../../../../etc/passwd"
check "encoded traversal: not served" test "$(status "$BASE/img/$TENANT/%2e%2e/${KEY}_t.webp")" != 200

# Body limits: 11 MB is past the server-level 10m. Only the import locations let it through to
# the upstream; everywhere else nginx answers 413 itself.
head -c $((11 * 1024 * 1024)) /dev/zero > "$WORK/big.bin"
# Relative @file: a native curl on Windows cannot open an MSYS-style /d/… path.
post_big() { (cd "$WORK" && status -X POST -H 'Content-Type: application/zip' --data-binary @big.bin "$BASE$1"); }
check "11 MB to /api/v1/backup/import: not refused by nginx" test "$(post_big /api/v1/backup/import)" != 413
check "11 MB to /api/v1/products: 413" test "$(post_big /api/v1/products)" = 413
check "11 MB to /api/v1/backup/import/<job>: 413 (exact location only)" test "$(post_big /api/v1/backup/import/$TENANT)" = 413
# The platform import regex repeats the admin allowlist: a client from the docker bridge is refused.
check "platform import from a non-admin IP: 403" test "$(status -X POST "$BASE/api/v1/platform/tenants/$TENANT/import")" = 403

# gzip: the web build and the API's list reads. Every other API response and the health checks
# stay uncompressed (BREACH, see nginx.conf), and so do the already-compressed product images.
encoding() { curl -sk --path-as-is -H 'Accept-Encoding: gzip' -D - -o /dev/null "$1" | tr -d '\r' | grep -i '^Content-Encoding:' | cut -d' ' -f2-; }
check "web: canvaskit.wasm gzipped" test "$(encoding "$BASE/canvaskit/canvaskit.wasm")" = gzip
check "web: flutter_bootstrap.js gzipped" test "$(encoding "$BASE/flutter_bootstrap.js")" = gzip
check "web: index.html gzipped" test "$(encoding "$BASE/")" = gzip
check "web: SPA fallback route gzipped" test "$(encoding "$BASE/sales/today")" = gzip
check "web: main.<release>.dart.js gzipped" test "$(encoding "$BASE/main.abc123.dart.js")" = gzip
check "web: main.<release>.dart.js keeps its immutable cache header" \
  test "$(curl -sk -H 'Accept-Encoding: gzip' -D - -o /dev/null "$BASE/main.abc123.dart.js" | tr -d '\r' | grep -i '^Cache-Control:' | cut -d' ' -f2-)" = "public, max-age=31536000, immutable"
for path in / /sales/today /flutter_bootstrap.js /main.abc123.dart.js /sw.js; do
  check "web $path: nosniff, and no other site may frame it" test "$(header "$BASE$path" X-Content-Type-Options) $(header "$BASE$path" X-Frame-Options)" = "nosniff SAMEORIGIN"
done
check "api: nginx adds no second pair to the one the API sends" test -z "$(header "$BASE/api/v1/sales" X-Frame-Options)$(header "$BASE/api/v1/sales" X-Content-Type-Options)"
check "web: .otf font gzipped (no ttf/otf in mime.types)" test "$(encoding "$BASE/assets/fonts/MaterialIcons-Regular.otf")" = gzip
check "web: png not gzipped" test -z "$(encoding "$BASE/icon.png")"
check "web: Vary Accept-Encoding" test -n "$(curl -sk -H 'Accept-Encoding: gzip' -D - -o /dev/null "$BASE/canvaskit/canvaskit.wasm" | tr -d '\r' | grep -i '^Vary: Accept-Encoding')"
check "web: no gzip when the client does not ask" test -z "$(curl -sk -D - -o /dev/null "$BASE/canvaskit/canvaskit.wasm" | tr -d '\r' | grep -i '^Content-Encoding:')"
check "web: gzipped body decodes to the file" test "$(curl -sk --compressed "$BASE/canvaskit/canvaskit.wasm" | wc -c | tr -d ' ')" = 4096
for list in products customers mechanics suppliers sales returns quotes purchase-orders; do
  check "api list /$list: gzipped" test "$(encoding "$BASE/api/v1/$list?page=1&limit=200")" = gzip
done
check "api list: gzipped body decodes to the upstream's" test "$(curl -sk --compressed "$BASE/api/v1/sales" | wc -c | tr -d ' ')" = 2000
check "api list: no gzip when the client does not ask" test -z "$(header "$BASE/api/v1/sales" Content-Encoding)"
gzip_get() { curl -sk --path-as-is -H 'Accept-Encoding: gzip' "$@"; }
check "api list: the ETag survives gzip" test "$(gzip_get -D - -o /dev/null "$BASE/api/v1/sales" | tr -d '\r' | grep -i '^ETag:' | cut -d' ' -f2-)" = 'W/"list"'
check "api list: If-None-Match still answers 304" test "$(gzip_get -o /dev/null -w '%{http_code}' -H 'If-None-Match: W/"list"' "$BASE/api/v1/sales")" = 304
check "api: POST /sales reaches the API (201)" test "$(gzip_get -X POST --data '{}' -o /dev/null -w '%{http_code}' "$BASE/api/v1/sales")" = 201
for path in auth/token auth/me auth/refresh "products/$TENANT" "sales/$TENANT" "products/$TENANT/suppliers" products/ products-x bootstrap settings sync/push; do
  check "api /$path: answered, not gzipped" test "$(gzip_get -D - -o /dev/null -w '%{http_code}' "$BASE/api/v1/$path" | tr -d '\r' | grep -iE '^Content-Encoding:|^[0-9]{3}$')" = 200
done
check "platform from a non-admin IP: still 403" test "$(status "$BASE/api/v1/platform/tenants")" = 403
check "health: not gzipped" test -z "$(encoding "$BASE/health/ready")"
check "product image: not gzipped" test -z "$(encoding "$T")"
# The checks above only see the paths they ask for. The config itself must name exactly these
# locations as the only ones with gzip on, so a `gzip on;` in http{}/server{} or a new one fails.
gzip_scopes() { # the enclosing `location`/`server`/`http` line of every `gzip on;`
  awk '/^[[:space:]]*(location|server|http)[[:space:]].*\{/ { scope = $0 }
       /^[[:space:]]*gzip[[:space:]]+on;/ { gsub(/^[[:space:]]+|[[:space:]]*\{$/, "", scope); print scope }' \
    "$ROOT/server/docker/nginx/nginx.conf"
}
check "gzip on only in the list reads and the two web-build locations" test "$(gzip_scopes)" = \
  "$(printf '%s\n' 'location ~ "^/api/v1/(products|customers|mechanics|suppliers|sales|returns|quotes|purchase-orders)$"' 'location /' 'location ~ "^/main\.[0-9a-z]+\.dart\.js$"')"

if [ "$fails" -eq 0 ]; then echo "all passed"; else docker logs "$NAME" 2>&1 | tail -20; echo "$fails failed"; exit 1; fi
