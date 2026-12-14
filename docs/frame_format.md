# Ethernet / IPv4 / UDP frame format

The layers are nested like envelopes: an **Ethernet frame** carries an **IPv4
packet**, which carries a **UDP datagram**, which carries the data. Each layer adds
a header and ignores what's inside.

```
| Preamble+SFD | Ethernet header | IPv4 header | UDP header | data      | padding  | FCS |
     8 B             14 B            20 B          8 B        0–1472 B   to 60 B    4 B
               |<--------------- built by eth_echo (min 60 B) ---------------->|
 (mii_tx adds the preamble/SFD at the start and the FCS at the end)
```

Examples below use the beacon `KC705 #0000002A\r\n` (17 B).

## Ethernet (layer 2): which device on this wire
| Offset | Size | Field | Beacon |
|---|---|---|---|
| — | 7 + 1 | Preamble `55`×7, SFD `D5` | clock sync + start marker |
| 0 | 6 | Destination MAC | `ff:ff:ff:ff:ff:ff` (broadcast) |
| 6 | 6 | Source MAC | `02:00:00:00:00:01` |
| 12 | 2 | EtherType | `0800` IPv4 (`0806` ARP) |
| 14 | 46–1500 | Payload | the IPv4 packet |
| end | 4 | FCS (CRC-32), least significant byte first | |

The minimum frame is 64 B including the FCS, so shorter payloads are zero-padded.
On MII each byte is sent as two nibbles, **low nibble first**.

## IPv4 (layer 3): which host
| Offset | Size | Field | Beacon |
|---|---|---|---|
| 14 | 1 | Version 4, header length 5 words | `45` |
| 15 | 1 | DSCP / ECN | `00` |
| 16 | 2 | Total length (IP + UDP + data) | 45 |
| 18 | 2 | Identification | +1 per packet |
| 20 | 2 | Flags / fragment offset | `0000` |
| 22 | 1 | TTL | 64 |
| 23 | 1 | Protocol | 17 = UDP |
| 24 | 2 | Header checksum: one's-complement sum of the 10 header words, inverted | computed |
| 26 | 4 | Source IP | 192.168.137.210 |
| 30 | 4 | Destination IP | 255.255.255.255 |

## UDP (layer 4): which program
| Offset | Size | Field | Beacon |
|---|---|---|---|
| 34 | 2 | Source port | 5005 |
| 36 | 2 | Destination port | 5005 |
| 38 | 2 | Length (8 + data) | 25 |
| 40 | 2 | Checksum | 0 = unused (allowed in IPv4) |
| 42 | … | Data | `KC705 #0000002A\r\n` |

Total: 42 B of headers + 17 B of data = 59 B, padded to 60, plus the 4 B FCS = **64 B**.

## ARP (no IP layer)
EtherType `0806`, with a 28 B body: *"who has IP X? tell MAC/IP Y"*, and the reply
*"IP X is at MAC Z"*. A PC uses it to learn the FPGA's MAC before sending UDP to it.

| Offset | Size | Field |
|---|---|---|
| 14 | 2 | Hardware type `0001` (Ethernet) |
| 16 | 2 | Protocol type `0800` |
| 18 | 1+1 | Address sizes `06`, `04` |
| 20 | 2 | Op: 1 = request, 2 = reply |
| 22 | 6+4 | Sender MAC, sender IP |
| 32 | 6+4 | Target MAC, target IP |

## UDP vs TCP
UDP adds only ports and a length: send it and hope it arrives. TCP sits in the same
place but adds a connection handshake, sequence numbers, acknowledgements and
retransmission, so delivery is reliable and in order. That's much more logic, so
this test uses UDP.
