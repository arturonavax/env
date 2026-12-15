"""Unit tests for periph-sync."""

from __future__ import annotations

import json
import sys
import tempfile
import time
import unittest
from pathlib import Path
from typing import List, Optional

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "files" / "periph-sync"))

from lib.config import AppConfig, HostConfig, PeerConfig, TargetDeviceConfig, load_config, validate_config  # noqa: E402
from lib.drivers import (  # noqa: E402
    DRIVER_REGISTRY,
    MultiTargetController,
    TargetDeviceInfo,
    TargetDriver,
    create_target_controller,
)
from lib.hidpp import (  # noqa: E402
    BLE_DEVICE_INDEX,
    BOLT_DEVICE_INDICES,
    HidppClient,
    HidppError,
    HidTransport,
    build_get_feature_frame,
    build_set_current_host_frame,
    parse_get_feature_response,
)
from lib.lifecycle import install_service, restart_service, service_status, uninstall_service  # noqa: E402
from lib.peer import PeerTransport, SyncCoordinator, sign_event, verify_event  # noqa: E402


class FakeHidTransport(HidTransport):
    def __init__(self, responses: List[bytes], stale: Optional[List[bytes]] = None) -> None:
        self.written: List[bytes] = []
        self.stale = list(stale or [])
        self.responses = list(responses)

    def write(self, data: bytes) -> None:
        self.written.append(data)

    def read(self, timeout_ms: int = 500) -> Optional[bytes]:
        if timeout_ms == 0:
            return self.stale.pop(0) if self.stale else None
        return self.responses.pop(0) if self.responses else None


class FakeTargetDriver(TargetDriver):
    def __init__(self, connected: bool = True) -> None:
        super().__init__(TargetDeviceConfig(id="fake-target"))
        self.connected = connected
        self.pushed_slots: List[int] = []

    def find_device(self) -> Optional[TargetDeviceInfo]:
        if not self.connected:
            return None
        return TargetDeviceInfo("fake-target", "/dev/hidraw99", "Fake Target", "ble", "046d", "b034")

    def probe(self):
        return self.find_device(), "ok"

    def switch_to_slot(self, target_slot_1based: int) -> bool:
        if not self.connected:
            return False
        self.pushed_slots.append(target_slot_1based)
        return True


class TestHidppProtocol(unittest.TestCase):
    def test_dynamic_discovery_and_set_current_host_ble(self) -> None:
        unrelated = bytes([0x11, 0xFF, 0x05, 0x00] + [0] * 16)
        valid_resp = bytes([0x11, 0xFF, 0x00, 0x0A, 0x09, 0x00, 0x00] + [0] * 13)
        transport = FakeHidTransport([unrelated, valid_resp])
        client = HidppClient(transport)

        used_idx = client.switch_host(BLE_DEVICE_INDEX, target_slot_1based=2)
        self.assertEqual(used_idx, 0x09)
        self.assertEqual(transport.written[0][:6], bytes([0x11, 0xFF, 0x00, 0x0A, 0x18, 0x14]))
        self.assertEqual(transport.written[1][:5], bytes([0x11, 0xFF, 0x09, 0x1A, 0x01]))

    def test_bolt_device_index_zero_based_slot(self) -> None:
        frame = build_set_current_host_frame(BOLT_DEVICE_INDICES[1], 0x0B, target_slot_1based=3)
        self.assertEqual(frame[0], 0x11)
        self.assertEqual(frame[1], 0x02)
        self.assertEqual(frame[2], 0x0B)
        self.assertEqual(frame[4], 0x02)

    def test_error_frame_raises(self) -> None:
        req = build_get_feature_frame(BLE_DEVICE_INDEX)
        self.assertEqual(req[4:6], b"\x18\x14")
        err = bytes([0x11, 0xFF, 0xFF, 0x0A, 0x00, 0x05] + [0] * 14)
        with self.assertRaises(HidppError):
            parse_get_feature_response(err, BLE_DEVICE_INDEX)

    def test_drain_stale_and_switch_with_cached_index(self) -> None:
        stale_mouse = [bytes([0x10, 0xFF, 0x02, 0x00, 0x01, 0x00, 0x00])]
        valid_resp = bytes([0x11, 0xFF, 0x00, 0x0A, 0x0B, 0x00, 0x00] + [0] * 13)
        transport = FakeHidTransport([valid_resp], stale=stale_mouse)
        client = HidppClient(transport)

        idx = client.discover_change_host_index(BLE_DEVICE_INDEX)
        self.assertEqual(idx, 0x0B)
        self.assertEqual(transport.stale, [])

        client.switch_host_with_index(BLE_DEVICE_INDEX, idx, target_slot_1based=3)
        self.assertEqual(transport.written[-1][:5], bytes([0x11, 0xFF, 0x0B, 0x1A, 0x02]))


