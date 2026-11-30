extends SceneTree

# Grounded physical movement contracts; controlled scene fixtures, not a claim
# of end-to-end keyboard mission completion.
const RUNNER := "res://scenes/player/runner.tscn"

func _init() -> void:
	call_deferred("_run")

func _finish(code: int, stage: Node = null) -> void:
	if is_instance_valid(stage):
		stage.queue_free()
	await process_frame
	await process_frame
	quit(code)

func _fail(why: String, stage: Node = null) -> void:
	push_error("[RUNNER_GROUNDED_TRAVERSAL] %s" % why)
	await _finish(1, stage)

func _solid(parent: Node3D, name: String, center: Vector3, size: Vector3) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = name
	body.position = center
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	body.add_child(shape)
	parent.add_child(body)
	return body

func _wait_grounded(runner: PlayerRunner, ticks: int = 140) -> bool:
	for i in range(ticks):
		await physics_frame
		if runner.is_on_floor():
			return true
	return false

func _wait_traversal_settled(runner: PlayerRunner, ticks: int = 170) -> bool:
	# move_and_collide carries the capsule during vault/mantle but does not
	# refresh CharacterBody3D's is_on_floor flag until regular move_and_slide.
	for i in range(ticks):
		await physics_frame
		if int(runner.get("_traverse_stage")) == 0:
			await physics_frame
			await physics_frame
			return runner.is_on_floor()
	return false

func _run() -> void:
	var packed: PackedScene = load(RUNNER) as PackedScene
	if packed == null:
		await _fail("Runner scene cannot be loaded")
		return
	var stage := Node3D.new()
	stage.name = "TraversalPhysicsFixture"
	root.add_child(stage)
	_solid(stage, "Ground", Vector3(0.0, -0.5, 0.0), Vector3(30, 1, 30))
	var camera := Camera3D.new()
	camera.name = "TraversalCamera"
	camera.position = Vector3(0.0, 8.0, 8.0)
	camera.current = true
	stage.add_child(camera)
	var runner := packed.instantiate() as PlayerRunner
	if runner == null:
		await _fail("Runner scene has wrong type", stage)
		return
	stage.add_child(runner)
	runner.position = Vector3.ZERO
	if not await _wait_grounded(runner):
		await _fail("Ground floor detection absent after gravity/slide", stage)
		return
	var events: Array[String] = []
	runner.traversal_started.connect(func(kind: String): events.append(kind))
	if not runner.request_traversal_action() or events.back() != "jump":
		await _fail("Free-space Space action must produce jump", stage)
		return
	if runner.request_traversal_action():
		await _fail("Airborne double jump was accepted", stage)
		return
	var airborne_footsteps := [0]
	runner.footstep_triggered.connect(func(): airborne_footsteps[0] += 1)
	runner.set_joystick_input(Vector2(0.0, -1.0))
	var apex := runner.global_position.y
	for i in range(25):
		await physics_frame
		apex = maxf(apex, runner.global_position.y)
	if airborne_footsteps[0] != 0:
		await _fail("Jumping with horizontal input played footsteps in midair", stage)
		return
	runner.set_joystick_input(Vector2.ZERO)
	for i in range(15):
		await physics_frame
		apex = maxf(apex, runner.global_position.y)
	if apex < 0.45:
		await _fail("Jump never lifted capsule; apex=%f" % apex, stage)
		return
	if not await _wait_grounded(runner):
		await _fail("Jump never landed back on real floor", stage)
		return
	runner.is_input_locked = true
	if runner.request_traversal_action():
		await _fail("Locked terminal interaction allowed traversal", stage)
		return
	runner.is_input_locked = false
	runner.set_mounted_posture(true)
	if runner.request_traversal_action():
		await _fail("Mounted handbrake-space was incorrectly used for jumping", stage)
		return
	runner.set_mounted_posture(false)
	await physics_frame

	# Face -Z into a low waist-high crate; normal walking cannot pass through.
	var crate := _solid(stage, "VaultCrate", Vector3(0.0, 0.33, -1.55), Vector3(2.2, 0.66, 1.3))
	runner.global_position = Vector3.ZERO
	runner.velocity = Vector3.ZERO
	if not await _wait_grounded(runner):
		await _fail("Runner not grounded for low vault fixture", stage)
		return
	var before := events.size()
	if not runner.request_traversal_action() or events.size() != before + 1 or events.back() != "vault":
		await _fail("Reachable 0.66m crate must cause contextual vault, not free jump", stage)
		return
	var crossed := false
	for i in range(130):
		await physics_frame
		if runner.global_position.z < -1.10:
			crossed = true
			break
	if not crossed:
		await _fail("Vault motion failed to physically cross crate, pos=%s" % runner.global_position, stage)
		return
	if not await _wait_traversal_settled(runner):
		await _fail("Vault did not physically complete and settle onto crate", stage)
		return

	# Taller ledges use the deliberate mantle mode, within a hard cap.
	crate.queue_free()
	await physics_frame
	var ledge := _solid(stage, "MantleLedge", Vector3(0.0, 0.55, -1.55), Vector3(2.2, 1.10, 1.3))
	runner.global_position = Vector3.ZERO
	runner.velocity = Vector3.ZERO
	if not await _wait_grounded(runner):
		await _fail("Runner not grounded for mantle fixture", stage)
		return
	before = events.size()
	if not runner.request_traversal_action() or events.size() != before + 1 or events.back() != "mantle":
		await _fail("1.1m ledge must use deliberate mantle", stage)
		return
	crossed = false
	for i in range(155):
		await physics_frame
		if runner.global_position.z < -1.10:
			crossed = true
			break
	if not crossed:
		await _fail("Mantle never crossed checked ledge, pos=%s" % runner.global_position, stage)
		return
	if not await _wait_traversal_settled(runner):
		await _fail("Mantle never physically completed and landed on actual ledge", stage)
		return

	# Exceeding the authored height cap must never produce an illicit mantle.
	ledge.queue_free()
	await physics_frame
	_solid(stage, "HighWall", Vector3(0.0, 1.05, -1.55), Vector3(2.2, 2.10, 1.3))
	runner.global_position = Vector3.ZERO
	runner.velocity = Vector3.ZERO
	# Repositioning in this white-box fixture invalidates the prior contact
	# cache; give the retained CharacterBody3D physics several real frames to
	# establish a new floor and rearm the consumed traversal input.
	for i in range(4):
		await physics_frame
	if not await _wait_grounded(runner):
		await _fail("Runner not grounded for high-wall reject fixture", stage)
		return
	before = events.size()
	var accepted := runner.request_traversal_action()
	if not accepted or events.size() != before + 1 or events.back() != "jump":
		await _fail("Tall wall rejected wrong: accepted=%s event=%s floor=%s consumed=%s stage=%s pos=%s" % [accepted, events.back(), runner.is_on_floor(), runner.get("_traversal_consumed"), runner.get("_traverse_stage"), runner.global_position], stage)
		return
	print("[RUNNER_GROUNDED_TRAVERSAL] PASS — jump/gravity/landing, no air-jump, lock/mount gates, physical low vault and tall mantle, high-wall reject")
	await _finish(0, stage)
