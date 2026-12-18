# ParkCore

**English** | [Türkçe](README.tr.md)

A parametric controller for a multi-level parking garage, written in synthesizable VHDL-2008. It detects
vehicle passages with sensor pairs, controls the entry and exit barriers, keeps total and per-floor occupancy,
assigns a floor to each admitted vehicle and reports sensor faults. The design is verified with self-checking
GHDL regressions and implemented out of context for a representative AMD Artix-7 device.

![Rendered 3D model of a three-floor parking garage with a spiral ramp, an entry and an exit barrier lane, and a sign at the entry](docs/images/parkcore-hero.jpg)

*Conceptual Blender visualization of the garage model the controller is designed for: one barrier-controlled
entry and exit, a shared ramp and three floors. It is an illustration, not a physical prototype; the design has
not been deployed or tested on FPGA hardware.*

## Overview

The garage has one entry and one exit. Each has a barrier and a pair of presence sensors, A and B, placed one
behind the other in the direction of travel. The floors are connected by a shared ramp, and the boundary between
the ramp and each floor has another sensor pair without a barrier. From these sensors alone the controller

- determines the direction of every passage and counts only completed passages;
- keeps the total count, the count of every floor, the number of vehicles on the ramps, an occupancy percentage
  and four occupancy levels (0–49 %, 50–79 %, 80–99 %, 100 %);
- refuses entry when the garage is full and assigns a floor to every admitted vehicle;
- never lowers a barrier while a vehicle is detected under it, and keeps both barriers raised in an emergency;
- detects implausible sensor sequences and inconsistent counts and reports them as fault flags.

The default configuration is **3 floors with 10 places each, at a 100 MHz clock**. The size and all timing
values are generics; counter widths are derived from them in `src/parkcore_pkg.vhd`.

| Generic | Default | Range | Meaning |
|---|---|---|---|
| `G_FLOORS` | 3 | 1–16 | number of floors |
| `G_FLOOR_CAPACITY` | 10 | 1–255 | places per floor |
| `G_CLK_HZ` | 100 000 000 | 1 000–10⁹, multiple of 1 000 | clock frequency |
| `G_FILTER_MS` | 20 | 1–1 000 | sensor filter time |
| `G_HOLD_OPEN_MS` | 2 000 | 1–60 000 | time the zone must stay clear before a barrier closes |
| `G_CLOSE_TRAVEL_MS` | 3 000 | 1–60 000 | time the barrier arm needs to come down |
| `G_PASSAGE_TIMEOUT_MS` | 30 000 | 1–600 000 | time limit for an unfinished passage |
| `G_RESERVATION_EN` | `false` | | optional reservation-aware floor allocation |

Generic values outside these ranges stop elaboration.

## Key Features

- **Direction-aware passage detection.** One `passage_fsm` per sensor pair (entry, exit and every floor
  boundary) recognizes the complete A→B or B→A sequence. A vehicle that turns back is not counted.
- **Barrier control with safety priority.** A raised barrier is lowered only after its zone has been clear for
  `G_HOLD_OPEN_MS`, and it reopens if a vehicle appears while it is closing.
- **Occupancy management.** Total, per-floor and ramp (transit) counts are updated together on each clock from
  completed passages, with an integrity check.
- **Floor allocation.** The least occupied floor with free space is assigned at admission; ties go to the lower
  floor. An optional reservation-aware mode is available at synthesis time.
- **Emergency mode.** Both barriers are raised and held open regardless of occupancy.
- **Fault reporting.** Six sticky fault flags and one alarm output, cleared by an acknowledge input once the
  cause has gone.
- **Registered system outputs.** The top level `parkcore_system` drives every output from a flip-flop, adds an
  entry sign (green/red) and pipelined values for floor displays.
- **Parametric and verified at the limits.** The same RTL is regression-tested from 1×1 up to 16×255.

## System Architecture

The design has a single clock, a synchronous active-high reset and only rising-edge processes.

