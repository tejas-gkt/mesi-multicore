# ECP5 results

yosys `synth_ecp5 -abc9`, then nextpnr on an LFE5U-45F (speed grade 6), seeds 1, 2, 3.
Bus pins are registered by `synth/synth_top.sv`, whose flip-flops are included. Post-route timing, no hardware run.

| Variant | LUT4 | Carry (CCU2C) | Flip-flops | LUT RAM (DPR16X4) | Block RAM | Multipliers | Fmax per seed (MHz) |
|---|---:|---:|---:|---:|---:|---:|---:|
| One hart | 9,044 | 556 | 3,077 | 258 | 7 | 4 | 36.4, 39.7, 41.7 |
| Two harts | 18,452 | 1,082 | 5,825 | 508 | 14 | 8 | 35.0, 34.0, 36.0 |
