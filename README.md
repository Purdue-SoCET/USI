# Universal Serial Interface (USI)

USI is a software-configurable serial communication block developed by Purdue's System-On-Chip Extension Technologies (SoCET) team for the AFTx09 microcontroller. The project combines protocol-specific UART, SPI, and I2C control with common data-handling hardware.

Each instance runs one protocol at a time. A system with multiple USI instances can assign different protocols through software instead of fixing every instance's communication role during chip design. Sharing resources introduces additional control and selection logic, so a USI instance is not necessarily smaller than a single dedicated controller. Hardware comparisons must account for buffer capacity, supported functionality, and concurrency.

## Architecture

The semester's work includes:

- A common register interface for configuration, commands, data, and status.
- Separate TX and RX datapaths for independent transmission and reception.
- Two 16-bit shift registers, reused by the selected protocol.
- A 256-byte FIFO array with a software-configurable RX/TX partition.
- Shared datapath TX/RX bit counters, with timing and some sequencing counters retained within the protocol controllers.
- RTL testbenches and FPGA prototyping with an Urbana board and external link partners, including an RP2350-based microcontroller.

Simplified data and control flow:

```mermaid
flowchart LR
    BUS["System bus / FPGA bus exerciser"] <--> REG["Register map"]
    REG -->|TX writes| FIFO["Shared memory: logical TX and RX FIFOs"]
    FIFO -->|RX reads| REG
    FIFO --> TX["TX shift register"]
    TX --> PEER["Serial pins / external device"]
    PEER --> RX["RX shift register"]
    RX --> FIFO
    REG -.-> CTRL["Control unit and selected protocol controller"]
    CTRL -.-> TX
    CTRL -.-> RX
```

Solid arrows show the main data paths; dashed arrows show configuration/control. The register map handles parallel bus accesses. The selected controller determines when data is loaded, shifted, sampled, and committed. The shifters and counters remain clocked by the system clock; protocol timing logic generates enables and serial-clock output transitions.

**Source-revision note:** the register map below matches the 19-location RTL shared for this project. Protocol integration differs between available revisions: the local checkout enables UART/SPI and disables I2C, while a later supplied top-level includes an I2C instance with unfinished connections. Confirm the final branch's I2C integration before treating its registers as an operational interface. An available configuration register alone does not establish implemented protocol support.

## Parameters

The supplied `USI` top-level has these parameters:

| Parameter | Default | Description |
|---|---:|---|
| `FIFO_SIZE` | `256` | Total shared FIFO capacity in bytes, divided between RX and TX. |
| `CLKDIV_BITS` | `16` | Width of the clock-divider setting and associated timing state. The register map accepts widths from 4 through 32. |

`RX_FIFO_SIZE` and `TX_FIFO_SIZE` are not parameters of this version. RX/TX capacities are selected by the FIFO boundary register. The shared FIFO module separately exposes `DEPTH_BYTES`, `BUSIF_BYTES=4`, and `DP_BYTES=2`; its use inside the datapath fixes the bus and datapath ports at 32 and 16 bits respectively.

The datapath requires at least four total FIFO bytes. Actual usable configurations also depend on access sizes: a TX bus write requires room for four bytes. Board banner/echo demos using an equal reset split require at least eight total bytes to leave four bytes for TX.

## Configurable RX/TX FIFO

For total capacity `D` and boundary `B`:

- RX occupies byte addresses `0` through `B-1`, with capacity `B`.
- TX occupies byte addresses `B` through `D-1`, with capacity `D-B`.
- Reset selects `B = floor(D/2)`: 128 RX bytes and 128 TX bytes at the default depth.

| Boundary at default depth | RX capacity | TX capacity |
|---:|---:|---:|
| `0` | 0 bytes | 256 bytes |
| `64` | 64 bytes | 192 bytes |
| `128` | 128 bytes | 128 bytes |
| `192` | 192 bytes | 64 bytes |
| `256` | 256 bytes | 0 bytes |