```
parkcore_system                       top level: registered outputs, sign and display values
  parkcore_top                        verified core
    tick_generator                    1 ms tick from the system clock
    input_conditioner (x2)            2-FF synchronizer and filter for sensors; synchronizer for emergency, alarm_ack
    passage_fsm (x G_FLOORS + 2)      direction and completion of one sensor pair
    entry_gate_fsm, exit_gate_fsm     barriers and admission
    occupancy_manager                 total, per-floor and transit counts, integrity
    occupancy_status                  percentage, level, garage full
    floor_allocator                   least occupied floor, optional reservation
    fault_manager                     sticky fault flags and alarm
  output registers                    one per core output
  entry_sign                          green/red entry light, with its own passage_fsm
  floor_guidance                      display values, three pipeline stages
```

![Block diagram of the parkcore_top core in six groups: inputs, admission and barriers, passage detection, counting and occupancy, fault management and outputs, with the signals between the modules](docs/images/core-architecture-en.png)

*Core `parkcore_top`. Zone index z: 0 is the entry, 1 the exit, 2+n the boundary of floor n+1. The output
registers, `entry_sign` and `floor_guidance` of `parkcore_system` are not shown.*

### Passage detection

Each zone has two sensors, A and B (1 = vehicle present). Their meaning depends on the zone: at the entry A is
outside and B inside, at the exit A is inside and B outside, and at a floor boundary A is on the ramp side and B
on the floor side. A complete A→B passage is the filtered sequence `10 → 11 → 01 → 00` and produces a one-clock
`pass_ab` pulse; the reverse sequence produces `pass_ba`. A vehicle may stop or move back at any point without
being counted. A change that cannot belong to a single vehicle (for example `00 → 11`) raises a sequence fault
and the FSM waits in `ST_RESYNC` until both sensors are clear. A zone that makes no progress for
`G_PASSAGE_TIMEOUT_MS` raises a timeout fault.

![State diagram of passage_fsm with eight states: ST_RESYNC, ST_CLEAR, three A-to-B states and three B-to-A states, with the transitions labelled by the filtered sensor values](docs/images/passage-fsm-en.png)

*`passage_fsm`: 15 regular transitions (P1–P15) and 7 fault transitions (F1–F7). All 22 transitions are taken in
the regression and match the RTL clock by clock; together with the gate FSMs, 43 of 43 transitions are covered.*

### Barriers and admission

`entry_gate_fsm` (5 states) opens the entry barrier when a vehicle waits at A and there is free space, and
assigns its floor at the same moment. Without space it signals `entry_denied` and keeps the barrier down. A
barrier stays up while its zone is occupied and starts to close only after the zone has been clear for
`G_HOLD_OPEN_MS`; a vehicle detected during `G_CLOSE_TRAVEL_MS` reopens it. If the garage becomes full while
the barrier is already up for a vehicle, the barrier stays up and the refusal is shown by the red sign instead.
`exit_gate_fsm` (4 states) follows the same rules without admission. Both FSMs start in `ST_HOLD_OPEN` after
reset, so an arm is lowered only after its zone has been seen clear. `entry_barrier_open` and `exit_barrier_open` are
commands; the design has no arm position feedback.

### Occupancy and floor allocation

`occupancy_manager` applies all passage pulses of a clock in one step: an entry increments the total, an exit
decrements it, a floor arrival or departure moves a vehicle between the ramp and that floor. The transit count
is the total minus the sum of the floors. `count_valid` drops, and stays low until reset, if the counts become
inconsistent.

`floor_allocator` compares all floors in parallel.

- **Default (`G_RESERVATION_EN = false`).** The floor with the fewest parked vehicles and at least one free
  place is assigned; a tie goes to the lower floor. Vehicles still on the ramps are not counted, so several of
  them can be sent to the same floor.
- **Optional (`G_RESERVATION_EN = true`).** Each assignment also counts as a reservation on that floor until a
  vehicle arrives there, so a burst of arrivals is spread over the floors. Because vehicles are not identified,
  the reservation is advisory: it changes only the recommended floor, never a count, an admission or a barrier.

### Emergency and faults

While `emergency` is active, both barriers go to `ST_HOLD_OPEN` and stay raised, also when the garage is full;
passages continue to be counted and the entry sign shows red. When the input is released, each barrier closes
by the normal hold-open rule.

