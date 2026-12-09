# Engineering project verification

December 8, 2026. Source revision before the verification update:
`d34704844967d0086809ae1d0472a7ae2f03236c`. The Zybo digital design
was imported from portfolio revision `5297976987cf284865fa2394d8c576f68fec461a`.

| Project | Reproduced result | Run or artifact |
| --- | --- | --- |
| [Analog Front-End Lab](../README.md) | 19 tests passed. The Python model gives a 1.592 kHz cutoff and a simulated signal-to-interference change from 7.96 to 29.95 dB. ngspice AC and transient checks passed. | `make test spice`; [metrics](metrics.json) |
| [Sensor-interface PCB](../projects/sensor-interface-pcb/) | KiCad 9 found zero errors, zero unconnected pads and four library-footprint mismatch warnings. PCB pads, the exported schematic netlist and the design manifest matched across 36 connections in 10 nets. The 401-point ideal-buffer ngspice check reproduced a 15.9 Hz nominal cutoff. | [KiCad 9 report](../projects/sensor-interface-pcb/results/drc-kicad9.txt); `make analyze` from the project directory |
| [STM32 sensor logger](../projects/bare-metal-stm32-logger/) | ARM cross-build and 16 host cases passed. Host replay recovered 50 telemetry frames from 500 synthetic ADC pairs without a CRC or averaging mismatch. Renode captured 14 CRC-valid USART2 frames from the target ELF, including five command responses. | `make all test replay`; [Renode command and capture](../projects/bare-metal-stm32-logger/#virtual-stm32-uart-check) |
| [Zybo motor controller](../projects/zybo-motor-controller/) | 19 Python tests and 7 RTL testbenches passed, plus a repeat of the PWM test at the production divider. 541 fixed-point vectors and 1,001 duty settings passed. The RTL loop returned within 2% of 300 RPM in 1.04 s after a modeled load step. | `python scripts/run_checks.py` then `python scripts/report.py`; [metrics](../projects/zybo-motor-controller/results/metrics.json) |
| [Sensor signal classifier](../projects/sensor-signal-classifier/) | 16 tests passed. Logistic regression classified 319/320 held-out synthetic records. At 5 dB SNR it achieved 36.56% accuracy versus 70.63% for the rules baseline. | `python -m unittest discover -s tests -v` then `python sensor_ml.py train --out results`; [noise sweep](../projects/sensor-signal-classifier/results/noise_sweep.csv) |
| [Zybo digital design](../projects/zybo-z7/) | Five RTL check groups passed, including all 16 switch patterns and all 16 PWM levels. | `make sim`; [simulator output](../projects/zybo-z7/results/simulation.txt) |

Toolchain: Python 3.12.16, NumPy 2.3.5, scikit-learn 1.8.0, Icarus
Verilog 12.0, ngspice 44.2, KiCad 9.0.2, GNU Arm Embedded GCC 14.2.1,
Renode 1.17.1. These checks used host test inputs, computer models, and
CAD project files. Hardware timing, fabricated PCB behavior, physical
motor performance and STM32 ADC/DMA acquisition remain unmeasured.
