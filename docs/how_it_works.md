# How eth_echo works

## Power-up
1. **Power-on reset** (1 ms).
2. **PHY reset** (Marvell 88E1111, 20 ms), then a 5 ms wake-up.
3. **MDIO** (2-wire management bus, 2.5 MHz) does two register writes:
   - reg9 = `0x0000`: stop advertising 1000 Mb/s
   - reg0 = `0x9200`: reset and restart auto-negotiation

   Check both against the 88E1111 datasheet for your board.
4. **Auto-negotiation:** the PHY and the link partner settle on **100 Mb/s full duplex**.
   The network side of the FPGA stays in reset until the MDIO writes finish.

## Transmit path (beacon / echo / ARP reply)
1. `eth_echo` picks what to send next. A pending ARP reply or echo goes before a due beacon.
2. It computes the IPv4 header checksum in 2 clock cycles, then writes the frame
   bytes into an async FIFO at 200 MHz (one byte per clock, pausing if the FIFO is full).
3. `mii_tx` runs on the PHY's 25 MHz `TX_CLK`. It sends the preamble and SFD, then each
   byte as two nibbles (low first), updating the CRC-32 as it goes. Then it appends the
   FCS (least significant byte first) and waits at least 24 nibble-times (the
   inter-frame gap).
4. The PHY encodes the nibbles for the cable (100BASE-TX: 4B5B, scrambling, MLT-3, 125 Mbaud).

The FIFO is filled 16× faster than MII drains it, so it can't run empty mid-frame.

## Receive path
1. The PHY recovers the clock and data from the cable and drives `RXD[3:0]`, `RX_DV`
   and `RX_ER` on its own 25 MHz `RX_CLK`.
2. `mii_rx` (input flops in the IOBs) waits for the SFD, rebuilds bytes and runs the
   CRC over the whole frame including the FCS. A good frame leaves the residue
   `0xDEBB20E3`. It also marks a frame bad on `RX_ER`, a runt (< 64 B) or a FIFO overflow.
3. The bytes cross into the 200 MHz domain through the RX async FIFO, each with
   `last` and `bad` flags.
4. `eth_echo` stores the first 128 bytes. When the frame ends:
   - bad → dropped (LED2)
   - ARP request for our IP → ARP reply queued
   - IPv4 (header length 5), protocol UDP, our MAC/IP, destination port 5005, length
     consistent → echo queued, with addresses swapped and up to 64 B of payload
   - anything else → ignored
5. While a reply is waiting or being sent, RX reading pauses. The echo payload is read
   straight from the receive buffer, so it must not be overwritten mid-send.

## Clock domains
| Clock | Source | Used by |
|---|---|---|
| `sys_clk` 200 MHz | KC705 LVDS oscillator | `eth_echo`, MDIO, LEDs |
| `mii_rx_clk` 25 MHz | PHY (recovered from the cable) | `mii_rx` |
| `mii_tx_clk` 25 MHz | PHY | `mii_tx` |

Every crossing goes through `async_fifo` (Gray-coded pointers, `ASYNC_REG`
synchronizers) or a 2-FF reset synchronizer. The XDC declares the three clocks
asynchronous.

## Timing numbers
| | |
|---|---|
| One byte on MII | 80 ns |
| Minimum frame (64 B + 8 B preamble) | 5.76 µs |
| Inter-frame gap | 0.96 µs |
| Beacon load on the link | ≈ 0.006 % |
| FPGA turnaround (last RX byte → first TX nibble) | ≈ 1 µs |
| PC round trip seen by Python | ~0.1–1 ms (dominated by the OS) |
