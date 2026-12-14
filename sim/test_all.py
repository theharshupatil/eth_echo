"""pytest runner for eth_echo (cocotb + Icarus).  cd sim && python3 -m pytest -q test_all.py"""
import os
from pathlib import Path
import pytest
from cocotb_tools.runner import get_runner

SIM = Path(__file__).resolve().parent
RTL = SIM.parent / "rtl"
TESTS = SIM / "tests"
WAVES = os.environ.get("WAVES", "0") == "1"


def run(name, sources, toplevel, test_module, parameters=None, testcase=None):
    runner = get_runner("icarus")
    build_dir = SIM / "sim_build" / name
    runner.build(sources=sources, hdl_toplevel=toplevel, parameters=parameters or {},
                 build_dir=build_dir, always=True, timescale=("1ns", "1ps"), waves=WAVES)
    results = runner.test(hdl_toplevel=toplevel, test_module=test_module, build_dir=build_dir,
                          test_dir=TESTS, waves=WAVES, testcase=testcase,
                          results_xml=str(build_dir / f"results_{testcase or name}.xml"),
                          extra_env={"PYTHONPATH": str(TESTS)})
    from cocotb_tools.check_results import get_results
    total, failed = get_results(results)
    assert failed == 0, f"{failed} of {total} cocotb tests failed in {name}"


# echo_top has only a power-on reset, so each scenario gets a fresh simulation
@pytest.mark.parametrize("case", ["beacons", "arp_reply", "udp_echo", "ignores_junk"])
def test_echo_top(case):
    params = dict(RST_CYCLES=10, PHY_RST_CYCLES=20, PHY_WAKE_CYCLES=20, MDC_DIV=2,
                  BEACON_CYCLES=4000, LOCAL_IP=0xC0A8000A, LOCAL_MAC=0x020000000001)
    srcs = [RTL / f"{n}.v" for n in ("crc32_d8", "async_fifo", "mii_tx", "mii_rx",
                                     "mdio_init", "eth_echo", "echo_top")]
    run("echo_top", srcs + [SIM / "stubs" / "IBUFDS.v"], "echo_top", "test_echo", params,
        testcase=case)
