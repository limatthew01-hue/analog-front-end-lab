# Zybo Z7 digital logic

Switch-to-LED control, a four-bit counter, and a PWM LED dimmer for the Digilent Zybo Z7-20.

This source package is a new reference implementation prepared for Matthew Li's engineering portfolio. It covers the three exercises described in his resume; it is not an archive of his original board project. RTL simulation passes. This version has not been synthesized, implemented, or tested on a physical board. The manufacturer board photo on the website is not a photograph of a completed build.

## Target and controls

- Board: Zybo Z7-20, Rev. B pin mapping.
- Device: `xc7z020clg400-1` (from Digilent's board definition).
- Clock: external 125 MHz PL clock on K17, constrained to 8 ns.
- No processor subsystem, SDK/Vitis, or board-file installation is required for this RTL project.

| Control | Behavior |
| --- | --- |
| No mode button | LD0–LD3 follow SW0–SW3. |
| Hold BTN1 | LD0–LD3 display a binary counter, 4 increments/s. |
| Hold BTN2 | All LEDs show PWM; SW3 is the most significant duty bit. |
| BTN1 + BTN2 | Reserved; LEDs off. |
| BTN0 | Reset counter and PWM; LEDs off while held. |

The count is retained when counter mode is released. Returning to counter mode starts a fresh tick interval. PWM runs continuously; entering its display mode does not restart its phase. The first frame after reset is off.

## Design

`switch_led.v` is a combinational baseline. `counter_ce.v` uses a 31,250,000-cycle enable at 125 MHz rather than a divided fabric clock. `pwm_led.v` uses a 256-cycle phase counter and captures a duty setting only when the frame wraps. `zybo_demo.v` synchronizes the physical inputs and selects the displayed output.

The PWM frequency is nominally 488.28125 kHz. Level 0 is 0%; levels 1–14 give `level / 16`; level 15 is explicitly 100%. In particular, 4, 8, and 12 give 25%, 50%, and 75%. This preserves true off and full-on endpoints. The frequency is calculated from the design clock, not measured on hardware.

Two-flop input synchronizers have `ASYNC_REG` attributes. They reduce metastability risk, but do not debounce the switches/buttons or make simultaneous multi-bit changes atomic. Mode buttons are interpreted as held states, not counted edges. Let switches settle before observing a duty level. The FPGA register initial values generate a brief startup reset; this depends on the AMD/Xilinx FPGA configuration behavior.

## Reproduce the simulation

Install Icarus Verilog (tested with version 12.0) and GNU Make, then run from this directory:

```sh
make sim
```

Success ends with `ALL CHECKS PASSED`. The self-checking testbench checks:

- all 16 switch combinations;
- counter reset, four-cycle tick spacing, 15-to-0 wrap, disabled hold, resume, and a one-cycle divider;
- all 16 PWM levels over a complete frame, including 0%/100%;
- a duty change during a frame, ensuring the current pulse is unchanged;
- synchronized top-level mode selection, reset priority, counter display, full-on PWM, and reserved mode.

The counter divider is reduced to 4 in simulation. The top-level hardware default remains 31,250,000. The simulation writes `build/zybo.vcd`, `build/simulation.log`, and `build/pwm_samples.csv`. Open the VCD in GTKWave if desired. The `results/` files are the recorded passing run; the website's PWM plot comes from that CSV. These are digital simulation results, not device measurements or a metastability analysis.

## Create the Vivado project

With Vivado on the PATH, run from this directory:

```sh
vivado -mode batch -source scripts/create_project.tcl
```

Open `build/vivado/zybo_digital_logic.xpr`. The script adds the RTL and constraints and selects `zybo_demo` as top. Run synthesis and implementation. Inspect the timing summary, clock report, CDC report, and DRCs. Confirm all ports are constrained and review the asynchronous input exceptions before generating a bitstream. Do not infer timing closure or resource use from the RTL simulation.

The constraints exclude the asynchronous input path only as far as the first synchronizer stage; the synchronizer register-to-register path remains timed. Ordinary external synchronous I/O delays are not applicable to the mechanical switches and visual LED loads in this demo.

Use Hardware Manager to connect by USB/JTAG and program the generated bitstream. BTN0 is the user button, not PROGB or PS-SRST. No flash programming or processor application is included.

## Board verification still to do

1. In switch mode, check each switch and its corresponding LED.
2. Hold BTN1: verify LD0 is the least significant bit, the count advances every 250 ms, wraps after 15, and BTN0 clears it. Release and resume to check count retention.
3. Hold BTN2: check levels 0, 4, 8, 12, and 15. Expected brightness steps are off, 25%, 50%, 75%, and fully on; perceived brightness will not be linear.
4. For an electrical PWM measurement, expose the internal PWM on a correctly constrained spare output in a separate measurement build. This package routes it only to the on-board LEDs. Record the measured period and duty before adding an oscilloscope result to the portfolio.
5. Save the Vivado timing/utilization reports, board revision, tool version, and photographs from the actual build.

## Sources

- [Digilent Zybo Z7 reference manual](https://digilent.com/reference/_media/reference/programmable-logic/zybo-z7/zybo-z7_rm.pdf): PL clock, switches/buttons, LEDs. The 125 MHz clock comes from the Ethernet PHY and is disabled if that PHY is held in hardware reset; this design does not drive PHY reset.
- [Digilent master XDC](https://github.com/Digilent/digilent-xdc/blob/master/Zybo-Z7-Master.xdc): pin assignments, compatible with Z7-20 and Z7-10 Rev. B. The selected device in the project script is specifically Z7-20.
- [Digilent board definition](https://github.com/Digilent/vivado-boards/blob/master/new/board_files/zybo-z7-20/A.0/board.xml): part name.

Digilent's MIT notice is retained in `DIGILENT_LICENSE.txt` for the adapted board constraints. The surrounding portfolio uses HTML5 UP Strata under its separate CC BY 3.0 license.

## Reproduction on December 8, 2026

Icarus Verilog 12.0 passed all five reported check groups: all 16 switch
mappings, the counter, all 16 PWM duty levels, frame-boundary updates and
reset, and top-level mode integration. Re-run with `make sim` and compare
against [the saved simulator output](results/simulation.txt). The testbench
uses reduced divider values for simulation and drives virtual board inputs.
On-board behavior and Vivado timing closure are pending.