class TestConfigValidation(unittest.TestCase):
    def test_rejects_invalid_slot_and_role(self) -> None:
        bad_slot = AppConfig(host=HostConfig(slot=4))
        with self.assertRaises(ValueError):
            validate_config(bad_slot)

        bad_role = AppConfig(host=HostConfig(slot=1, role="invalid"))
        with self.assertRaises(ValueError):
            validate_config(bad_role)

        bad_peer = AppConfig(host=HostConfig(slot=1), peers=[PeerConfig(slot=9, name="bad", address="127.0.0.1")])
        with self.assertRaises(ValueError):
            validate_config(bad_peer)

    def test_load_existing_template_config(self) -> None:
        cfg = load_config(REPO_ROOT / "files" / "periph-sync" / "config.toml")
        self.assertEqual(cfg.host.slot, 1)
        self.assertEqual(cfg.host.listen_host, "127.0.0.1")
        self.assertGreaterEqual(len(cfg.triggers), 1)
        self.assertGreaterEqual(len(cfg.targets), 1)


class TestExtensibleDrivers(unittest.TestCase):
    def test_driver_registry_and_command_driver(self) -> None:
        self.assertIn("logitech-hidpp20", DRIVER_REGISTRY)
        self.assertIn("command", DRIVER_REGISTRY)
        self.assertIn("signaler", DRIVER_REGISTRY)

        ctrl = create_target_controller(
            [
                TargetDeviceConfig(
                    id="custom-cmd",
                    driver="command",
                    command_template="python3 -c 'import sys; sys.exit(0 if \"{slot}\"==\"2\" else 1)'",
                )
            ]
        )
        self.assertTrue(ctrl.is_connected())
        self.assertTrue(ctrl.switch_to_slot(2))
        self.assertFalse(ctrl.switch_to_slot(3))

    def test_signaler_role_disables_push(self) -> None:
        ctrl = create_target_controller([TargetDeviceConfig(id="mouse")], role="signaler")
        self.assertFalse(ctrl.is_connected())
        self.assertFalse(ctrl.switch_to_slot(2))


