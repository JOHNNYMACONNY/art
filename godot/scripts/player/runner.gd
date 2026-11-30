class_name PlayerRunner
extends CharacterBody3D

# Runner Locomotion & Hero Identity Script
# Screen-relative analog movement, floating left-thumb joystick support, 8-way visual facing,
# authentic skeletal animation blending (idle, walk, run, bike_ride), and mounted motorcycle riding posture.

@export var move_speed: float = 8.5
@export var acceleration: float = 40.0
@export var friction: float = 35.0
# Grounded, physical traversal. The player has no free wall-climbing or flying.
@export var gravity_strength: float = 24.0
@export var jump_speed: float = 8.2
@export var vault_max_height: float = 0.85
@export var mantle_max_height: float = 1.35

const TRAVERSE_NONE := 0
const TRAVERSE_RISE := 1
const TRAVERSE_CROSS := 2
const GROUND_COYOTE_SECONDS := 0.11
const TRAVERSE_PROBE_DISTANCE := 1.15
const TRAVERSE_LANDING_DISTANCE := 1.35

var _ground_coyote: float = 0.0
var _traversal_consumed: bool = false
var _traverse_stage: int = TRAVERSE_NONE
var _traverse_target: Vector3 = Vector3.ZERO
var _traverse_kind: String = ""

@export var material_main: Material
@export var material_visor: Material
@export var material_comm: Material

@onready var mesh_pivot: Node3D = $MeshPivot
@onready var torso_node: Node3D = $MeshPivot/Torso
@onready var head_node: Node3D = $MeshPivot/Head
@onready var left_arm: Node3D = $MeshPivot/LeftArm
@onready var right_arm: Node3D = $MeshPivot/RightArm
@onready var left_leg: Node3D = $MeshPivot/LeftLeg
@onready var right_leg: Node3D = $MeshPivot/RightLeg
@onready var anim_player: AnimationPlayer = $MeshPivot/Model/AnimationPlayer if has_node("MeshPivot/Model/AnimationPlayer") else null

var joystick_vector := Vector2.ZERO
var is_input_locked: bool = false
var is_mounted: bool = false

const STRIKE_COOLDOWN_TIME: float = 0.38
const STRIKE_DURATION: float = 0.28
const STRIKE_REACH_M: float = 2.2
const STRIKE_ARC_DEG: float = 90.0
const STRIKE_DAMAGE: int = 1

# Production 09 — bounded Street Combat survivability. These are tracer tuning
# values, not a generalized RPG stat framework.
const MAX_HEALTH: float = 100.0
const MAX_ARMOR: float = 50.0
const DEFAULT_ARMOR: float = 25.0
const HIT_INVULNERABILITY_SEC: float = 0.55
const SAFE_RECOVERY_DELAY_SEC: float = 3.0
const SAFE_RECOVERY_RATE: float = 12.0
const SAFE_RECOVERY_CAP: float = 65.0

var current_health: float = MAX_HEALTH
var current_armor: float = DEFAULT_ARMOR
var _damage_immunity_remaining: float = 0.0
var _time_since_damage: float = 0.0
var _safe_recovery_enabled: bool = false
var _depletion_emitted: bool = false

var is_striking: bool = false
var _strike_timer: float = 0.0
var _strike_cooldown: float = 0.0

signal footstep_triggered
signal traversal_started(kind: String)
signal traversal_finished(kind: String)
signal strike_triggered(hit_target: Node3D, hit_pos: Vector3)
signal strike_performed
signal vitals_changed(health: float, armor: float)
signal damage_taken(raw_damage: float, health_damage: float, armor_damage: float)
signal depleted

var _step_timer: float = 0.0
var _anim_time: float = 0.0

func _ready() -> void:
	# Floor snap retains grounding at the top of low slopes/ramps. It never
	# authorizes stepping through a vertical wall.
	floor_snap_length = 0.25
	_setup_mesh_materials()
	_setup_car_animations()
	_setup_bike_animations()
	_reset_standing_pose()
	if anim_player and anim_player.has_animation("idle"):
		anim_player.play("idle")

