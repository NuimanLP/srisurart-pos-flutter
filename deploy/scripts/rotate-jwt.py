#!/usr/bin/env python3
"""Replace the RS256 key pair that signs logins (JWT_PRIVATE_KEY + JWT_PUBLIC_KEYS) in a host's .env.

    rotate-jwt.py <.env> <backup copy>          new pair, both halves at once; everything else stays as it is
    rotate-jwt.py --running <.env> <container>… do these api containers run the pair of the .env?

Never prints a key, only short fingerprints of public ones. Stops, with .env untouched, at anything it did
not expect. When and in what order: docs/rules/ci-cd-deploy.md "Rotating the login keys".
"""
import hashlib
import os
import re
import subprocess
import sys

VALUE = r"""=("[^"]*"|'[^']*'|[^\n]*)$"""  # "…" or '…' over several lines, or one bare line
IN_CONTAINER = r"""
const c = require('crypto'), pem = (n) => process.env[n].replace(/\\n/g, '\n').trim();
const pub = pem('JWT_PUBLIC_KEYS'), sig = c.sign('RSA-SHA256', Buffer.from('x'), pem('JWT_PRIVATE_KEY'));
const fits = c.verify('RSA-SHA256', Buffer.from('x'), pub, sig);
console.log(c.createHash('sha256').update(pub.replace(/\s/g, '')).digest('hex').slice(0, 16), fits);
"""


def stop(why):
    sys.exit(f"STOP: {why}. Nothing was changed.")


def openssl(*args, data=None):
    run = subprocess.run(["openssl", *args], input=data, capture_output=True)
    if run.returncode:
        stop("openssl failed")
    return run.stdout.decode().replace("\r\n", "\n").strip()


def find(text, name, label):
    found = list(re.finditer(rf"(?m)^{name}{VALUE}", text))
    if len(found) != 1:
        stop(f"{name} is there {len(found)} times")
    pem = plain(found[0][1])
    if pem.count(f"{label} KEY-----") != 2 or not pem.startswith("-----BEGIN"):
        stop(f"{name} is not exactly one PEM key: look by hand")
    return found[0]


def plain(value):
    return value.strip("\"'").replace("\\n", "\n").strip()


def fingerprint(pem):
    return hashlib.sha256(re.sub(r"\s", "", pem).encode()).hexdigest()[:16]


def put(match, pem):
    """The new key in the way the old one was written: same quotes, one line or several."""
    name, value = match[0].split("=", 1)
    quote = value[0] if value[:1] in ("'", '"') else ""
    if "\\n" in value:
        pem = pem.replace("\n", "\\n")
    elif not quote:
        stop(f"{name} spans several lines without quotes")
    return f"{name}={quote}{pem}{quote}"


def write_new(path, text):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", newline="") as f:
        f.write(text)
        f.flush()
        os.fsync(f.fileno())


def rotate(env, backup):
    with open(env, newline="") as f:
        old = f.read()
    private, public = find(old, "JWT_PRIVATE_KEY", "PRIVATE"), find(old, "JWT_PUBLIC_KEYS", "PUBLIC")
    new_private = openssl("genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048")
    new_public = openssl("pkey", "-pubout", data=new_private.encode())
    new = old
    for match, pem in sorted([(private, new_private), (public, new_public)], key=lambda x: -x[0].start()):
        new = new[: match.start()] + put(match, pem) + new[match.end() :]
    others = [re.sub(rf"(?m)^JWT_(PRIVATE_KEY|PUBLIC_KEYS){VALUE}", "", t) for t in (old, new)]
    if others[0] != others[1]:
        stop("another line would change")
    owner = os.stat(env)
    write_new(backup, old)
    write_new(env + ".rotate", new)
    if hasattr(os, "chown"):
        os.chown(env + ".rotate", owner.st_uid, owner.st_gid)
    os.replace(env + ".rotate", env)
    print(f"public key before {fingerprint(plain(public[1]))}, now {fingerprint(new_public)}")


def running(env, containers):
    with open(env, newline="") as f:
        want = fingerprint(plain(find(f.read(), "JWT_PUBLIC_KEYS", "PUBLIC")[1]))
    red = False
    for name in containers:
        run = subprocess.run(["docker", "exec", "-i", name, "node", "-"], input=IN_CONTAINER.encode(), capture_output=True)
        got = run.stdout.decode().split() if run.returncode == 0 else []
        ok = got == [want, "true"]
        red = red or not ok
        print(f"{name}: {'runs the pair of the .env' if ok else 'does NOT run the pair of the .env'}")
    sys.exit(1 if red else 0)


if __name__ == "__main__":
    args = sys.argv[1:]
    if len(args) >= 3 and args[0] == "--running":
        running(args[1], args[2:])
    elif len(args) == 2 and not args[0].startswith("-"):
        rotate(*args)
    else:
        sys.exit(__doc__)
