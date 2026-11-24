# Factorial bench report: run 1 AC rows with the battery rerun (2026-11-23)

- runs: 128
- source: ac rows from 2026-11-22-factorial-run1.csv
- source: battery rows from 2026-11-23-factorial-battery-rerun.csv
- MB/s is 10^6 bytes per second. Intervals are 95% percentile bootstrap intervals of the mean difference (4000 resamples, seed 1), each within the other factors' levels.

## Cells

| power | Defender | tool | affinity | n | mean | median | min | max |
|---|---|---|---|---|---|---|---|---|
| battery | on | windd | cpu0 | 8 | 4984 | 5020 | 4791 | 5074 |
| battery | on | windd | float | 8 | 4820 | 4919 | 4009 | 5037 |
| battery | on | diskspd | cpu0 | 8 | 4904 | 4975 | 4479 | 5072 |
| battery | on | diskspd | float | 8 | 4800 | 4890 | 3960 | 5020 |
| battery | off | windd | cpu0 | 8 | 5018 | 5026 | 4953 | 5052 |
| battery | off | windd | float | 8 | 4828 | 4945 | 4271 | 4990 |
| battery | off | diskspd | cpu0 | 8 | 5017 | 5010 | 4934 | 5118 |
| battery | off | diskspd | float | 8 | 4939 | 4934 | 4853 | 5036 |
| ac | on | windd | cpu0 | 8 | 5189 | 5176 | 5160 | 5269 |
| ac | on | windd | float | 8 | 5243 | 5243 | 5225 | 5255 |
| ac | on | diskspd | cpu0 | 8 | 5197 | 5193 | 5160 | 5253 |
| ac | on | diskspd | float | 8 | 5249 | 5254 | 5201 | 5264 |
| ac | off | windd | cpu0 | 8 | 5129 | 5142 | 5008 | 5226 |
| ac | off | windd | float | 8 | 5244 | 5244 | 5234 | 5254 |
| ac | off | diskspd | cpu0 | 8 | 5120 | 5102 | 5012 | 5217 |
| ac | off | diskspd | float | 8 | 5250 | 5250 | 5235 | 5260 |

## Simple effects: battery - ac

| within | n | difference | 95% CI | CI includes 0 |
|---|---|---|---|---|
| windd, cpu0, Defender on | 8 vs 8 | -205 | [-273, -148] | no |
| windd, cpu0, Defender off | 8 vs 8 | -111 | [-158, -60] | no |
| windd, float, Defender on | 8 vs 8 | -423 | [-672, -267] | no |
| windd, float, Defender off | 8 vs 8 | -416 | [-596, -279] | no |
| diskspd, cpu0, Defender on | 8 vs 8 | -292 | [-434, -178] | no |
| diskspd, cpu0, Defender off | 8 vs 8 | -103 | [-165, -41] | no |
| diskspd, float, Defender on | 8 vs 8 | -449 | [-704, -296] | no |
| diskspd, float, Defender off | 8 vs 8 | -310 | [-351, -265] | no |

## Simple effects: Defender on - off

| within | n | difference | 95% CI | CI includes 0 |
|---|---|---|---|---|
| windd, cpu0, ac | 8 vs 8 | 60 | [13, 114] | no |
| windd, cpu0, battery | 8 vs 8 | -35 | [-103, 21] | yes |
| windd, float, ac | 8 vs 8 | -1 | [-10, 7] | yes |
| windd, float, battery | 8 vs 8 | -8 | [-299, 247] | yes |
| diskspd, cpu0, ac | 8 vs 8 | 77 | [31, 123] | no |
| diskspd, cpu0, battery | 8 vs 8 | -113 | [-257, 9] | yes |
| diskspd, float, ac | 8 vs 8 | -0 | [-16, 11] | yes |
| diskspd, float, battery | 8 vs 8 | -139 | [-398, 25] | yes |

## Simple effects: float - cpu0

| within | n | difference | 95% CI | CI includes 0 |
|---|---|---|---|---|
| windd, Defender on, ac | 8 vs 8 | 54 | [26, 76] | no |
| windd, Defender on, battery | 8 vs 8 | -163 | [-421, 11] | yes |
| windd, Defender off, ac | 8 vs 8 | 115 | [73, 163] | no |
| windd, Defender off, battery | 8 vs 8 | -190 | [-376, -50] | no |
| diskspd, Defender on, ac | 8 vs 8 | 53 | [29, 73] | no |
| diskspd, Defender on, battery | 8 vs 8 | -104 | [-385, 134] | yes |
| diskspd, Defender off, ac | 8 vs 8 | 130 | [87, 172] | no |
| diskspd, Defender off, battery | 8 vs 8 | -78 | [-140, -18] | no |

## Simple effects: windd - diskspd

| within | n | difference | 95% CI | CI includes 0 |
|---|---|---|---|---|
| cpu0, Defender on, ac | 8 vs 8 | -8 | [-36, 24] | yes |
| cpu0, Defender on, battery | 8 vs 8 | 79 | [-51, 234] | yes |
| cpu0, Defender off, ac | 8 vs 8 | 10 | [-54, 69] | yes |
| cpu0, Defender off, battery | 8 vs 8 | 2 | [-49, 48] | yes |
| float, Defender on, ac | 8 vs 8 | -6 | [-19, 10] | yes |
| float, Defender on, battery | 8 vs 8 | 20 | [-301, 349] | yes |
| float, Defender off, ac | 8 vs 8 | -5 | [-13, 2] | yes |
| float, Defender off, battery | 8 vs 8 | -111 | [-299, 36] | yes |

## Position in the round (all cells)

| position | n | mean |
|---|---|---|
| 1 | 32 | 5087 |
| 2 | 32 | 5019 |
| 3 | 32 | 5059 |
| 4 | 32 | 5068 |

