# Litmus tests

How often the outcome that sequential consistency forbids was seen, on four harts.

| Test | Runs | Store buffer (TSO) | No store buffer (SC) | TSO allows it |
|---|---:|---:|---:|---|
| SB | 2,400 | 327 | 0 | yes |
| SB+fences | 2,400 | 0 | 0 | no |
| MP | 2,400 | 0 | 0 | no |
| LB | 2,400 | 0 | 0 | no |
| CoRR | 2,400 | 0 | 0 | no |
| 2+2W | 2,400 | 0 | 0 | no |
| WRC | 2,400 | 0 | 0 | no |
| IRIW | 2,400 | 0 | 0 | no |
| SB+amoswaps | 2,400 | 0 | 0 | no |
