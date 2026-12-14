"""
Shared cocotb helpers for the eth_echo testbenches.

  - Ethernet FCS helpers
  - MII bus-functional models: MiiDriver drives the DUT's RX pins,
    MiiMonitor captures and checks frames on its TX pins
"""
import struct
import zlib

import cocotb
from cocotb.triggers import FallingEdge, RisingEdge, Timer


def fcs_bytes(frame_wo_fcs: bytes) -> bytes:
    return struct.pack("<I", zlib.crc32(frame_wo_fcs) & 0xFFFFFFFF)


def with_fcs(frame_wo_fcs: bytes) -> bytes:
    f = frame_wo_fcs + b"\x00" * max(0, 60 - len(frame_wo_fcs))
    return f + fcs_bytes(f)


def mac_bytes(m: int) -> bytes:
    return m.to_bytes(6, "big")


def ip_str(ip: int) -> str:
    return ".".join(str((ip >> s) & 0xFF) for s in (24, 16, 8, 0))


def sig(v) -> int:
    """Value of a signal as int (X/Z -> -1)."""
    try:
        return int(v.value)
    except ValueError:
        return -1


# --------------------------------------------------------------------------
# MII bus-functional models
# --------------------------------------------------------------------------
class MiiDriver:
    """Drives rxd/rx_dv/rx_er (what the PHY sends into the FPGA)."""

    def __init__(self, clk, rxd, rx_dv, rx_er=None):
        self.clk, self.rxd, self.rx_dv, self.rx_er = clk, rxd, rx_dv, rx_er
        self.queue = []
        rxd.value = 0
        rx_dv.value = 0
        if rx_er is not None:
            rx_er.value = 0
        self._task = cocotb.start_soon(self._run())

    def send(self, frame_with_fcs: bytes, preamble=7, er_at=None, cut_at=None):
        self.queue.append((frame_with_fcs, preamble, er_at, cut_at))

    async def _run(self):
        while True:
            if not self.queue:
                await FallingEdge(self.clk)
                continue
            frame, pre, er_at, cut_at = self.queue.pop(0)
            nibbles = [0x5] * (2 * pre + 1) + [0xD]
            for b in frame:
                nibbles += [b & 0xF, b >> 4]
            if cut_at is not None:
                nibbles = nibbles[:cut_at]
            for i, n in enumerate(nibbles):
                await FallingEdge(self.clk)
                self.rxd.value = n
                self.rx_dv.value = 1
                if self.rx_er is not None:
                    self.rx_er.value = 1 if (er_at is not None and i == er_at) else 0
            await FallingEdge(self.clk)
            self.rx_dv.value = 0
            self.rxd.value = 0
            if self.rx_er is not None:
                self.rx_er.value = 0
            for _ in range(24):                       # inter-frame gap
                await FallingEdge(self.clk)


class MiiMonitor:
    """Captures txd/tx_en (what the FPGA sends to the PHY).
    Each captured frame is checked for a correct preamble/SFD and FCS."""

    def __init__(self, clk, txd, tx_en, callback=None):
        self.clk, self.txd, self.tx_en = clk, txd, tx_en
        self.frames = []          # raw bytes incl. FCS (no preamble)
        self.errors = []
        self.gaps = []            # idle cycles before each frame
        self.callback = callback
        cocotb.start_soon(self._run())

    async def _run(self):
        nibs, idle, in_frame = [], 999, False
        while True:
            await RisingEdge(self.clk)
            en = sig(self.tx_en)
            if en == 1:
                if not in_frame:
                    self.gaps.append(idle)
                    in_frame, nibs = True, []
                nibs.append(sig(self.txd))
                idle = 0
            else:
                if in_frame:
                    in_frame = False
                    self._finish(nibs)
                idle += 1

    def _finish(self, nibs):
        try:
            sfd = nibs.index(0xD)
        except ValueError:
            self.errors.append("no SFD")
            return
        if sfd != 15 or any(n != 5 for n in nibs[:sfd]):
            self.errors.append(f"bad preamble ({sfd} nibbles before SFD)")
        body = nibs[sfd + 1:]
        if len(body) % 2:
            self.errors.append("odd nibble count")
            body = body[:-1]
        data = bytes(body[i] | (body[i + 1] << 4) for i in range(0, len(body), 2))
        if len(data) < 64:
            self.errors.append(f"runt frame ({len(data)} bytes)")
        if fcs_bytes(data[:-4]) != data[-4:]:
            self.errors.append("bad FCS")
        self.frames.append(data)
        if self.callback:
            self.callback(data)


def _mac_str(m: int) -> str:
    return ":".join(f"{(m >> s) & 0xFF:02x}" for s in range(40, -8, -8))


async def wait_until(clk, cond, max_cycles, what="condition"):
    for _ in range(max_cycles):
        if cond():
            return
        await RisingEdge(clk)
    raise AssertionError(f"timeout waiting for {what}")


async def settle(t_ns=1):
    await Timer(t_ns, unit="ns")
