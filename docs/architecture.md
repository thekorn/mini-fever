# Game engine architecture

Mini Fever runs the same Zig simulation and draws the same board on desktop and in a browser. The engine meets the game at two points: the host calls game rules in response to input and elapsed time, and the game hands back colored triangles for the renderer to display.

![Native and browser hosts run the shared World and Scene, then send triangles to Vulkan or WebGL 2 respectively.](architecture.png)

[Editable Excalidraw overview](architecture.excalidraw)

The diagram follows the board during play. Before play, both hosts draw the same animated [title screen](../src/title.zig). [Zig controls](../src/ui.zig) fit the scene to the window and handle presses and releases on Start Game. On desktop, the [Developer panel](../src/panel.zig) uses Dear ImGui to draw over the board without adding triangles to the shared scene.

## Who owns a frame?

The **host** keeps a `World` alive across frames. It also keeps the camera, current gesture, pause flag and drawing buffer. Those have different lifetimes: a train survives a mouse release, a drag ends on release, and the scene rewrites the buffer on every draw.

The **game** decides what an action means and what the result looks like:

- [World](../src/sim.zig) creates a region from a seed using [terrain generation](../src/Terrain.zig). It owns stations, passenger queues, services, trains and the balance. Each service groups its line and trains. Each train carries its own [running cost](../src/operating.zig). The [industrial economy](../src/Economy.zig) tracks production at the mine and factory. [Town lights](../src/Light.zig) affect both passenger demand and the glow around stations.
- [Scene.drawWorld](../src/scene.zig) reads a `*const World` and combines it with the camera and UI. It draws the landscape, route, stations and trains, then places overlays and [lettering](../src/font.zig). It can show a proposed track without adding it to a service.

The **renderer** only needs the resulting geometry and the native app's embedded texture. [board.zig](../src/board.zig) defines the shared `Vertex`: three floats for position including depth, then four for color including alpha. A route, a train and a letter all reach the graphics API as triangles.

On desktop, the [UI layer](../src/Layer.zig) adds texture coordinates for fonts and icons. Vulkan draws these triangles in a second batch before the Developer panel. They test against the board's depth so a train can cover a label, but leave depth untouched so transparent corners never hide the next letter.

## From Pine End to Highmoor

Start a new game and drag from Pine End to Highmoor. The preview can span many frames. The rest of the diagram follows a successful release through the next draw.

![The host requests a preview, connects the stations on release, updates the world unless paused, draws the scene and submits the populated vertices.](route.png)

[Editable Excalidraw walkthrough](route.excalidraw)

1. **Pick a station.** [Native input](../src/main.zig) and [browser events](../web/game.js) convert window or canvas coordinates to the 1280 × 720 board. Over the map, `Camera.unproject` reverses pan and zoom. `World.stationAt` can now compare the pointer with stations in the 3840 × 2160 region. Pressing on Pine End records its index in `drag_from`. Pressing on empty land starts a pan instead.
2. **Preview the track.** While the button is down, the scene calls `Route.octilinear` from Pine End to the cursor, snapping to Highmoor when hovered. It draws a translucent route using straight and diagonal segments. No money has changed hands.
3. **Commit on release.** The native loop or [WebAssembly `release`](../src/web.zig) calls `World.connect`. For a first line the stations must differ. The cost is the track length times the track rate, rounded up, plus 500 for the first train. If funds fall short, the host shows the required amount and the world stays unchanged. Otherwise `connect` spends the money, rebuilds the two-stop line and places its train at Pine End.
4. **Advance time.** Both hosts hand the frame's elapsed time to [FixedStep](../src/FixedStep.zig), which runs `World.update` in steps of exactly 1/60 second and carries the leftover to the next frame. A game therefore plays out the same at 30 Hz and 120 Hz. Each frame counts for at most 0.1 second, so a stall drops the rest instead of jumping ahead, while time banked before it carries over. Each step advances industry, updates town lights and passenger timers, then updates the trains on each open service. A pause feeds it no time, so a resumed game picks up where it stopped. You can still build a line and see the train at its starting platform.
5. **Draw the result.** The host clears the drag on release. The scene now reads the selected service's stored route and layers several strokes to make the track glow. It writes vertices into host memory. The host submits only the populated part of that buffer.

Extending a line uses the same `connect` call but requires an existing end and a new station. You pay only for track. Extending at the start changes where distance zero lies, so `connect` shifts each train's distance to keep it in place. Shift-dragging an end instead uses [endpoint.move](../src/endpoint.zig) to replace that stop.

## Two ways to present the same board

| Stage | Native (`zig build run`) | Browser (`zig build web`) |
| --- | --- | --- |
| Start | [main.zig](../src/main.zig) passes the GLFW window size, clock and pointer to the title screen. | [game.js](../web/game.js) calls `titleFrame` in [web.zig](../src/web.zig). `titleLayout` positions a transparent [HTML button](../web/index.html) over the Zig control for keyboard and screen reader access. |
| Drive a frame | GLFW callbacks queue presses and releases with their pointer positions and modifiers. [Game](../src/Game.zig) applies them in order. | Pointer and keyboard events call Zig exports. `requestAnimationFrame` supplies the elapsed seconds for `frame`. |
| Build geometry | [Frame.draw](../src/Frame.zig) calls `drawWorld`, sets the background and returns the vertex count. | `frame` calls `drawWorld` directly and returns the count. `vertexData()` exposes the buffer address. |
| Present | [vk.zig](../src/vk.zig) submits the vertices to Vulkan for both screens. It initializes ImGui on the first gameplay frame and submits the panel after the board. | JavaScript reads 28 bytes per vertex from WebAssembly memory, uploads them to WebGL 2 and calls `drawArrays` on the canvas. |

The two hosts translate input separately. A new shortcut needs handling in both. Keeping its rule in `World` lets [simulation tests](../src/sim_test.zig) exercise the same behavior without a window or graphics device.

## Native services run alongside the game

**Music has its own clock.** Both hosts use [Player](../src/Player.zig) to compose the same stereo score. On desktop, [audio.zig](../src/audio.zig) opens an SDL3 stream. The main loop publishes the [volume or mute setting](../src/Music.zig) through an atomic target. Only the audio callback advances playback. On the browser title screen, [game.js](../web/game.js) copies the score into one looping Web Audio buffer. If the browser suspends playback, the first user gesture resumes the same loop. Starting, pausing or restarting the simulation leaves playback alone. If audio initialization fails, the game continues silently.

**Debug controls use the running world.** The [Developer panel](../src/panel.zig) updates the balance and music settings directly. When ImGui captures the pointer, the native host ignores map presses and scrolling. The [debug client](../src/debug_client.zig) talks to a [local socket server](../src/debug_server.zig) that the host polls before processing input. It reads counts from the same world and can change state even while simulation time is paused. Set `MINI_FEVER_DEBUG=0` to disable the socket.

**Hot reload replaces drawing code.** Normally [Live.draw](../src/Live.zig) points to the built-in `Frame.draw`. On Linux and macOS, [tools/live.sh](../tools/live.sh) rebuilds scene and font edits into a shared library. Between frames, `Live.poll` switches to the new `drawScene` only after loading it and finding the symbol. A failed build or load leaves the last working scene active.

The [Frame](../src/Frame.zig) passed across that boundary borrows the world and vertex storage and carries camera and UI values. The host keeps the trains, money and camera through a reload. Never retain frame pointers. Restart the watcher for changes to shared layouts, simulation, input, shaders or other host code.