`fault_manager` keeps six sticky flags in `fault_flags` and combines them into `alarm`:

| Bit | Flag | Cause |
|---|---|---|
| 0 | `SEQUENCE` | invalid sensor change in a zone |
| 1 | `TIMEOUT` | a passage made no progress for `G_PASSAGE_TIMEOUT_MS` |
| 2 | `COUNT_INTEGRITY` | inconsistent counts; cleared only by reset |
| 3 | `OVER_CAPACITY` | a floor or the garage exceeds its capacity |
| 4 | `WRONG_WAY` | complete passage against the direction of the entry or exit |
| 5 | `TRANSIT` | the floors hold more vehicles than the garage total |

A flag stays set until its cause has gone and `alarm_ack` is applied.

### Registered system outputs

`parkcore_system` registers every core output, so the barrier commands are glitch-free and the output paths
are short, at the cost of one clock of latency. It adds two features beyond the core:

- `entry_sign`: green only for an admitted vehicle at the entry; red during reset, emergency, refusal, full
  garage, invalid counts, entry faults or close following. The sign only reads the core and cannot hold or
  lower a barrier.
- `floor_guidance`: per-floor occupied and free places, percentages, lamps and full flags, garage totals and the
  recommended floor, computed in three pipeline stages. `data_valid` hides all availability when the counts are
  not valid.

## Verification & Implementation

Three levels of evidence are distinguished below. All of them are simulation or static timing results; **no
FPGA board, pin assignment, bitstream or hardware test was used.**

### Behavioral simulation (GHDL 6.0.0)

Self-checking testbenches check the RTL against expected behavior, partly with reference models, and fail on
any mismatch. A run passes only
if GHDL exits with 0, the log contains exactly one `TEST_PASSED` marker and no assertion error, exception or
timeout. Negative tests check that the harness itself detects failures.

| Check | Configurations | Result |
|---|---|---|
| Regression | units and full core, 1×1 to 16×255, both allocation modes | 91/91 positive runs (68 249 176 checks); 51/51 negative tests fail as expected |
| Core tests on `parkcore_system` | core testbenches through an adapter that accounts for the output registers | 34/34 runs (7 337 094 checks) |
| Generic boundary campaign | 1–16 floors, 1–255 places, both modes | 80/80 runs (8 822 083 checks) |
| Mutation check | 39 deliberate RTL errors | 39/39 detected; unchanged design passes |
| FSM coverage | `passage_fsm`, `entry_gate_fsm`, `exit_gate_fsm` | 43/43 transitions taken; RTL equal to the specification clock by clock |

![GTKWave waveform of a normal entry: entry sensors A and B, passage state from st_clear through st_ab_start, st_ab_middle and st_ab_end back to st_clear, entry barrier states from st_closed to st_open, st_hold_open and st_closing, assigned floor 0, and total and transit counts changing from 0 to 1](docs/images/waveform-normal-entry.png)

*Normal entry, unmodified GTKWave capture of the `system_3x10` regression run (core `parkcore_top`, 3×10,
test clock 1 kHz so that 1 clock = 1 ms). The vehicle passes A then B, the barrier opens on arrival, holds
after the zone clears and closes; floor 1 (`assigned_floor = 0`) is assigned. `pass_ab` is high for a single
clock (at 200.5 ms) and is therefore barely visible in this window of about 150 ms; `total_count` and `transit_count`
change from 0 to 1 one clock later, at the marker (201.5 ms).*

### Gate-level simulation (Vivado 2022.2, XSim)

| Check | Scope | Result |
|---|---|---|
| Behavioral simulation sets in Vivado | same testbenches | 23/23 |
| Native gate-level simulation | core, Xilinx cells, post-synthesis and post-implementation, functional and timing, 3×10, 5×16, 16×255 with and without reservation | 24/24 |
| Timing replay of `parkcore_system` | routed and synthesized netlists, Xilinx cells and independent cell models | 12/12 and 12/12; no output glitch |

### Out-of-context implementation (Vivado 2022.2)

Target `xc7a35tcpg236-1` (Artix-7), chosen as a representative device; the original requirements name none.
Out of context, 100 MHz clock constraint, no I/O buffers or pin locations. Top level `parkcore_system`.

