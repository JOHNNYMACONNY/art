extends SceneTree

# #214 — the authored 0.5m core deck must be traversable with retained
# on-foot movement. This uses real CharacterBody3D physics/joystick input,
# but it is a controlled scene fixture, NOT browser keyboard proof.
const SCENE := "res://scenes/prototype/scrap_test_block.tscn"

func _init() -> void:
    call_deferred("_run")

func _finish(code: int, game: Node = null) -> void:
    if is_instance_valid(game):
        game.queue_free()
    await process_frame
    await process_frame
    quit(code)

func _fail(reason: String, game: Node = null) -> void:
    push_error("[MISSION_PANEL_WALKWAY_214] %s" % reason)
    await _finish(1, game)

func _run() -> void:
    var packed: PackedScene = load(SCENE) as PackedScene
    if packed == null:
        await _fail("Retained playable scene failed to load")
        return
    var game: Node3D = packed.instantiate() as Node3D
    root.add_child(game)
    await process_frame
    await physics_frame
    await physics_frame
    var runner: PlayerRunner = game.get_node_or_null("Runner") as PlayerRunner
    var camera: Camera3D = game.get_node_or_null("ChinatownCamera3D") as Camera3D
    var panel: CorrodedPanel = game.get_node_or_null("CorrodedPanel") as CorrodedPanel
    var ramp: StaticBody3D = game.get_node_or_null("PanelAccessRamp") as StaticBody3D
    if runner == null or camera == null or panel == null or ramp == null:
        await _fail("Core, runner, camera or physical access ramp missing", game)
        return
    var collision: CollisionShape3D = ramp.get_node_or_null("CollisionShape3D") as CollisionShape3D
    if collision == null or collision.disabled:
        await _fail("Core deck access ramp has no enabled physical collision", game)
        return
    # The walkway must remain traversable only by the on-foot runner;
    # adding a new physical barrier to the courier/gate pursuit lane is
    # a real canonical V4 regression, not an acceptable side effect.
    if (ramp.collision_layer & runner.collision_mask) == 0:
        await _fail("Runner mask does not collide with the new access ramp", game)
        return
    for vehicle in [game.get("courier_bike"), game.get("scrap_hauler"), game.get("muscle_coupe")]:
        var moving_vehicle: CollisionObject3D = vehicle as CollisionObject3D
        if moving_vehicle != null and (ramp.collision_layer & moving_vehicle.collision_mask) != 0:
            await _fail("Access ramp incorrectly blocks vehicle escape lane: %s" % moving_vehicle.name, game)
            return

    # Godot scene Transform3D serializes basis rows. The front lip must
    # dip below floor, while the back overlaps the half-meter platform.
    # Otherwise a capsule collides with an uphill wall before traversal.
    var ramp_front: Vector3 = ramp.to_global(Vector3(0.0, 0.07, 1.5))
    var ramp_rear: Vector3 = ramp.to_global(Vector3(0.0, 0.07, -1.5))
    if ramp_front.y > 0.03 or ramp_rear.y < 0.55:
        await _fail("Access ramp slopes wrong way or has a high entry lip, front=%s rear=%s" % [ramp_front, ramp_rear], game)
        return

    # Isolate the physical east/west camera projection while retaining the
    # real PlayerRunner movement/acceleration, ground and obstacle collisions.
    camera.set_process(false)
    camera.set_physics_process(false)
    camera.global_transform = Transform3D(Basis.IDENTITY, Vector3(0.0, 12.0, 10.0))
    runner.global_position = Vector3(0.0, 0.0, -0.9)
    runner.velocity = Vector3.ZERO
    var started: Vector3 = runner.global_position
    runner.set_joystick_input(Vector2(0.0, -1.0))

    var reached: bool = false
    for tick in range(110):
        await physics_frame
        if runner.global_position.z < -4.8 and runner.global_position.distance_to(panel.global_position) < 2.3:
            reached = true
            break
    runner.set_joystick_input(Vector2.ZERO)
    if not reached:
        await _fail("Runner blocked before physical panel range, start=%s end=%s panel=%s" % [started, runner.global_position, panel.global_position], game)
        return
    if runner.global_position.y < 0.25:
        await _fail("Runner reached deck but never climbed retained raised surface, end=%s" % runner.global_position, game)
        return
    print("[MISSION_PANEL_WALKWAY_214] PASS — actual runner movement crossed raised step via collidable ramp to panel range: %s" % runner.global_position)
    await _finish(0, game)
