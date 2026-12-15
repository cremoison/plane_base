extends Node
class_name AircraftController

@export var is_engine_on: bool = true

@export var aircraft_physics: AircraftPhysics
@export var pitch_surfaces: Array[AeroSurface]  # coda
@export var roll_surfaces: Array[AeroSurface]   # ali
@export var yaw_surfaces: Array[AeroSurface]    # timone

@export var throttle_step : float = 50000

@export var max_deflection: float = 40.0 # maximum flap rotation degrees

@export_group("Roll (A/D)")
## Frazione dell'escursione massima usata dagli alettoni (1 = tutta, 0.5 = meta').
@export_range(0.0, 1.0) var roll_authority: float = 0.5
## Velocita' con cui gli alettoni raggiungono il fondo corsa (1/s): 2 = mezzo secondo.
## Piu' basso = il rollio parte piu' dolcemente.
@export var roll_response: float = 2.0
## Velocita' con cui gli alettoni tornano al centro quando lasci il tasto (1/s).
@export var roll_return: float = 4.0

var _roll_input: float = 0.0 # rollio "morbido" effettivamente applicato

func _process(delta):
	if not aircraft_physics : return

	var pitch_input = Input.get_axis("pitch_up", "pitch_down")

	# Il tasto e' tutto-o-niente: gli alettoni si muovono gradualmente verso il comando
	var roll_target := Input.get_axis("roll_left", "roll_right") * roll_authority
	var roll_rate := roll_return if absf(roll_target) < absf(_roll_input) else roll_response
	_roll_input = move_toward(_roll_input, roll_target, roll_rate * delta)
	var roll_input := _roll_input
	var yaw_input = Input.get_axis("yaw_left", "yaw_right")

	aircraft_physics.current_yaw_input = yaw_input
	aircraft_physics.current_pitch_input = pitch_input

	var speed = aircraft_physics.linear_velocity.length()
	var speed_damping = clamp(60.0 / speed, 0.1, 1.0) if speed > 60.0 else 1.0
	var current_deflection = max_deflection * speed_damping

	for surface in pitch_surfaces:
		surface.set_flap_angle(pitch_input * current_deflection)
	for surface in roll_surfaces:
		surface.set_flap_angle(roll_input * current_deflection)
	for surface in yaw_surfaces:
		surface.set_flap_angle(yaw_input * current_deflection)

	var phys := aircraft_physics

	if Input.is_action_pressed("throttle_up"):
		is_engine_on = true
		phys.thrust += throttle_step * delta
	elif is_engine_on:
		if Input.is_action_pressed("throttle_down"):
			phys.thrust -= throttle_step * delta
		else:
			# ritorno verso la spinta di base solo a motore acceso
			phys.thrust = move_toward(phys.thrust, phys.base_thrust, throttle_step * 0.5 * delta)

	if is_engine_on:
		phys.thrust = clampf(phys.thrust, 0.0, phys.max_thrust)
		if phys.thrust <= 0.0:
			is_engine_on = false
	else:
		phys.thrust = move_toward(phys.thrust, 0.0, throttle_step * delta)
	
	if Input.is_action_pressed("airbrake"):
		aircraft_physics.is_airbrake_deployed = true
	else: 
		aircraft_physics.is_airbrake_deployed = false
