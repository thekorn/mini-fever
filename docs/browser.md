# Playing in a browser (experimental)

From the repository root in the [development shell](development.md), build the static site and serve it with Python 3:

```sh
zig build web
python3 -m http.server 8000 --bind 127.0.0.1 --directory zig-out/web
```

Open <http://127.0.0.1:8000/>. Once the animated title appears, click or tap **Start Game**, or press **Tab** to focus it and **Enter** or **Space** to start. The title fills the window. The board keeps its 16:9 shape.

Use HTTP because the page fetches `mini-fever.wasm`. You can also serve the contents of `zig-out/web` from any static web server. Rebuild and reload after changing the game or page.

Drag from Pine End to Highmoor or Millbank to start carrying passengers. Drag from either end to extend the route. Drag empty land to pan, scroll over the map to zoom, and press **0** to see the whole region. **Tab** switches between the T1 and T2 lines, and the other keys act on the one named in the footer. **T** buys a train, **Shift+T** retires one, **Space** pauses or resumes, **Shift**-dragging a line end moves it to another station, **Backspace** removes the selected line, a right-click on a track removes that line, and **R** starts a fresh map.

The title plays the native soundtrack at 25% volume. If your browser blocks autoplay, click or tap anywhere on the title or press **Tab** to hear the music before starting. **Start Game** also unlocks playback. Music continues through pauses and restarts. Mute the tab to silence it. If audio is unavailable, you can still play.

Use a desktop browser with WebAssembly, WebGL 2, a mouse and a keyboard. The Zig simulation and scene run locally in the tab. WebGL draws the same triangles as Vulkan. Reloading loses the game, and background tabs can slow or suspend play. The developer panel and the debug socket are native only.