func _setup_car_animations() -> void:
	if not anim_player:
		return
	var lib := anim_player.get_animation_library("")
	if not lib:
		return
	if ResourceLoader.exists("res://scenes/player/anim_car_drive.res"):
		if lib.has_animation("car_drive"):
			lib.remove_animation("car_drive")
		lib.add_animation("car_drive", load("res://scenes/player/anim_car_drive.res"))
	if ResourceLoader.exists("res://scenes/player/anim_car_steer_left.res"):
		if lib.has_animation("car_steer_left"):
			lib.remove_animation("car_steer_left")
		lib.add_animation("car_steer_left", load("res://scenes/player/anim_car_steer_left.res"))
	if ResourceLoader.exists("res://scenes/player/anim_car_steer_right.res"):
		if lib.has_animation("car_steer_right"):
			lib.remove_animation("car_steer_right")
		lib.add_animation("car_steer_right", load("res://scenes/player/anim_car_steer_right.res"))

func _setup_bike_animations() -> void:
	if not anim_player:
		return
	var lib := anim_player.get_animation_library("")
	if not lib:
		return
	if ResourceLoader.exists("res://scenes/player/anim_bike_ride.res"):
		if lib.has_animation("bike_ride"):
			lib.remove_animation("bike_ride")
		lib.add_animation("bike_ride", load("res://scenes/player/anim_bike_ride.res"))
	if ResourceLoader.exists("res://scenes/player/anim_bike_lean_left.res"):
		if lib.has_animation("bike_lean_left"):
			lib.remove_animation("bike_lean_left")
		lib.add_animation("bike_lean_left", load("res://scenes/player/anim_bike_lean_left.res"))
	if ResourceLoader.exists("res://scenes/player/anim_bike_lean_right.res"):
		if lib.has_animation("bike_lean_right"):
			lib.remove_animation("bike_lean_right")
		lib.add_animation("bike_lean_right", load("res://scenes/player/anim_bike_lean_right.res"))

const SKIN_ATLASES = {
	"DEFAULT": preload("res://textures/urban_clutter/tex_runner_atlas.png"),
	"SILENT_CORE": preload("res://textures/urban_clutter/tex_runner_atlas_silent_core.png")
}

@export_enum("DEFAULT", "SILENT_CORE") var skin_variant: String = "DEFAULT":
	set(val):
		skin_variant = val
		if is_node_ready():
			set_skin(skin_variant)

func _setup_mesh_materials() -> void:
	var runner_mesh := find_child("Runner_Mesh", true, false) as MeshInstance3D
	if runner_mesh:
		if material_main:
			runner_mesh.set_surface_override_material(0, material_main.duplicate())
		if material_visor:
			runner_mesh.set_surface_override_material(1, material_visor.duplicate())
		if material_comm:
			runner_mesh.set_surface_override_material(2, material_comm.duplicate())
	if skin_variant != "DEFAULT":
		set_skin(skin_variant)

func set_skin(skin_id: String) -> void:
	skin_variant = skin_id
	if not SKIN_ATLASES.has(skin_id):
		return
	var atlas: Texture2D = SKIN_ATLASES[skin_id]
	var runner_mesh := find_child("Runner_Mesh", true, false) as MeshInstance3D
	if not runner_mesh:
		return
	for i in range(3):
		var mat := runner_mesh.get_surface_override_material(i)
		if mat is ShaderMaterial:
			mat.set_shader_parameter("albedo_texture", atlas)
		else:
			var base_src := material_main if i == 0 else (material_visor if i == 1 else material_comm)
			if base_src is ShaderMaterial:
				var new_mat := base_src.duplicate() as ShaderMaterial
				new_mat.set_shader_parameter("albedo_texture", atlas)
				runner_mesh.set_surface_override_material(i, new_mat)



var current_vehicle_posture: String = "none"
var current_steering: float = 0.0
var target_steering: float = 0.0

func set_vehicle_steering(steer: float) -> void:
	target_steering = clampf(steer, -1.0, 1.0)

