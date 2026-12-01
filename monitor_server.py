"""NetControl local API: Windows metrics + real account/TOTP authentication.

For the classroom demo, this service binds only to 127.0.0.1. Accounts are
stored in SQLite; passwords use PBKDF2-HMAC-SHA256; TOTP follows RFC 6238
(SHA-1, 6 digits, 30-second step). This is a local educational implementation,
not a public production deployment.
"""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
import struct
import threading
import time
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import quote

import psutil

HOST = "127.0.0.1"
PORT = 8765
DB_PATH = Path(os.environ.get("NETCONTROL_DB_PATH", Path(__file__).with_name("netcontrol_auth.db")))
SAMPLE_INTERVAL_SECONDS = 1.0
PASSWORD_ITERATIONS = 310_000
CHALLENGE_TTL_SECONDS = 5 * 60
SESSION_TTL_SECONDS = 12 * 60 * 60
TOTP_PERIOD_SECONDS = 30
TOTP_ISSUER = "NetControl"

_lock = threading.Lock()
_metrics: dict[str, Any] = {
    "cpu_percent": 0.0,
    "ram_percent": 0.0,
    "ram_used_gb": 0.0,
    "ram_total_gb": 0.0,
    "net_recv_kbps": 0.0,
    "net_sent_kbps": 0.0,
    "timestamp": time.time(),
}


@contextmanager
def db_connection():
    connection = sqlite3.connect(DB_PATH, timeout=15)
    connection.row_factory = sqlite3.Row
    try:
        yield connection
        connection.commit()
    except Exception:
        connection.rollback()
        raise
    finally:
        connection.close()


def initialize_database() -> None:
    with db_connection() as db:
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("""CREATE TABLE IF NOT EXISTS users (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            email TEXT NOT NULL UNIQUE COLLATE NOCASE,
            password_salt TEXT NOT NULL,
            password_hash TEXT NOT NULL,
            totp_secret TEXT NOT NULL,
            totp_enabled INTEGER NOT NULL DEFAULT 0,
            last_totp_counter INTEGER NOT NULL DEFAULT -1,
            created_at REAL NOT NULL
        )""")
        db.execute("""CREATE TABLE IF NOT EXISTS challenges (
            token_hash TEXT PRIMARY KEY,
            user_id INTEGER NOT NULL,
            purpose TEXT NOT NULL,
            expires_at REAL NOT NULL,
            attempts INTEGER NOT NULL DEFAULT 0,
            FOREIGN KEY(user_id) REFERENCES users(id) ON DELETE CASCADE
        )""")
        db.execute("""CREATE TABLE IF NOT EXISTS sessions (
            token_hash TEXT PRIMARY KEY,
            user_id INTEGER NOT NULL,
            expires_at REAL NOT NULL,
            created_at REAL NOT NULL,
            FOREIGN KEY(user_id) REFERENCES users(id) ON DELETE CASCADE
        )""")
        db.execute("DELETE FROM challenges WHERE expires_at < ?", (time.time(),))
        db.execute("DELETE FROM sessions WHERE expires_at < ?", (time.time(),))


def _json_error(message: str) -> dict[str, str]:
    return {"error": message}


def _hash_password(password: str, salt: bytes) -> str:
    digest = hashlib.pbkdf2_hmac(
        "sha256", password.encode("utf-8"), salt, PASSWORD_ITERATIONS
    )
    return digest.hex()


def _new_totp_secret() -> str:
    return base64.b32encode(secrets.token_bytes(20)).decode("ascii").rstrip("=")


def _totp_code(secret: str, counter: int) -> str:
    padding = "=" * ((8 - len(secret) % 8) % 8)
    key = base64.b32decode(secret + padding, casefold=True)
    digest = hmac.new(key, struct.pack(">Q", counter), hashlib.sha1).digest()
    offset = digest[-1] & 0x0F
    binary = struct.unpack(">I", digest[offset:offset + 4])[0] & 0x7FFFFFFF
    return f"{binary % 1_000_000:06d}"


