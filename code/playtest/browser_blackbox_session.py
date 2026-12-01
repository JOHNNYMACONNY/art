#!/usr/bin/env python3
"""Experimental real-Chromium keyboard session against the exported Godot Web game.

This is browser input and actual canvas-frame evidence, not subjective listening.
Never promotes unapproved recorded audio or asserts game quality from CI alone.
"""
from __future__ import annotations

import argparse
import http.server
import json
import shutil
import threading
import time
from pathlib import Path

from PIL import Image, ImageChops
from playwright.sync_api import sync_playwright


class IsolatedHandler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()

    def log_message(self, *_args):
        return


def frame_change(a: Path, b: Path) -> dict:
    with Image.open(a) as first, Image.open(b) as second:
        a_rgb = first.convert("RGB")
        b_rgb = second.convert("RGB")
        if a_rgb.size != b_rgb.size:
            raise RuntimeError("Canvas dimensions changed during keyboard session")
        width, height = a_rgb.size
        center = (width // 5, height // 6, width * 4 // 5, height * 5 // 6)
        delta = ImageChops.difference(a_rgb.crop(center), b_rgb.crop(center))
        histogram = delta.convert("L").histogram()
        pixels = sum(histogram)
        changed = sum(histogram[12:])
        return {"changed_center_ratio": round(changed / max(1, pixels), 6), "pixels": pixels}



def visually_inspect_action_label(screenshot: Path) -> dict:
    """Conservative screenshot-only hint for the 960x540 diagnostic HUD.

    These bounds come from inspected real Chromium captures: a highlighted
    [E] RIDE BIKE label has a narrower bright-green glyph band than the
    longer [E] DRIVE COUPE / HAULER labels. This is NOT OCR, a gameplay
    state query, or authoritative evidence of mounting. Unknown layouts and
    low-confidence highlights must return "unknown".
    """
    with Image.open(screenshot) as original:
        image = original.convert("RGB")
        if image.size != (960, 540):
            return {"hint": "unknown", "reason": "unexpected_capture_resolution", "size": list(image.size)}
        lit = []
        for y in range(444, 488):
            for x in range(782, 944):
                r, g, b = image.getpixel((x, y))
                if g > 60 and g > r * 1.35 and g > b * 1.02:
                    lit.append((x, y))
    if not lit:
        return {"hint": "unknown", "green_pixels": 0}
    width = max(x for x, _ in lit) - min(x for x, _ in lit) + 1
    count = len(lit)
    # Based on separately inspected, real 960x540 frames: the highlighted
    # [E] PEEL PANEL glyph spans ~114 px / 690 green pixels; the bike
    # spans ~97 px / 647 pixels. Neither hint proves the in-game action.
    hint = "other_or_unhighlighted"
    # Real captured [E] RIDE BIKE is 97 px / ~645 green pixels.
    # [E] INTERCEPT was 106 px / 685 pixels: the former broad 88..107
    # threshold misclassified it as a bike, so the probe pressed E on
    # a different target and then drove before it ever mounted anything.
    if 93 <= width <= 101 and 570 <= count <= 710:
        hint = "possible_courier_action"
    elif 103 <= width <= 108 and 615 <= count <= 740:
        hint = "possible_intercept_action"
    elif 108 <= width <= 120 and 570 <= count <= 800:
        hint = "possible_core_panel_action"
    elif 122 <= width <= 131 and 730 <= count <= 815:
        # TUNE SIGNAL and DRIVE COUPE may overlap: the separate cyan
        # phase/range cue must corroborate before any E is pressed.
        hint = "possible_long_action"
    return {"hint": hint, "green_pixels": count, "glyph_band_width": width}


def visually_inspect_mount_hud(screenshot: Path) -> dict:
    """Conservative visible top-right HUD geometry; never read Godot state.

    Verified real 960x540 browser screenshots show [M] MAP text occupying
    x=850..920 (~300 light pixels), while [DISMOUNT] occupies x=818..920
    (~464 light pixels). This is a candidate only, not proof of occupancy.
    """
    with Image.open(screenshot) as original:
        image = original.convert("RGB")
        if image.size != (960, 540):
            return {"hint": "unknown", "reason": "unexpected_capture_resolution"}
        lit = []
        for y in range(36, 68):
            for x in range(802, 945):
                r, g, b = image.getpixel((x, y))
                if min(r, g, b) > 135 and max(r, g, b) - min(r, g, b) < 45:
                    lit.append((x, y))
    if not lit:
        return {"hint": "unknown", "bright_pixels": 0}
    width = max(x for x, _ in lit) - min(x for x, _ in lit) + 1
    count = len(lit)
    hint = "unknown"
    if 90 <= width <= 116 and 370 <= count <= 610:
        hint = "possible_mounted"
    elif 60 <= width <= 80 and 210 <= count <= 365:
        hint = "possible_on_foot"
    return {"hint": hint, "bright_pixels": count, "glyph_band_width": width}


def visually_inspect_tuner_wayfinding(screenshot: Path) -> dict:
    """Recognize the near-terminal CYAN HUD shape, not text or game state.

    Real 960x540 screenshots at 4m display MOVE CLOSER ending x332
    (~1002 cyan pixels); at a genuinely eligible 2m, SEEK [E] TUNE
    SIGNAL ends x319 (~932 pixels). Other layouts remain unclassified.
    """
    with Image.open(screenshot) as original:
        image = original.convert("RGB")
        if image.size != (960, 540):
            return {"hint": "unknown", "reason": "unexpected_capture_resolution"}
        lit = []
        for y in range(96, 115):
            for x in range(36, 410):
                r, g, b = image.getpixel((x, y))
                if b > 95 and b > r * 1.3 and g > r * 1.3 and abs(g - b) < 100:
                    lit.append(x)
    if not lit:
        return {"hint": "unknown", "cyan_pixels": 0}
    rightmost = max(lit)
    hint = "possible_ready_tuner_wayfinding" if (
        311 <= rightmost <= 324 and 850 <= len(lit) <= 1030
    ) else "other_or_unhighlighted"
    return {"hint": hint, "cyan_pixels": len(lit), "cyan_rightmost": rightmost}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--site", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    site = args.site.resolve()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    source_sha = (site / "PLAYTEST_BUILD.txt").read_text().strip()
    if len(source_sha) != 40 or any(ch not in "0123456789abcdef" for ch in source_sha):
        raise RuntimeError("Missing exact-source build marker")
    browser_path = next((path for path in [shutil.which("google-chrome"), shutil.which("chromium"), shutil.which("chromium-browser")] if path), None)
    if not browser_path:
        raise RuntimeError("GitHub runner has no installed Chromium/Chrome executable")

    import os
    old_cwd = os.getcwd()
    os.chdir(site)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), IsolatedHandler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    url = "http://127.0.0.1:%d/index.html" % server.server_port

    evidence = {
        "source_sha": source_sha,
        "mode": "automated_blackbox_keyboard_in_real_chromium",
        "human_perceptual_listening": False,
        "audio_output_audibility": "UNVERIFIED",
        "browser_path": browser_path,
        "steps": [],
        "messages": [],
        "finished": False,
    }
    try:
        with sync_playwright() as p:
            browser = p.chromium.launch(
                executable_path=browser_path, headless=True,
                args=[
                    "--no-sandbox", "--disable-dev-shm-usage",
                    "--enable-webgl", "--enable-unsafe-swiftshader",
                    "--use-gl=angle", "--use-angle=swiftshader",
                    "--disable-gpu-sandbox", "--autoplay-policy=no-user-gesture-required",
                ],
            )
            context = browser.new_context(viewport={"width": 960, "height": 540})
            page = context.new_page()
            page.on("console", lambda message: evidence["messages"].append(
                {"type": "console_" + message.type, "text": message.text[:500]}))
            page.on("pageerror", lambda error: evidence["messages"].append(
                {"type": "page_error", "text": str(error)[:600]}))
            page.on("crash", lambda: evidence["messages"].append(
                {"type": "page_crash", "text": "browser page crashed"}))
            page.goto(url, wait_until="domcontentloaded", timeout=30000)
            evidence["cross_origin_isolated"] = page.evaluate("window.crossOriginIsolated")
            # The Godot bootstrap removes the progress/status element only after
            # WebAssembly and the large .pck finish loading and Engine.startGame() resolves.
            page.locator("#status").wait_for(state="detached", timeout=180000)
            canvas = page.locator("#canvas")
            canvas.wait_for(state="visible", timeout=12000)
            canvas.focus()
            page.wait_for_timeout(1700)
            first = output / "01_spawn.png"
            page.screenshot(path=str(first))
            evidence["steps"].append("load and screenshot game spawn")
            if page.evaluate("document.getElementById('canvas').width") < 200:
                raise RuntimeError("Godot canvas width too small")

            # Separate real-input on-foot Space check on the throwaway diagnostic
            # run. A fresh Web page reload still resets the courier route later.
            # This records visible behavior, not a Godot state assertion.
            page.keyboard.press("Space")
            page.wait_for_timeout(210)
            jump_frame = output / "01b_foot_space_traversal.png"
            page.screenshot(path=str(jump_frame))
            evidence["steps"].append("press real on-foot Space; capture airborne candidate")
            evidence["jump_visual_verification"] = "REQUIRES_VISUAL_INSPECTION_OF_01_AND_01B"
            evidence["jump_frame_change"] = frame_change(first, jump_frame)
            page.wait_for_timeout(1100)

            page.keyboard.down("w")
            page.wait_for_timeout(1500)
            page.keyboard.up("w")
            page.wait_for_timeout(550)
            second = output / "02_walk_forward.png"
            page.screenshot(path=str(second))
            evidence["steps"].append("hold W 1.5s, release, screenshot")

            page.keyboard.down("a")
            page.keyboard.down("w")
            page.wait_for_timeout(1100)
            page.keyboard.up("a")
            page.keyboard.up("w")
            page.wait_for_timeout(450)
            third = output / "03_diagonal_traverse.png"
            page.screenshot(path=str(third))
            evidence["steps"].append("hold W+A 1.1s, release, screenshot")

            page.keyboard.press("r")
            page.wait_for_timeout(700)
            fourth = output / "04_toggle_radio.png"
            page.screenshot(path=str(fourth))
            evidence["steps"].append("toggle R radio, screenshot")

            page.keyboard.press("m")
            page.wait_for_timeout(750)
            fifth = output / "05_map.png"
            page.screenshot(path=str(fifth))
            evidence["steps"].append("toggle M map, screenshot")

            page.keyboard.press("m")
            page.keyboard.press("e")
            page.wait_for_timeout(800)
            sixth = output / "06_action.png"
            page.screenshot(path=str(sixth))
            evidence["steps"].append("close map and attempt E action, screenshot")

            # Independent real-keyboard attempt toward the initial bike objective.
            # This is not an internal state setter and does not assert a mount.
            # Restart after the earlier diagnostic motions so the approach is reproducible.
            page.reload(wait_until="domcontentloaded", timeout=30000)
            page.locator("#status").wait_for(state="detached", timeout=180000)
            page.locator("#canvas").focus()
            page.wait_for_timeout(900)
            seventh = output / "07_fresh_bike_attempt.png"
            page.screenshot(path=str(seventh))
            evidence["steps"].append("reload for independent first-bike keyboard attempt")

            # Camera-relative W advances through the opening corridor; adding D
            # next follows the forward/right projection toward the parked bike.
            page.keyboard.down("w")
            page.wait_for_timeout(360)
            page.keyboard.down("d")
            page.wait_for_timeout(680)
            page.keyboard.up("d")
            page.keyboard.up("w")
            page.wait_for_timeout(350)
            eighth = output / "08_bike_approach.png"
            page.screenshot(path=str(eighth))
            evidence["steps"].append("real keyboard: W 0.36s, then W+D 0.68s, screenshot bike approach")

            # Avoid an early blind E: it previously mounted a different
            # vehicle when framerate-dependent travel landed beside a coupe.
            ninth = output / "09_bike_mount_attempt.png"
            page.screenshot(path=str(ninth))
            evidence["steps"].append("observe early approach; skip blind E before target identified")
            evidence["visual_action_hints"] = []
            evidence["visual_action_hints"].append(
                {"frame": ninth.name, **visually_inspect_action_label(ninth)}
            )

            page.keyboard.down("w")
            page.wait_for_timeout(900)
            page.keyboard.up("w")
            page.wait_for_timeout(500)
            tenth = output / "10_after_mount_attempt.png"
            page.screenshot(path=str(tenth))
            evidence["steps"].append("real W 0.9s, screenshot before selecting a vehicle")
            observation = visually_inspect_action_label(tenth)
            evidence["visual_action_hints"].append({"frame": tenth.name, **observation})
            candidate = observation["hint"] == "possible_courier_action"

            if not candidate:
                # Bounded real-keyboard corrective probes. In the observed
                # wrong-coupe frame, the game's existing live objective cue
                # points RIGHT. Probe short screen-right moves first rather
                # than blindly walking away to the left; check the actual
                # action glyph after every move and never press E on a coupe.
                # Motion remains framerate-dependent, so failure is reported.
                for index, (key, duration_ms) in enumerate([
                    ("d", 180), ("d", 180), ("d", 200), ("d", 200),
                    ("w", 180), ("d", 200), ("s", 220), ("a", 240),
                    ("a", 240), ("s", 200), ("d", 220), ("d", 220),
                ], 1):
                    page.keyboard.down(key)
                    page.wait_for_timeout(duration_ms)
                    page.keyboard.up(key)
                    page.wait_for_timeout(180)
                    probe = output / f"10b_search_{index:02d}.png"
                    page.screenshot(path=str(probe))
                    observation = visually_inspect_action_label(probe)
                    evidence["visual_action_hints"].append(
                        {"frame": probe.name, "keyboard": key, **observation}
                    )
                    if observation["hint"] == "possible_courier_action":
                        candidate = True
                        evidence["steps"].append(
                            f"visual courier prompt candidate appeared after real {key} navigation"
                        )
                        break

            evidence["courier_prompt_visual_candidate"] = candidate
            evidence["courier_candidate_is_authoritative"] = False
            if candidate:
                page.keyboard.press("e")
                page.wait_for_timeout(1100)
                evidence["steps"].append("press real E only on visually likely courier prompt")
            else:
                evidence["steps"].append(
                    "NO COURIER PROMPT: do not press E, avoid unintentionally mounting another vehicle"
                )

            eleventh = output / "11_bike_close_action.png"
            page.screenshot(path=str(eleventh))
            mounted_hint = visually_inspect_mount_hud(eleventh)
            evidence["visual_mount_hints"] = [{"frame": eleventh.name, **mounted_hint}]
            visually_mounted = candidate and mounted_hint["hint"] == "possible_mounted"
            evidence["courier_mount_visual_candidate"] = visually_mounted
            if visually_mounted:
                page.keyboard.down("w")
                page.wait_for_timeout(1400)
                page.keyboard.up("w")
                page.wait_for_timeout(550)
                evidence["steps"].append("hold real W only after visible [DISMOUNT] HUD candidate")
            else:
                evidence["steps"].append("no mounted HUD candidate: suppress driving and tuner attempt")
            twelfth = output / "12_post_close_action_drive.png"
            page.screenshot(path=str(twelfth))

            evidence["bike_mount_verification"] = (
                "REQUIRES_VISUAL_INSPECTION_OF_11_AND_12"
                if visually_mounted else
                ("BLOCKED_MOUNT_HUD_NOT_VISIBLE" if candidate else "BLOCKED_NO_COURIER_PROMPT_CANDIDATE")
            )
            evidence["mission_outcome_verification"] = "UNVERIFIED"
            evidence["frame_change"] = {
                "spawn_to_forward": frame_change(first, second),
                "forward_to_diagonal": frame_change(second, third),
                "radio_to_map": frame_change(fourth, fifth),
                "fresh_start_to_bike_approach": frame_change(seventh, eighth),
                "approach_to_preaction": frame_change(eighth, ninth),
                "preaction_to_bike_candidate_search": frame_change(ninth, tenth),
                "candidate_action_to_followup": frame_change(eleventh, twelfth),
            }

            if visually_mounted:
                # No state setters: real Space/E, on-foot movement and mouse.
                # This attempt is captured but must not be called a success
                # without inspection of the actual tuner and mission HUD.
                page.keyboard.down("Space")
                page.wait_for_timeout(2500)
                page.keyboard.up("Space")
                page.wait_for_timeout(350)
                thirteenth = output / "13_brake_for_tuner.png"
                page.screenshot(path=str(thirteenth))

                page.keyboard.press("e")
                page.wait_for_timeout(800)
                fourteenth = output / "14_tuner_dismount_attempt.png"
                page.screenshot(path=str(fourteenth))
                after_dismount = visually_inspect_mount_hud(fourteenth)
                evidence["visual_mount_hints"].append({"frame": fourteenth.name, **after_dismount})
                # Do not accidentally drive the bike toward the mast or issue
                # another E that might remount it after a successful dismount.
                if after_dismount["hint"] == "possible_mounted":
                    page.keyboard.down("Space")
                    page.wait_for_timeout(1700)
                    page.keyboard.up("Space")
                    page.wait_for_timeout(450)
                    page.keyboard.press("e")
                    page.wait_for_timeout(750)
                    dismount_retry = output / "14a_dismount_recheck.png"
                    page.screenshot(path=str(dismount_retry))
                    after_dismount = visually_inspect_mount_hud(dismount_retry)
                    evidence["visual_mount_hints"].append({"frame": dismount_retry.name, **after_dismount})
                if after_dismount["hint"] != "possible_on_foot":
                    evidence["steps"].append("dismount not visually verified: no on-foot tuner gesture claim")
                else:
                    evidence["steps"].append("visible on-foot HUD after real E dismount")

                if after_dismount["hint"] == "possible_on_foot":
                    page.keyboard.down("w")
                    page.keyboard.down("d")
                    page.wait_for_timeout(540)
                    page.keyboard.up("d")
                    page.keyboard.up("w")
                    page.wait_for_timeout(350)
                    fourteenth_b = output / "14b_walk_to_tuner.png"
                    page.screenshot(path=str(fourteenth_b))
    
                    # Do not press E blindly at the 5m mission-arrival radius.
                    # Main's real Web frames show an actionable 2m SEEK [E]
                    # TUNE SIGNAL after two short forward moves. DRIVE COUPE
                    # can have nearly identical prompt geometry, so require
                    # the highlighted action AND the cyan ready-to-tune cue.
                    tuner_candidate = False
                    evidence["tuner_wayfinding_probes"] = []
                    for index, (keys, duration_ms) in enumerate([
                        (("w",), 210), (("w",), 210),
                        (("w",), 210), (("w",), 210),
                        (("w", "a"), 170), (("w", "d"), 170),
                    ], 1):
                        for key in keys:
                            page.keyboard.down(key)
                        page.wait_for_timeout(duration_ms)
                        for key in reversed(keys):
                            page.keyboard.up(key)
                        page.wait_for_timeout(250)
                        probe = output / f"14c_tuner_approach_{index:02d}.png"
                        page.screenshot(path=str(probe))
                        glyph = visually_inspect_action_label(probe)
                        cue = visually_inspect_tuner_wayfinding(probe)
                        evidence["tuner_wayfinding_probes"].append({
                            "frame": probe.name, "keyboard": "+".join(keys),
                            "glyph": glyph, "cue": cue,
                        })
                        is_long_highlighted_action = (
                            122 <= glyph.get("glyph_band_width", 0) <= 131
                            and 730 <= glyph.get("green_pixels", 0) <= 815
                        )
                        if is_long_highlighted_action and cue["hint"] == "possible_ready_tuner_wayfinding":
                            tuner_candidate = True
                            evidence["steps"].append(
                                "visible near-tuner cue plus highlighted long E action after real movement"
                            )
                            break
                    evidence["tuner_prompt_visual_candidate"] = tuner_candidate
                    evidence["tuner_candidate_is_authoritative"] = False
                    if not tuner_candidate:
                        evidence["steps"].append("NO ACTIONABLE TUNER CANDIDATE: do not press blind E")
                        evidence["tuner_spoof_verification"] = "NOT_ATTEMPTED_NO_TUNER_PROMPT_CANDIDATE"
                        evidence["core_extraction_verification"] = "NOT_ATTEMPTED_NO_TUNER_PROMPT_CANDIDATE"
                        evidence["pursuit_verification"] = "NOT_ATTEMPTED_NO_TUNER_PROMPT_CANDIDATE"
                    else:
                        page.keyboard.press("e")
                        page.wait_for_timeout(750)
                        fifteenth = output / "15_tuner_interact_attempt.png"
                        page.screenshot(path=str(fifteenth))
    
                        page.mouse.move(300, 280)
                        page.mouse.down()
                        page.mouse.move(620, 280, steps=48)
                        page.wait_for_timeout(850)
                        sixteenth = output / "16_tuner_drag_held.png"
                        page.screenshot(path=str(sixteenth))
                        page.mouse.up()
                        page.wait_for_timeout(600)
                        seventeenth = output / "17_after_tuner_drag.png"
                        page.screenshot(path=str(seventeenth))
    
                        evidence["steps"].append(
                            "real Space/E, W+D and mouse-drag tuner attempt; outcome to inspect"
                        )
                        evidence["tuner_spoof_verification"] = (
                            "REQUIRES_VISUAL_INSPECTION_OF_13_TO_17"
                            if after_dismount["hint"] == "possible_on_foot"
                            else "UNVERIFIED_NO_ON_FOOT_HUD"
                        )
                        evidence["frame_change"].update({
                            "brake_to_dismount": frame_change(thirteenth, fourteenth),
                            "dismount_to_tuner_approach": frame_change(fourteenth, fourteenth_b),
                            "approach_to_tuner_interaction": frame_change(fourteenth_b, fifteenth),
                            "tuner_interaction_to_drag": frame_change(fifteenth, sixteenth),
                            "tuner_drag_to_release": frame_change(sixteenth, seventeenth),
                        })
    
                        # Follow the actual rendered [E] PEEL PANEL action, not a
                        # presumed successful mission state. The game owns every
                        # gesture, core extraction and pursuit transition.
                        panel_hint = visually_inspect_action_label(seventeenth)
                        evidence["visual_action_hints"].append({
                            "frame": seventeenth.name, **panel_hint
                        })
                        panel_candidate = panel_hint["hint"] == "possible_core_panel_action"
                        evidence["panel_wayfinding_probes"] = []
                        if not panel_candidate:
                            # Real Chromium source fb302e28 shows CORE PANEL //
                            # 7m // AHEAD on tuner lock. The former S+A first step
                            # increased the displayed distance to 8m and diverted
                            # toward the rover. Probe short forward steps first;
                            # adjust laterally only if the real [E] panel prompt
                            # has not appeared. No destination coordinates or
                            # Godot state are read by this browser-only route.
                            for index, (keys, duration_ms) in enumerate([
                                (("w",), 210), (("w",), 210),
                                (("w",), 210), (("w",), 210),
                                (("w",), 210), (("w",), 210),
                                (("w",), 210), (("w",), 210),
                                (("w", "a"), 180), (("w", "d"), 180),
                                (("a",), 170), (("d",), 170),
                                (("w",), 210), (("s",), 170),
                            ], 1):
                                for key in keys:
                                    page.keyboard.down(key)
                                page.wait_for_timeout(duration_ms)
                                for key in reversed(keys):
                                    page.keyboard.up(key)
                                page.wait_for_timeout(280)
                                approach = output / f"17b_panel_approach_{index:02d}.png"
                                page.screenshot(path=str(approach))
                                hint = visually_inspect_action_label(approach)
                                evidence["panel_wayfinding_probes"].append({
                                    "frame": approach.name, "keyboard": "+".join(keys),
                                    **hint
                                })
                                if hint["hint"] == "possible_core_panel_action":
                                    panel_candidate = True
                                    break
                        evidence["core_panel_prompt_visual_candidate"] = panel_candidate
                        evidence["core_panel_candidate_is_authoritative"] = False
                        if panel_candidate:
                            page.keyboard.press("e")
                            page.wait_for_timeout(550)
                            eighteenth = output / "18_panel_peel_prompt_attempt.png"
                            page.screenshot(path=str(eighteenth))
                            evidence["steps"].append("press real E on visually likely [E] PEEL PANEL")
    
                            # The retained gesture requires a downward peel, not the
                            # horizontal tuner drag. A real mouse press, move, and
                            # release must produce the exposed-core UI on its own.
                            page.mouse.move(410, 190)
                            page.mouse.down()
                            page.mouse.move(410, 420, steps=42)
                            page.wait_for_timeout(450)
                            nineteenth = output / "19_panel_peel_drag_held.png"
                            page.screenshot(path=str(nineteenth))
                            page.mouse.up()
                            page.wait_for_timeout(300)
                            nineteenth_b = output / "19b_panel_peel_released.png"
                            page.screenshot(path=str(nineteenth_b))
                            evidence["steps"].append("real left-mouse drag downward 230px and release; screenshot exposure")
    
                            # [E] is the documented core-tap binding while the
                            # EXPOSE_CORE overlay is visible. Capture the result
                            # without calling any Godot state getter or setter.
                            page.keyboard.press("e")
                            page.wait_for_timeout(1000)
                            twentieth = output / "20_core_extraction_attempt.png"
                            page.screenshot(path=str(twentieth))
                            page.wait_for_timeout(5200)
                            twenty_first = output / "21_pursuit_after_core_attempt.png"
                            page.screenshot(path=str(twenty_first))
                            evidence["steps"].append("press real E to tap exposed core; observe 5.2 seconds for echo/pursuit")
                            evidence["core_extraction_verification"] = "REQUIRES_VISUAL_AND_CONSOLE_INSPECTION_OF_18_TO_21"

                            # Probe the first genuine chase outcome with actual
                            # browser keyboard input. No Godot state calls, path
                            # teleports, forced evasion, or forged mission event.
                            # Start with camera-back (away from the panel yard),
                            # then a short lateral route toward the known exit.
                            evidence["pursuit_escape_input_probes"] = []
                            for index, (keys, duration_ms) in enumerate([
                                (("s",), 1050),
                                (("s",), 900),
                                (("s", "a"), 1350),
                                (("s",), 2100),
                                (("s",), 2000),
                            ], 1):
                                for key in keys:
                                    page.keyboard.down(key)
                                page.wait_for_timeout(duration_ms)
                                for key in reversed(keys):
                                    page.keyboard.up(key)
                                page.wait_for_timeout(300)
                                snapshot = output / f"22_escape_input_{index:02d}.png"
                                page.screenshot(path=str(snapshot))
                                evidence["pursuit_escape_input_probes"].append({
                                    "frame": snapshot.name, "keys": "+".join(keys),
                                    "duration_ms": duration_ms,
                                    "action_hint": visually_inspect_action_label(snapshot),
                                    "mount_hint": visually_inspect_mount_hud(snapshot),
                                })
                            page.wait_for_timeout(3600)
                            outcome = output / "23_mission_outcome_observation.png"
                            page.screenshot(path=str(outcome))
                            evidence["steps"].append(
                                "real on-foot S/S+A escape keys for 7.4s, then 3.6s of outcome observation"
                            )
                            observed_messages = [
                                m.get("text", "") for m in evidence["messages"]
                                if m.get("type") == "console_log"
                            ]
                            evidence["mission_outcome_log_candidates"] = [
                                message for message in observed_messages if (
                                    "TARGET INTERCEPTED" in message
                                    or "Recovery complete. Transitioned to RETRY_READY" in message
                                    or "Contact evaded" in message
                                    or "De-escalation completed" in message
                                    or "JOB COMPLETE" in message
                                )
                            ]
                            if any("TARGET INTERCEPTED" in message for message in observed_messages):
                                evidence["mission_outcome_verification"] = "INTERCEPTION_LOG_CANDIDATE_REQUIRES_HUD_INSPECTION"
                            elif any("De-escalation completed" in message for message in observed_messages):
                                evidence["mission_outcome_verification"] = "EVASION_LOG_CANDIDATE_REQUIRES_HUD_INSPECTION"
                            else:
                                evidence["mission_outcome_verification"] = "UNVERIFIED_NO_CLEAR_ESCAPE_OR_INTERCEPTION"
                            evidence["pursuit_verification"] = "REQUIRES_VISUAL_AND_CONSOLE_INSPECTION_OF_20_TO_21"
                            evidence["frame_change"].update({
                                "panel_prompt_to_peel_start": frame_change(seventeenth, eighteenth),
                                "peel_start_to_drag": frame_change(eighteenth, nineteenth),
                                "peel_release_to_core_attempt": frame_change(nineteenth_b, twentieth),
                                "core_attempt_to_pursuit_observation": frame_change(twentieth, twenty_first),
                            })
                        else:
                            evidence["core_extraction_verification"] = "NOT_ATTEMPTED_NO_PANEL_ACTION_CANDIDATE"
                            evidence["pursuit_verification"] = "NOT_ATTEMPTED_NO_PANEL_ACTION_CANDIDATE"
                else:
                    evidence["tuner_spoof_verification"] = "NOT_ATTEMPTED_NO_ON_FOOT_HUD"
                    evidence["core_extraction_verification"] = "NOT_ATTEMPTED_NO_ON_FOOT_HUD"
                    evidence["pursuit_verification"] = "NOT_ATTEMPTED_NO_ON_FOOT_HUD"
            else:
                evidence["tuner_spoof_verification"] = "NOT_ATTEMPTED_NO_VISIBLE_COURIER_MOUNT"
                evidence["core_extraction_verification"] = "NOT_ATTEMPTED_NO_VISIBLE_COURIER_MOUNT"
                evidence["pursuit_verification"] = "NOT_ATTEMPTED_NO_VISIBLE_COURIER_MOUNT"

            evidence["canvas"] = page.evaluate("({w:canvas.width,h:canvas.height})")
            evidence["finished"] = True
            context.close()
            browser.close()
    except Exception as exc:
        evidence["failure"] = str(exc)
    finally:
        server.shutdown()
        os.chdir(old_cwd)
        (output / "playthrough.json").write_text(json.dumps(evidence, indent=2) + "\n")
        print(json.dumps({
            "finished": evidence["finished"], "source_sha": source_sha,
            "frame_change": evidence.get("frame_change", {}),
            "failure": evidence.get("failure"),
            "messages_tail": evidence["messages"][-8:],
        }), flush=True)
    return 0 if evidence["finished"] else 2


if __name__ == "__main__":
    raise SystemExit(main())
