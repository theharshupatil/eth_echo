"""echo_top end to end: MII pins <-> scapy. Beacon every 4000 clk (20 us) here."""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import Timer
from scapy.all import Ether, IP, UDP, ARP, Raw
from common import MiiDriver, MiiMonitor, with_fcs, sig

FPGA_MAC, FPGA_IP = "02:00:00:00:00:01", "192.168.0.10"
PC_MAC, PC_IP = "02:00:00:00:00:02", "192.168.0.20"


async def setup(dut):
    Clock(dut.sysclk_p, 5, unit="ns").start()
    dut.sysclk_n.value = 0
    Clock(dut.phy_tx_clk, 40, unit="ns").start()
    Clock(dut.phy_rx_clk, 40, unit="ns").start()
    drv = MiiDriver(dut.phy_rx_clk, dut.phy_rxd, dut.phy_rx_dv, dut.phy_rx_er)
    mon = MiiMonitor(dut.phy_tx_clk, dut.phy_txd, dut.phy_tx_en)
    await Timer(10, unit="us")                       # reset + MDIO writes (~3 us here) done
    return drv, mon


def parsed(mon):
    return [Ether(f[:-4]) for f in mon.frames]


def check_ip_udp(p):
    ip, u = p[IP], p[UDP]
    c = ip.chksum
    del ip.chksum
    assert Ether(bytes(p))[IP].chksum == c, "IP header checksum"
    assert u.chksum == 0, "UDP checksum is sent as 0 (unused)"
    assert ip.len == 20 + u.len, "IP total length = 20 + UDP length"


@cocotb.test()
async def beacons(dut):
    drv, mon = await setup(dut)
    await Timer(110, unit="us")
    assert not mon.errors, mon.errors
    ps = [p for p in parsed(mon) if UDP in p]
    assert len(ps) >= 4, f"only {len(ps)} beacons"
    for n, p in enumerate(ps):
        assert p.dst == "ff:ff:ff:ff:ff:ff" and p[IP].dst == "255.255.255.255"
        assert p[IP].src == FPGA_IP and p[UDP].sport == 5005 and p[UDP].dport == 5005
        assert p[UDP].len == 8 + 17 and p[IP].len == 28 + 17
        data = bytes(p[UDP].payload)[:17]
        assert data == f"KC705 #{n:08X}\r\n".encode(), data
        check_ip_udp(p)
    assert len({p[IP].id for p in ps}) == len(ps), "IP ID increments"


@cocotb.test()
async def arp_reply(dut):
    drv, mon = await setup(dut)
    req = Ether(src=PC_MAC, dst="ff:ff:ff:ff:ff:ff") / ARP(
        op=1, hwsrc=PC_MAC, psrc=PC_IP, pdst=FPGA_IP)
    drv.send(with_fcs(bytes(req)))
    await Timer(30, unit="us")
    r = [p for p in parsed(mon) if ARP in p]
    assert len(r) == 1, r
    a = r[0][ARP]
    assert r[0].dst == PC_MAC and a.op == 2 and a.hwsrc == FPGA_MAC and a.psrc == FPGA_IP
    assert a.hwdst == PC_MAC and a.pdst == PC_IP
    # ARP for someone else: no reply
    drv.send(with_fcs(bytes(Ether(src=PC_MAC, dst="ff:ff:ff:ff:ff:ff") / ARP(
        op=1, hwsrc=PC_MAC, psrc=PC_IP, pdst="192.168.0.99"))))
    await Timer(30, unit="us")
    assert len([p for p in parsed(mon) if ARP in p]) == 1


@cocotb.test()
async def udp_echo(dut):
    drv, mon = await setup(dut)
    for msg in (b"1", b"hello fpga\n", b"x" * 18, b"y" * 19, bytes(range(64)), b"z" * 100):
        n0 = len(mon.frames)
        pkt = Ether(src=PC_MAC, dst=FPGA_MAC) / IP(src=PC_IP, dst=FPGA_IP) / \
            UDP(sport=54321, dport=5005) / Raw(msg)
        drv.send(with_fcs(bytes(pkt)))
        await Timer(40, unit="us")
        echoes = [p for p in parsed(mon)[n0:] if UDP in p and p[UDP].dport == 54321]
        assert len(echoes) == 1, f"echo for {msg!r}: {len(echoes)}"
        p = echoes[0]
        exp = msg[:64]
        assert p.dst == PC_MAC and p[IP].dst == PC_IP and p[IP].src == FPGA_IP
        assert p[UDP].sport == 5005 and p[UDP].len == 8 + len(exp)
        assert bytes(p[UDP].payload)[:len(exp)] == exp
        check_ip_udp(p)
    assert not mon.errors, mon.errors
    assert sig(dut.led) >= 0


@cocotb.test()
async def ignores_junk(dut):
    """Bad FCS, wrong port, wrong IP: no echo. A good one afterwards still works."""
    drv, mon = await setup(dut)
    base = Ether(src=PC_MAC, dst=FPGA_MAC) / IP(src=PC_IP, dst=FPGA_IP)
    bad = bytearray(with_fcs(bytes(base / UDP(sport=1111, dport=5005) / Raw(b"bad"))))
    bad[-1] ^= 0xFF
    drv.send(bytes(bad))
    drv.send(with_fcs(bytes(base / UDP(sport=1112, dport=5006) / Raw(b"port"))))
    drv.send(with_fcs(bytes(Ether(src=PC_MAC, dst=FPGA_MAC) / IP(src=PC_IP, dst="192.168.0.11") /
                            UDP(sport=1113, dport=5005) / Raw(b"ip"))))
    await Timer(60, unit="us")
    assert not [p for p in parsed(mon) if UDP in p and p[UDP].dport in (1111, 1112, 1113)]
    drv.send(with_fcs(bytes(base / UDP(sport=1114, dport=5005) / Raw(b"ok"))))
    await Timer(40, unit="us")
    assert [p for p in parsed(mon) if UDP in p and p[UDP].dport == 1114]
