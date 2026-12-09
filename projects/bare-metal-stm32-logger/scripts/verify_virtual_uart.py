"""Run the unmodified Cortex-M4 ELF and check frames on Renode's virtual USART2."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from host.protocol import FRAME_BYTES, Message, decode, encode


def verify(renode, elf):
    build = ROOT / "build"
    build.mkdir(exist_ok=True)
    capture = build / "renode-uart.bin"
    capture.unlink(missing_ok=True)
    script = build / "renode-uart.resc"
    commands = [
        "mach create",
        f'machine LoadPlatformDescription @{ROOT / "sim/stm32f401-uart.repl"}',
        f"sysbus LoadELF @{elf}",
        f"sysbus.usart2 CreateFileBackend @{capture}",
        'emulation RunFor "0.350"',
    ]

    requests = [
        Message(kind=0x12, sequence=101),
        Message(kind=0x11, sequence=102, a=3295),
        Message(kind=0x11, sequence=103, a=2900),
        Message(kind=0x10, sequence=104, a=40),
        Message(kind=0x12, sequence=105),
        Message(kind=0x20, sequence=106),
    ]
    for request in requests:
        packet = bytearray(encode(request))
        if request.sequence == 105:
            packet[-1] ^= 1
        for byte in packet:
            commands.extend((f"sysbus.usart2 WriteChar 0x{byte:02x}",
                             'emulation RunFor "0.0005"'))
        commands.append('emulation RunFor "0.005"')
    commands.extend(('emulation RunFor "0.200"', "quit"))
    script.write_text("\n".join(commands) + "\n", encoding="utf-8")
    with (build / "renode-uart.log").open("w", encoding="utf-8") as log:
        subprocess.run([renode, "--disable-gui", "--plain", "-P", "-1", str(script)],
                       stdout=log, stderr=subprocess.STDOUT, timeout=60, check=True)

    wire = capture.read_bytes()
    assert wire and len(wire) % FRAME_BYTES == 0, "truncated or empty UART capture"
    frames = [decode(wire[i:i + FRAME_BYTES]) for i in range(0, len(wire), FRAME_BYTES)]
    acks = [f for f in frames if f.kind == 0x80]
    assert [(f.sequence, f.b, f.a, f.vref) for f in acks] == [
        (101, 0x12, 0, 3300), (102, 0x11, 0, 3295), (103, 0x11, 1, 3295),
        (104, 0x10, 0, 3295), (106, 0x20, 2, 3295),
    ], "wrong ACK payload or response to the corrupt request"

    telemetry = [f for f in frames if f.kind == 1]
    assert len(acks) + len(telemetry) == len(frames), "unexpected frame kind"
    assert len(telemetry) >= 8, "expected startup and faster periodic telemetry"
    assert [f.sequence for f in telemetry] == list(range(len(telemetry)))
    assert all((f.tick, f.a, f.b, f.dropped, f.flags) == (0, 0, 0, 0, 0x300)
               for f in telemetry), "expected stale/empty telemetry without ADC stimulus"
    assert [f.vref for f in telemetry[:3]] == [3300] * 3
    assert [f.vref for f in telemetry[3:]] == [3295] * (len(telemetry) - 3)
    period_ack = next(i for i, f in enumerate(frames) if f.kind == 0x80 and f.sequence == 104)
    assert sum(f.kind == 1 for f in frames[period_ack + 1:]) >= 5

    return {
        "scope": "Cortex-M4 firmware ELF and emulated USART2 with empty ADC input",
        "renode": subprocess.check_output([renode, "--version"], text=True).splitlines()[0],
        "elf_sha256": hashlib.sha256(elf.read_bytes()).hexdigest(),
        "wire_bytes": len(wire),
        "crc_valid_frames": len(frames),
        "telemetry_frames": len(telemetry),
        "command_responses": len(acks),
        "corrupted_requests_ignored": 1,
        "startup_reference_mv": telemetry[0].vref,
        "updated_reference_mv": telemetry[-1].vref,
        "requested_report_period_ms": 40,
        "telemetry_flags": "STALE | EMPTY",
        "wire_hex": wire.hex(),
        "limits": "The ADC register stub supplies no conversions. TIM2-to-ADC, DMA acquisition, physical UART and board measurements are outside this check.",
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--renode", default="renode")
    parser.add_argument("--elf", type=Path, default=ROOT / "build/logger.elf")
    parser.add_argument("--out", type=Path, default=ROOT / "results/virtual-uart.json")
    args = parser.parse_args()
    result = verify(args.renode, args.elf.resolve())
    report = json.dumps(result, indent=2) + "\n"
    args.out.write_text(report, encoding="utf-8")
    print(report)
