# Playing Mini Fever

Mini Fever draws on Transport Fever's networks and Mini Metro's schematic style. The map looks like a signal board after dark, with glowing routes against a navy landscape.

## Towns and passengers

Each new game generates a landscape from elevation. You might get an inland lake district, a peninsula or a chain of islands. Rivers can join on the way to a lake or the sea, and some regions have no rivers at all. The region always measures 3840 × 2160, regardless of window size, and has 12 cities, one mine and one factory.

The starting district has three cities: Pine End, a circle; Millbank, a square; and Highmoor, a triangle. Press **0** to see the full region and reach nine more towns with two lines. A town sends passengers only while a line with a train serves it. Riders choose a shape they can reach by train, wait on the small board above their city and get off at the next city matching their shape.

When you retire the last train on a line, riders stop planning trips over that track. If a destination becomes unreachable, riders on the other train give up at the next stop. Those waiting to transfer at a mine or factory give up immediately. Riders waiting in town keep their places until service resumes or new arrivals push them out.

## Freight and income

Try **Pine End → Ridge Mine → Bay Factory → Millbank**. Cities send workers to both workplaces. A miner takes three seconds to extract one ore. The factory needs one worker and one ore to make a crate of goods in five seconds. Watch the progress bars above the stops. When storage fills, production waits for a pickup.

A train drops off workers and ore and loads stock that is ready. It never waits for a shift in progress: ore or a crate that isn't finished goes on a later train.

The icons beside each train show its separate wagon: a person for each worker, an amber diamond for ore and a mint crate for goods. The wagon has one place for each workplace's worker and one each for ore and goods. All six passenger seats stay available.

You start with **2,000**. Track costs 1 per map unit along the bends, rounded up for each new connection. Each train costs 500. Drag onto a station to preview the price in the footer before releasing. Opening a line includes its first train. The four stops above cost at most 1,700 altogether, leaving at least 300. Removing a line gives no refund.

Each train also costs **70 for every minute** it runs, taken from the budget a minute at a time. The footer shows what the selected line's trains cost together. A train the budget cannot pay finishes its trip to an end of the line and waits there, dark inside an amber outline, until the budget covers its minute. Waiting costs nothing. A waiting train keeps its riders and freight but takes on no more, and while all of a line's trains wait, its towns send nobody to ride it. A busy train earns about ten times its cost.

Each passenger or worker earns 25 on arrival. Each finished crate earns 100 at a city. Ore earns nothing on its own. If you run short, wait for deliveries, restart with R, or click **Budget +1000** in the Developer panel, even while paused.

## Controls

In a browser, you can [play entirely by touch](browser.md#play-by-touch). Use the buttons above the map to pan, zoom, fit the region, pause, restart or mute music. Below the map, select **T1** or **T2** to add or retire trains, move an end or remove the line. Drag between stations to build. To replace an end instead of extending the line, tap **Move end** before dragging.

### Mouse and keyboard

- Drag empty map space to pan, or hold the middle mouse button and drag anywhere on the map. Scroll the wheel or swipe with two fingers on a trackpad to zoom around the pointer. Press 0 to restore the overhead view without restarting the game.
- Press the mouse on one station, drag to another, and release to open the T1 Timber line. A train starts at the station you dragged from.
- Press Tab to switch between T1 Timber, in coral, and T2 Tide, in blue. The footer names the selected line, which glows on the map. Dragging, T and Backspace act on it.
- Open T2 by dragging between a station on T1 and a station off it. The two lines share exactly one station, marked with a second ring and both line labels. T2 costs its track plus its first train, like T1. Riders bound for a town shape that only the other line reaches get off at the shared station and wait there for that line's train. If its board is full they stay aboard and try again on the next visit.
- Drag from a station at either end of the selected line to a station neither line reaches yet to extend it. Stations you can connect pulse.
- Hold Shift and drag from a station at either end of the selected line to a station it doesn't reach to move that end there. The line is redrawn from the stop before it. You pay for the new track only, and the old leg gives no refund. Riders aboard for a town the line no longer reaches get off at the next stop and give up, and the town left behind slowly dims. Trains keep only the freight they can still deliver on the new route. With both lines open, a move must keep exactly one shared station.
- Press T to add a train to the selected line, up to three. A new train waits at whichever platform is furthest from the other trains. The small train icons in the footer count all trains on the line, including parked ones. At either end of the line a train waits until the one ahead has a fair share of the round trip. Only running trains count toward this spacing and the cost per minute.
- Each train runs from end to end and stops at every station on the way. It drops off riders bound for that station and picks up waiting passengers headed for a stop further along its way, up to six riders. The others wait for the train coming back. Riders show as shapes on the train.
- Press Shift+T to retire the selected line's newest train. Its running cost stops and its riders give up. There is no refund. You can still extend or move the track after retiring the last train. Press T to restore service.
- Right-click a line to remove it, or press Backspace to remove the selected one. Backspace also cancels any track you're dragging. Passengers on board give up and wagon loads are lost. Stock at workplaces stays put. The other line keeps running.
- Click the pause or play button above the map or press Space to pause or resume. R starts a new game and Esc quits the native game. If you restart while paused, the new game stays paused.
- Click the speaker above the map to mute or unmute music. Music starts at 25% on the title screen and continues while paused. Some browsers wait for you to click, tap or press a key first. The native Developer panel shows the same mute setting and lets you adjust Volume even while muted. Without an audio device the game runs silently.
- Click the arrow next to Developer to collapse or reopen the panel. The FPS counter keeps measuring frames while the game is paused.

## Town growth and crowding

Each passenger who arrives gives the town one point of light, and each crate of goods gives four. A lit town glows amber, and the glow widens at 30, 90, 200 and 400 points, which are levels 2 to 5. A town sends more passengers with each level, from about 18 a minute at level 1 to 41 at level 5.

As a station fills up, its board turns amber and then coral, and a coral halo grows around it. A passenger turned away at a full board takes one point of light back, and a town that no train serves loses a point every five seconds.

The header adds up the levels of every lit town. Beside it, in amber, it counts passengers who gave up because their station was full or their line was removed. The footer says what each train is doing and how many riders it carries. The window title counts delivered passengers and those who gave up.
