#!/usr/bin/env python3
"""Daemon event-driven que alimenta os indicadores do eww.

Fontes:
  * Bateria  -> UPower via D-Bus (system bus), com consumo amostrado do sysfs
  * Audio    -> `pactl subscribe` (eventos) + consultas curtas (saída e microfone)
  * Caps/Num -> X11 (`led_mask`) em poll de 100ms
  * Brilho   -> sysfs em poll de 250ms

Saída: uma linha JSON por atualização, no formato esperado por
`deflisten system` no eww.
"""

from __future__ import annotations

import asyncio
import json
import os
import re
import signal
import sys
import time
from collections import defaultdict, deque
from glob import glob

try:
    from dbus_next.aio import MessageBus
    from dbus_next import BusType
    from dbus_next.signature import Variant
except Exception:  # pragma: no cover - dependencia ausente
    MessageBus = None
    BusType = None
    Variant = ()

try:
    from Xlib import display as xdisplay
except Exception:  # pragma: no cover - dependencia ausente
    xdisplay = None


UPOWER_NAME = "org.freedesktop.UPower"
UPOWER_PATH = "/org/freedesktop/UPower"
UPOWER_DEVICE_IFACE = "org.freedesktop.UPower.Device"
DBUS_PROPERTIES = "org.freedesktop.DBus.Properties"

STATE_LABELS = {
    0: "unknown",
    1: "charging",
    2: "discharging",
    3: "empty",
    4: "fully-charged",
    5: "pending-charge",
    6: "pending-discharge",
}

STATE_TEXT = {
    "charging": "Carregando",
    "discharging": "Descarregando",
    "fully-charged": "Cheia",
    "pending-charge": "Aguardando carga",
    "pending-discharge": "Aguardando descarga",
    "empty": "Vazia",
    "unknown": "Desconhecido",
    "": "Desconhecido",
}


def log(message: str) -> None:
    print(f"[eww-daemon] {message}", file=sys.stderr, flush=True)


DEBUG = bool(os.environ.get("EWW_DAEMON_DEBUG"))


def debug(message: str) -> None:
    if DEBUG:
        log(f"{time.monotonic():.3f} {message}")


def unwrap(value):
    if Variant and isinstance(value, Variant):
        return value.value
    return value


def fmt_time(seconds) -> str:
    """Formata segundos como '4h 48min' / '1h' / '35min'."""
    try:
        seconds = float(seconds)
    except (TypeError, ValueError):
        return "--"
    if seconds <= 0:
        return "--"
    total = int(round(seconds / 60.0))
    if total <= 0:
        return "--"
    hours, minutes = divmod(total, 60)
    if hours > 0 and minutes > 0:
        return f"{hours}h {minutes:02d}min"
    if hours > 0:
        return f"{hours}h"
    return f"{minutes}min"


def fmt_rate(watts) -> str:
    if watts is None:
        return "--"
    try:
        return f"{float(watts):.2f} W"
    except (TypeError, ValueError):
        return "--"


def translate_state(state: str) -> str:
    return STATE_TEXT.get(state, state or "Desconhecido")


def battery_visual(percent: int, state: str) -> tuple[str, str]:
    if state == "charging":
        return "󰂄", "charging"
    if state == "fully-charged":
        return "󰂂", "good"
    if percent <= 10:
        return "󰂃", "critical"
    if percent <= 25:
        return "󰁻", "low"
    if percent <= 45:
        return "󰁽", "good"
    if percent <= 65:
        return "󰁿", "good"
    if percent <= 85:
        return "󰂁", "good"
    return "󰂂", "good"


def audio_visual(volume: int, muted: bool) -> tuple[str, str]:
    if muted:
        return "\U000f075f", "muted"  # volume-mute
    if volume <= 0:
        return "\U000f0581", ""  # volume-off
    if volume <= 40:
        return "\U000f057f", ""  # volume-low
    if volume <= 70:
        return "\U000f0580", ""  # volume-medium
    return "\U000f057e", ""  # volume-high