| Configuration | Purpose | WNS (ns) | WHS (ns) | LUT | FF |
|---|---|---|---|---|---|
| 3×10 | **default** | +1.685 | +0.136 | 368 | 533 |
| 3×10, reservation | optional mode | +1.774 | +0.108 | 426 | 574 |
| 5×16 | scalability | +1.426 | +0.064 | 572 | 761 |
| 5×16, reservation | scalability | +1.639 | +0.106 | 730 | 836 |
| 16×255 | generic limit | +0.293 | +0.106 | 2 241 | 1 998 |
| 16×255, reservation | generic limit | +0.005 | +0.052 | 2 900 | 2 323 |

The default configuration uses about 1.8 % of the LUTs and 1.3 % of the flip-flops of the device, with no DSP
and no block RAM. Every configuration meets setup and hold at 100 MHz, but the 16×255 margins are small and
depend on placement. In most configurations the critical path starts at the `rst` port; its input delay is an
interface assumption (max 4.9 ns, min 1.9 ns after the clock edge), not a measured board value, and outputs are
unconstrained.

## Getting Started

### Verified toolchain

| Tool | Version | Required for | Status |
|---|---|---|---|
| Windows 11, Windows PowerShell | 5.1 | regression script | verified |
| GHDL | 6.0.0, mcode backend, Windows build | all behavioral simulation | verified |
| Python | 3.11 | mutation, FSM check and replay scripts | verified |
| matplotlib | 3.10 | FSM diagram output of `fsm_artifacts.py` only | verified |
| GTKWave | 3.3.100 | optional; views in `tb/waves/` | verified |
| AMD Vivado ML Standard | 2022.2 | synthesis, implementation, gate-level simulation | verified (see below) |

Other operating systems, GHDL versions or backends, PowerShell 7 and other Vivado versions have not been
tested. The Python scripts and GHDL are cross-platform in principle, but no run outside Windows has been made.

### Locating GHDL

GHDL is not bundled. The scripts look for it in this order: the `-Ghdl` parameter (`run_regression.ps1` only),
the `GHDL` environment variable, `.tools/ghdl-6.0.0/bin/ghdl.exe` in the repository, then `PATH`.
`ghwdump.exe` (used by `fsm_artifacts.py`) is found through `GHWDUMP`, the same `.tools` folder, the folder of
GHDL, or `PATH`. The parameter, environment variable and `PATH` lookups have been tested; the `.tools`
fallback has not.

### Behavioral regression

From the repository root in PowerShell:

```powershell
$env:GHDL = 'C:\path\to\ghdl\bin\ghdl.exe'   # or pass -Ghdl, or put ghdl on PATH

# All unit and core tests, including the negative tests (about 6 minutes on the verified machine)
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_regression.ps1

# Only tests whose name contains "passage"
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_regression.ps1 -Filter passage

# Core tests against parkcore_system; the 16x255 cases need the longer limit
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_regression.ps1 -System -WallClockSeconds 900

# 80 runs at the generic limits
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_regression.ps1 -Boundary

# Deliberate RTL errors must all be detected
python scripts/mutation_check.py

# FSM check against the waveforms of the last regression run (run the regression first)
python scripts/fsm_artifacts.py --check
```

Each run ends with `REGRESSION PASSED` or `REGRESSION FAILED` and writes logs, waveforms and `summary.txt` to
`build/regression/`, `build/system/` or `build/boundary/`. The default wall-clock limit is 120 s per test run.
**The two maximum-size system cases, `system_16x255` and `system_16x255_res`, exceed it in `-System` mode and
require `-WallClockSeconds 900`**; with the default limit they are reported as failed because of the timeout,
not because of the design. The mutation result is written to `build/mutation/result.txt`.

### Synthesis and implementation (optional)

The Vivado results above were produced with these scripts from RTL and constraint files that differ from
these only in source comments, in the original development environment; the Vivado flows have not been re-run from this repository. Run them from
the repository root with Vivado 2022.2 on `PATH`, use `-log` and do not redirect the output of `vivado.bat`:

