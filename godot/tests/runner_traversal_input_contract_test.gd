extends SceneTree

# Input contract for foot/vehicle/gesture and touch parity. Scene-level
# key dispatch, not browser keyboard or physical-device latency proof.
const GAME := "res://scenes/prototype/scrap_test_block.tscn"

func _init() -> void:
	call_deferred("_run")

func _finish(exit_code: int, scene: Node = null) -> void:
	if is_instance_valid(scene):
		scene.queue_free()
	await process_frame
	await process_frame
	quit(exit_code)

func _fail(reason: String, scene: Node = null) -> void:
	push_error("[RUNNER_TRAVERSAL_INPUT] %s" % reason)
	await _finish(1, scene)

func _key(code: Key, down: bool = true) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.pressed = down
	event.echo = false
	return event

func _run() -> void:
	var packed := load(GAME) as PackedScene
	if packed == null:
		await _fail("Playable scene missing")
		return
	var scene := packed.instantiate()
	root.add_child(scene)
	await process_frame
	var ui := scene.get_node_or_null("CanvasLayer/TouchControlsUI") as TouchControlsUI
	if ui == null or ui.traversal_button == null or not ui.traversal_button.visible:
		await _fail("On-foot touch JUMP / VAULT control not visible", scene)
		return
	var traversals := [0]
	var strikes := [0]
	var brakes := [0]
	ui.traversal_pressed.connect(func(): traversals[0] += 1)
	ui.strike_pressed.connect(func(): strikes[0] += 1)
	ui.driving_handbrake_updated.connect(func(_value: bool): brakes[0] += 1)
	ui._input(_key(KEY_SPACE))
	if traversals[0] != 1 or strikes[0] != 0:
		await _fail("On-foot Space must traverse, not strike", scene)
		return
	ui._input(_key(KEY_J))
	if strikes[0] != 1:
		await _fail("J must retain melee attack binding", scene)
		return
	ui._on_traversal_button_clicked()
	if traversals[0] != 2:
		await _fail("Touch traversal button must match foot Space", scene)
		return
	ui.show_gesture_overlay("TUNE_SIGNAL")
	if ui.traversal_button.visible:
		await _fail("Traversal button leaked through terminal interaction overlay", scene)
		return
	ui._input(_key(KEY_SPACE))
	ui._on_traversal_button_clicked()
	if traversals[0] != 2:
		await _fail("Traversal must not interrupt tuner/peel interaction", scene)
		return
	ui.close_interaction_overlay()
	var surveyed_ui := ui as GearsSurveyedRouteTouchControls
	if surveyed_ui == null:
		await _fail("Playable scene is not wired to surveyed route UI", scene)
		return
	surveyed_ui.set_map_modal_active(true)
	if surveyed_ui.traversal_button.visible:
		await _fail("Jump touch control remains active over open map", scene)
		return
	surveyed_ui._input(_key(KEY_SPACE))
	surveyed_ui._on_traversal_button_clicked()
	if traversals[0] != 2:
		await _fail("Open map leaked foot Space or touch jump", scene)
		return
	surveyed_ui.set_map_modal_active(false)
	ui.set_mode(TouchControlsUI.UIMode.VEHICLE_DRIVING)
	if ui.traversal_button.visible:
		await _fail("Foot traversal button leaked into vehicle driving", scene)
		return
	var brakes_before: int = int(brakes[0])
	ui._input(_key(KEY_SPACE))
	if traversals[0] != 2 or brakes[0] <= brakes_before:
		await _fail("Vehicle Space no longer controls retained handbrake", scene)
		return
	ui._input(_key(KEY_SPACE, false))
	ui.set_mode(TouchControlsUI.UIMode.FOOT_TRAVERSAL)
	if not ui.traversal_button.visible:
		await _fail("Touch traversal did not return after dismount", scene)
		return
	print("[RUNNER_TRAVERSAL_INPUT] PASS — foot Space and touch button traverse, J melee, gesture lock, vehicle Space handbrake")
	await _finish(0, scene)
