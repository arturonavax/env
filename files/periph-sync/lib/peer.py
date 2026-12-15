"""HMAC-SHA256 authenticated peer sync and dual-mode coordination."""

from __future__ import annotations

import hashlib
import hmac
import json
import logging
import socket
import threading
import time
import uuid
from collections import OrderedDict, deque
from typing import Callable, Optional

from .config import HostConfig, PeerConfig, is_secret_strong
from .drivers import MultiTargetController

LOG = logging.getLogger("periph-sync.peer")
MAX_DATAGRAM_BYTES = 1024
RATE_LIMIT_MAX_PKTS = 15
RATE_LIMIT_WINDOW_S = 1.0
LOOPBACK_HOSTS = {"127.0.0.1", "localhost", "::1"}


def _canonical_payload(msg: dict) -> bytes:
    filtered = {k: v for k, v in msg.items() if k != "sig"}
    return json.dumps(filtered, sort_keys=True, separators=(",", ":")).encode("utf-8")


def sign_event(msg: dict, secret: str) -> dict:
    """Attach HMAC-SHA256 signature to an event dict."""
    signed = dict(msg)
    signed["sig"] = hmac.new(
        secret.encode("utf-8"),
        _canonical_payload(signed),
        hashlib.sha256,
    ).hexdigest()
    return signed


