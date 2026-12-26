# Zybo Motor Speed Controller

Fixed-point `50 Hz` PI DC motor controller with `20 kHz` PWM, 4-edge quadrature encoder decoding, CRC-8 UART command/telemetry protocol, latched safety fault interlocks, and a physical **Digilent Zybo Z7-20 (`xc7z020clg400-1`) Hardware-in-the-Loop (HIL)** self-validation suite.

![zybo-motor-controller Physical FPGA HIL Step & Load-Rejection Response](results/hardware_hil_step_response.png)

## Verification Scope & Honesty Boundary

- **What was physically validated on live Zybo Z7-20 silicon (`openXC7` bitstream `motor_top.bit`):** Full real-time execution at **`125.10–125.24 MHz`** of the actual synthesizable control and serial RTL — 6-byte `CRC-8` `uart_tx` command injector -> `serial_link` `uart_rx` parser -> `50 Hz` fixed-point `pi_controller` (`DSP48E1` + parallelized saturation logic) -> `20 kHz` `pwm` (`6,250` clocks/period, `90%` max cap) -> hardware PWM high-cycle monitor -> 4-edge `quadrature` decoder -> 12-byte `CRC-8` `uart_tx` telemetry stream checked by an on-chip UART RX monitor with an atomic 3-word register snapshot.
- **On-chip HIL boundary:** Because no external Pololu #5133 geared motor, DRV8833 H-bridge, external motor PSU, or Pmod USB-UART adapter was connected to the Pmod pins, closed-loop feedback and `90 RPM` load disturbance steps were driven on-chip by [`rtl/hil_motor_plant.v`](rtl/hil_motor_plant.v) (running the switched-PWM first-order rotor physics at `125 MHz`) and routed internally into `serial_link.rx`. The switched external Pololu motor, electrical DRV8833 current/thermal behavior, and external Pmod pins were **not** electrically loaded.
- **Toolchain note:** `openXC7` (`yosys` + `nextpnr-xilinx` + `prjxray`) closed static timing at **`127.16 MHz`** with `0` warnings/`0` errors and built [`motor_top.bit`](build/openxc7/motor_top.bit). [`scripts/build_vivado.tcl`](scripts/build_vivado.tcl) and [`constraints/zybo-z7.xdc`](constraints/zybo-z7.xdc) are packaged for AMD Vivado, which was not run natively on Apple Silicon macOS.

## Architecture

```mermaid
flowchart LR
    JTAG["OpenOCD JTAG USER1\n(jtag_reg_bridge.v\nFW_ID = 0x5A4D5452)"] -->|cmd 0x09| INJ["6B CRC-8 UART TX\n(115200 baud)"]
    JTAG -->|HIL ctrl 0x08:\narm, faults, 90 RPM load| HIL
    INJ -->|eff_uart_rx| SL["serial_link.v\nCRC-8 RX Parser &\n20 Hz Telemetry TX"]
    SL -->|cmd_valid, target, enable, clear| CORE["motor_core.v\nWatchdog, Stall & Reverse Faults\nQ28 Speed + /4 Filter"]
    CORE --> PI["pi_controller.v\n50 Hz Fixed-Point Q8 PI\nAnti-Windup Hold & Parallel Sat"]
    PI -->|duty_permille 0..900| PWM["pwm.v\n20 kHz, 6250 cycles/frame"]
    PWM -->|motor_in1| HIL["hil_motor_plant.v\nSwitched-PWM 1st-Order Plant +\nFault Injectors (external absent)"]
    PWM -->|motor_in1| PWMMON["HW PWM High-Cycle Capture\n(reg 0x11)"]
    HIL -->|quad A/B| QUAD["quadrature.v\n2-FF Sync + Illegal State Detect"]
    QUAD --> CORE
    SL -->|12B CRC-8 UART TX| MON["On-Chip UART RX Verifier\n& Atomic Snapshot 0x0E..0x10"]
    MON --> JTAG
```

## Timing Closure & Bug-Fix Engineering Log (15 ps -> +136 ps Closure + Race Fix)

Converting the controller from `46.88 MHz` (initial unpipelined synthesis) to `127.16 MHz` deterministic `--seed 1` closure on openXC7 required systematic critical-path optimization without breaking any cycle-accurate `1`-tick PI or RTL testbench assertion:

