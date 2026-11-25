# Factorial bench report: run 1 AC rows with the battery rerun (2026-11-23)

- runs: 128
- excluded: 20 runs where the Defender state read back disagreed with the one set (left out of every cell and interval below)
- source: ac rows from 2026-11-22-factorial-run1.csv
- source: battery rows from 2026-11-23-factorial-battery-rerun.csv
- MB/s is 10^6 bytes per second. Intervals are 95% percentile block-bootstrap intervals of the mean difference (4000 resamples, seed 1), each within the other factors' levels. The resampling unit is the sub-block (power x Defender state x sub-block), the unit the design randomises; Defender and power effects resample each side's sub-blocks independently, tool and affinity effects resample the shared sub-blocks jointly. With 2 sub-blocks per Defender state an interval can take only a few distinct values and is a coarse statement of the block-to-block spread, not a precise one: with 2 blocks per side it is close to the range of the block-mean combinations, so the adjusted interval cannot be wider than the 95% one.
- multiplicity: 32 intervals are reported and the 95% intervals are unadjusted, so about 1.6 would exclude 0 by chance alone if no effect existed. The adjusted column is the Bonferroni interval at 99.84% across all 32.

## Cells

| power | Defender | tool | affinity | n | mean | median | min | max |
|---|---|---|---|---|---|---|---|---|
| battery | on | windd | cpu0 | 8 | 4984 | 5020 | 4791 | 5074 |
| battery | on | windd | float | 8 | 4820 | 4919 | 4009 | 5037 |
| battery | on | diskspd | cpu0 | 8 | 4904 | 4975 | 4479 | 5072 |
| battery | on | diskspd | float | 8 | 4800 | 4890 | 3960 | 5020 |
| battery | off | windd | cpu0 | 5 | 5007 | 5007 | 4953 | 5052 |
| battery | off | windd | float | 5 | 4964 | 4964 | 4936 | 4990 |
| battery | off | diskspd | cpu0 | 5 | 4991 | 4974 | 4934 | 5118 |
| battery | off | diskspd | float | 5 | 4967 | 4941 | 4899 | 5036 |
| ac | on | windd | cpu0 | 8 | 5189 | 5176 | 5160 | 5269 |
| ac | on | windd | float | 8 | 5243 | 5243 | 5225 | 5255 |
| ac | on | diskspd | cpu0 | 8 | 5197 | 5193 | 5160 | 5253 |
| ac | on | diskspd | float | 8 | 5249 | 5254 | 5201 | 5264 |
| ac | off | windd | cpu0 | 6 | 5118 | 5127 | 5008 | 5226 |
| ac | off | windd | float | 6 | 5243 | 5243 | 5234 | 5254 |
| ac | off | diskspd | cpu0 | 6 | 5139 | 5127 | 5086 | 5217 |
| ac | off | diskspd | float | 6 | 5250 | 5254 | 5235 | 5260 |

## Simple effects: battery - ac

| within | n | blocks | difference | 95% CI | adjusted CI | CI includes 0 | adjusted includes 0 |
|---|---|---|---|---|---|---|---|
| windd, cpu0, Defender on | 8 vs 8 | 2 vs 2 | -205 | [-220, -191] | [-220, -191] | no | no |
| windd, cpu0, Defender off | 5 vs 6 | 2 vs 2 | -110 | [-189, -49] | [-189, -49] | no | no |
| windd, float, Defender on | 8 vs 8 | 2 vs 2 | -423 | [-573, -272] | [-573, -272] | no | no |
| windd, float, Defender off | 5 vs 6 | 2 vs 2 | -279 | [-289, -252] | [-289, -252] | no | no |
| diskspd, cpu0, Defender on | 8 vs 8 | 2 vs 2 | -292 | [-360, -224] | [-360, -224] | no | no |
| diskspd, cpu0, Defender off | 5 vs 6 | 2 vs 2 | -148 | [-154, -146] | [-154, -146] | no | no |
| diskspd, float, Defender on | 8 vs 8 | 2 vs 2 | -449 | [-558, -339] | [-558, -339] | no | no |
| diskspd, float, Defender off | 5 vs 6 | 2 vs 2 | -283 | [-325, -271] | [-325, -271] | no | no |

