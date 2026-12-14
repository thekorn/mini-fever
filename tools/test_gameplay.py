# /// script
# requires-python = ">=3.11"
# dependencies = ["playwright==1.66.0", "openai==3.68.0"]
# ///
"""Play the web build with real pointer input. Run after zig build web."""

import argparse
import base64
import os
import re
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread

from openai import APIError, OpenAI
from playwright.sync_api import Page, expect, sync_playwright

OUT = Path(__file__).resolve().parents[1] / "zig-out"
# Station centers on the opening 1280 × 720 board for seed 1.
CITIES = {
    "Pine End": {"x": 771, "y": 358},
    "Millbank": {"x": 196, "y": 560},
    "Highmoor": {"x": 1057, "y": 576},
}
ROUTES = {
    "pine-mill": ("Pine End", "Millbank"),
    "pine-high": ("Pine End", "Highmoor"),
    "mill-high": ("Millbank", "Highmoor"),
}


def decide(client: OpenAI, board: bytes, name: str, question: str) -> str:
    choices = [
        {"value": key, "description": f"{a} to {b}"} for key, (a, b) in ROUTES.items()
    ]
    if name == "visible_route":
        choices.append({"value": "none", "description": "No clear connection"})
    image = base64.b64encode(board).decode("ascii")
    evidence = {"type": "input_image", "image_url": f"data:image/png;base64,{image}"}
    result = client.decisions.create(
        model="gpt-6-luna",
        input=[{"role": "user", "content": [evidence]}],
        questions=[
            {
                "type": "choice",
                "name": name,
                "instructions": question,
                "choices": choices,
            }
        ],
    )
    (answer,) = result.answers
    if answer.type != "choice" or answer.choice not in [c["value"] for c in choices]:
        raise RuntimeError(f"No valid decision for {name}: {answer.type}")
    print(f"{name}: {answer.choice} ({result.usage.input_tokens} input tokens)")
    return answer.choice


def play(page: Page, route: str, client: OpenAI | None) -> None:
    page.get_by_role("button", name="Start Game").click()
    page.get_by_role("button", name="Pause").click()
    expect(page).to_have_title("mini fever | delivered 0")
    canvas = page.locator("canvas")
    retire = page.get_by_role("button", name="Retire train")
    add = page.get_by_role("button", name="Add train")
    expect(retire).to_be_disabled()
    expect(add).to_be_disabled()

    opening = canvas.screenshot(path=OUT / "gameplay/opening.png")
    if client:
        route = decide(
            client,
            opening,
            "opening",
            "Which pair of towns is closest on this map? Shorter track costs less.",
        )
    print(f"Replay: uv run tools/test_gameplay.py --route {route}", flush=True)
    start, end = ROUTES[route]
    canvas.drag_to(canvas, source_position=CITIES[start], target_position=CITIES[end])
    expect(retire).to_be_enabled()

    page.get_by_role("button", name="Resume").click()
    expect(page).to_have_title(
        re.compile(r"^mini fever \| delivered [1-9]\d*$"), timeout=45_000
    )
    page.get_by_role("button", name="Pause").click()
    print(page.title())
    delivered = canvas.screenshot(path=OUT / "gameplay/delivered.png")

    retire.click()
    page.get_by_role("button", name="Retire newest train?").click()
    expect(retire).to_be_disabled()
    expect(add).to_be_enabled()
    add.click()
    expect(retire).to_be_enabled()

    page.get_by_role("button", name="Restart").click()
    page.get_by_role("button", name="Restart game?").click()
    expect(page).to_have_title("mini fever | delivered 0")
    expect(page.get_by_role("button", name="Resume")).to_be_visible()
    expect(retire).to_be_disabled()
    expect(add).to_be_disabled()

    if client:
        # Read the rendered track independently, without revealing the first choice.
        visible = decide(
            client,
            delivered,
            "visible_route",
            "Which two towns does the coral track connect? Both endpoints have a T1 label. Ignore stations the track passes without a T1 label.",
        )
        if visible != route:
            raise AssertionError(f"Expected {route}, visual check reported {visible}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--route", choices=ROUTES, default="pine-mill")
    mode.add_argument(
        "--decisions", action="store_true", help="Send two board images to OpenAI"
    )
    args = parser.parse_args()
    key = os.environ.pop("OPENAI_API_KEY", None)
    if args.decisions and not key:
        parser.error("--decisions requires OPENAI_API_KEY")
    if not (OUT / "web/mini-fever.wasm").is_file():
        parser.error("Run zig build web first")

    for image in ("opening.png", "delivered.png", "failure.png"):
        (OUT / "gameplay" / image).unlink(missing_ok=True)
    client = OpenAI(api_key=key, max_retries=0, timeout=20) if args.decisions else None
    handler = partial(SimpleHTTPRequestHandler, directory=OUT / "web")
    with (
        ThreadingHTTPServer(("127.0.0.1", 0), handler) as server,
        sync_playwright() as pw,
    ):
        Thread(target=server.serve_forever, daemon=True).start()
        browser = pw.chromium.launch(
            channel="chrome",
            executable_path=os.getenv("CHROME_PATH"),
            args=["--enable-unsafe-swiftshader"],
        )
        page = browser.new_page(viewport={"width": 1280, "height": 856})
        errors = []
        page.on("pageerror", errors.append)
        page.add_init_script("crypto.getRandomValues = values => values.fill(1)")
        try:
            page.goto(f"http://127.0.0.1:{server.server_port}/")
            play(page, args.route, client)
            if errors:
                raise errors[0]
        except APIError as error:
            raise SystemExit(
                f"OpenAI Decisions failed: {type(error).__name__}"
            ) from None
        except Exception:
            page.screenshot(path=OUT / "gameplay/failure.png")
            print(f"Game: {page.locator('body').inner_text()}; errors: {errors}")
            raise
        finally:
            browser.close()
            server.shutdown()


if __name__ == "__main__":
    main()