class TestPeerSyncAndSecurity(unittest.TestCase):
    def test_hmac_sign_verify_and_replay(self) -> None:
        secret = "unit-test-secret"
        now = 1700000000.0
        pkt = sign_event({"event_id": "e1", "source_slot": 2, "ts": now}, secret)
        raw = json.dumps(pkt).encode("utf-8")

        self.assertIsNotNone(verify_event(raw, secret, replay_window_sec=30, now_ts=now + 5))
        self.assertIsNone(verify_event(raw, "wrong-secret", replay_window_sec=30, now_ts=now))
        self.assertIsNone(verify_event(raw, secret, replay_window_sec=30, now_ts=now + 120))

    def test_connect_push_dedup_cooldown_and_ownership(self) -> None:
        clock = [100.0]
        drv = FakeTargetDriver(connected=True)
        targets = MultiTargetController([drv])
        cfg = HostConfig(slot=1, cooldown_ms=2000)
        coord = SyncCoordinator(cfg, [PeerConfig(2, "peer-b", "127.0.0.1")], targets, now_fn=lambda: clock[0])

        self.assertFalse(coord.handle_peer_connect_push({"event_id": "a", "source_slot": 1}))
        self.assertTrue(coord.handle_peer_connect_push({"event_id": "b", "source_slot": 2}))
        self.assertEqual(drv.pushed_slots, [2])
        self.assertFalse(coord.handle_peer_connect_push({"event_id": "b", "source_slot": 3}))
        clock[0] = 100.5
        self.assertFalse(coord.handle_peer_connect_push({"event_id": "c", "source_slot": 3}))
        clock[0] = 105.0
        drv.connected = False
        self.assertFalse(coord.handle_peer_connect_push({"event_id": "d", "source_slot": 3}))

    def test_disconnect_fallback_cancelled_by_peer_connect_push(self) -> None:
        drv = FakeTargetDriver(connected=True)
        targets = MultiTargetController([drv])
        cfg = HostConfig(slot=1, disconnect_grace_ms=80, fallback_target_slot=2)
        coord = SyncCoordinator(cfg, [PeerConfig(2, "peer-b", "127.0.0.1")], targets, ping_fn=lambda _s, _ms: True)
        coord.on_local_trigger_disconnected()
        self.assertTrue(coord.handle_peer_connect_push({"event_id": "p1", "source_slot": 2}))
        time.sleep(0.15)
        self.assertEqual(drv.pushed_slots, [2])

    def test_udp_loopback_retransmit_deduplicates_to_single_push(self) -> None:
        drv = FakeTargetDriver(connected=True)
        targets = MultiTargetController([drv])
        secret = "loopback-deterministic-secret-32chars"

        recv_cfg = HostConfig(slot=1, listen_host="127.0.0.1", listen_port=47911, shared_secret=secret)
        coord = SyncCoordinator(recv_cfg, [PeerConfig(2, "sender", "127.0.0.1", 47912)], targets)
        server = PeerTransport(recv_cfg, [PeerConfig(2, "sender", "127.0.0.1", 47912)], on_connect_push=coord.handle_peer_connect_push)
        server.start()
        try:
            send_cfg = HostConfig(slot=2, listen_host="127.0.0.1", listen_port=47912, shared_secret=secret)
            sender = PeerTransport(send_cfg, [PeerConfig(1, "receiver", "127.0.0.1", 47911)], on_connect_push=lambda _m: None)
            self.assertTrue(sender.ping_slot(1, timeout_ms=150))
            sender.broadcast_connect_push("primary-keyboard", repeats=3)
            time.sleep(0.15)
            self.assertEqual(drv.pushed_slots, [2])
        finally:
            server.stop()

    def test_ip_allowlist_blocks_non_whitelisted_sender(self) -> None:
        drv = FakeTargetDriver(connected=True)
        targets = MultiTargetController([drv])
        secret = "loopback-deterministic-secret-32chars"

        # Allowlist only 100.64.0.99, NOT 127.0.0.1
        recv_cfg = HostConfig(slot=1, listen_host="127.0.0.1", listen_port=47913, shared_secret=secret)
        coord = SyncCoordinator(recv_cfg, [PeerConfig(2, "remote", "100.64.0.99", 47914)], targets)
        server = PeerTransport(recv_cfg, [PeerConfig(2, "remote", "100.64.0.99", 47914)], on_connect_push=coord.handle_peer_connect_push)
        server.start()
        try:
            send_cfg = HostConfig(slot=2, listen_host="127.0.0.1", listen_port=47914, shared_secret=secret)
            sender = PeerTransport(send_cfg, [PeerConfig(1, "receiver", "127.0.0.1", 47913)], on_connect_push=lambda _m: None)
            self.assertFalse(sender.ping_slot(1, timeout_ms=120))
            sender.broadcast_connect_push("primary-keyboard", repeats=1)
            time.sleep(0.1)
            self.assertEqual(drv.pushed_slots, [])
        finally:
            server.stop()

    def test_fail_closed_weak_secret_on_network(self) -> None:
        cfg = HostConfig(slot=1, listen_host="0.0.0.0", shared_secret="CHANGE_ME_PLACEHOLDER")
        pt = PeerTransport(cfg, [PeerConfig(2, "remote", "100.64.0.2")], on_connect_push=lambda _m: None)
        self.assertFalse(pt._network_enabled)
        self.assertFalse(pt.ping_slot(2, timeout_ms=50))

    def test_probe_peer_ok_auth_failed_and_unreachable(self) -> None:
        drv = FakeTargetDriver(connected=True)
        targets = MultiTargetController([drv])
        server_secret = "server-secret-value-at-least-32-chars"
        wrong_secret = "wrong-secret-value-at-least-32-chars!"

        recv_cfg = HostConfig(slot=1, listen_host="127.0.0.1", listen_port=47915, shared_secret=server_secret)
        server = PeerTransport(
            recv_cfg,
            [PeerConfig(2, "sender", "127.0.0.1", 47916)],
            on_connect_push=lambda _m: None,
        )
        server.start()
        try:
            ok_client = PeerTransport(
                HostConfig(slot=2, listen_host="127.0.0.1", shared_secret=server_secret),
                [PeerConfig(1, "srv", "127.0.0.1", 47915)],
                on_connect_push=lambda _m: None,
            )
            st_ok, _ = ok_client.probe_peer(PeerConfig(1, "srv", "127.0.0.1", 47915), timeout_ms=200)
            self.assertEqual(st_ok, "ok")

            bad_client = PeerTransport(
                HostConfig(slot=2, listen_host="127.0.0.1", shared_secret=wrong_secret),
                [PeerConfig(1, "srv", "127.0.0.1", 47915)],
                on_connect_push=lambda _m: None,
            )
            st_bad, _ = bad_client.probe_peer(PeerConfig(1, "srv", "127.0.0.1", 47915), timeout_ms=200)
            self.assertEqual(st_bad, "auth_failed")

            st_unreach, _ = ok_client.probe_peer(PeerConfig(1, "dead", "127.0.0.1", 47919), timeout_ms=80)
            self.assertEqual(st_unreach, "unreachable")
        finally:
            server.stop()