func _physics_process(delta: float) -> void:
	_update_survivability(delta)
	if _strike_cooldown > 0.0:
		_strike_cooldown = maxf(0.0, _strike_cooldown - delta)

	if is_striking:
		_strike_timer += delta
		var strike_progress: float = clampf(_strike_timer / STRIKE_DURATION, 0.0, 1.0)
		if right_arm:
			if strike_progress < 0.4:
				var t := strike_progress / 0.4
				right_arm.rotation.x = lerp_angle(deg_to_rad(-10.0), deg_to_rad(-85.0), t)
				right_arm.rotation.y = lerp_angle(deg_to_rad(4.0), deg_to_rad(-25.0), t)
			else:
				var t := (strike_progress - 0.4) / 0.6
				right_arm.rotation.x = lerp_angle(deg_to_rad(-85.0), deg_to_rad(-10.0), t)
				right_arm.rotation.y = lerp_angle(deg_to_rad(-25.0), deg_to_rad(4.0), t)
		if torso_node:
			if strike_progress < 0.4:
				torso_node.rotation.y = lerp_angle(0.0, deg_to_rad(-18.0), strike_progress / 0.4)
			else:
				torso_node.rotation.y = lerp_angle(deg_to_rad(-18.0), 0.0, (strike_progress - 0.4) / 0.6)
		if _strike_timer >= STRIKE_DURATION:
			is_striking = false
			_reset_standing_pose()

	if is_mounted:
		_traverse_stage = TRAVERSE_NONE
		_ground_coyote = 0.0
		current_steering = move_toward(current_steering, target_steering, delta * 8.0)
		if current_vehicle_posture == "car":
			var target_anim := "car_drive"
			if current_steering > 0.15:
				target_anim = "car_steer_right"
			elif current_steering < -0.15:
				target_anim = "car_steer_left"
			if anim_player and anim_player.has_animation(target_anim):
				if anim_player.current_animation != target_anim:
					anim_player.play(target_anim, 0.15)
		else:
			var target_anim := "bike_ride"
			if current_steering > 0.15:
				target_anim = "bike_lean_right"
			elif current_steering < -0.15:
				target_anim = "bike_lean_left"
			if anim_player and anim_player.has_animation(target_anim):
				if anim_player.current_animation != target_anim:
					anim_player.play(target_anim, 0.15)
		return

	if is_input_locked:
		_traverse_stage = TRAVERSE_NONE
		velocity = Vector3.ZERO
		_reset_standing_pose()
		if anim_player and anim_player.has_animation("idle"):
			if anim_player.current_animation != "idle":
				anim_player.play("idle", 0.2)
		return

	if _traverse_stage != TRAVERSE_NONE:
		_advance_traversal(delta)
		return

	# Grounding expires after a short coyote window; jumping is only legal
	# while grounded (or immediately after running off a ledge).
	_ground_coyote = GROUND_COYOTE_SECONDS if is_on_floor() else maxf(0.0, _ground_coyote - delta)

	# Touch joystick has authority while active; otherwise accept physical/logical desktop keys.
	var input_dir := joystick_vector
	if input_dir.length() < 0.05:
		var kb_x: float = 0.0
		var kb_y: float = 0.0
		if Input.is_physical_key_pressed(KEY_D) or Input.is_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT) or Input.is_key_pressed(KEY_RIGHT) or Input.is_action_pressed("ui_right"):
			kb_x += 1.0
		if Input.is_physical_key_pressed(KEY_A) or Input.is_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT) or Input.is_key_pressed(KEY_LEFT) or Input.is_action_pressed("ui_left"):
			kb_x -= 1.0
		if Input.is_physical_key_pressed(KEY_S) or Input.is_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN) or Input.is_key_pressed(KEY_DOWN) or Input.is_action_pressed("ui_down"):
			kb_y += 1.0
		if Input.is_physical_key_pressed(KEY_W) or Input.is_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP) or Input.is_key_pressed(KEY_UP) or Input.is_action_pressed("ui_up"):
			kb_y -= 1.0
		input_dir = Vector2(kb_x, kb_y)
		if input_dir.length() > 1.0:
			input_dir = input_dir.normalized()

	if input_dir.length() > 0.05:
		# Preserve analog touch magnitude while deriving direction from the live camera basis.
		var input_strength: float = minf(input_dir.length(), 1.0)
		var normalized_input := input_dir.normalized()

		# Project the active camera's basis onto the horizontal plane. If no camera is
		# active yet, retain the historical 45-degree frame as a startup fallback.
		var camera_3d := get_viewport().get_camera_3d() if is_inside_tree() else null
		var forward_xz := Vector3(-0.707107, 0.0, -0.707107)
		var right_xz := Vector3(0.707107, 0.0, -0.707107)
		if camera_3d:
			var camera_basis := camera_3d.global_transform.basis
			var forward_candidate := Vector3(-camera_basis.z.x, 0.0, -camera_basis.z.z)
			if forward_candidate.length_squared() > 0.001:
				forward_xz = forward_candidate.normalized()
			var right_candidate := Vector3(camera_basis.x.x, 0.0, camera_basis.x.z)
			if right_candidate.length_squared() > 0.001:
				right_xz = right_candidate.normalized()

		# Screen space: Up = -Y, Down = +Y, Left = -X, Right = +X.
		var move_dir := (right_xz * normalized_input.x + forward_xz * (-normalized_input.y)).normalized()
		var target_vel := move_dir * (move_speed * input_strength)

		var horizontal := Vector3(velocity.x, 0.0, velocity.z).move_toward(target_vel, acceleration * delta)
		velocity.x = horizontal.x
		velocity.z = horizontal.z

		# 8-Way visual mesh facing direction
		if mesh_pivot:
			var target_angle := atan2(-move_dir.x, -move_dir.z)
			var snap_step: float = PI / 4.0
			var snapped_angle: float = round(target_angle / snap_step) * snap_step
			mesh_pivot.rotation.y = lerp_angle(mesh_pivot.rotation.y, snapped_angle, delta * 15.0)

		# Skeletal locomotion animation
		var cur_speed := velocity.length()
		if anim_player:
			if cur_speed < 4.5 and anim_player.has_animation("walk"):
				if anim_player.current_animation != "walk":
					anim_player.play("walk", 0.15)
				anim_player.speed_scale = clampf(cur_speed / 3.2, 0.6, 1.4)
			elif anim_player.has_animation("run"):
				if anim_player.current_animation != "run":
					anim_player.play("run", 0.15)
				anim_player.speed_scale = clampf(cur_speed / 8.5, 0.8, 1.6)

		# Compatibility procedural stride on dummy nodes
		_anim_time += delta * velocity.length() * 2.2
		var leg_swing: float = sin(_anim_time) * 0.55
		var arm_swing: float = sin(_anim_time) * 0.45
		if left_leg: left_leg.rotation.x = leg_swing
		if right_leg: right_leg.rotation.x = -leg_swing
		if left_arm: left_arm.rotation.x = -arm_swing
		if right_arm and not is_striking: right_arm.rotation.x = arm_swing
		if torso_node and not is_striking: torso_node.position.y = 1.15 + abs(sin(_anim_time * 2.0)) * 0.04
		if head_node: head_node.position = Vector3(0, 1.48 + abs(sin(_anim_time * 2.0)) * 0.03, -0.06)

		# Trigger recorded footstep audio only while physically grounded.
		# Jump velocity is vertical and must never count as foot travel.
		if is_on_floor():
			_step_timer += delta * Vector2(velocity.x, velocity.z).length()
			if _step_timer > 3.0:
				_step_timer = 0.0
				emit_signal("footstep_triggered")
		else:
			_step_timer = 0.0
	else:
		var horizontal := Vector3(velocity.x, 0.0, velocity.z).move_toward(Vector3.ZERO, friction * delta)
		velocity.x = horizontal.x
		velocity.z = horizontal.z
		_step_timer = 0.0
		if not is_striking:
			_reset_standing_pose()
		if anim_player and anim_player.has_animation("idle"):
			if anim_player.current_animation != "idle":
				anim_player.play("idle", 0.2)
				anim_player.speed_scale = 1.0

	# Separate vertical collision from screen-relative horizontal movement.
	# Old velocity.move_toward(target_vel) used to erase the Y component.
	if is_on_floor() and velocity.y <= 0.0:
		velocity.y = -0.1
	else:
		velocity.y = maxf(velocity.y - gravity_strength * delta, -35.0)
	move_and_slide()
	# Only a fresh physical slide proves landing. move_and_collide during
	# vault/mantle does not refresh the old floor flag, so clearing this
	# latch before move_and_slide could allow a midair second jump.
	if is_on_floor() and velocity.y <= 0.0:
		_traversal_consumed = false