class Daemon:
    def __init__(self) -> None:
        self.stopping = False

        # ------------------------------ Estado ------------------------------
        self.state = {
            "battery": {
                "present": False,
                "display": {
                    "percent": 0,
                    "state": "Desconhecido",
                    "time": "--",
                    "rate": "--",
                    "icon": "󰂎",
                    "class": "",
                },
                "batteries": [],
                "brightness": {"percent": 0},
            },
            "audio": {
                "volume": 0,
                "muted": False,
                "mic_volume": 0,
                "mic_muted": False,
                "icon": "󰕾",
                "class": "",
                "device": "",
            },
            "keyboard": {"caps": False, "num": False},
        }

        # ------------------------------ UPower ------------------------------
        self.bus = None
        self.root = None
        self.root_obj = None
        self.display_path = None
        self.display_props: dict = {}
        self.battery_props: dict[str, dict] = {}
        self.prop_proxies: dict[str, object] = {}
        self.proxy_objects: dict[str, object] = {}
        self.upower_lock = asyncio.Lock()
        self._upower_task = None
        self.power_samples: dict[str, deque] = defaultdict(lambda: deque(maxlen=3))

        # ------------------------------ Audio -------------------------------
        self._audio_task = None
        self._audio_lock = asyncio.Lock()
        self.audio_proc = None
        self.default_sink = ""
        self.default_source = ""
        self._pending_sink = False
        self._pending_source = False
        self._pending_server = False

        # ---------------------------- Teclado/X11 ---------------------------
        self.xdisplay = None

        # ------------------------------ Brilho ------------------------------
        self.backlight_dir = self._find_backlight()
        self.brightness_pct = 0

        # ------------------------------ Emissão -----------------------------
        self._emit_event = asyncio.Event()
        self._last_json = None

    # ------------------------------------------------------------------ util
    @staticmethod
    def _find_backlight() -> str | None:
        dirs = sorted(glob("/sys/class/backlight/*"))
        for path in dirs:
            if os.path.isfile(os.path.join(path, "brightness")):
                return path
        return None

    @staticmethod
    async def _run(*args: str) -> str:
        proc = await asyncio.create_subprocess_exec(
            *args,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
        )
        out, _ = await proc.communicate()
        return out.decode("utf-8", "replace")

    @staticmethod
    async def _run_safe(*args: str) -> str:
        try:
            return await Daemon._run(*args)
        except Exception:  # noqa: BLE001
            return ""

    def _schedule_emit(self) -> None:
        self._emit_event.set()

    def _dump(self) -> str:
        return json.dumps(self.state, ensure_ascii=False, separators=(",", ":"))

    # --------------------------------------------------------------- emitter
    async def emitter_loop(self) -> None:
        while not self.stopping:
            await self._emit_event.wait()
            self._emit_event.clear()
            await asyncio.sleep(0.03)
            payload = self._dump()
            if payload == self._last_json:
                continue
            self._last_json = payload
            debug(f"emit {len(payload)} bytes")
            try:
                sys.stdout.write(payload + "\n")
                sys.stdout.flush()
            except (BrokenPipeError, OSError):
                self.stopping = True
                return

    # ---------------------------------------------------------------- UPower
    async def _get_props(self, path: str) -> dict:
        proxy = self.prop_proxies.get(path)
        if proxy is None:
            introspection = await self.bus.introspect(UPOWER_NAME, path)
            obj = self.bus.get_proxy_object(UPOWER_NAME, path, introspection)
            proxy = obj.get_interface(DBUS_PROPERTIES)

            def on_changed(interface_name, changed_properties, invalidated_properties):
                self._request_upower_refresh()

            proxy.on_properties_changed(on_changed)
            self.prop_proxies[path] = proxy
            self.proxy_objects[path] = obj
        raw = await proxy.call_get_all(UPOWER_DEVICE_IFACE)
        return {key: unwrap(value) for key, value in raw.items()}

    def _request_upower_refresh(self) -> None:
        if self.stopping:
            return
        if self._upower_task and not self._upower_task.done():
            return
        self._upower_task = asyncio.create_task(self._debounced_upower_refresh())

    async def _debounced_upower_refresh(self) -> None:
        try:
            await asyncio.sleep(0.05)
            await self.refresh_upower()
        except asyncio.CancelledError:
            raise
        except Exception as exc:  # noqa: BLE001
            log(f"refresh UPower falhou: {exc}")

    async def _setup_upower(self) -> None:
        self.bus = await MessageBus(bus_type=BusType.SYSTEM).connect()
        introspection = await self.bus.introspect(UPOWER_NAME, UPOWER_PATH)
        self.root_obj = self.bus.get_proxy_object(
            UPOWER_NAME, UPOWER_PATH, introspection
        )
        self.root = self.root_obj.get_interface(UPOWER_NAME)

        def on_device_added(device_path):
            self._request_upower_refresh()

        def on_device_removed(device_path):
            self._request_upower_refresh()

        self.root.on_device_added(on_device_added)
        self.root.on_device_removed(on_device_removed)
        # proxies antigos não valem mais
        self.prop_proxies.clear()
        self.proxy_objects.clear()
        await self.refresh_upower()

    async def refresh_upower(self) -> None:
        if self.root is None:
            return
        async with self.upower_lock:
            devices = await self.root.call_enumerate_devices()
            self.display_path = await self.root.call_get_display_device()

            try:
                self.display_props = await self._get_props(self.display_path)
            except Exception as exc:  # noqa: BLE001
                log(f"props do DisplayDevice falharam: {exc}")

            new_batteries: dict[str, dict] = {}
            for path in devices:
                if "/battery_BAT" not in path:
                    continue
                try:
                    new_batteries[path] = await self._get_props(path)
                except Exception as exc:  # noqa: BLE001
                    log(f"props de {path} falharam: {exc}")
                    if path in self.battery_props:
                        new_batteries[path] = self.battery_props[path]
            self.battery_props = new_batteries
            self._rebuild_battery_state()

    async def upower_loop(self) -> None:
        while not self.stopping:
            try:
                await self._setup_upower()
                while not self.stopping:
                    await asyncio.sleep(20)
                    await self.refresh_upower()
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001
                log(f"loop do UPower falhou: {exc}")
                if self.bus is not None:
                    try:
                        self.bus.disconnect()
                    except Exception:  # noqa: BLE001
                        pass
                self.bus = None
                self.root = None
                await asyncio.sleep(2)

    # --------------------------------------------------------------- bateria
    def _battery_watts(self, native_path: str, props: dict):
        samples = self.power_samples.get(native_path)
        if samples:
            return sum(samples) / len(samples)
        rate = props.get("EnergyRate")
        return float(rate) if rate is not None else None

    def _rebuild_battery_state(self) -> None:
        batteries = []
        total_watts = 0.0
        have_watts = False

        for _path, props in self.battery_props.items():
            if not props.get("IsPresent", True):
                continue
            native = props.get("NativePath") or "Bateria"
            percent = int(props.get("Percentage") or 0)
            state_raw = STATE_LABELS.get(int(props.get("State") or 0), "unknown")
            if state_raw in ("charging", "pending-charge"):
                seconds = props.get("TimeToFull")
                if not seconds:
                    seconds = props.get("TimeToEmpty")
            else:
                seconds = props.get("TimeToEmpty")
                if not seconds:
                    seconds = props.get("TimeToFull")
            watts = self._battery_watts(native, props)
            if watts is not None:
                total_watts += watts
                have_watts = True
            icon, cls = battery_visual(percent, state_raw)
            batteries.append(
                {
                    "name": native,
                    "model": props.get("Model") or "",
                    "percent": percent,
                    "state": translate_state(state_raw),
                    "time": fmt_time(seconds),
                    "rate": fmt_rate(watts),
                    "icon": icon,
                    "class": cls,
                }
            )

        display = self.state["battery"]["display"]
        present = bool(self.display_props.get("IsPresent"))
        if present:
            percent = int(self.display_props.get("Percentage") or 0)
            state_raw = STATE_LABELS.get(
                int(self.display_props.get("State") or 0), "unknown"
            )
            if state_raw in ("charging", "pending-charge"):
                seconds = self.display_props.get("TimeToFull")
                if not seconds:
                    seconds = self.display_props.get("TimeToEmpty")
            else:
                seconds = self.display_props.get("TimeToEmpty")
                if not seconds:
                    seconds = self.display_props.get("TimeToFull")
            if have_watts:
                watts = total_watts
            else:
                watts = self.display_props.get("EnergyRate")
            icon, cls = battery_visual(percent, state_raw)
            display = {
                "percent": percent,
                "state": translate_state(state_raw),
                "time": fmt_time(seconds),
                "rate": fmt_rate(watts),
                "icon": icon,
                "class": cls,
            }

        self.state["battery"]["present"] = present
        self.state["battery"]["display"] = display
        self.state["battery"]["batteries"] = batteries
        self.state["battery"]["brightness"] = {"percent": self.brightness_pct}
        self._schedule_emit()

    def sample_power(self) -> None:
        for _path, props in self.battery_props.items():
            native = props.get("NativePath")
            if not native:
                continue
            file_path = f"/sys/class/power_supply/{native}/power_now"
            try:
                with open(file_path, "r", encoding="ascii") as handle:
                    microwatts = int(handle.read().strip())
            except (OSError, ValueError):
                continue
            self.power_samples[native].append(microwatts / 1_000_000.0)
        if self.battery_props:
            self._rebuild_battery_state()

    async def power_loop(self) -> None:
        # primeira amostra imediata para não esperar 10s pelo consumo
        self.sample_power()
        while not self.stopping:
            await asyncio.sleep(10)
            self.sample_power()

    # ---------------------------------------------------------------- brilho
    def _read_brightness(self) -> int | None:
        if not self.backlight_dir:
            self.backlight_dir = self._find_backlight()
            if not self.backlight_dir:
                return None
        try:
            with open(
                os.path.join(self.backlight_dir, "brightness"), "r", encoding="ascii"
            ) as handle:
                value = int(handle.read().strip())
            with open(
                os.path.join(self.backlight_dir, "max_brightness"),
                "r",
                encoding="ascii",
            ) as handle:
                maximum = int(handle.read().strip())
        except (OSError, ValueError):
            return None
        if maximum <= 0:
            return None
        return round(value * 100 / maximum)

    async def brightness_loop(self) -> None:
        while not self.stopping:
            percent = self._read_brightness()
            if percent is not None and percent != self.brightness_pct:
                self.brightness_pct = percent
                self.state["battery"]["brightness"] = {"percent": percent}
                self._schedule_emit()
            await asyncio.sleep(0.25)

    # ----------------------------------------------------------------- audio
    @staticmethod
    def _parse_audio_objects(text: str) -> dict[str, dict]:
        """Converte `pactl list sinks|sources` em {name: {desc, volume, muted}}."""
        items: dict[str, dict] = {}
        current = None

        def commit() -> None:
            nonlocal current
            if current and current.get("name"):
                items[current["name"]] = {
                    "desc": current.get("desc") or current["name"],
                    "volume": current.get("volume", 0),
                    "muted": current.get("muted", False),
                }
            current = None

        for line in text.splitlines():
            if line.startswith("Sink #") or line.startswith("Source #"):
                commit()
                current = {}
                continue
            if current is None:
                continue
            stripped = line.strip()
            if stripped.startswith("Name:"):
                current["name"] = stripped.split(":", 1)[1].strip()
            elif stripped.startswith("Description:"):
                current["desc"] = stripped.split(":", 1)[1].strip()
            elif stripped.startswith("Mute:"):
                current["muted"] = "yes" in stripped.split(":", 1)[1].lower()
            elif stripped.startswith("Volume:"):
                match = re.search(r"(\d+)%", stripped)
                if match and "volume" not in current:
                    current["volume"] = int(match.group(1))
        commit()
        return items

    async def _refresh_default_names(self) -> None:
        sink, source = await asyncio.gather(
            self._run_safe("pactl", "get-default-sink"),
            self._run_safe("pactl", "get-default-source"),
        )
        sink = sink.strip()
        source = source.strip()
        if sink:
            self.default_sink = sink
        if source:
            self.default_source = source

    async def refresh_audio(
        self, sink: bool = True, source: bool = True, server: bool = False
    ) -> None:
        debug(f"refresh_audio sink={sink} source={source} server={server}")
        async with self._audio_lock:
            started = time.monotonic()
            if server or not self.default_sink or not self.default_source:
                await self._refresh_default_names()

            audio = self.state["audio"]

            if sink and self.default_sink:
                sinks = self._parse_audio_objects(
                    await self._run_safe("pactl", "list", "sinks")
                )
                info = sinks.get(self.default_sink)
                if info is None:
                    await self._refresh_default_names()
                    info = sinks.get(self.default_sink)
                if info is not None:
                    audio["volume"] = info["volume"]
                    audio["muted"] = info["muted"]
                    audio["device"] = info["desc"]
                    audio["icon"], audio["class"] = audio_visual(
                        info["volume"], info["muted"]
                    )

            if source and self.default_source:
                sources = self._parse_audio_objects(
                    await self._run_safe("pactl", "list", "sources")
                )
                info = sources.get(self.default_source)
                if info is None:
                    await self._refresh_default_names()
                    info = sources.get(self.default_source)
                if info is not None:
                    audio["mic_volume"] = info["volume"]
                    audio["mic_muted"] = info["muted"]

            debug(f"refresh_audio done in {(time.monotonic() - started) * 1000:.0f}ms")
            self._schedule_emit()

    def _debounce_audio(
        self, sink: bool = False, source: bool = False, server: bool = False
    ) -> None:
        self._pending_sink = self._pending_sink or sink or server
        self._pending_source = self._pending_source or source or server
        self._pending_server = self._pending_server or server
        debug(
            f"debounce sink={sink} source={source} server={server} "
            f"pending=({self._pending_sink},{self._pending_source},{self._pending_server})"
        )
        if self._audio_task and not self._audio_task.done():
            self._audio_task.cancel()
        self._audio_task = asyncio.create_task(self._audio_after_debounce())

    async def _audio_after_debounce(self) -> None:
        try:
            await asyncio.sleep(0.03)
        except asyncio.CancelledError:
            return
        debug("debounce fired")
        sink = self._pending_sink
        source = self._pending_source
        server = self._pending_server
        self._pending_sink = False
        self._pending_source = False
        self._pending_server = False
        await self.refresh_audio(sink=sink, source=source, server=server)

    async def audio_event_loop(self) -> None:
        while not self.stopping:
            try:
                self.audio_proc = await asyncio.create_subprocess_exec(
                    "pactl",
                    "subscribe",
                    stdout=asyncio.subprocess.PIPE,
                    stderr=asyncio.subprocess.DEVNULL,
                )
                assert self.audio_proc.stdout is not None
                while not self.stopping:
                    line = await self.audio_proc.stdout.readline()
                    if not line:
                        break
                    event = line.decode("utf-8", "replace")
                    debug(f"event: {event.strip()}")
                    if " on server " in event:
                        self._debounce_audio(server=True)
                    elif " on sink " in event:
                        self._debounce_audio(sink=True)
                    elif " on source " in event:
                        self._debounce_audio(source=True)
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001
                log(f"pactl subscribe falhou: {exc}")
            finally:
                if self.audio_proc is not None:
                    try:
                        self.audio_proc.terminate()
                    except ProcessLookupError:
                        pass
                    self.audio_proc = None
            if not self.stopping:
                await asyncio.sleep(1)

    # --------------------------------------------------------------- teclado
    def _read_locks(self) -> tuple[bool, bool] | None:
        if xdisplay is None:
            return None
        try:
            if self.xdisplay is None:
                self.xdisplay = xdisplay.Display()
            mask = self.xdisplay.get_keyboard_control().led_mask
            return bool(mask & 1), bool(mask & 2)
        except Exception:  # noqa: BLE001
            if self.xdisplay is not None:
                try:
                    self.xdisplay.close()
                except Exception:  # noqa: BLE001
                    pass
                self.xdisplay = None
            return None

    async def keyboard_loop(self) -> None:
        if xdisplay is None:
            log("python-xlib indisponivel; Caps/Num desativados")
            return
        while not self.stopping:
            locks = self._read_locks()
            if locks is not None:
                caps, num = locks
                current = self.state["keyboard"]
                if current["caps"] != caps or current["num"] != num:
                    self.state["keyboard"] = {"caps": caps, "num": num}
                    self._schedule_emit()
                await asyncio.sleep(0.1)
            else:
                await asyncio.sleep(1)

    # ----------------------------------------------------------------- ciclo
    async def run(self) -> None:
        tasks = [
            asyncio.create_task(self.emitter_loop()),
            asyncio.create_task(self.upower_loop()),
            asyncio.create_task(self.power_loop()),
            asyncio.create_task(self.brightness_loop()),
            asyncio.create_task(self.keyboard_loop()),
            asyncio.create_task(self.audio_event_loop()),
        ]
        # áudio inicial (não depender de um evento para o primeiro valor)
        tasks.append(asyncio.create_task(self.refresh_audio()))

        self._schedule_emit()
        try:
            while not self.stopping:
                await asyncio.sleep(0.5)
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
            if self.audio_proc is not None:
                try:
                    self.audio_proc.terminate()
                except ProcessLookupError:
                    pass
            if self.xdisplay is not None:
                try:
                    self.xdisplay.close()
                except Exception:  # noqa: BLE001
                    pass
            if self.bus is not None:
                try:
                    self.bus.disconnect()
                except Exception:  # noqa: BLE001
                    pass

    def stop(self, *_args) -> None:
        self.stopping = True


async def main() -> int:
    daemon = Daemon()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            loop.add_signal_handler(sig, daemon.stop)
        except NotImplementedError:  # pragma: no cover
            pass
    await daemon.run()
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(asyncio.run(main()))
    except KeyboardInterrupt:
        raise SystemExit(0)
