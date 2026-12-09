extends CharacterBody2D

@onready var animated_sprite: AnimatedSprite2D = $AnimatedSprite2D
@onready var footstep_player: AudioStreamPlayer2D = $FootstepPlayer
@onready var dash_player: AudioStreamPlayer2D = $DashPlayer

var controls_enabled: bool = true

#movement
const SPEED := 250.0
const JUMP_VELOCITY := -400.0
const GRAVITY := 1200.0

# Coyote time
const COYOTE_TIME := 0.12
var coyote_timer: float = 0.0

# Dash
const DASH_SPEED := 800.0
const DASH_DURATION := 0.15
const DASH_COOLDOWN := 0.5

# Upward wall dash
var is_dashing: bool = false
var dash_timer: float = 0.0
var dash_cooldown_timer: float = 0.0
var dash_direction: float = 1.0

# Jump buffer
const JUMP_BUFFER_TIME := 0.12
var jump_buffer_timer: float = 0.0

# Wall smoothing
const WALL_COYOTE_TIME := 0.10
var wall_coyote_timer: float = 0.0

# Wall movement
const WALL_SLIDE_SPEED := 100.0
const WALL_JUMP_VELOCITY := -400.0
const WALL_JUMP_PUSH := 0.0   # small value like 40.0 nudges you off the wall
var wall_jump_used: bool = false
var last_wall_jump_side: float = 0.0
var wall_detected: bool = false
var wall_normal: Vector2 = Vector2.ZERO

var is_wall_grabbing: bool = false

# Player health
var max_health: int:
	get:
		return GameState.get_max_health()

var health: int:
	get:
		return GameState.health
	set(value):
		GameState.health = value
var is_dead: bool = false
var is_hurt: bool = false
var projectile_released: bool = false

# Existing dash protection
var is_invincible: bool = false

# Protection after taking damage
@export var hurt_invulnerability_duration: float = 0.8
var hurt_invulnerability_timer: float = 0.0

@onready var health_label: Label = $HUD/HealthDisplay/HealthLabel
@onready var health_bar: ProgressBar = $HUD/HealthDisplay/HealthBar

# Combat
const MAX_AMMO: int = GameState.MAX_AMMO
const MELEE_COOLDOWN := 0.30
#const MELEE_DAMAGE := 25
const SHOOT_RELEASE_FRAME := 7

# Melee combo
const MAX_COMBO: int = 3
const COMBO_QUEUE_START: float = 0.60

const ATTACK_1_DAMAGE: int = 25
const ATTACK_2_DAMAGE: int = 40

const ATTACK_1_IMPACT_FRAME: int = 3
const ATTACK_2_IMPACT_FRAME: int = 4

var combo_step: int = 0
var combo_queued: bool = false
var can_queue_combo: bool = false

var melee_hit_registered: bool = false

#Ranged 
var ammo: int:
	get:
		return GameState.ammo
	set(value):
		GameState.ammo = value

var is_attacking := false
var attack_cooldown := 0.0

var is_melee_attacking: bool = false

var hit_targets: Array[Node] = []

@onready var combat_pivot: Node2D = $CombatPivot
@onready var melee_hitbox: Area2D = $CombatPivot/MeleeHitBox
@onready var shoot_point: Marker2D = $CombatPivot/ShootPoint

# Footstep audio
var footstep_timer: float = 0.0
const FOOTSTEP_INTERVAL := 0.25

func _ready() -> void:
	add_to_group("player")
	animated_sprite.animation_finished.connect(_on_animation_finished)
	animated_sprite.frame_changed.connect(_on_animation_frame_changed)

	# These animations must emit animation_finished.
	for animation_name in ["attack_1", "attack_2", "shoot", "hurt", "death"]:
		animated_sprite.sprite_frames.set_animation_loop(animation_name, false)
	
	GameState.health_changed.connect(
		_on_health_changed
	)

	GameState.max_health_changed.connect(
		_on_max_health_changed
	)

	update_health_ui()

	melee_hitbox.monitoring = true
	update_combat_facing()