1. **Removed high-fanout combinational reset (`por != 255`)**: Replaced with registered `por_reset_r` and duplicated `reset_r` / `reset_hil_r` flip-flops in `motor_top.v`.
2. **Eliminated combinational 11-byte UART TX CRC chain**: Moved `tx_crc <= crc_byte(tx_crc, tx_data)` from `tx_state == 0` (through an 11:1 `packet[tx_index]` mux) into `tx_state == 1` once `tx_data` is registered — freeing `~1,085` bit-clocks of Slack while keeping identical wire output.
3. **Parallelized `pi_controller.v` saturation & distributed `gain * target` arithmetic**: Rewrote `(target*10 - measured) * gain` as `(integral - meas_ext * gain) + (target_rpm * gain*10)` and computed shifted bounds (`t_u_ge_sat = t_u_term - SAT_LIM_U`) in parallel with `candidate_u` so overflow detection uses only MSB sign bit `!sat_ge_diff[25]`, removing two back-to-back 26-bit `CARRY4` comparators.
4. **Pipelined `motor_core.v` speed filter & `hil_motor_plant.v`**: Added 3-stage `rpm_pipe_s1..s3` in `motor_core.v` and 3-cycle scaling pipeline in `hil_motor_plant.v`.
5. **Fixed live hardware packet tearing race caught during 3x regression**: Iteration 2 of the first 3x hardware regression flagged `uart_telemetry_packets crc_ok=False` despite `bad_crc_cnt=0` because the 20 Hz UART stream updated `last_pkt_w0..w2` in between separate JTAG scans of `0x0E`, `0x0F`, and `0x10`. Added atomic `snap_pkt_w1` / `snap_pkt_w2` capture triggered on `bus_rd_en && bus_addr == 7'h0E`, eliminating tearing completely (`33/33` checks passed across all 3 subsequent reloads).

## Hardware Setup

| Connection / Setting | Value |
| --- | --- |
| Current Self-Test Mode (HIL) | Digilent Zybo Z7-20 only (`JP5 = JTAG`, `JP6 = USB`, single Micro-USB cable on `J12`) — zero external wires required |
| Future External Motor Bench | See [`docs/hardware.md`](docs/hardware.md) & [`docs/wiring.svg`](docs/wiring.svg): external DRV8833 + Pololu #5133 (`JA1/JA2` PWM, `JB1..JB3` encoder & driver fault, separate motor power supply, external 3.3 V Pmod USB-UART on `JE1/JE2`). **Never power a motor from a Pmod pin.** |
| Protocol Framing | [`docs/protocol.md`](docs/protocol.md) — 6-byte RX commands (`0xA5` + `CRC-8/SMBUS`) & 12-byte TX telemetry (`0x5A` + `CRC-8/SMBUS`, `115200 8N1`) |

## Reproduction Instructions

### 1. Python Model Tests & Icarus Verilog RTL Regression

```sh
python scripts/run_checks.py
python scripts/report.py
```

Runs `19` Python unit tests (`0.004s`) and `9` Icarus Verilog testbenches (`tb_pwm` @ 1000 & 6250 cycles, `tb_quadrature`, `tb_pi` across 541 fixed-point vectors, `tb_core`, `tb_serial`, `tb_top`, `tb_closed_loop`, and `tb_hil_jtag` including atomic JTAG telemetry packet snapshot verification).

### 2. Bitstream Build

**openXC7 (verified natively on Apple M1 macOS):**

```sh
python ../../scripts/build_openxc7.py \
  --top motor_top \
  --xdc constraints/zybo-z7-openxc7.xdc \
  --out-dir build/openxc7 \
  --sources rtl/uart.v rtl/serial_link.v rtl/pwm.v rtl/quadrature.v \
            rtl/pi_controller.v rtl/motor_core.v rtl/hil_motor_plant.v \
            rtl/jtag_reg_bridge.v rtl/motor_top.v
```

**AMD Vivado (on x86-64 Vivado workstation):**

```sh
vivado -mode batch -source scripts/build_vivado.tcl -tclargs xc7z020clg400-1
```

### 3. Live FPGA Hardware Validation

From the lab root:

```sh
python hw_validate.py --projects zybo-motor-controller
```

## Resource Utilization & Static Timing (openXC7 `nextpnr-xilinx`)

Device: `xc7z020clg400-1` · Summary: [`results/openxc7_build_summary.json`](results/openxc7_build_summary.json) · Critical paths: [`results/openxc7_timing_report.txt`](results/openxc7_timing_report.txt)

| Resource | Used | Available | Utilization |
| --- | ---: | ---: | ---: |
| Slice LUTs (`SLICE_LUTX`) | 2,345 | 53,200 | 4.41% |
| Slice Flip-Flops (`SLICE_FFX`) | 1,891 | 106,400 | 1.78% |
| Carry Chains (`CARRY4`) | 309 | 13,300 | 2.32% |
| DSP Blocks (`DSP48E1`) | 12 | 220 | 5.45% |
| I/O Pads (`PAD`) | 14 | 125 | 11.20% |

| Clock Domain | Target | Achieved Fmax | Critical Path | WNS | Status |
| --- | ---: | ---: | --- | ---: | --- |
| `core.clk` (`sysclk` 125 MHz) | 125.00 MHz (8.00 ns) | **127.16 MHz** (7.86 ns) | 3.47 ns logic + 4.39 ns routing (`watchdog_count` compare) | **+0.136 ns** | **PASS** |
| `u_jtag.bscan_tck` (`USER1`) | 10.00 MHz (100.00 ns) | **561.80 MHz** (1.78 ns) | 0.57 ns logic + 1.21 ns routing | **+98.22 ns** | **PASS** |

