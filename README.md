# FPGA USB – USB 2.0 Full-Speed CDC (Virtual COM Port) Device in VHDL

A self-contained USB 2.0 **full-speed (12 Mb/s)** device core written in plain VHDL. It enumerates as a standard **CDC ACM** (Communications Device Class, Abstract Control Model) device, so Windows, Linux and macOS see it as a serial port (COMx, `/dev/ttyACMx`, `/dev/cu.usbmodem…`) using their built-in drivers. No external USB PHY or vendor IP is needed: the FPGA drives D+ and D− directly.

On the FPGA side it presents two simple byte FIFOs (transmit and receive), the host's line-coding settings (baud rate, data bits, parity, stop bits) and the RTS/DTR control lines. You can put a UART, a command interpreter or any other logic behind it.

---

## Learn to build it from scratch

🎓 **Udemy course: [Build a USB CDC Device in VHDL – From Scratch on an FPGA](https://www.udemy.com/course/usb-cdc-device-design-in-vhdl-from-first-principles/)**

Want to understand how every part of this core works? The course walks you through designing a USB full-speed CDC device in VHDL from first principles, from the bit-level transceiver and enumeration through to a working virtual COM port.

The course takes you very close to the design in this repository. Since it was recorded, the repository has gained further improvements, such as retries, flow control, data-toggle checking and `SERIAL_STATE` notifications. Use the course to learn how it all works, and this repository as the latest reference design.

---

## Contents

- [Learn to build it from scratch](#learn-to-build-it-from-scratch)
- [Features](#features)
- [Block diagram](#block-diagram)
- [Source files](#source-files)
- [USB_Top_Level interface](#usb_top_level-interface)
- [USB device description](#usb-device-description)
- [How it works](#how-it-works)
- [Protocol robustness](#protocol-robustness)
- [Hardware requirements](#hardware-requirements)
- [Building](#building)
- [Simulation](#simulation)
- [Testing on a PC](#testing-on-a-pc)
- [Customising](#customising)
- [Known limitations](#known-limitations)

---

## Features

- USB 2.0 full-speed device, 48 MHz single clock domain
- CDC ACM virtual COM port with no custom host driver needed
- Bit-level transceiver in VHDL: NRZI encoding/decoding, bit stuffing/unstuffing, sync and EOP handling, CRC16 generation
- Receiver re-aligns its sampling point on every line transition, so it tolerates host clock offsets
- Chapter 9 standard requests and CDC class requests (see [Supported requests](#supported-requests))
- Bulk IN/OUT data endpoint with 64-byte transmit and receive FIFOs
- **Flow control:** OUT packets are NAKed when the receive FIFO is full, so no data is lost when the FPGA side is slow
- **Retries:** packets are only committed when the host ACKs them, and lost packets are re-sent with the same data and data toggle
- Data-toggle checking on bulk OUT, so retried packets are not stored twice
- CDC `SERIAL_STATE` notifications for UART framing, parity and overrun errors
- Default line coding of 115200 baud, 8N1, until the host sets one
- Descriptors (device, configuration, strings) held in a small ROM and easy to edit

---

## Block diagram

```mermaid
flowchart LR
    subgraph Host["USB host (PC)"]
    end

    subgraph Core["USB_Top_Level"]
        RX["USB_RX<br/>(Sync, USB_RX_BIT_SAMPLER)<br/>NRZI decode, unstuff, packetise"]
        TX["USB_TX<br/>(ShiftRegister x2, USBCRC16)<br/>NRZI encode, stuff, CRC16, EOP"]
        SM["Protocol state machine<br/>(tokens, handshakes, control transfers,<br/>data toggles, retries)"]
        ROM["Descriptor_ROM"]
        TXF["tx_fifo<br/>(fifo_simple + packer)"]
        RXF["rx_fifo<br/>(fifo_simple + unpacker)"]
    end

    subgraph User["Your FPGA logic"]
    end

    Host <-- "D+ / D-" --> RX
    Host <-- "D+ / D-" --> TX
    RX --> SM
    SM --> TX
    ROM --> SM
    SM --> RXF
    TXF --> SM
    RXF -- "rx_fifo_rd_*" --> User
    User -- "tx_fifo_wr_*" --> TXF
    SM -- "UART settings, RTS/DTR" --> User
    User -- "bOverrun / bParity / bFraming" --> SM
```

---

## Source files

| File | Entity | Purpose |
|---|---|---|
| `USB_Top_Level.vhd` | `USB_Top_Level` | Core top level: packet filtering, protocol state machine, data toggles, control-transfer handling, FIFO and ROM instances |
| `PKG_USB.vhd` | `PKG_USB` (package) | PIDs, request codes, descriptor types, `USB_BUFFER_SIZE`, sync field, reset time |
| `USB_RX.vhd` | `USB_RX` | Receiver: input synchronisers, J/K/SE0 detection, USB bus-reset detection, packet assembly, `rx_new_message_rdy` |
| `USB_RX_SAMPLER.vhd` | `USB_RX_BIT_SAMPLER` | 4× oversampling bit recovery, NRZI decoding, bit unstuffing, re-alignment on every transition |
| `Sync.vhd` | `Sync` | Configurable flip-flop synchroniser chain for the D+/D− inputs |
| `USB_TX.vhd` | `USB_TX` | Transmitter: sync + PID + data + CRC16 + EOP, NRZI encoding, bit stuffing, output enable |
| `USB_Crc.vhd` | `USBCRC16` | CRC16 (x¹⁶ + x¹⁵ + x² + 1) generator used by the transmitter |
| `ShiftRegister.vhd` | `ShiftRegister` | Loadable shift register with bit counter (data and CRC shifting in `USB_TX`) |
| `Descriptor_ROM.vhd` | `Descriptor_ROM` | Device, configuration, interface, CDC functional, endpoint and string descriptors |
| `tx_fifo.vhd` | `tx_fifo` | Byte FIFO that packs up to `USB_BUFFER_SIZE` bytes into one bulk IN packet |
| `rx_fifo.vhd` | `rx_fifo` | Unpacks a received bulk OUT packet into a byte FIFO; reports `ready` when a full packet fits |
| `fifo_simple.vhd` | `fifo_simple` | Generic synchronous FIFO (overflow/underflow protected, exposes fill `level`) |
| `HardwareTestFixture.vhd` | `HardwareTestFixture` | Example FPGA top level: 25 → 48 MHz PLL, reset extender, USB core, and a loopback that echoes received bytes back to the PC |
| `TestBenchDriver.vhd` | `TestBenchDriver` | Simulation "host": sends tokens/setup/data packets and checks the device's replies |

`HardwareTestFixture` also uses a `PLL` entity (25 MHz in, 48 MHz out) generated with the FPGA vendor's PLL IP. It isn't part of the core.

---

## USB_Top_Level interface

All signals are synchronous to `clk_48MHz`.

| Port | Dir | Width | Description |
|---|---|---|---|
| `nrst` | in | 1 | Asynchronous active-low reset |
| `clk_48MHz` | in | 1 | 48 MHz clock (4 samples per full-speed bit). Must be within ±0.25 % (USB spec) |
| **Transmit (FPGA → PC)** | | | |
| `tx_fifo_wr_en` | in | 1 | Write `tx_fifo_wr_data` into the transmit FIFO (only when `tx_fifo_full = '0'`) |
| `tx_fifo_wr_data` | in | 8 | Byte to send to the PC |
| `tx_fifo_full` | out | 1 | Transmit FIFO is full; do not write |
| **Receive (PC → FPGA)** | | | |
| `rx_fifo_empty` | out | 1 | `'0'` when at least one received byte is available |
| `rx_fifo_rd_data` | out | 8 | Oldest received byte. Valid from the clock **after** `rx_fifo_empty` goes low, and one clock after each pop |
| `rx_fifo_rd_en` | in | 1 | Pulse for one clock to consume the byte on `rx_fifo_rd_data` |
| **Line coding (from host)** | | | |
| `UARTBaudRate` | out | 32 | `dwDTERate` in baud (default 115200) |
| `UARTStopBits` | out | 8 | `bCharFormat`: 0 = 1, 1 = 1.5, 2 = 2 stop bits |
| `UARTParity` | out | 8 | `bParityType`: 0 none, 1 odd, 2 even, 3 mark, 4 space |
| `UARTDataBits` | out | 8 | `bDataBits`: 5, 6, 7, 8 or 16 (default 8) |
| **Control lines (from host)** | | | |
| `rts` | out | 1 | RTS from `SET_CONTROL_LINE_STATE` |
| `dtr` | out | 1 | DTR from `SET_CONTROL_LINE_STATE` (most terminals raise it when the port is opened) |
| **UART status (to host)** | | | |
| `bOverrun` | in | 1 | Pulse (or level) on a UART overrun error |
| `bParity` | in | 1 | Pulse (or level) on a UART parity error |
| `bFraming` | in | 1 | Pulse (or level) on a UART framing error |
| **USB bus** | | | |
| `usb_dp` | inout | 1 | USB D+ |
| `usb_dm` | inout | 1 | USB D− |

The error inputs are latched internally until the host has been sent, and has acknowledged, a `SERIAL_STATE` notification carrying them. A one-clock pulse is enough.

### Minimal usage

```vhdl
USB_Device : entity work.USB_Top_Level
port map
(
    nrst            => usb_nrst,
    clk_48MHz       => clk_48MHz,

    tx_fifo_wr_en   => tx_wr_en,
    tx_fifo_full    => tx_full,
    tx_fifo_wr_data => tx_data,

    rx_fifo_rd_en   => rx_rd_en,
    rx_fifo_empty   => rx_empty,
    rx_fifo_rd_data => rx_data,

    UARTBaudRate    => baud_rate,
    UARTDataBits    => data_bits,
    UARTStopBits    => stop_bits,
    UARTParity      => parity,

    rts             => rts,
    dtr             => dtr,

    bOverrun        => uart_overrun,
    bParity         => uart_parity_err,
    bFraming        => uart_framing_err,

    usb_dp          => USB_DP,
    usb_dm          => USB_DM
);
```

`HardwareTestFixture.vhd` is a complete working example. It echoes every byte received from the PC back to the PC, and it only moves a byte when the receive FIFO has data **and** the transmit FIFO has room.

---

## USB device description

### Identity

| Field | Value |
|---|---|
| USB version | 2.0 (`bcdUSB = 0x0200`), full speed |
| Class | CDC (`bDeviceClass = 0x02`) |
| VID / PID | `0x16D0` / `0x145D` |
| `bcdDevice` | 1.00 |
| Manufacturer string | `FPGA` |
| Product string | `FPGA USB` |
| Serial number string | `123` |
| Power | Bus powered, 100 mA (`bMaxPower = 0x32`) |
| Configurations | 1 |

### Interfaces and endpoints

| Interface | Class | Endpoint | Type | Max packet | Use |
|---|---|---|---|---|---|
| 0 – Communication | CDC, ACM subclass | EP0 | Control | 8 | Enumeration, CDC class requests |
| | | EP2 IN (`0x82`) | Interrupt, 16 ms | 16 | `SERIAL_STATE` notifications |
| 1 – Data | CDC Data | EP1 OUT (`0x01`) | Bulk | 8 (`USB_BUFFER_SIZE`) | PC → FPGA data |
| | | EP1 IN (`0x81`) | Bulk | 8 (`USB_BUFFER_SIZE`) | FPGA → PC data |

The configuration descriptor (67 bytes) also includes the CDC Header (CDC 1.10), Call Management, ACM (`bmCapabilities = 0x02`: line coding, control line state, serial state) and Union functional descriptors.

### Supported requests

| Request | Behaviour |
|---|---|
| `GET_DESCRIPTOR` (device, configuration, string 0–3) | Served from `Descriptor_ROM` in 8-byte packets, limited to `wLength`, with a trailing zero-length packet when needed |
| `GET_DESCRIPTOR` (device qualifier) | STALL (full-speed-only device) |
| `SET_ADDRESS` | New address takes effect after the status stage is ACKed |
| `SET_CONFIGURATION` / `GET_CONFIGURATION` | Stores/returns the configuration value; resets the EP1/EP2 data toggles to DATA0 |
| `GET_STATUS` | Returns `0x0000` |
| `GET_INTERFACE` | Returns 0 (no alternate settings) |
| `CLEAR_FEATURE`, `SET_FEATURE`, `SET_INTERFACE`, `SET_DESCRIPTOR` | Accepted, no action |
| CDC `SET_LINE_CODING` / `GET_LINE_CODING` | Stores/returns baud rate, stop bits, parity, data bits |
| CDC `SET_CONTROL_LINE_STATE` | Updates `rts` / `dtr` |
| Anything else | Protocol STALL in the data or status stage |

---

## How it works

### Receiver (`USB_RX`, `USB_RX_BIT_SAMPLER`)

1. D+ and D− are synchronised to `clk_48MHz` and decoded into a differential state (J/K) and SE0.
2. A J→K transition at the start of the sync field starts reception. Each bit is sampled 2 clocks after the line transition (mid-bit). The sampling point is **re-aligned on every transition**, so clock differences can only build up for at most 7 bits (bit stuffing guarantees a transition at least that often).
3. Bits are NRZI-decoded and stuffed bits are removed.
4. Bits are collected into `rx_message` (sync, PID and up to `USB_BUFFER_SIZE` data bytes). At the end of packet, `rx_new_message_rdy` pulses, but only if the sync byte was valid.
5. SE0 for longer than 2.5 µs is detected as a **USB bus reset**, which resets the whole core (including the device address).

### Packet filtering (`USB_Top_Level`)

- The receiver also hears everything the device transmits. All received packets are ignored from the start of each transmission until 32 clocks after it completes.
- SOF packets are ignored. ACK, NAK and STALL handshakes are decoded separately.
- Token address and endpoint are extracted. A token and its data packet are only acted on if the address matches the device's address.

### Protocol state machine (`USB_Top_Level`)

The state machine handles each token addressed to the device:

- **SETUP** → receive the 8-byte setup packet (DATA0 only), ACK it and decode the request. A SETUP is accepted in **any** state and abandons any control transfer in progress.
- **IN on EP0** → data stage (descriptors, line coding, status, …) or status-stage zero-length packet.
- **OUT on EP0** → data stage (`SET_LINE_CODING`) or status stage.
- **OUT on EP1** → store the packet in the RX FIFO and ACK it (or NAK it if the FIFO can't take a full packet).
- **IN on EP1** → send up to 8 bytes from the TX FIFO, or a zero-length packet if it's empty.
- **IN on EP2** → send a `SERIAL_STATE` notification if a UART error is pending, otherwise NAK.

Bulk and interrupt tokens that arrive in the middle of a control transfer are serviced, and the control transfer then carries on.

### Transmitter (`USB_TX`, `USBCRC16`, `ShiftRegister`)

1. The message (PID + data) is loaded with the sync byte into a shift register.
2. CRC16 is calculated over the data bits using a 16-bit look-ahead, so the CRC is ready when the data finishes.
3. Bits are NRZI-encoded with bit stuffing (a 0 after six 1s) and driven from internal D+/D− registers. The packet ends with two bit times of SE0 and one bit of J, and then the bus is released.
4. Outside packets the outputs are tristated. Reset never drives the bus.

### FIFOs

- `tx_fifo` packs bytes into a bulk IN packet: it collects bytes until 8 are available or the FIFO runs empty, then offers that packet. A FIFO word is only released when the host ACKs the packet.
- `rx_fifo` writes the data bytes of an accepted OUT packet into a byte FIFO one by one. Its `ready` output is high when the FIFO is idle and has room for a full packet.
- `fifo_simple` ignores writes when full and reads when empty, so a misbehaving user can't corrupt its state.

---

## Protocol robustness

| Situation | Behaviour |
|---|---|
| Host doesn't ACK an IN packet (CRC error, lost packet) | Nothing is committed: FIFO word kept, descriptor position restored, data toggle unchanged. The host's retry gets the identical packet |
| Device's ACK to an OUT packet is lost | The host retries with the same data toggle; the device ACKs again but discards the duplicate |
| PC sends faster than the FPGA reads | OUT packets are NAKed until the RX FIFO has room; the host retries later |
| Descriptor length is a multiple of 8 and shorter than `wLength` | A zero-length packet ends the data stage |
| Unsupported request | STALL is sent in reply to the next token of that request, never unsolicited |
| OUT to a non-existent endpoint | The device waits for the data packet, then STALLs |
| New SETUP during a control transfer | The old transfer is abandoned and the new one starts |
| ACKs meant for other devices (behind a hub) | Ignored; only an ACK to the device's own packet toggles its data PID |
| Received packet with a corrupt sync byte | Ignored |

---

## Hardware requirements

- **Clock:** 48 MHz with an accuracy of at least ±0.25 %. A crystal oscillator plus a PLL is fine; `HardwareTestFixture` uses a 25 MHz oscillator and a PLL.
- **D+ pull-up:** a full-speed device must have a **1.5 kΩ pull-up from D+ to 3.0–3.6 V**. This is how the host detects the device. If the pull-up is switchable (e.g. from an FPGA pin), the host only sees the device once the FPGA is ready.
- **I/O:** 3.3 V LVCMOS/LVTTL on D+ and D−.
- **Recommended Quartus assignments** for `usb_dp` / `usb_dm`: *Fast Output Register = ON* and *Fast Output Enable Register = ON*, to keep the skew between D+ and D− small.

---

## Building

The design files are plain VHDL and compile as VHDL-93 or VHDL-2008. Quartus (Lite/Standard) is the tested flow:

1. Add all the `.vhd` files above (plus your PLL) to the project, all compiled into library `work`.
2. Use `HardwareTestFixture` as the top level, or instantiate `USB_Top_Level` in your own design.
3. Constrain the 25 MHz input clock. The PLL output clock is derived automatically, and the D+/D− inputs are asynchronous: they go through the `Sync` synchronisers.
4. Assign the pins, and set the fast output register options above.

`TestBenchDriver.vhd` uses VHDL-2008 (unconstrained arrays of `std_logic_vector`), so compile the simulation with `-2008`.

---

## Simulation

`TestBenchDriver` acts as the USB host. It contains its own `USB_TX` and `USB_RX` instances and procedures such as:

- `SendTokenPacket(PID, Address, Endpoint)`
- `SendSetupRequestDataPacket(bmRequestType, bRequest, wValue, wIndex, wLength)`
- `SendDataOutPacket(Data [, PID])`
- `SendACK`
- `WriteToTxFIFO(Byte)`, `ReadDataFromRXFIFO`
- `StoreRxMessageIntoByteArray(Array, StartIndex)`

The default sequence:

1. `SET_ADDRESS` to address 1
2. `GET_DESCRIPTOR` (device), read in three IN transactions
3. EP1 OUT with 4 bytes, then a check of the RX FIFO contents
4. Writing 4 bytes into the TX FIFO and reading them back with an EP1 IN

A testbench top level connects `TestBenchDriver` to `USB_Top_Level` (D+/D− with weak `'H'`/`'L'` idle levels) and generates the 48 MHz clock and reset.

Useful extra cases:

- **Missing ACK:** skip `SendACK` after an IN, send the IN again, and check that the same bytes and data PID come back.
- **Flow control:** send nine 8-byte OUT packets without reading. Expect eight ACKs and one NAK.
- **ZLP descriptor:** read string 3 with `wLength = 0xFF`. Expect 8 bytes, then a zero-length packet.
- **Data toggle:** send the same OUT packet twice with the same PID. It should be stored only once.
- **SERIAL_STATE:** pulse `bFraming`, then IN on EP2. Expect `A1 20 00 00 00 00 02 00 10 00`.

---

## Testing on a PC

### Serial port

- **Windows 10/11:** the inbox `usbser.sys` driver binds automatically. The device appears as *USB Serial Device (COMx)*. The product string ("FPGA USB") shows under Device Manager → Properties → Details → *Bus reported device description*.
- **Linux:** `cdc_acm` binds automatically → `/dev/ttyACM0`. `dmesg` and `lsusb -v -d 16d0:145d` show the descriptors.
- **macOS:** appears as `/dev/cu.usbmodem…`.

With `HardwareTestFixture`, anything typed in a terminal (PuTTY, Tera Term, `screen`, `minicom`, …) is echoed back. The baud rate setting doesn't matter for the loopback itself; it's reported on `UARTBaudRate`.

### Low-level (chapter 9) tests on Windows

Tools that send raw control requests need the **WinUSB** driver instead of `usbser.sys`:

1. Run [Zadig](https://zadig.akeo.ie), choose *Options → List All Devices*, select **FPGA USB (16D0 145D)**, choose **WinUSB** and click *Replace Driver*. The COM port disappears while WinUSB is bound.
2. Run the descriptor/control-request tests.
3. To get the COM port back: Device Manager → *Uninstall device* (tick *delete the driver*), then unplug and re-plug.

On Linux, libusb-based tools can detach `cdc_acm` temporarily, so no driver swap is needed.

---

## Customising

| What | Where |
|---|---|
| VID / PID / `bcdDevice` | `Descriptor_ROM.vhd`, entries 8–13. Use a VID/PID you are allowed to use |
| Strings (manufacturer, product, serial) | `Descriptor_ROM.vhd` string descriptors (UTF-16LE, `bLength` = 2 + 2 × characters), **and** the matching `descriptor_size` in `SM_PROCESS_SETUP_REQUEST` (`USB_Top_Level.vhd`) |
| Bus power | `Descriptor_ROM.vhd` entries 27 (`bmAttributes`) and 28 (`bMaxPower`, 2 mA units) |
| Default line coding | Reset branch of `USB_State_Machine` in `USB_Top_Level.vhd` |
| FIFO depths | `DEPTH` generics of `TxFIFO` / `RxFIFO` in `USB_Top_Level.vhd` (power of 2) |
| Bulk packet size | `USB_BUFFER_SIZE` in `PKG_USB.vhd`. It sets the bulk wMaxPacketSize, the FIFO packet width and the RX buffer. Full speed allows 8, 16, 32 or 64 |

When you change a descriptor, check that its `bLength`/`wTotalLength`, the ROM address and `descriptor_size` all agree. On Windows, a changed descriptor may need the device to be uninstalled once, because Windows caches device information.

---

## Known limitations

- **No CRC check on received packets.** Corrupted OUT/SETUP data is accepted (rare on a short direct cable). CRC5 on tokens isn't checked either.
- **No suspend/resume handling** and no remote wakeup. The device doesn't reduce its current draw when the bus is suspended.
- `CLEAR_FEATURE(ENDPOINT_HALT)` / `SET_FEATURE` are accepted but have no effect; endpoints are never halted.
- CDC `SEND_BREAK` and other optional ACM requests are not supported (they are STALLed).
- Bulk IN returns a zero-length packet, rather than a NAK, when the TX FIFO is empty.
- Up to 4 string descriptors (index decoded from 2 bits) and 256 bytes of descriptor ROM.
- Full speed only. Low speed and high speed are not supported.
- With the default 8-byte bulk packets, throughput is well below the full-speed maximum. Increase `USB_BUFFER_SIZE` if you need more.
