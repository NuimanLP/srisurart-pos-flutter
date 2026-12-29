#!/usr/bin/env bash
# rotate-jwt.py on made-up .env files. Needs python3 + openssl.
set -uo pipefail
SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/rotate-jwt.py"
PY=python3
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
fails=0
check() { if "${@:2}"; then echo "ok   - $1"; else echo "FAIL - $1"; fails=$((fails + 1)); fi; }
refuses() { # the file must stay as it was, and no key may be printed
  cp "$1" "$1.was"
  ! "$PY" "$SCRIPT" "$1" "$1.bak" > "$W/out" 2>&1 && grep -q '^STOP: ' "$W/out" && cmp -s "$1" "$1.was" && ! grep -q 'KEY-----' "$W/out" && [[ ! -e "$1.bak" ]]
}

openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 2> /dev/null | tr -d '\r' > "$W/old.key"
openssl pkey -in "$W/old.key" -pubout 2> /dev/null | tr -d '\r' > "$W/old.pub"
one_line() { awk '{ printf "%s%s", (NR > 1 ? "\\n" : ""), $0 }' "$1"; }

# Around the keys: values that a careless rewrite would spoil.
env_file() { # <file> <private value> <public value>
  printf '%s\n' '# shop' "POSTGRES_PASSWORD='a\$b=c'" "JWT_PRIVATE_KEY=$2" 'CORS_ORIGINS=https://a,https://b' "JWT_PUBLIC_KEYS=$3" '#JWT_PUBLIC_KEYS=old note' > "$1"
  printf 'LAST=no newline at the end' >> "$1"
}
env_file "$W/several" "\"$(cat "$W/old.key")\"" "\"$(cat "$W/old.pub")\""
env_file "$W/one" "\"$(one_line "$W/old.key")\"" "\"$(one_line "$W/old.pub")\""
env_file "$W/bare" "$(one_line "$W/old.key")" "$(one_line "$W/old.pub")"

value() { "$PY" -c "
import re, sys
v = re.search(r'(?m)^' + sys.argv[2] + r'=(\"[^\"]*\"|[^\n]*)\$', open(sys.argv[1], newline='').read())[1]
sys.stdout.write(v.strip('\"').replace('\\\\n', '\n') + '\n')" "$1" "$2"; }
new_pair_fits() {
  value "$1" JWT_PRIVATE_KEY > "$W/new.key"; value "$1" JWT_PUBLIC_KEYS > "$W/new.pub"
  grep -q 'BEGIN PUBLIC KEY' "$W/new.pub" && [[ "$(openssl pkey -in "$W/new.key" -pubout 2> /dev/null | tr -d '\r\n')" == "$(tr -d '\r\n' < "$W/new.pub")" ]] &&
    ! cmp -s "$W/new.pub" "$W/old.pub"
}
rest_unchanged() { # drop both keys in both files, compare what is left byte by byte
  "$PY" - "$1" "$2" <<'PY'
import re, sys
rest = [re.sub(r'(?m)^JWT_(PRIVATE_KEY|PUBLIC_KEYS)=("[^"]*"|[^\n]*)$', r'\1', open(f, newline='').read()) for f in sys.argv[1:]]
sys.exit(rest[0] != rest[1])
PY
}
for f in several one bare; do
  cp "$W/$f" "$W/$f.was"
  check "$f: rotates" "$PY" "$SCRIPT" "$W/$f" "$W/$f.bak"
  check "$f: the new halves fit each other and are not the old ones" new_pair_fits "$W/$f"
  check "$f: every other byte is the same" rest_unchanged "$W/$f.was" "$W/$f"
  check "$f: the backup is the old file" cmp -s "$W/$f.was" "$W/$f.bak"
  [[ "$(uname)" != Linux ]] || check "$f: only the owner can read both" test "$(stat -c %a "$W/$f" "$W/$f.bak" | sort -u)" = 600
done
"$PY" "$SCRIPT" "$W/one" "$W/again.bak" > "$W/out" 2>&1
check "it prints fingerprints and no key" bash -c "grep -Eq '^public key before [0-9a-f]{16}, now [0-9a-f]{16}\$' '$W/out' && ! grep -q 'KEY-----' '$W/out'"
no_overwrite() { cp "$W/one" "$W/one.x"; [[ -s "$W/again.bak" ]] && ! "$PY" "$SCRIPT" "$W/one" "$W/again.bak" > /dev/null 2>&1 && cmp -s "$W/one" "$W/one.x"; }
check "an older backup is not overwritten" no_overwrite

{ cat "$W/several.was"; printf '\nJWT_PRIVATE_KEY=x\n'; } > "$W/twice"
env_file "$W/two-publics" "\"$(cat "$W/old.key")\"" "\"$(cat "$W/old.pub")"$'\n'"$(cat "$W/old.pub")\""
env_file "$W/swapped" "\"$(cat "$W/old.pub")\"" "\"$(cat "$W/old.key")\""
grep -v '^JWT_PUBLIC_KEYS' "$W/one.was" > "$W/missing"
for f in twice two-publics swapped missing; do check "refuses, and leaves alone: $f" refuses "$W/$f"; done

if [[ "$fails" -eq 0 ]]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