# One contextual input: low obstruction = quick vault; reachable tall ledge
# = deliberate mantle; empty space = normal gravity-driven jump.
# All traversal actions require grounded state, collision checks and an
# unmounted, unlocked player. Striking stays on J.
func request_traversal_action() -> bool:
	if is_mounted or is_input_locked or is_striking or _traverse_stage != TRAVERSE_NONE or _traversal_consumed:
		return false
	if not is_on_floor() and _ground_coyote <= 0.0:
		return false
	var ledge := _scan_contextual_ledge()
	if not ledge.is_empty():
		_traverse_target = ledge["target"] as Vector3
		_traverse_kind = str(ledge["kind"])
		_traverse_stage = TRAVERSE_RISE
		_traversal_consumed = true
		_ground_coyote = 0.0
		velocity = Vector3.ZERO
		traversal_started.emit(_traverse_kind)
		return true
	velocity.y = jump_speed
	_traversal_consumed = true
	_ground_coyote = 0.0
	traversal_started.emit("jump")
	return true

func _scan_contextual_ledge() -> Dictionary:
	if not is_inside_tree():
		return {}
	var forward := get_facing_direction()
	forward.y = 0.0
	if forward.length_squared() < 0.1:
		return {}
	forward = forward.normalized()
	var state := get_world_3d().direct_space_state
	var front_query := PhysicsRayQueryParameters3D.create(
		global_position + Vector3.UP * 0.33,
		global_position + Vector3.UP * 0.33 + forward * TRAVERSE_PROBE_DISTANCE,
		collision_mask,
		[get_rid()]
	)
	var front := state.intersect_ray(front_query)
	if front.is_empty() or not (front.get("collider") is StaticBody3D):
		return {}
	var side_normal: Vector3 = front["normal"] as Vector3
	if side_normal.dot(forward) > -0.4 or absf(side_normal.y) > 0.35:
		return {}
	var top_at := global_position + forward * TRAVERSE_LANDING_DISTANCE
	var top_query := PhysicsRayQueryParameters3D.create(
		Vector3(top_at.x, global_position.y + mantle_max_height + 1.2, top_at.z),
		Vector3(top_at.x, global_position.y - 0.25, top_at.z),
		collision_mask,
		[get_rid()]
	)
	var top := state.intersect_ray(top_query)
	if top.is_empty() or not (top.get("collider") is StaticBody3D):
		return {}
	var top_normal: Vector3 = top["normal"] as Vector3
	if top_normal.dot(Vector3.UP) < 0.85:
		return {}
	var raised := (top["position"] as Vector3).y - global_position.y
	if raised < 0.24 or raised > mantle_max_height:
		return {}
	var landing: Vector3 = top["position"] as Vector3
	landing.y += 0.06
	var capsule := get_node_or_null("CollisionShape3D") as CollisionShape3D
	if capsule == null or capsule.shape == null:
		return {}
	var occupancy := PhysicsShapeQueryParameters3D.new()
	occupancy.shape = capsule.shape
	occupancy.transform = Transform3D(
		global_transform.basis, landing + Vector3.UP * 0.9
	)
	occupancy.collision_mask = collision_mask
	occupancy.exclude = [get_rid()]
	occupancy.margin = 0.015
	if not state.intersect_shape(occupancy, 1).is_empty():
		return {}
	return {
		"target": landing,
		"kind": "vault" if raised <= vault_max_height else "mantle",
	}

