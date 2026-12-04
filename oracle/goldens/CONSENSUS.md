# Layer-2 backend consensus (rive_canvas vs rive_webgl, deterministic clock)

Metric: frac of pixels with max-channel |diff| > 16 between backends at matched tick.

| fixture | tick | frac>16 | verdict |
|---|---|---|---|
| hello_world | 1 | 0.00000 | GOLDEN (maxdiff=1, AA-identical) |
| car_widgets_v01 | 1 | 0.00164 | GOLDEN (0.16% edge px on 5.8MP) |
| ball_test | 1 | 0.01128 | DISAGREE — grows to 0.042 @t5 |
| ball_test | 5 | 0.04205 | DISAGREE |
| jellyfish_test | 1 | 0.08985 | DISAGREE |
| echo_show_demo | 1 | 0.23342 | DISAGREE — worst |
| echo_show_demo | 5 | 0.22817 | DISAGREE |

Goldens pinned: canvas render + depdump semantic dump per fixture.
Disagreements filed: backend-dependent oracle — "the reference" is not
unique for SM-heavy/animated fixtures; scoreboard should carry a
backend-consensus witness column before trusting raster-dist on these.