func _on_health_changed(
	_current_health: int,
	_max_health: int
) -> void:
	update_health_ui()

func _on_max_health_changed(
	_new_max_health: int
) -> void:
	update_health_ui()
	
func update_health_ui() -> void:
	health_label.text = "Health: %d/%d" % [health, max_health]

	health_bar.min_value = 0
	health_bar.max_value = max_health
	health_bar.value = health

func _process(delta: float) -> void:
	if is_dead:
		return
		
	if attack_cooldown > 0.0:
		attack_cooldown -= delta

	# Don't attack while dashing
	if is_dashing or is_hurt:
		return

	if Input.is_action_just_pressed("attack_melee"):
		melee_attack()

	if Input.is_action_just_pressed("attack_ranged"):
		ranged_attack()

func get_melee_damage(base_damage: int) -> int:
	return roundi(
		base_damage * GameState.get_melee_multiplier()
	)

func melee_attack() -> void:
	if is_dead or is_hurt or is_dashing:
		return

	# Already performing a melee attack.
	# Queue the next attack instead of restarting the animation.
	if is_melee_attacking:
		if can_queue_combo and combo_step < MAX_COMBO:
			combo_queued = true
		return

	# Don't interrupt ranged attacks.
	if is_attacking:
		return

	if attack_cooldown > 0.0:
		return

	start_melee_combo()

func start_melee_combo() -> void:
	is_attacking = true
	is_melee_attacking = true

	combo_step = 1
	combo_queued = false
	can_queue_combo = false

	attack_cooldown = MELEE_COOLDOWN

	play_melee_combo_attack()
	
func play_melee_combo_attack() -> void:
	combo_queued = false
	can_queue_combo = false
	melee_hit_registered = false

	hit_targets.clear()

	match combo_step:
		1:
			animated_sprite.speed_scale = 1.0
			animated_sprite.play("attack_1")
			AudioManager.play_attack_slash()

		2:
			animated_sprite.speed_scale = 1.2
			animated_sprite.play("attack_1")
			AudioManager.play_attack_slash()

		3:
			animated_sprite.speed_scale = 1.0
			animated_sprite.play("attack_2")
			AudioManager.play_attack_heavy()

func check_melee_hits(damage: int) -> void:
	var bodies := melee_hitbox.get_overlapping_bodies()

	for body in bodies:
		if body in hit_targets:
			continue

		if body.has_method("take_damage"):
			body.take_damage(damage)
			hit_targets.append(body)
	
func ranged_attack() -> void:
	if is_dead or is_hurt or is_dashing or is_attacking or ammo <= 0:
		return

	is_attacking = true
	projectile_released = false
	animated_sprite.play("shoot")


func cancel_attack() -> void:
	is_attacking = false
	is_melee_attacking = false
	projectile_released = false

	combo_step = 0
	combo_queued = false
	can_queue_combo = false
	melee_hit_registered = false

	animated_sprite.speed_scale = 1.0
	
	hit_targets.clear()


func _on_animation_frame_changed() -> void:
	if is_dead or is_hurt or is_dashing:
		return


	# --------------------------------------------------------
	# RANGED ATTACK
	# --------------------------------------------------------

	if is_attacking and animated_sprite.animation == "shoot":
		if not projectile_released and animated_sprite.frame >= SHOOT_RELEASE_FRAME:
			projectile_released = true
			ammo -= 1
			spawn_projectile()

		return

	# --------------------------------------------------------
	# MELEE ATTACK
	# --------------------------------------------------------

	if not is_melee_attacking:
		return

	# --------------------------------------------------------
	# IMPACT FRAME
	# --------------------------------------------------------

	if not melee_hit_registered:
		match combo_step:
			1, 2:
				if animated_sprite.frame >= ATTACK_1_IMPACT_FRAME:
					melee_hit_registered = true
					check_melee_hits(get_melee_damage(ATTACK_1_DAMAGE)
					)

			3:
				if animated_sprite.frame >= ATTACK_2_IMPACT_FRAME:
					melee_hit_registered = true
					check_melee_hits(
						get_melee_damage(ATTACK_2_DAMAGE)
					)


	# --------------------------------------------------------
	# COMBO QUEUE WINDOW
	# --------------------------------------------------------

	if combo_step < MAX_COMBO:
		var animation_name := animated_sprite.animation

		var frame_count: int = animated_sprite.sprite_frames.get_frame_count(
			animation_name
		)

		var queue_start_frame: int = int(
			frame_count * COMBO_QUEUE_START
		)

		if animated_sprite.frame >= queue_start_frame:
			can_queue_combo = true