func _advance_traversal(delta: float) -> void:
	velocity = Vector3.ZERO
	var speed := 7.0 if _traverse_kind == "vault" else 4.5
	if _traverse_stage == TRAVERSE_RISE:
		# Raise the *real* capsule above the ledge before crossing. No free
		# lerp/teleport through geometry: abort if this physical sweep hits.
		var rise := _traverse_target.y + 0.08 - global_position.y
		if rise > 0.025:
			var collision := move_and_collide(Vector3.UP * minf(speed * delta, rise))
			if collision != null:
				_traverse_stage = TRAVERSE_NONE
				return
		else:
			_traverse_stage = TRAVERSE_CROSS
	if _traverse_stage == TRAVERSE_CROSS:
		var across := Vector3(
			_traverse_target.x - global_position.x,
			0.0,
			_traverse_target.z - global_position.z
		)
		if across.length() <= 0.07:
			var finished_kind := _traverse_kind
			_traverse_stage = TRAVERSE_NONE
			traversal_finished.emit(finished_kind)
		else:
			var collision := move_and_collide(across.limit_length(speed * delta))
			if collision != null:
				_traverse_stage = TRAVERSE_NONE

func set_safe_recovery_enabled(enabled: bool) -> void:
	_safe_recovery_enabled = enabled

