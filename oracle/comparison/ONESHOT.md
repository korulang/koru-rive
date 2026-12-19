# Initial pose in oneshotblend.riv

The red arrow starts at different angles in the Canvas and WebGL players pinned at 2.37.0. The difference narrows at tick 2 and is down to 58 pixels at tick 7. Both runs produced the same pixel counts and observed time steps on this Mac. Which initial pose should an independent player target?

The example uses the 265-byte fixture from rive-cpp revision ab3125064f8e0c81c3c4096c6781f94343745d4a. The fixture remains in its original checkout. The probe checks its SHA-256. It needs Node.js, npm and Chrome. From this folder with a matching checkout available, run

```sh
npm ci --ignore-scripts
node oneshot.mjs /path/to/rive-cpp/tests/unit_tests/assets/oneshotblend.riv captures
```

Open captures/index.html to inspect the pairs. The PNGs and results.json include raw captures and the time steps observed after onLoad. Browser requests are fulfilled locally. The script uses a fresh page per tick and backend, a simulated 30 Hz clock, two explicit redraws at the final timestamp and a canvas screenshot for both packages. No Koru runtime or compiler is involved.

This is an isolated observation with SwiftShader and a controlled clock. It does not identify the cause or establish expected behavior. Before reporting upstream, check a current release, ordinary browser playback without explicit redraws and hardware WebGL.

## Check the pose before redraws

For a control, set `RIVE_BROWSER_SERIES` to an existing directory when running
`oracle/render_browser.mjs`. Use separate directories for Canvas and WebGL.
The harness captures each frame synchronously after the animation callbacks
and uses the last capture as the output PNG. This avoids both explicit
redraws and readback after Chrome discards the WebGL drawing buffer.
Set `RIVE_TRACE_CLOCK=1` to check the actual advances.

In the 2.37.0 controlled run at tick 1, the two players agreed before
redraws (no pixels above 16). Holding the timestamp fixed and calling
`draw` twice moved the WebGL arrow, with 8.2216% of pixels differing
from the initial Canvas frame. Canvas stayed fixed. Treat the redraw
experiment separately from playback comparisons.