func _on_animation_finished() -> void:
	match animated_sprite.animation:
		"death":
			if is_dead:
				get_tree().call_deferred("reload_current_scene")


		"hurt":
			is_hurt = false
			update_animation(
				Input.get_axis("move_left", "move_right")
			)


		"attack_1", "attack_2":
			handle_melee_animation_finished()


		"shoot":
			cancel_attack()
			update_animation(
				Input.get_axis("move_left", "move_right")
			)

func handle_melee_animation_finished() -> void:
	if not is_melee_attacking:
		return

	if combo_queued and combo_step < MAX_COMBO:
		combo_step += 1
		play_melee_combo_attack()
		return

	cancel_attack()

	update_animation(
		Input.get_axis("move_left", "move_right")
	)

func spawn_projectile() -> void:
	var projectile_scene = preload("res://Scenes/projectile.tscn")
	var projectile = projectile_scene.instantiate()

	var projectile_direction := Vector2.RIGHT

	if animated_sprite.flip_h:
		projectile_direction = Vector2.LEFT

	get_tree().current_scene.add_child(projectile)

	projectile.global_position = shoot_point.global_position
	projectile.setup(projectile_direction)
	
func add_ammo(amount: int) -> int:
	var space_available: int = MAX_AMMO - ammo

	if space_available <= 0:
		return 0

	var amount_added: int = mini(amount, space_available)

	ammo += amount_added

	print("Ammo: ", ammo, "/", MAX_AMMO)

	return amount_added
	
func update_combat_facing() -> void:
	if animated_sprite.flip_h:
		combat_pivot.scale.x = -1.0
	else:
		combat_pivot.scale.x = 1.0