func reset_vitals(health: float = MAX_HEALTH, armor: float = DEFAULT_ARMOR) -> void:
	current_health = clampf(health, 0.0, MAX_HEALTH)
	current_armor = clampf(armor, 0.0, MAX_ARMOR)
	_damage_immunity_remaining = 0.0
	_time_since_damage = 0.0
	_depletion_emitted = current_health <= 0.0
	vitals_changed.emit(current_health, current_armor)

func restock_armor() -> bool:
	if current_health <= 0.0 or current_armor >= MAX_ARMOR:
		return false
	current_armor = MAX_ARMOR
	vitals_changed.emit(current_health, current_armor)
	return true

func apply_damage(amount: float) -> Dictionary:
	var result := {
		"accepted": false,
		"raw_damage": maxf(amount, 0.0),
		"armor_damage": 0.0,
		"health_damage": 0.0,
		"depleted": current_health <= 0.0,
	}
	if amount <= 0.0 or current_health <= 0.0 or _damage_immunity_remaining > 0.0:
		return result

	var remaining := amount
	var armor_damage := minf(current_armor, remaining)
	current_armor = clampf(current_armor - armor_damage, 0.0, MAX_ARMOR)
	remaining -= armor_damage

	var health_before := current_health
	current_health = clampf(current_health - remaining, 0.0, MAX_HEALTH)
	var health_damage := health_before - current_health

	_damage_immunity_remaining = HIT_INVULNERABILITY_SEC
	_time_since_damage = 0.0
	result["accepted"] = true
	result["armor_damage"] = armor_damage
	result["health_damage"] = health_damage
	result["depleted"] = current_health <= 0.0
	damage_taken.emit(amount, health_damage, armor_damage)
	vitals_changed.emit(current_health, current_armor)

	if current_health <= 0.0 and not _depletion_emitted:
		_depletion_emitted = true
		depleted.emit()
	return result

func _update_survivability(delta: float) -> void:
	var safe_delta := maxf(delta, 0.0)
	_damage_immunity_remaining = maxf(0.0, _damage_immunity_remaining - safe_delta)
	_time_since_damage += safe_delta
	if not _safe_recovery_enabled or current_health <= 0.0 or current_health >= SAFE_RECOVERY_CAP:
		return
	if _time_since_damage < SAFE_RECOVERY_DELAY_SEC:
		return

	var previous_health := current_health
	current_health = minf(SAFE_RECOVERY_CAP, current_health + SAFE_RECOVERY_RATE * safe_delta)
	if not is_equal_approx(previous_health, current_health):
		vitals_changed.emit(current_health, current_armor)

func set_joystick_input(vec: Vector2) -> void:
	joystick_vector = vec

func get_facing_direction() -> Vector3:
	var facing_basis := mesh_pivot.global_transform.basis if mesh_pivot != null else global_transform.basis
	var facing := Vector3(-facing_basis.z.x, 0.0, -facing_basis.z.z)
	if facing.length_squared() <= 0.001:
		return Vector3.FORWARD
	return facing.normalized()