Write the boundary to `FIFO_SPLIT` only when both queues are empty, the protocol and datapath are idle, and no FIFO access, flush, or conflicting datapath request is occurring. Unsafe requests return a bus error. Repartitioning does not move queued data and does not happen automatically when a protocol changes.

Allocating everything to one direction disables the other queue. This is useful only when the transfer can operate without that direction's buffering. The supplied SPI engine requires both a queued TX byte and available RX space, including when the transmitted byte is only used to clock in a response.

## Register Map

Offsets are byte offsets from the USI base address. All accesses use the 32-bit bus and all four byte strobes (`strobe=4'hF`). Registers are spaced four bytes apart; the field width below is the number of meaningful bits, not a requirement for 32 storage bits at every address.

`C = $clog2(FIFO_SIZE + 1)`, which is 9 at the default depth.

| Offset | Register | Field width | Access | Description |
|---|---|---:|:---:|---|
| `0x00` | MODE | 3 | R/W | `0`=idle, `1`=UART, `2`=SPI, `3`=I2C. Accepted modes depend on `SUPPORTED_MODES` in the top-level's register-map instance. Write while idle. |
| `0x04` | CLKDIV | `CLKDIV_BITS` | R/W | Protocol timing divider. UART counts cycles per bit; the supplied SPI engine counts cycles per SCLK half-period. Write while idle. |
| `0x08` | STATUS | 3 | R | `[0]` busy, `[1]` done, `[2]` aggregate protocol/FIFO error. Reading does not clear flags. |
| `0x0C` | FIFO STATUS | 4 | R | `[0]` RX empty, `[1]` RX full, `[2]` TX empty, `[3]` TX full. |
| `0x10` | DATA | 32 | W/R | Write requests a four-byte TX push. Read returns and pops up to four queued RX bytes. Earliest byte is in `[7:0]`. |
| `0x14` | FIFO FLUSH | 2 | W | `[0]` flush RX, `[1]` flush TX. Write `1`, `2`, or `3` for RX, TX, or both. |
| `0x18` | START | 1 | W | `[0]` requests a start. The supplied SPI engine exchanges one byte per accepted start; UART begins from queued TX data automatically. |
| `0x1C` | TRANSFER COUNT | 32 | R/W | Stores the requested transfer count. Unused by the supplied top-level's protocol engines. |
| `0x20` | SPI LENGTH | 6 | R/W | Stores a length value; the low-six-bit field accepts 5 through 32. The supplied SPI engine remains fixed at eight bits. |
| `0x24` | SPI CONFIG | 8 | R/W | Configuration storage; unused by the supplied SPI engine. |
| `0x28` | I2C CONFIG | 8 | R/W | Configuration storage. The supplied I2C controller uses `[0]` for direction and `[1]` for address-format selection; confirm integration and field use in the final revision. |
| `0x2C` | I2C ADDRESS | 7 | R/W | Stores a seven-bit address. The later supplied top-level does not connect this value to its I2C instance. This does not establish working 10-bit addressing. |
| `0x30` | STATUS CLEAR | 2, at `[2:1]` | W | `[1]` clear done, `[2]` clear error. Write `2`, `4`, or `6` for done, error, or both. |
| `0x34` | RX COUNT | `C` | R | Queued RX bytes. |
| `0x38` | TX COUNT | `C` | R | Queued TX bytes. |
| `0x3C` | ABORT | 1 | W | `[0]` requests cancellation. Abort is distinct from flushing the queues. |
| `0x40` | UART CONFIG | 3 | R/W | `[1:0]`: `00` none, `01` odd, `10` even parity; `11` rejected. `[2]` enables RTS/CTS flow control. Write while idle. |
| `0x44` | FIFO SPLIT | `C` | R/W | Requested RX/TX boundary, from `0` through `FIFO_SIZE`. Read returns the last accepted boundary. |