func _physics_process(delta: float) -> void:
	if is_dead:
		return

	hurt_invulnerability_timer = maxf(
		hurt_invulnerability_timer - delta,
		0.0
	)
	
	if not controls_enabled:
		velocity.x = 0.0
		move_and_slide()
		return

	# --------------------------------------------------------
	# DASH TIMERS
	# --------------------------------------------------------

	update_dash_timers(delta)


	# Briefly suspend input while hurt; gravity still applies.
	if is_hurt:
		velocity.x = 0.0
		if not is_on_floor():
			velocity.y += GRAVITY * delta
		move_and_slide()
		return


	# --------------------------------------------------------
	# WALL DETECTION
	# --------------------------------------------------------
	if Input.is_action_just_pressed("dash") and dash_cooldown_timer <= 0.0 and not is_wall_grabbing:
		start_dash()
	# --------------------------------------------------------
	# JUMP BUFFER
	# --------------------------------------------------------

	if Input.is_action_just_pressed("jump"):
		jump_buffer_timer = JUMP_BUFFER_TIME
	else:
		jump_buffer_timer = maxf(jump_buffer_timer - delta, 0.0)


	update_wall_grab()


	# --------------------------------------------------------
	# START DASH
	# --------------------------------------------------------

	if Input.is_action_just_pressed("dash") and dash_cooldown_timer <= 0.0:
		start_dash()


	# --------------------------------------------------------
	# DASH MOVEMENT
	# --------------------------------------------------------

	if is_dashing:
		handle_dash()
		update_animation(0.0)
		move_and_slide()
		return


	# --------------------------------------------------------
	# GRAVITY
	# --------------------------------------------------------

	if not is_on_floor():

		if is_wall_grabbing:
			velocity.y = min(
				velocity.y + GRAVITY * delta,
				WALL_SLIDE_SPEED
			)
		else:
			velocity.y += GRAVITY * delta


		# --------------------------------------------------------
	# COYOTE TIME
	# --------------------------------------------------------

	if is_on_floor():
		coyote_timer = COYOTE_TIME
		wall_coyote_timer = 0.0
		wall_jump_used = false
	else:
		coyote_timer -= delta

	if is_wall_grabbing:
		wall_coyote_timer = WALL_COYOTE_TIME
	else:
		wall_coyote_timer = maxf(wall_coyote_timer - delta, 0.0)


	# --------------------------------------------------------
	# INPUT
	# --------------------------------------------------------

	var direction := Input.get_axis("move_left", "move_right")


	# --------------------------------------------------------
	# JUMP (uses buffered input)
	# --------------------------------------------------------

	if jump_buffer_timer > 0.0:

		# Normal jump
		if coyote_timer > 0.0:
			velocity.y = JUMP_VELOCITY
			coyote_timer = 0.0
			jump_buffer_timer = 0.0

		# Wall jump: straight up, once per wall
		elif is_wall_grabbing or wall_coyote_timer > 0.0:
			velocity.y = WALL_JUMP_VELOCITY
			velocity.x = wall_normal.x * WALL_JUMP_PUSH

			wall_jump_used = true
			last_wall_jump_side = wall_normal.x

			is_wall_grabbing = false
			wall_coyote_timer = 0.0
			jump_buffer_timer = 0.0


	# --------------------------------------------------------
	# HORIZONTAL MOVEMENT
	# --------------------------------------------------------

	if is_wall_grabbing:
		velocity.x = 0.0

	elif direction != 0:
		velocity.x = direction * SPEED
		animated_sprite.flip_h = direction < 0
		update_combat_facing()

	else:
		velocity.x = move_toward(velocity.x, 0, SPEED)


	# --------------------------------------------------------
	# ANIMATION
	# --------------------------------------------------------
	update_animation(direction)


	# --------------------------------------------------------
	# FOOTSTEPS
	# --------------------------------------------------------

	update_footsteps(direction, delta)


	# --------------------------------------------------------
	# MOVE
	# --------------------------------------------------------

	move_and_slide()


func update_dash_timers(delta: float) -> void:

	if dash_timer > 0.0:

		dash_timer -= delta

		if dash_timer <= 0.0:

			is_dashing = false
			is_invincible = false


	if dash_cooldown_timer > 0.0:

		dash_cooldown_timer -= delta


func start_dash() -> void:

	if is_dead or is_hurt or is_wall_grabbing or dash_cooldown_timer > 0.0:
		return

	cancel_attack()
	footstep_player.stop()
	# Calculate the animation's normal duration.
	var frames: SpriteFrames = animated_sprite.sprite_frames
	var frame_count: int = frames.get_frame_count("dash")
	var animation_fps: float = frames.get_animation_speed("dash")
	var animation_duration: float = 0.0

	for frame_index in range(frame_count):
		animation_duration += frames.get_frame_duration("dash", frame_index) / animation_fps

	# Fit the complete animation into the dash duration.
	animated_sprite.play("dash", animation_duration / DASH_DURATION)
	animated_sprite.set_frame_and_progress(0, 0.0)

	is_dashing = true
	is_invincible = true
	
	
	dash_player.play()

	dash_timer = DASH_DURATION
	dash_cooldown_timer = GameState.get_dash_cooldown(
		DASH_COOLDOWN
	)


	var direction := Input.get_axis("move_left", "move_right")

	if direction != 0:
		dash_direction = direction
	else:
		dash_direction = -1.0 if animated_sprite.flip_h else 1.0

	animated_sprite.flip_h = dash_direction < 0.0
	update_combat_facing()
	velocity.x = dash_direction * DASH_SPEED
	velocity.y = 0.0

