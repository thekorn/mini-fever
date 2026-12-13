# Playing in a browser (experimental)

From the repository root in the [development shell](development.md), build the static site and serve it with Python 3:

```sh
zig build web
python3 -m http.server 8000 --bind 127.0.0.1 --directory zig-out/web
```

Open <http://127.0.0.1:8000/>. Once the animated title appears, click or tap **Start Game**, or press **Tab** to focus it and **Enter** or **Space** to start. The title fills the window. The board keeps its 16:9 shape.

Use HTTP because the page fetches `mini-fever.wasm`. You can also serve the contents of `zig-out/web` from any static web server. Rebuild and reload after changing the game or page.

## Play by touch

Drag from Pine End to Highmoor or Millbank to start carrying passengers. Hold over the destination to see the price. Lift there to build, or lift over empty land to cancel. The buttons below the map act on the highlighted line.

| Action | Touch | Mouse or keyboard |
| --- | --- | --- |
| Select a line | Tap **T1 Timber** or **T2 Tide**. | Tab |
| Extend a line | Drag either end to a new station. | Drag the end. |
| Replace an end | Tap **Move end**, then drag the end to its replacement. The next drag builds normally. | Shift-drag |
| Buy a train | Tap **Add train**. Each costs 500, up to three per line. | T |
| Retire the newest train | Tap **Retire train** and confirm. | Shift+T |
| Remove track and trains | Select the line, tap **Remove line** and confirm. | Backspace or right-click the track. |
| Pan | Drag empty land. Tap **Pan** to drag even from a station. Tap it again to build. | Drag empty land or middle-drag anywhere. |
| Zoom | Tap **+** or **−** to zoom around the center. | Scroll over the map. |
| See the whole region | Tap **Fit map**. | 0 |
| Pause or resume | Tap **Pause** or **Resume**. | Space |
| Start over | Tap **Restart** and confirm. A paused game stays paused. | R |

Use **Mute music** or **Unmute music** on the title screen or above the map. Music plays at 25% volume. If the browser blocks autoplay, tap the title or **Start Game** to allow playback. Muting first keeps the game silent through start, pause and restart. If audio is unavailable, you can still play.

Use a tablet or desktop browser with WebAssembly and WebGL 2. The game runs locally in the tab. Reloading loses the game, and background tabs can slow or suspend play. The developer panel and the debug socket are native only.
