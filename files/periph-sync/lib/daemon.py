"""Main daemon loop wiring PeripheralWatcher, MultiTargetController, and PeerTransport."""

from __future__ import annotations

import logging
import signal
import threading

from .config import AppConfig
from .drivers import create_target_controller
from .peer import PeerTransport, SyncCoordinator
from .watcher import TriggerEvent, create_peripheral_watcher

LOG = logging.getLogger("periph-sync.daemon")


def run_daemon(cfg: AppConfig) -> int:
    """Run periph-sync daemon in user space until SIGINT/SIGTERM."""
    stop_event = threading.Event()
    watcher = create_peripheral_watcher(cfg.triggers)
    targets = create_target_controller(cfg.targets, role=cfg.host.role)

    coordinator_holder: list[SyncCoordinator] = []

    def _on_peer_push(msg: dict) -> None:
        if coordinator_holder:
            coordinator_holder[0].handle_peer_connect_push(msg)

    transport = PeerTransport(cfg.host, cfg.peers, on_connect_push=_on_peer_push)
    coordinator = SyncCoordinator(
        host_cfg=cfg.host,
        peers=cfg.peers,
        targets=targets,
        ping_fn=transport.ping_slot,
        broadcast_fn=transport.broadcast_connect_push,
        is_trigger_connected_fn=watcher.is_connected,
    )
    coordinator_holder.append(coordinator)

    def _on_trigger_event(ev: TriggerEvent) -> None:
        if ev.kind == "connected":
            LOG.info("Trigger attached [%s]: %s (%s:%s)", ev.trigger_id, ev.device_name, ev.vid, ev.pid)
            coordinator.on_local_trigger_connected(ev.trigger_id)
        else:
            LOG.info("Trigger detached [%s]: %s", ev.trigger_id, ev.device_name)
            coordinator.on_local_trigger_disconnected()

    def _handle_sig(_signum: int, _frame: object) -> None:
        stop_event.set()

    signal.signal(signal.SIGINT, _handle_sig)
    signal.signal(signal.SIGTERM, _handle_sig)

    transport.start()
    LOG.info(
        "periph-sync started (slot=%d, role=%s, udp=%s:%d, peers=%d, triggers=%d, targets=%d)",
        cfg.host.slot,
        cfg.host.role,
        cfg.host.listen_host,
        cfg.host.listen_port,
        len(cfg.peers),
        len(cfg.triggers),
        len(cfg.targets),
    )

    try:
        watcher.watch(_on_trigger_event, stop_event)
    finally:
        transport.stop()
        LOG.info("periph-sync stopped.")
    return 0
