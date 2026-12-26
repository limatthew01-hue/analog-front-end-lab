# Zybo Z7 Digital Logic & Self-Test Suite

Synchronous Verilog switch-to-LED baseline, 4 Hz clock-enable binary counter, glitch-free `488.28125 kHz` PWM LED dimmer, and an on-chip power-up/JTAG Built-In Self-Test (`BIST`) validated on live **Digilent Zybo Z7-20 (`xc7z020clg400-1`)** silicon.

![zybo-z7 Physical PWM Duty Linearity on Zybo Z7-20](results/hardware_pwm_linearity.png)

## Verification Scope & Honesty Boundary

- **What is physically measured on Zybo Z7-20 silicon (`openXC7` bitstream `zybo_demo.bit`):** `125 MHz` PL clock frequency (`125.202–125.375 MHz` measured via OpenOCD `BSCANE2` window), power-up and re-triggered 100-check `BIST` (`CRC-32 = 0xF1CB7A6F`), all 16 switch-to-LED states (`sw` virtual JTAG override -> `led[3:0]`), 4-bit counter reset/advance/hold, hardware 256-cycle PWM duty-cycle capture across all 16 brightness levels (`0..256`), and negative `CRC-8` / bad-magic rejection.
- **What is NOT tested externally:** Physical tactile button bounces / hand-toggled slide switches (`BTN0..BTN2`, `SW0..SW3`) were exercised cleanly via the JTAG virtual override mux inside `zybo_demo.v` while reading back the physical `led[3:0]` pins; no external oscilloscope probe was attached to an LED or Pmod pin.
- **Toolchain note:** Synthesis, P&R, static timing analysis, and bitstream generation ran natively via **openXC7** (`yosys` + `nextpnr-xilinx` + `prjxray`). A batch AMD **Vivado** script ([`scripts/build_vivado.tcl`](scripts/build_vivado.tcl)) and Digilent constraints ([`constraints/zybo-z7.xdc`](constraints/zybo-z7.xdc)) are included and checked against Digilent's master XDC, but Vivado (`report_utilization`, `report_timing_summary`, `report_power`) has not been executed on this Apple Silicon macOS host.

## Architecture

```mermaid
flowchart LR
    SYS["sysclk (125 MHz, K17)"] --> SYNC["2-FF ASYNC_REG Sync\n(btn[2:0], sw[3:0])"]
    JTAG["Digilent FT2232H JTAG\n(BSCANE2 USER1 0x02)"] --> BR["jtag_reg_bridge.v\nCRC-8/SMBUS 0x07\nFW_ID = 0x5A594231"]
    BR <-->|virtual overrides\n& readback regs| MUX["Mode / Override Mux"]
    SYNC --> MUX
    MUX --> SW["switch_led.v\nDirect SW->LED"]
    MUX --> CNT["counter_ce.v\n31,250,000-cycle CE (4 Hz)"]
    MUX --> PWM["pwm_led.v\n488.28 kHz, 256-step frame latch"]
    PWM --> PWMCAP["HW PWM High-Cycle Capture\n(256-clock window)"]
    SYS --> BIST["On-Chip Boot & Retrigger BIST\n(100 checks, CRC-32 0xF1CB7A6F)"]
    SW --> LED["led[3:0]\n(M14, M15, G14, D18)"]
    CNT --> LED
    PWM --> LED
```

## Hardware Setup (Digilent Zybo Z7-20)

| Item | Requirement / Setting |
| --- | --- |
| Board & Device | Digilent Zybo Z7-20 Rev. B (`xc7z020clg400-1`) |
| Clock Pin | `K17` (`LVCMOS33`, `125 MHz` Ethernet PHY ref clock; no PS/PHY reset required) |
| Jumpers | `JP5 = JTAG` (volatile SRAM configuration), `JP6 = USB` (powered via host USB) |
| Cable | Single Micro-USB data cable connected to `J12` (`FT2232H` Ch A JTAG MPSSE) |
| Constraints | [`constraints/zybo-z7.xdc`](constraints/zybo-z7.xdc) (Vivado), [`constraints/zybo-z7-openxc7.xdc`](constraints/zybo-z7-openxc7.xdc) (openXC7) |

## Reproduction Instructions

### 1. RTL Simulation (Icarus Verilog)

```sh
make sim sim_jtag
```

Runs [`sim/tb_zybo.v`](sim/tb_zybo.v) and [`sim/tb_zybo_jtag.v`](sim/tb_zybo_jtag.v) (using [`sim/sim_bscane2.v`](sim/sim_bscane2.v) to model Xilinx `BSCANE2`). Produces `ALL CHECKS PASSED`, `PASS BIST: 100/100 checks passed`, `BIST CRC-32 = 0xf1cb7a6f`, and `PASS JTAG virtual override + hardware PWM capture (0, 64, 128, 192, 256)`.

### 2. FPGA Bitstream Build

**openXC7 (verified on macOS arm64/x64):**

```sh
python ../../scripts/build_openxc7.py \
  --top zybo_demo \
  --xdc constraints/zybo-z7-openxc7.xdc \
  --out-dir build/openxc7 \
  --sources rtl/counter_ce.v rtl/pwm_led.v rtl/switch_led.v rtl/jtag_reg_bridge.v rtl/zybo_demo.v
```

**AMD Vivado (on supported Linux/Windows x86-64 Vivado hosts):**

```sh
vivado -mode batch -source scripts/build_vivado.tcl -tclargs xc7z020clg400-1
```

This writes `build/vivado/zybo_demo.bit`, `utilization.rpt`, `timing.rpt`, `power.rpt`, `drc.rpt`, and `cdc.rpt`.