func set_mounted_posture(mounted: bool) -> void:
	set_vehicle_driving_posture(mounted, "bike")

func set_vehicle_driving_posture(mounted: bool, posture_type: String = "car") -> void:
	is_mounted = mounted
	current_vehicle_posture = posture_type if mounted else "none"
	if not mesh_pivot:
		return

	if is_instance_valid(anim_player):
		if mounted:
			if posture_type == "car" and anim_player.has_animation("car_drive"):
				anim_player.play("car_drive", 0.15)
			elif anim_player.has_animation("bike_ride"):
				anim_player.play("bike_ride", 0.15)
		elif anim_player.has_animation("idle"):
			anim_player.play("idle", 0.2)

	if mounted and posture_type == "car":
		# Automotive driving posture: reclined lumbar spine against backrest, head upright, hands at 10-and-2
		if torso_node:
			torso_node.position = Vector3(0, 0.45, -0.05)
			torso_node.rotation.x = deg_to_rad(12.0)
		if head_node:
			head_node.position = Vector3(0, 0.78, -0.04)
			head_node.rotation.x = deg_to_rad(-8.0)
		if left_arm:
			left_arm.position = Vector3(-0.24, 0.58, 0.15)
			left_arm.rotation.x = deg_to_rad(-45.0)
			left_arm.rotation.y = deg_to_rad(-12.0)
		if right_arm:
			right_arm.position = Vector3(0.24, 0.58, 0.15)
			right_arm.rotation.x = deg_to_rad(-45.0)
			right_arm.rotation.y = deg_to_rad(12.0)
		if left_leg:
			left_leg.position = Vector3(-0.18, 0.25, 0.25)
			left_leg.rotation.x = deg_to_rad(-80.0)
			left_leg.rotation.y = deg_to_rad(8.0)
		if right_leg:
			right_leg.position = Vector3(0.18, 0.25, 0.25)
			right_leg.rotation.x = deg_to_rad(-80.0)
			right_leg.rotation.y = deg_to_rad(-8.0)
		mesh_pivot.rotation.y = 0.0
	elif mounted and posture_type == "bike":
		# Riding motorcycle posture: seated, forward crouch, hands reaching forward to grips
		if torso_node:
			torso_node.position = Vector3(0, 0.48, 0.08)
			torso_node.rotation.x = deg_to_rad(-26.0)
		if head_node:
			head_node.position = Vector3(0, 0.80, -0.18)
			head_node.rotation.x = deg_to_rad(14.0)
		if left_arm:
			left_arm.position = Vector3(-0.27, 0.60, -0.06)
			left_arm.rotation.x = deg_to_rad(-65.0)
			left_arm.rotation.y = deg_to_rad(-15.0)
		if right_arm:
			right_arm.position = Vector3(0.27, 0.60, -0.06)
			right_arm.rotation.x = deg_to_rad(-65.0)
			right_arm.rotation.y = deg_to_rad(15.0)
		if left_leg:
			left_leg.position = Vector3(-0.24, 0.28, 0.12)
			left_leg.rotation.x = deg_to_rad(-70.0)
			left_leg.rotation.y = deg_to_rad(18.0)
		if right_leg:
			right_leg.position = Vector3(0.24, 0.28, 0.12)
			right_leg.rotation.x = deg_to_rad(-70.0)
			right_leg.rotation.y = deg_to_rad(-18.0)
		mesh_pivot.rotation.y = 0.0
	else:
		_reset_standing_pose()

func _reset_standing_pose() -> void:
	if torso_node:
		torso_node.position = Vector3(0, 1.15, 0)
		torso_node.rotation.x = deg_to_rad(-6.0)
	if head_node:
		head_node.position = Vector3(0, 1.48, -0.06)
		head_node.rotation.x = deg_to_rad(6.0)
	if left_arm:
		left_arm.position = Vector3(-0.28, 1.28, -0.04)
		left_arm.rotation = Vector3(deg_to_rad(8.0), 0, deg_to_rad(-4.0))
	if right_arm:
		right_arm.position = Vector3(0.28, 1.28, -0.04)
		right_arm.rotation = Vector3(deg_to_rad(-10.0), 0, deg_to_rad(4.0))
	if left_leg:
		left_leg.position = Vector3(-0.13, 0.85, 0.03)
		left_leg.rotation = Vector3(deg_to_rad(-4.0), 0, 0)
	if right_leg:
		right_leg.position = Vector3(0.13, 0.85, -0.04)
		right_leg.rotation = Vector3(deg_to_rad(6.0), 0, 0)