*0 warnings, 0 errors. Note: Vivado `report_utilization`, `report_timing_summary`, and `report_power` are scripted in [`scripts/build_vivado.tcl`](scripts/build_vivado.tcl) but unexecuted without a local Vivado installation.*

## Simulation vs. Physical Validation Results

- **RTL & Python Simulation** ([`results/verification.txt`](results/verification.txt), [`results/report.md`](results/report.md), [`results/closed_loop.svg`](results/closed_loop.svg)): `19/19` Python tests + `9/9` Icarus Verilog TBs pass (`tb_hil_jtag`: `297.1` -> `299.2` RPM after load disturbance, `duty=416->477`‰, `uart_good=27`, `uart_bad=0`).
- **Live Zybo Z7-20 Physical HIL (`×3` Reloads)** ([`results/hardware_validation.txt`](results/hardware_validation.txt), [`results/hardware_hil_step_response.csv`](results/hardware_hil_step_response.csv)):
  - **33/33 hardware checks passed** (`11/11` × 3 full reloads); measured PL clock `125.098–125.243 MHz`.
  - **300 RPM Step + 90 RPM Load Step:** Tracks to `291.9 RPM` (`2919.0` rpm×10) before load, rejects `90 RPM` load at `295.0 RPM` (`2950.2` rpm×10) by raising PI PWM duty `410.4 -> 472.0`‰.
  - **Hardware PWM Duty Monitor:** Measured `2,956` HIGH cycles per `6,250`-cycle (`20 kHz`) PWM frame (`expected 2,956 ± 15`).
  - **CRC-8 UART Stream:** Received `45` real `12`-byte `0x5A` telemetry frames over `115200` baud loopback (`bad_crc=0`, atomic snapshot `crc_ok=True`, `target=300`, `rpm_x10=2948`).
  - **Latched Fault Interlocks:** Driver fault (`0x01`), illegal quadrature transition (`0x08`), and stall timeout (`0x04`) all forced immediate PWM `duty=0` coast, held latch when fault cleared while armed, and cleared only after physical arm (`eff_arm`) dropped low and a `STOP + CLEAR` CRC-8 frame arrived.

## Known Limitations

1. Physical motor inertia, friction nonlinearity, DRV8833 switching dead-time, and real optical/magnetic encoder jitter were not tested because no external motor/driver rig is attached.
2. External Pmod `UART` (`JE1/JE2`) pins require an external 3.3 V USB-UART adapter; the Zybo Z7-20's on-board FT2232H Channel B UART wires to Zynq PS `MIO48/49`, not PL pins.
3. Control mode is unidirectional PWM/coast (`motor_in2 = 0`); regenerative braking and current-loop sensing are out of scope.

## Interview Preparation Questions & Answers

1. **Why require disarm (`!arm`), `cmd_target == 0`, `cmd_enable == 0`, AND `cmd_clear == 1` to clear a fault latch?**
   Auto-clearing a latched over-current or stall fault just because the transient disappeared risks restarting a jammed or shorted motor unexpectedly while enabled. Enforcing a two-factor hardware/software safety interlock guarantees the operator has disabled both the command setpoint (`STOP`) and the hardware enable toggle (`!arm`) before re-energizing the H-bridge.
2. **How did you avoid multi-cycle combinational division in the 50 Hz speed estimator and PI controller?**
   Fixed-point division by constant `CPR_MILLI` (`SPEED_K_Q28`) and division by `5` (`RECIP_5_Q16 = 13108`) are replaced at elaboration/compile time with scaled unsigned/signed constant multiplications and arithmetic right shifts, mapping cleanly onto Xilinx `DSP48E1` / shift-add structures (`12 DSP48E1` total across controller and HIL plant).
3. **Why did multi-word JTAG reads of the UART telemetry buffer flake occasionally across long regression runs, and how did you fix it?**
   Sequential 32-bit reads over USB-JTAG take several milliseconds, allowing the 20 Hz hardware UART monitor to overwrite `last_pkt_w0..w2` mid-read, tearing words across packet N and packet N+1 so the software CRC-8 check failed. Latching `snap_pkt_w1 <= last_pkt_w1` and `snap_pkt_w2 <= last_pkt_w2` atomically on the exact `sysclk` cycle `0x0E` (`w0`) is read makes all three 32-bit words strictly consistent without needing to pause UART reception.
4. **How can a 26-bit PI pipeline close timing above 125 MHz on XC7Z020 without changing 1-cycle tick latency?**
   By restructuring `(target*10 - measured)*gain` into parallel `(integral - measured*gain)` and shifted constant thresholds `(target*gain*10 - SAT_LIM_U)`, the overflow flag reduces to the sign bit of an adder computed concurrently with `candidate_u`, eliminating sequential comparator `CARRY4` delay while keeping exact fixed-point equivalence across all `541` reference test vectors.