```powershell
# parkcore_system, default 3x10, without a project (results in build/vivado/default_3x10/)
mkdir build/vivado
vivado -mode batch -nojournal -log build/vivado/vivado.log -source scripts/vivado_build.tcl

# Vivado projects with all configurations and simulation sets (delete vivado/ first if it exists)
vivado -mode batch -nojournal -nolog -source scripts/create_vivado_project.tcl
vivado -mode batch -nojournal -log build/vivado_project.log -source scripts/verify_vivado_project.tcl
```

`verify_vivado_project.tcl` runs every simulation set, design run and gate-level simulation and runs for
tens of minutes; `-tclargs sim|runs|gate` runs one part. The gate-level replay scripts (`gate_replay.py`,
`system_replay.py`, `gate_timing_rerun.ps1`, `xsim_crosscheck.ps1`, `gate_cell_check.py`) need the netlists that
these Vivado flows produce and cannot run from a fresh clone alone.

## Technical Documentation

| Path | Content |
|---|---|
| `src/` | synthesizable VHDL-2008, 14 files; `parkcore_pkg.vhd` holds types, widths and constants |
| `tb/` | self-checking testbenches `tb_<unit>.vhd`, shared support package and adapters |
| `tb/gate/` | Verilog timing replay benches and independent cell models |
| `tb/waves/` | saved GTKWave (`.gtkw`) and Vivado (`.wcfg`) waveform views |
| `constraints/` | `parkcore_top.xdc` (clock, false paths into synchronizers), `parkcore_ooc.xdc` (out-of-context clock and reset input delay) |
| `scripts/` | regression, mutation, FSM check, Vivado and replay scripts |
| `docs/images/` | figures used in this README |
| `docs/reports/` | technical reports (PDF) in English and Turkish |
| `vhdl_ls.toml` | library mapping for the VHDL language server (editor analysis only) |

Source comments are in Turkish; identifiers, file names and commands are in English. Some comments cite
codes from the private development records, such as design decisions (`D-0xx`) and assumptions (`A08`,
`A09`), and planning documents under `docs/` that are not part of this repository. The technical reports
describe the design assumptions and the main design decisions, but do not list these codes.

The technical reports cover requirements, architecture, FSM design, timing, verification and implementation
results in detail:

- [Technical report (English, PDF)](docs/reports/ParkCore_Technical_Report_EN.pdf)
- [Teknik rapor (Türkçe, PDF)](docs/reports/ParkCore_Technical_Report_TR.pdf)

## Known Limitations

- **No hardware validation.** The design has not run on an FPGA. Timing ends at the module ports of an
  out-of-context implementation on a representative device; a board design needs its own pin, I/O and reset
  constraints.
- **Two sensors cannot separate every vehicle.** If the gap between two vehicles is shorter than the A–B
  spacing, the zone never becomes clear between them and they are counted as one, without an alarm. This
  sensor trace is identical to that of a single vehicle reversing further than the spacing and moving on again,
  and two bumper-to-bumper vehicles look like one long vehicle, so two sensors cannot tell these cases apart.
  A vehicle shorter than the A–B spacing is not counted. Measured in a separate tailgating experiment; the red
  sign cannot physically stop a vehicle.
- **No vehicle identification.** Vehicles are counted, not identified. The assigned floor is a recommendation;
  the controller cannot know which floor a vehicle actually takes, and without reservation several vehicles on
  the ramps can be sent to the same floor. `OVER_CAPACITY` reports when a floor exceeds its capacity.
- **Undetectable sensor faults.** A sensor that stays permanently inactive is not detected in every situation.
- **Barrier outputs are commands.** There is no arm position feedback.
- **Recommended floor is not live availability.** The display recommendation is the floor of the last admission.
- **Small timing margins at 16×255.** The maximum-size configurations meet 100 MHz with small,
  placement-dependent margins (+0.005 ns with reservation), set by the reset path into the occupancy counters.
- **Reset assumptions.** `rst` must be synchronous to `clk`; a board design would add a reset synchronizer and
  must recheck the reset input timing.
- **No formal verification.** Correctness is supported by simulation, mutation testing and static timing
  analysis, not by formal proof.
- **License.** No license has been selected yet; until one is added, all rights are reserved.