class TestUserSpaceLifecycle(unittest.TestCase):
    def test_install_idempotent_and_uninstall_preserve_and_purge(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            cfg_path = home / ".config" / "periph-sync" / "config.toml"
            tmpl = REPO_ROOT / "files" / "periph-sync" / "config.toml"
            bin_path = REPO_ROOT / "files" / "periph-sync" / "periph-sync"

            a1 = install_service(bin_path, tmpl, cfg_path, home=home, os_name="Linux", run_system_cmds=False)
            self.assertEqual(len(a1), 2)
            self.assertTrue(cfg_path.exists())
            self.assertEqual(cfg_path.stat().st_mode & 0o777, 0o600)
            self.assertIn("installed", service_status(home=home, os_name="Linux"))

            # Idempotent second install makes zero changes
            a2 = install_service(bin_path, tmpl, cfg_path, home=home, os_name="Linux", run_system_cmds=False)
            self.assertEqual(a2, [])

            # Existing 0644 config gets tightened to 0600 automatically
            cfg_path.chmod(0o644)
            a3 = install_service(bin_path, tmpl, cfg_path, home=home, os_name="Linux", run_system_cmds=False)
            self.assertEqual(cfg_path.stat().st_mode & 0o777, 0o600)
            self.assertTrue(any("0600" in item for item in a3))

            # Uninstall preserves config by default
            uninstall_service(purge_config=False, config_path=cfg_path, home=home, os_name="Linux", run_system_cmds=False)
            self.assertTrue(cfg_path.exists())
            self.assertIn("not installed", service_status(home=home, os_name="Linux"))

            # Uninstall with purge_config removes config too
            install_service(bin_path, tmpl, cfg_path, home=home, os_name="Linux", run_system_cmds=False)
            self.assertEqual(restart_service(home=home, os_name="Linux", run_system_cmds=False), [])
            uninstall_service(purge_config=True, config_path=cfg_path, home=home, os_name="Linux", run_system_cmds=False)
            self.assertFalse(cfg_path.exists())


if __name__ == "__main__":
    unittest.main()