#	FLIP CHARACTER
	animated_sprite.flip_h = dash_direction < 0.0
	update_combat_facing()
	velocity.x = dash_direction * DASH_SPEED
	velocity.y = 0.0


	animated_sprite.flip_h = dash_direction < 0.0
	update_combat_facing()
	velocity.x = dash_direction * DASH_SPEED
	velocity.y = 0.0


func handle_dash() -> void:
	velocity.x = dash_direction * DASH_SPEED
	velocity.y = 0.0

func update_wall_grab() -> void:
	is_wall_grabbing = false

	if is_on_floor():
		return

	if not is_on_wall():
		return

	var normal := get_wall_normal()
	wall_normal = normal

	var direction := Input.get_axis("move_left", "move_right")

	# Must be pressing toward the wall
	if direction * normal.x >= 0:
		return

	# Already used the jump on this wall; a wall on the other side resets it
	if wall_jump_used and is_equal_approx(normal.x, last_wall_jump_side):
		return

	is_wall_grabbing=true
		
func update_wall_debug() -> void:
	wall_detected = is_on_wall()

	if wall_detected:
		wall_normal = get_wall_normal()
	else:
		wall_normal = Vector2.ZERO

	queue_redraw()

func _draw() -> void:
	if wall_detected:
		draw_line(
			Vector2.ZERO,
			-wall_normal * 50.0,
			Color.RED,
			4.0
		)

func update_animation(direction: float) -> void:
	# Priority: death > hurt > dash > attack > jump > run / idle.
	if is_dead or is_hurt:
		return

	if is_dashing:
		return

	if is_attacking:
		return

	# Negative vertical velocity also covers the jump's first frame,
	# before move_and_slide updates the floor state.
	if not is_on_floor() or velocity.y < 0.0:
		animated_sprite.play("jump")
	elif direction != 0:
		animated_sprite.play("run")
	else:
		animated_sprite.play("idle")


func update_footsteps(direction: float, delta: float) -> void:
	if is_dead or is_hurt or is_dashing:
		footstep_player.stop()
		footstep_timer = 0.0
		return

	# Only play footsteps when moving on the ground
	if is_on_floor() and direction != 0:
		footstep_timer -= delta

		if footstep_timer <= 0.0:
			footstep_player.play()
			footstep_timer = FOOTSTEP_INTERVAL
	else:
		# Reset the timer when airborne or standing still
		footstep_timer = 0.0

func heal(amount: int) -> int:
	if is_dead or amount <= 0:
		return 0

	# Do not consume health pickups while already at full health.
	if health >= max_health:
		return 0

	var health_before: int = health

	health = clampi(health + amount, 0, max_health)

	var amount_healed: int = health - health_before

	update_health_ui()

	print(
		"Player healed ",
		amount_healed,
		" HP. Health: ",
		health,
		"/",
		max_health
	)

	return amount_healed

func take_damage(amount: int, bypass_protection: bool = false) -> void:
	if is_dead or amount <= 0:
		return

	if not bypass_protection:
		if is_invincible or hurt_invulnerability_timer > 0.0:
			return

	health = clampi(health - amount, 0, max_health)
	update_health_ui()

	if health <= 0:
		die()
		return

	hurt_invulnerability_timer = hurt_invulnerability_duration
	cancel_attack()
	is_dashing = false
	is_invincible = false
	dash_timer = 0.0
	is_hurt = true
	velocity.x = 0.0
	footstep_player.stop()
	dash_player.stop()
	animated_sprite.play("hurt")



func die() -> void:
	if is_dead:
		return

	is_dead = true
	is_hurt = false
	is_dashing = false
	is_invincible = false

	cancel_attack()

	velocity = Vector2.ZERO

	footstep_player.stop()
	dash_player.stop()

	# Play the death animation.
	animated_sprite.play("death")

	# Wait until the death animation finishes.
	await animated_sprite.animation_finished

	# Return to the last saved sanctuary.
	SaveManager.respawn_player()