def verify_event(
    raw_bytes: bytes,
    secret: str,
    replay_window_sec: int = 30,
    now_ts: Optional[float] = None,
) -> Optional[dict]:
    """Verify JSON, HMAC-SHA256 signature, and replay timestamp window."""
    try:
        msg = json.loads(raw_bytes.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return None
    if not isinstance(msg, dict) or "sig" not in msg or "ts" not in msg:
        return None

    expected = hmac.new(
        secret.encode("utf-8"),
        _canonical_payload(msg),
        hashlib.sha256,
    ).hexdigest()
    if not hmac.compare_digest(str(msg["sig"]), expected):
        return None

    now = time.time() if now_ts is None else now_ts
    try:
        ts = float(msg["ts"])
    except (TypeError, ValueError):
        return None
    if abs(now - ts) > replay_window_sec:
        return None
    return msg


class PeerTransport:
    """Lightweight UDP transport with IP allowlist, rate limit, and fail-closed HMAC."""

    def __init__(
        self,
        host_cfg: HostConfig,
        peers: list[PeerConfig],
        on_connect_push: Callable[[dict], None],
    ) -> None:
        self.host_cfg = host_cfg
        self.peers = peers
        self.on_connect_push = on_connect_push
        self._sock: Optional[socket.socket] = None
        self._send_lock = threading.Lock()
        self._stop = threading.Event()
        self._thread: Optional[threading.Thread] = None
        self._allowed_ips: set[str] = {p.address for p in peers if p.address} | {
            ip for ip in host_cfg.allowed_ips if ip
        }
        self._rate_buckets: dict[str, deque[float]] = {}

        uses_network = (host_cfg.listen_host not in LOOPBACK_HOSTS) or any(
            p.address not in LOOPBACK_HOSTS for p in peers
        )
        if uses_network and not is_secret_strong(host_cfg.shared_secret):
            self._network_enabled = False
            LOG.error(
                "Refusing non-loopback peer sync: shared_secret is weak or placeholder. "
                "Generate one with 'openssl rand -hex 32' in config.toml."
            )
        else:
            self._network_enabled = True

    def _is_ip_allowed(self, ip: str) -> bool:
        return ip in self._allowed_ips

    def _check_rate_limit(self, ip: str) -> bool:
        now = time.monotonic()
        bucket = self._rate_buckets.setdefault(ip, deque())
        while bucket and (now - bucket[0]) > RATE_LIMIT_WINDOW_S:
            bucket.popleft()
        if len(bucket) >= RATE_LIMIT_MAX_PKTS:
            return False
        bucket.append(now)
        return True

    def start(self) -> None:
        if not self._network_enabled:
            return
        self._sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self._sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._sock.bind((self.host_cfg.listen_host, self.host_cfg.listen_port))
        self._sock.settimeout(0.3)
        self._thread = threading.Thread(target=self._serve_loop, daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()
        if self._thread:
            self._thread.join(timeout=1.5)
        if self._sock:
            try:
                self._sock.close()
            except OSError:
                pass

    def _serve_loop(self) -> None:
        assert self._sock is not None
        while not self._stop.is_set():
            try:
                data, addr = self._sock.recvfrom(MAX_DATAGRAM_BYTES + 1)
            except socket.timeout:
                continue
            except OSError:
                break

            src_ip = addr[0]
            if not self._is_ip_allowed(src_ip):
                LOG.debug("Dropped packet from non-whitelisted IP %s", src_ip)
                continue
            if len(data) > MAX_DATAGRAM_BYTES:
                LOG.debug("Dropped oversized datagram (%d bytes) from %s", len(data), src_ip)
                continue
            if not self._check_rate_limit(src_ip):
                LOG.warning("Rate limit exceeded for peer IP %s", src_ip)
                continue

            msg = verify_event(
                data,
                self.host_cfg.shared_secret,
                replay_window_sec=self.host_cfg.replay_window_sec,
            )
            if msg is None:
                # Only whitelisted peer IPs reach this point; notify auth mismatch for doctor diagnostics
                auth_err = json.dumps(
                    {"v": 1, "type": "auth_error", "slot": self.host_cfg.slot}
                ).encode("utf-8")
                try:
                    with self._send_lock:
                        self._sock.sendto(auth_err, addr)
                except OSError:
                    pass
                continue

            kind = msg.get("type", "connect_push")
            if kind == "ping":
                pong = sign_event(
                    {
                        "v": 1,
                        "type": "pong",
                        "event_id": msg.get("event_id", ""),
                        "slot": self.host_cfg.slot,
                        "ts": time.time(),
                    },
                    self.host_cfg.shared_secret,
                )
                try:
                    with self._send_lock:
                        self._sock.sendto(json.dumps(pong).encode("utf-8"), addr)
                except OSError:
                    pass
            elif kind == "connect_push":
                self.on_connect_push(msg)
                ack = sign_event(
                    {
                        "v": 1,
                        "type": "ack",
                        "event_id": msg.get("event_id", ""),
                        "slot": self.host_cfg.slot,
                        "ts": time.time(),
                    },
                    self.host_cfg.shared_secret,
                )
                try:
                    with self._send_lock:
                        self._sock.sendto(json.dumps(ack).encode("utf-8"), addr)
                except OSError:
                    pass

    def broadcast_connect_push(self, trigger_id: str, repeats: int = 3) -> str:
        """Broadcast signed connect_push with idempotent UDP retransmit for Wi-Fi/VPN reliability."""
        event_id = str(uuid.uuid4())
        if not self._network_enabled or not self.peers:
            return event_id
        pkt = sign_event(
            {
                "v": 1,
                "type": "connect_push",
                "event_id": event_id,
                "source_slot": self.host_cfg.slot,
                "trigger_id": trigger_id,
                "ts": time.time(),
            },
            self.host_cfg.shared_secret,
        )
        raw = json.dumps(pkt).encode("utf-8")
        sock = self._sock or socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            for attempt in range(max(1, repeats)):
                if attempt > 0:
                    time.sleep(0.04)
                for peer in self.peers:
                    try:
                        with self._send_lock:
                            sock.sendto(raw, (peer.address, peer.port))
                    except OSError as exc:
                        LOG.debug("Failed sending connect_push to %s: %s", peer.name, exc)
        finally:
            if self._sock is None:
                sock.close()
        return event_id

    def ping_slot(self, target_slot: int, timeout_ms: int = 150) -> bool:
        if not self._network_enabled:
            return False
        matching = [p for p in self.peers if p.slot == target_slot]
        if not matching:
            return False

        pkt = sign_event(
            {
                "v": 1,
                "type": "ping",
                "event_id": str(uuid.uuid4()),
                "source_slot": self.host_cfg.slot,
                "ts": time.time(),
            },
            self.host_cfg.shared_secret,
        )
        raw = json.dumps(pkt).encode("utf-8")
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.settimeout(max(0.02, timeout_ms / 1000.0))
            for peer in matching:
                try:
                    s.sendto(raw, (peer.address, peer.port))
                    resp, _ = s.recvfrom(MAX_DATAGRAM_BYTES)
                    verified = verify_event(
                        resp,
                        self.host_cfg.shared_secret,
                        replay_window_sec=self.host_cfg.replay_window_sec,
                    )
                    if verified and verified.get("type") == "pong":
                        return True
                except OSError:
                    continue
        return False

    def probe_peer(self, peer: PeerConfig, timeout_ms: int = 500) -> tuple[str, str]:
        """Actively probe a peer to distinguish ok vs auth_failed vs unreachable."""
        if not self._network_enabled:
            return "skipped", "local shared_secret is weak/placeholder"

        pkt = sign_event(
            {
                "v": 1,
                "type": "ping",
                "event_id": str(uuid.uuid4()),
                "source_slot": self.host_cfg.slot,
                "ts": time.time(),
            },
            self.host_cfg.shared_secret,
        )
        raw = json.dumps(pkt).encode("utf-8")
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.settimeout(max(0.05, timeout_ms / 1000.0))
            t0 = time.monotonic()
            try:
                s.sendto(raw, (peer.address, peer.port))
                resp, _ = s.recvfrom(MAX_DATAGRAM_BYTES)
            except OSError:
                return "unreachable", f"no response within {timeout_ms}ms (offline, wrong IP, or firewall)"

            rtt_ms = int((time.monotonic() - t0) * 1000)
            verified = verify_event(
                resp,
                self.host_cfg.shared_secret,
                replay_window_sec=self.host_cfg.replay_window_sec,
            )
            if verified and verified.get("type") == "pong":
                return "ok", f"authenticated ({rtt_ms}ms)"
            try:
                raw_json = json.loads(resp.decode("utf-8"))
                if isinstance(raw_json, dict) and raw_json.get("type") == "auth_error":
                    return "auth_failed", "reachable, but shared_secret mismatch"
            except (UnicodeDecodeError, json.JSONDecodeError):
                pass
            return "auth_failed", "reachable, but HMAC verification failed (shared_secret mismatch)"


class SyncCoordinator:
    """Dual-mode Connect-Push + Disconnect-Push coordinator with anti-loop guards."""

    def __init__(
        self,
        host_cfg: HostConfig,
        peers: list[PeerConfig],
        targets: MultiTargetController,
        ping_fn: Optional[Callable[[int, int], bool]] = None,
        broadcast_fn: Optional[Callable[[str], str]] = None,
        is_trigger_connected_fn: Optional[Callable[[], bool]] = None,
        now_fn: Optional[Callable[[], float]] = None,
    ) -> None:
        self.host_cfg = host_cfg
        self.peers = peers
        self.targets = targets
        self.ping_fn = ping_fn or (lambda _slot, _ms: True)
        self.broadcast_fn = broadcast_fn or (lambda _tid: str(uuid.uuid4()))
        self.is_trigger_connected_fn = is_trigger_connected_fn or (lambda: False)
        self.now_fn = now_fn or time.monotonic

        self._lock = threading.Lock()
        self._seen_events: OrderedDict[str, float] = OrderedDict()
        self._last_push_ts: float = -9999.0
        self._last_peer_event_ts: float = -9999.0
        self._fallback_timer: Optional[threading.Timer] = None

        if not self.peers:
            LOG.warning(
                "Standalone mode (0 peers): returning target devices from another host requires running periph-sync there."
            )
        elif self.host_cfg.shared_secret.startswith("CHANGE_ME"):
            LOG.warning(
                "Default placeholder shared_secret is active; replace it with 'openssl rand -hex 32' in config.toml."
            )

    def _dedupe(self, event_id: str) -> bool:
        if not event_id or event_id in self._seen_events:
            return False
        self._seen_events[event_id] = self.now_fn()
        while len(self._seen_events) > 256:
            self._seen_events.popitem(last=False)
        return True

    def _in_cooldown(self) -> bool:
        return (self.now_fn() - self._last_push_ts) * 1000.0 < self.host_cfg.cooldown_ms

    def _cancel_fallback_timer(self) -> None:
        if self._fallback_timer is not None:
            self._fallback_timer.cancel()
            self._fallback_timer = None

    def handle_peer_connect_push(self, msg: dict) -> bool:
        """Trigger 1: Peer Connect-Push received from incoming host."""
        event_id = str(msg.get("event_id", ""))
        try:
            source_slot = int(msg["source_slot"])
        except (KeyError, TypeError, ValueError):
            return False

        with self._lock:
            if not self._dedupe(event_id):
                return False
            self._last_peer_event_ts = self.now_fn()
            self._cancel_fallback_timer()

            if source_slot == self.host_cfg.slot:
                return False
            if self._in_cooldown():
                return False
            if not self.targets.is_connected():
                return False

            ok = self.targets.switch_to_slot(source_slot)
            if ok:
                self._last_push_ts = self.now_fn()
            return ok

    def on_local_trigger_connected(self, trigger_id: str) -> None:
        with self._lock:
            self._cancel_fallback_timer()
        if self.peers:
            eid = self.broadcast_fn(trigger_id)
            LOG.info("Trigger '%s' connected locally (slot %d); sent connect_push %s.", trigger_id, self.host_cfg.slot, eid)

    def on_local_trigger_disconnected(self) -> None:
        if not self.host_cfg.enable_disconnect_fallback:
            return
        if self.host_cfg.fallback_target_slot == self.host_cfg.slot:
            return

        disconnect_ts = self.now_fn()
        with self._lock:
            self._cancel_fallback_timer()
            delay_s = max(0.05, self.host_cfg.disconnect_grace_ms / 1000.0)
            timer = threading.Timer(
                delay_s,
                self._execute_disconnect_fallback,
                args=(disconnect_ts,),
            )
            timer.daemon = True
            self._fallback_timer = timer
            timer.start()

    def _execute_disconnect_fallback(self, disconnect_ts: float) -> bool:
        with self._lock:
            self._fallback_timer = None
            if self._last_peer_event_ts >= disconnect_ts:
                return False
            if self.is_trigger_connected_fn():
                return False
            if self._in_cooldown():
                return False
            if not self.targets.is_connected():
                return False

            target = self.host_cfg.fallback_target_slot
            if any(p.slot == target for p in self.peers):
                if not self.ping_fn(target, self.host_cfg.peer_ping_timeout_ms):
                    LOG.warning("Target slot %d unreachable (<%dms); keeping targets locally.", target, self.host_cfg.peer_ping_timeout_ms)
                    return False

            ok = self.targets.switch_to_slot(target)
            if ok:
                self._last_push_ts = self.now_fn()
            return ok
