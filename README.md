# eth_echo

**A tiny, readable Ethernet / IPv4 / UDP stack for FPGAs, written from scratch in Verilog. No CPU, no vendor MAC IP.**

![sim](https://github.com/theharshupatil/eth_echo/actions/workflows/sim.yml/badge.svg)
![license](https://img.shields.io/badge/license-MIT-blue)

`eth_echo` makes an FPGA talk on a real Ethernet cable. It does three things:

- **Beacon:** every 100 ms it broadcasts a UDP packet `KC705 #00000000`, `#00000001`, …
- **Echo:** any UDP packet sent to it on port 5005 comes straight back.
- **ARP:** it answers "who has 192.168.137.210?" so a PC can find it.

It's meant as a **first Ethernet bring-up** for a new board and as a **way to learn
Ethernet by reading code**. The whole stack is ~1000 lines of Verilog and every
frame is checked byte-for-byte in simulation against [scapy](https://scapy.net/).

> **Status:** simulation-verified (cocotb + Icarus, CI on every push).
> Hardware bring-up on the Xilinx **KC705** is in progress. Results will be added here.

```
 PC (Wireshark / Python)                      FPGA (XC7K325T @ 200 MHz)
        │                                ┌──────────────────────────────────────────┐
  RJ45 ─┤  88E1111 PHY ── MII 4 bit ─────┤ mii_rx ─► async FIFO ─► eth_echo ─┐       │
        │  100 Mb/s     25 MHz           │                     (parse, ARP, │       │
        │               ◄────────────────┤ mii_tx ◄─ async FIFO ◄─ beacon,  ┘       │
        │                                │   + CRC-32               echo)           │
        │                   MDIO ◄───────┤ mdio_init (force 10/100)                 │
        └                                └──────────────────────────────────────────┘
```

## Quick start

**Simulate (no board needed):**
```bash
pip install -r requirements.txt        # cocotb 2.1, pytest, scapy
# + Icarus Verilog 12   (macOS: brew install icarus-verilog, Ubuntu: apt install iverilog)
make test                               # 4 end-to-end tests, ~10 s
make waves                              # same, with waveforms (open in Surfer / GTKWave)
```

**On a KC705:**
1. `make build` (Vivado), then program `build_vivado/echo_top.bit`.
2. Connect a direct Ethernet cable to a laptop. Set the laptop's IP to `192.168.137.50 / 255.255.255.0`.
3. Watch Wireshark with the filter `udp.port == 5005`: you should see 10 beacons per second.
4. Run `python3 pc_monitor.py`, type `hello`, and it comes back from the FPGA.
5. Run `python3 pc_monitor.py --flood 1000` as a stress test (expects 1000/1000 echoed).

**LEDs** toggle on each event: `0` beacon · `1` good frame received · `2` bad frame
(CRC error, should stay still) · `3` echo sent · `4` ARP reply sent.

## What's inside

| File | What it does |
|---|---|
| `rtl/echo_top.v` | Top level: clock, power-on and PHY reset sequence, MDIO, FIFOs, LEDs |
| `rtl/eth_echo.v` | Parses received frames (ARP / IPv4 / UDP) and builds beacon, echo and ARP-reply frames, including the IP header checksum |
| `rtl/mii_tx.v` | FIFO → MII nibbles: preamble, SFD, low-nibble-first data, CRC-32 FCS, inter-frame gap |
| `rtl/mii_rx.v` | MII nibbles → FIFO: finds the SFD, rebuilds bytes, checks the FCS (residue `0xDEBB20E3`) |
| `rtl/crc32_d8.v` | Ethernet CRC-32, 8 bits per clock |
| `rtl/async_fifo.v` | Clock-domain crossing: Gray-code pointers, 2-FF synchronizers |
| `rtl/mdio_init.v` | Two MDIO writes so the PHY links at 10/100 (MII) instead of 1000 |
| `constr/kc705_echo.xdc` | KC705 pins, clocks, MII I/O timing |
| `sim/` | cocotb tests + scapy-based MII driver/monitor |
| `pc_monitor.py` | Laptop side: show beacons, type to echo, flood test (standard library only) |
| `docs/` | [How it works](docs/how_it_works.md) · [Ethernet / IP / UDP frame format](docs/frame_format.md) |

## Numbers

| | |
|---|---|
| Line rate | 100 Mb/s (MII: 4 bits × 25 MHz, both clocks from the PHY) |
| FPGA clock | 200 MHz |
| Beacon | 64 B frame, 5.76 µs on the wire, 10 per second |
| Echo | up to 64 B payload. FPGA turnaround ≈ 1 µs after the last received byte. |
| Defaults | MAC `02:00:00:00:00:01` (locally administered), IP `192.168.137.210`, UDP port 5005. All are Verilog parameters. |

## Tests

`make test` runs the whole chip (`echo_top`) with the MII pins driven and checked from Python:

- **beacons:** exact text, incrementing counter, broadcast addresses, valid IP checksum
- **arp_reply:** replies to its own IP, ignores ARP for other IPs
- **udp_echo:** payloads of 1, 11, 18, 19, 64 and 100 bytes (100 is clipped to 64). Includes the 60-byte minimum-frame padding edge.
- **ignores_junk:** bad CRC, wrong port and wrong IP produce no reply, and the next good packet still works

## Limitations (by design, to stay small)

- 10/100 MII only. No GMII/RGMII yet.
- No ICMP, so `ping` gets no reply. No DHCP: the IP address is fixed.
- The UDP checksum is sent as 0 (allowed in IPv4).
- Echoes the first 64 payload bytes. While a reply is going out, RX pauses, so long bursts can be dropped.

## Roadmap

- [ ] Hardware results on the KC705 (Wireshark capture, flood test)
- [ ] ICMP echo, so `ping` works
- [ ] Port to the Digilent Arty A7 (DP83848 MII PHY)
- [ ] UDP → register read/write bridge, to control FPGA logic from Python
- [ ] RGMII / 1 Gb/s

## Background

Written as the Ethernet bring-up step for an FPGA-controlled free-space-optics
alignment project. Contributions and board ports are welcome: open an issue or a PR.

## License

[MIT](LICENSE) © 2026 Harshvardhan Patil