## Simple effects: Defender on - off

| within | n | blocks | difference | 95% CI | adjusted CI | CI includes 0 | adjusted includes 0 |
|---|---|---|---|---|---|---|---|
| windd, cpu0, ac | 8 vs 6 | 2 vs 2 | 71 | [35, 132] | [35, 132] | no | no |
| windd, cpu0, battery | 8 vs 5 | 2 vs 2 | -24 | [-39, 33] | [-39, 33] | yes | yes |
| windd, float, ac | 8 vs 6 | 2 vs 2 | -0 | [-8, 6] | [-8, 6] | yes | yes |
| windd, float, battery | 8 vs 5 | 2 vs 2 | -144 | [-315, 8] | [-315, 8] | yes | yes |
| diskspd, cpu0, ac | 8 vs 6 | 2 vs 2 | 57 | [50, 64] | [50, 64] | no | no |
| diskspd, cpu0, battery | 8 vs 5 | 2 vs 2 | -87 | [-150, -20] | [-150, -20] | no | no |
| diskspd, float, ac | 8 vs 6 | 2 vs 2 | -1 | [-10, 9] | [-10, 9] | yes | yes |
| diskspd, float, battery | 8 vs 5 | 2 vs 2 | -166 | [-278, -25] | [-278, -25] | no | no |

## Simple effects: float - cpu0

| within | n | blocks | difference | 95% CI | adjusted CI | CI includes 0 | adjusted includes 0 |
|---|---|---|---|---|---|---|---|
| windd, Defender on, ac | 8 vs 8 | 2 vs 2 | 54 | [47, 62] | [47, 62] | no | no |
| windd, Defender on, battery | 8 vs 8 | 2 vs 2 | -163 | [-307, -20] | [-307, -20] | no | no |
| windd, Defender off, ac | 6 vs 6 | 2 vs 2 | 126 | [100, 177] | [100, 177] | no | no |
| windd, Defender off, battery | 5 vs 5 | 2 vs 2 | -43 | [-64, 37] | [-64, 37] | yes | yes |
| diskspd, Defender on, ac | 8 vs 8 | 2 vs 2 | 53 | [38, 67] | [38, 67] | no | no |
| diskspd, Defender on, battery | 8 vs 8 | 2 vs 2 | -104 | [-267, 59] | [-267, 59] | yes | yes |
| diskspd, Defender off, ac | 6 vs 6 | 2 vs 2 | 111 | [108, 112] | [108, 112] | no | no |
| diskspd, Defender off, battery | 5 vs 5 | 2 vs 2 | -24 | [-59, -16] | [-59, -16] | no | no |

## Simple effects: windd - diskspd

| within | n | blocks | difference | 95% CI | adjusted CI | CI includes 0 | adjusted includes 0 |
|---|---|---|---|---|---|---|---|
| cpu0, Defender on, ac | 8 vs 8 | 2 vs 2 | -8 | [-13, -2] | [-13, -2] | no | no |
| cpu0, Defender on, battery | 8 vs 8 | 2 vs 2 | 79 | [16, 143] | [16, 143] | no | no |
| cpu0, Defender off, ac | 6 vs 6 | 2 vs 2 | -22 | [-70, 3] | [-70, 3] | yes | yes |
| cpu0, Defender off, battery | 5 vs 5 | 2 vs 2 | 16 | [-33, 28] | [-33, 28] | yes | yes |
| float, Defender on, ac | 8 vs 8 | 2 vs 2 | -6 | [-19, 6] | [-19, 6] | yes | yes |
| float, Defender on, battery | 8 vs 8 | 2 vs 2 | 20 | [-24, 64] | [-24, 64] | yes | yes |
| float, Defender off, ac | 6 vs 6 | 2 vs 2 | -7 | [-9, -1] | [-9, -1] | no | no |
| float, Defender off, battery | 5 vs 5 | 2 vs 2 | -3 | [-20, 63] | [-20, 63] | yes | yes |

## Position in the round (all cells)

| position | n | mean |
|---|---|---|
| 1 | 27 | 5093 |
| 2 | 27 | 5040 |
| 3 | 27 | 5055 |
| 4 | 27 | 5080 |