def _matching_totp_counter(secret: str, code: str) -> int | None:
    if not re.fullmatch(r"\d{6}", code):
        return None
    current = int(time.time() // TOTP_PERIOD_SECONDS)
    # Permit one 30-second interval of clock drift in either direction.
    for counter in (current - 1, current, current + 1):
        if counter >= 0 and hmac.compare_digest(_totp_code(secret, counter), code):
            return counter
    return None


def _otpauth_uri(email: str, secret: str) -> str:
    label = quote(f"{TOTP_ISSUER}:{email}", safe="")
    issuer = quote(TOTP_ISSUER, safe="")
    return (
        f"otpauth://totp/{label}?secret={secret}&issuer={issuer}"
        f"&algorithm=SHA1&digits=6&period={TOTP_PERIOD_SECONDS}"
    )


def _token_hash(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def _create_challenge(db: sqlite3.Connection, user_id: int, purpose: str) -> str:
    token = secrets.token_urlsafe(32)
    db.execute(
        "INSERT INTO challenges(token_hash,user_id,purpose,expires_at,attempts) VALUES(?,?,?,?,0)",
        (_token_hash(token), user_id, purpose, time.time() + CHALLENGE_TTL_SECONDS),
    )
    return token


def _issue_session(db: sqlite3.Connection, user_id: int) -> str:
    token = secrets.token_urlsafe(48)
    db.execute(
        "INSERT INTO sessions(token_hash,user_id,expires_at,created_at) VALUES(?,?,?,?)",
        (_token_hash(token), user_id, time.time() + SESSION_TTL_SECONDS, time.time()),
    )
    return token


def _get_challenge(db: sqlite3.Connection, token: str, purpose: str):
    row = db.execute(
        "SELECT * FROM challenges WHERE token_hash=? AND purpose=?",
        (_token_hash(token), purpose),
    ).fetchone()
    if row is None or row["expires_at"] < time.time() or row["attempts"] >= 5:
        if row is not None:
            db.execute("DELETE FROM challenges WHERE token_hash=?", (_token_hash(token),))
        return None
    return row


def _record_bad_code(db: sqlite3.Connection, token: str) -> None:
    db.execute(
        "UPDATE challenges SET attempts=attempts+1 WHERE token_hash=?",
        (_token_hash(token),),
    )


def _sample_forever() -> None:
    psutil.cpu_percent(interval=None)
    previous_net = psutil.net_io_counters()
    previous_time = time.perf_counter()
    while True:
        time.sleep(SAMPLE_INTERVAL_SECONDS)
        cpu = float(psutil.cpu_percent(interval=None))
        memory = psutil.virtual_memory()
        current_net = psutil.net_io_counters()
        current_time = time.perf_counter()
        elapsed = max(current_time - previous_time, 0.001)
        recv = max(0.0, (current_net.bytes_recv - previous_net.bytes_recv) / 1024.0 / elapsed)
        sent = max(0.0, (current_net.bytes_sent - previous_net.bytes_sent) / 1024.0 / elapsed)
        gib = 1024.0 ** 3
        with _lock:
            _metrics.update({
                "cpu_percent": round(cpu, 1),
                "ram_percent": round(float(memory.percent), 1),
                "ram_used_gb": round(memory.used / gib, 2),
                "ram_total_gb": round(memory.total / gib, 2),
                "net_recv_kbps": round(recv, 1),
                "net_sent_kbps": round(sent, 1),
                "timestamp": time.time(),
            })
        previous_net = current_net
        previous_time = current_time


class NetControlHandler(BaseHTTPRequestHandler):
    server_version = "NetControlLocalAPI/2.0"

    def _cors(self) -> None:
        origin = self.headers.get("Origin", "")
        # Flutter Web local origins only; this server is intentionally loopback-only.
        if re.fullmatch(r"http://(localhost|127\.0\.0\.1)(:\d+)?", origin):
            self.send_header("Access-Control-Allow-Origin", origin)
            self.send_header("Vary", "Origin")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, Authorization")

    def _send_json(self, status: int, payload: dict[str, Any]) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self._cors()
        self.end_headers()
        self.wfile.write(body)

    def _session_user(self) -> int | None:
        header = self.headers.get("Authorization", "")
        if not header.startswith("Bearer "):
            return None
        token = header[7:].strip()
        if not token:
            return None
        with db_connection() as db:
            row = db.execute(
                "SELECT user_id FROM sessions WHERE token_hash=? AND expires_at>?",
                (_token_hash(token), time.time()),
            ).fetchone()
            return int(row["user_id"]) if row else None

    def _read_json(self) -> dict[str, Any]:
        length = int(self.headers.get("Content-Length", "0"))
        if length <= 0 or length > 16_384:
            raise ValueError("Invalid request body.")
        raw = self.rfile.read(length)
        payload = json.loads(raw.decode("utf-8"))
        if not isinstance(payload, dict):
            raise ValueError("JSON body must be an object.")
        return payload

    def do_OPTIONS(self) -> None:  # noqa: N802
        self.send_response(204)
        self._cors()
        self.send_header("Access-Control-Max-Age", "600")
        self.end_headers()

    def do_GET(self) -> None:  # noqa: N802
        if self.path == "/health":
            self._send_json(200, {"status": "ok", "service": "netcontrol-local-api"})
            return
        if self.path == "/api/metrics":
            if self._session_user() is None:
                self._send_json(401, _json_error("Authentication required."))
                return
            with _lock:
                payload = dict(_metrics)
            self._send_json(200, payload)
            return
        self._send_json(404, _json_error("Not found."))

    def do_POST(self) -> None:  # noqa: N802
        try:
            body = self._read_json()
        except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
            self._send_json(400, _json_error("Invalid JSON request."))
            return

        if self.path == "/api/auth/register":
            self._register(body)
        elif self.path == "/api/auth/login":
            self._login(body)
        elif self.path == "/api/auth/2fa/enable":
            self._enable_2fa(body)
        elif self.path == "/api/auth/2fa/verify":
            self._verify_2fa(body)
        elif self.path == "/api/auth/logout":
            self._logout()
        else:
            self._send_json(404, _json_error("Unknown endpoint."))

    def _register(self, body: dict[str, Any]) -> None:
        email = str(body.get("email", "")).strip().lower()
        password = body.get("password", "")
        if not re.fullmatch(r"[^\s@]+@[^\s@]+\.[^\s@]+", email):
            self._send_json(400, _json_error("Entrez une adresse e-mail valide."))
            return
        if not isinstance(password, str) or len(password) < 10:
            self._send_json(400, _json_error("Le mot de passe doit contenir au moins 10 caractères."))
            return
        salt = secrets.token_bytes(16)
        password_hash = _hash_password(password, salt)
        secret = _new_totp_secret()
        try:
            with db_connection() as db:
                cursor = db.execute(
                    "INSERT INTO users(email,password_salt,password_hash,totp_secret,created_at) VALUES(?,?,?,?,?)",
                    (email, base64.b64encode(salt).decode("ascii"), password_hash, secret, time.time()),
                )
                user_id = int(cursor.lastrowid)
                setup_token = _create_challenge(db, user_id, "setup")
        except sqlite3.IntegrityError:
            self._send_json(409, _json_error("Un compte existe déjà avec cette adresse e-mail."))
            return
        self._send_json(201, {
            "next_step": "setup_2fa",
            "setup_token": setup_token,
            "email": email,
            "totp_secret": secret,
            "otpauth_uri": _otpauth_uri(email, secret),
        })

    def _login(self, body: dict[str, Any]) -> None:
        email = str(body.get("email", "")).strip().lower()
        password = body.get("password", "")
        if not isinstance(password, str):
            self._send_json(400, _json_error("Email ou mot de passe incorrect."))
            return
        with db_connection() as db:
            user = db.execute("SELECT * FROM users WHERE email=?", (email,)).fetchone()
            if user is None:
                # Do one PBKDF2 operation to reduce account-enumeration timing differences.
                _hash_password(password, b"NetControlDummySalt")
                self._send_json(401, _json_error("Email ou mot de passe incorrect."))
                return
            salt = base64.b64decode(user["password_salt"])
            candidate = _hash_password(password, salt)
            if not hmac.compare_digest(candidate, user["password_hash"]):
                self._send_json(401, _json_error("Email ou mot de passe incorrect."))
                return
            if int(user["totp_enabled"]) == 1:
                challenge = _create_challenge(db, int(user["id"]), "login")
                self._send_json(200, {
                    "next_step": "verify_2fa",
                    "challenge_token": challenge,
                    "email": email,
                })
                return
            setup_token = _create_challenge(db, int(user["id"]), "setup")
            self._send_json(200, {
                "next_step": "setup_2fa",
                "setup_token": setup_token,
                "email": email,
                "totp_secret": user["totp_secret"],
                "otpauth_uri": _otpauth_uri(email, user["totp_secret"]),
            })

    def _enable_2fa(self, body: dict[str, Any]) -> None:
        token = str(body.get("setup_token", ""))
        code = str(body.get("code", "")).strip()
        with db_connection() as db:
            challenge = _get_challenge(db, token, "setup")
            if challenge is None:
                self._send_json(401, _json_error("La configuration a expiré. Recommencez."))
                return
            user = db.execute("SELECT * FROM users WHERE id=?", (challenge["user_id"],)).fetchone()
            counter = _matching_totp_counter(user["totp_secret"], code)
            if counter is None or counter <= int(user["last_totp_counter"]):
                _record_bad_code(db, token)
                self._send_json(401, _json_error("Code invalide. Vérifiez l'application Authenticator et réessayez."))
                return
            db.execute(
                "UPDATE users SET totp_enabled=1,last_totp_counter=? WHERE id=?",
                (counter, user["id"]),
            )
            db.execute("DELETE FROM challenges WHERE user_id=?", (user["id"],))
            access_token = _issue_session(db, int(user["id"]))
            self._send_json(200, {"access_token": access_token, "email": user["email"]})

    def _verify_2fa(self, body: dict[str, Any]) -> None:
        token = str(body.get("challenge_token", ""))
        code = str(body.get("code", "")).strip()
        with db_connection() as db:
            challenge = _get_challenge(db, token, "login")
            if challenge is None:
                self._send_json(401, _json_error("La demande a expiré. Reconnectez-vous."))
                return
            user = db.execute("SELECT * FROM users WHERE id=?", (challenge["user_id"],)).fetchone()
            counter = _matching_totp_counter(user["totp_secret"], code)
            if counter is None or counter <= int(user["last_totp_counter"]):
                _record_bad_code(db, token)
                self._send_json(401, _json_error("Code incorrect, expiré ou déjà utilisé."))
                return
            db.execute("UPDATE users SET last_totp_counter=? WHERE id=?", (counter, user["id"]))
            db.execute("DELETE FROM challenges WHERE token_hash=?", (_token_hash(token),))
            access_token = _issue_session(db, int(user["id"]))
            self._send_json(200, {"access_token": access_token, "email": user["email"]})

    def _logout(self) -> None:
        header = self.headers.get("Authorization", "")
        if not header.startswith("Bearer "):
            self._send_json(401, _json_error("Session introuvable."))
            return
        token = header[7:].strip()
        with db_connection() as db:
            db.execute("DELETE FROM sessions WHERE token_hash=?", (_token_hash(token),))
        self._send_json(200, {"ok": True})

    def log_message(self, format_string: str, *args: Any) -> None:
        print(f"[{self.log_date_time_string()}] {self.address_string()} {format_string % args}")


def main() -> None:
    initialize_database()
    sampler = threading.Thread(target=_sample_forever, daemon=True)
    sampler.start()
    server = ThreadingHTTPServer((HOST, PORT), NetControlHandler)
    print("=" * 64)
    print(" NetControl API + Windows Monitoring is running")
    print(f" API:       http://{HOST}:{PORT}")
    print(f" Metrics:   http://{HOST}:{PORT}/api/metrics")
    print(f" Health:    http://{HOST}:{PORT}/health")
    print(f" Database:  {DB_PATH}")
    print(" TOTP:      6 digits, refreshed every 30 seconds")
    print(" Keep this terminal open. Press Ctrl+C to stop.")
    print("=" * 64)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopping NetControl API...")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