### 3. Physical Hardware Validation

From the lab root (`/path/to/zybo-z7-hardware-lab`):

```sh
python hw_validate.py --projects zybo-z7
```

Programs `build/openxc7/zybo_demo.bit` via `openFPGALoader -b zybo_z7_20` and runs all 16 live JTAG/hardware checks, exporting logs, JSON/CSV, and linearity plots to `results/`.

## Resource Utilization & Static Timing (openXC7 `nextpnr-xilinx`)

Device: `xc7z020clg400-1` · Post-route build: [`results/openxc7_build_summary.json`](results/openxc7_build_summary.json) · Full report: [`results/openxc7_timing_report.txt`](results/openxc7_timing_report.txt)

| Resource | Used | Available | Utilization |
| --- | ---: | ---: | ---: |
| Slice LUTs (`SLICE_LUTX`) | 747 | 53,200 | 1.40% |
| Slice Flip-Flops (`SLICE_FFX`) | 616 | 106,400 | 0.58% |
| Carry Chains (`CARRY4`) | 58 | 13,300 | 0.44% |
| I/O Pads (`PAD`) | 12 | 125 | 9.60% |

| Clock Domain | Target | Achieved Fmax | Critical Path | WNS | Status |
| --- | ---: | ---: | --- | ---: | --- |
| `counter.clk` (`sysclk` 125 MHz) | 125.00 MHz (8.00 ns) | **127.39 MHz** (7.85 ns) | 1.38 ns logic + 6.47 ns routing | **+0.150 ns** | **PASS** |
| `u_jtag.bscan_tck` (`USER1`) | 10.00 MHz (100.00 ns) | **546.45 MHz** (1.83 ns) | 0.60 ns logic + 1.23 ns routing | **+98.17 ns** | **PASS** |

*Static timing, utilization warnings/errors: `0` warnings, `0` errors. Estimated power (`report_power`) requires Vivado execution on x86-64.*

## Simulation & Physical Validation Results

| Verification Layer | Tool / Target | Coverage & Key Measurements | Artifact Link |
| --- | --- | --- | --- |
| **RTL Unit & Top Sim** | Icarus Verilog (`tb_zybo.v`, `tb_zybo_jtag.v`) | 16 switches, counter cadence/hold/wrap, 16 PWM duty levels + frame latch, 100-check BIST (`0xF1CB7A6F`) | [`results/simulation.txt`](results/simulation.txt), [`results/pwm_samples.csv`](results/pwm_samples.csv) |
| **Live Zybo Z7-20 (`×3` Reloads)** | `openFPGALoader` + OpenOCD `BSCANE2` | **48/48 checks passed** (`16/16` × 3 runs); PL `sysclk = 125.202–125.375 MHz`; all 16 switch & 16 PWM captures (`0..256`) matched (`0` errors); intentional bad-CRC/magic rejected (`delta=2`, `0` spurious errors) | [`results/hardware_validation.txt`](results/hardware_validation.txt), [`results/hardware_validation.json`](results/hardware_validation.json), [`results/hardware_pwm_sweep.csv`](results/hardware_pwm_sweep.csv) |

## Known Limitations

1. Virtual inputs from `jtag_reg_bridge` validate all PL logic, clock enables, PWM counters, and output LED paths inside real silicon, but do not mechanically depress `BTN0..BTN2` or slide `SW0..SW3` solder joints.
2. External electrical characteristics (LED rise/fall time, electrical PWM frequency on Pmod header with a scope) were verified digitally at the `256`-cycle capture register inside the PL, not on an external oscilloscope.
3. Vivado batch implementation (`scripts/build_vivado.tcl`) and `report_power` remain to be run on a Vivado host.

## Interview Preparation Questions & Answers

1. **Why use a 250 ms clock-enable (`counter_ce`) on the 125 MHz clock instead of dividing the clock signal in logic?**
   Generating a ripple/divided fabric clock introduces a separate clock domain with high skew on general routing and creates hold/setup CDC hazards when sampled by `125 MHz` control logic. Keeping every sequential element on the single `BUFG`-routed `125 MHz` clock and asserting a 1-cycle `ce` pulse every `31,250,000` cycles avoids CDC completely and simplifies static timing closure (`127.39 MHz` vs `125.00 MHz`).
2. **How does `pwm_led.v` avoid glitches when changing duty cycles dynamically?**
   The active threshold `duty_latched` is only updated when `phase == 8'hFF` (the end of each 256-cycle PWM frame). Mid-frame duty changes take effect cleanly on the next frame boundary, preventing double pulses or short runt pulses, while reset forces `pwm_out` off immediately.
3. **Why does level 15 output `256/256` (`100%`) instead of `15/16` (`93.75%`)?**
   Standard 4-bit comparators (`phase < {level, 4'b0}`) max out at `240/256`. Special-casing `level == 15` (all ones) to hold `pwm_out` constantly high across all 256 cycles gives true `0%` off at `0` and true `100%` full-on at `15`, with uniform `level / 16` steps in between (`4->25%`, `8->50%`, `12->75%`).
4. **How do you safely bridge commands between the JTAG `TCK` clock (`u_jtag.bscan_tck`) and `125 MHz` `sysclk`?**
   `jtag_reg_bridge.v` validates the `64`-bit scan packet (magic `0xA5`, CRC-8/SMBUS `0x07`) inside `TCK`, toggles a request strobe (`tgl_tck`) while holding payload registers static, and synchronizes that toggle through a 2-FF `ASYNC_REG` CDC synchronizer + edge detector in `sysclk`, acknowledging back via `ack_tgl` so no multi-bit buses cross asynchronous clock domains without a ready/ack handshake.