func _has_clear_strike_path(candidate: Node3D) -> bool:
	if candidate == null or not is_inside_tree():
		return false
	var origin := global_position + Vector3(0, 0.9, 0)
	var target := candidate.global_position + Vector3(0, 0.6, 0)
	var query := PhysicsRayQueryParameters3D.create(origin, target)
	query.exclude = [get_rid()]
	var ray_res := get_world_3d().direct_space_state.intersect_ray(query)
	if ray_res.is_empty():
		# Group-based targets are allowed to omit a physics collider; an empty
		# path is therefore unobstructed.
		return true
	var collider = ray_res.get("collider")
	if not (collider is Node):
		return false
	var node: Node = collider
	while node != null:
		if node == candidate:
			return true
		node = node.get_parent()
	return false

func strike() -> bool:
	if is_input_locked or is_mounted or _strike_cooldown > 0.0 or is_striking:
		return false

	is_striking = true
	_strike_timer = 0.0
	_strike_cooldown = STRIKE_COOLDOWN_TIME

	var facing_dir := Vector3.FORWARD
	if mesh_pivot:
		facing_dir = -mesh_pivot.global_transform.basis.z.normalized()
		if facing_dir.length_squared() < 0.001:
			facing_dir = Vector3.FORWARD

	# Forward kinetic impulse
	velocity += facing_dir * 3.6

	# Hit detection
	var hit_target: Node3D = null
	var hit_position: Vector3 = global_position + facing_dir * STRIKE_REACH_M
	if is_inside_tree():
		var space_state := get_world_3d().direct_space_state
		var query := PhysicsRayQueryParameters3D.create(
			global_position + Vector3(0, 0.9, 0),
			global_position + Vector3(0, 0.9, 0) + facing_dir * STRIKE_REACH_M
		)
		query.exclude = [get_rid()]
		var ray_res := space_state.intersect_ray(query)
		if ray_res and ray_res.has("collider"):
			var col = ray_res["collider"]
			if col is Node:
				var strike_node: Node = col
				while strike_node != null and strike_node != self and not strike_node.has_method("take_hit"):
					strike_node = strike_node.get_parent()
				if strike_node is Node3D and strike_node.has_method("take_hit"):
					hit_target = strike_node as Node3D
					hit_position = ray_res["position"]

	if not hit_target or not hit_target.has_method("take_hit"):
		var candidates: Array[Node] = []
		for c in get_tree().get_nodes_in_group("damageable"):
			candidates.append(c)
		for c in get_tree().get_nodes_in_group("strike_target"):
			if not candidates.has(c):
				candidates.append(c)

		var best_candidate: Node3D = null
		var best_dist: float = STRIKE_REACH_M

		for cand in candidates:
			if not (cand is Node3D) or cand == self:
				continue
			var cand_pos: Vector3 = (cand as Node3D).global_position
			var to_cand := cand_pos - global_position
			to_cand.y = 0.0
			var dist := to_cand.length()
			if dist <= STRIKE_REACH_M:
				var cand_dir := to_cand.normalized()
				var angle_deg := rad_to_deg(facing_dir.angle_to(cand_dir))
				if angle_deg <= STRIKE_ARC_DEG * 0.5:
					if dist < best_dist and _has_clear_strike_path(cand as Node3D):
						best_dist = dist
						best_candidate = cand

		if best_candidate:
			hit_target = best_candidate
			hit_position = best_candidate.global_position

	if hit_target and hit_target.has_method("take_hit"):
		hit_target.take_hit(STRIKE_DAMAGE, hit_position, facing_dir)

	emit_signal("strike_triggered", hit_target, hit_position)
	emit_signal("strike_performed")
	return true

