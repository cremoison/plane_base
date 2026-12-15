extends Node
class_name AircraftController

@export var is_engine_on: bool = true

@export var aircraft_physics: AircraftPhysics
@export var pitch_surfaces: Array[AeroSurface]  # coda
@export var roll_surfaces: Array[AeroSurface]   # ali
@export var yaw_surfaces: Array[AeroSurface]    # timone

@export var throttle_step : float = 50000

@export var max_deflection: float = 40.0 # maximum flap rotation degrees

# La risposta progressiva (tocco breve = correzione minima, tasto tenuto = deflessione
# crescente) e' gestita da ogni AeroSurface: si regola nel gruppo "Control response"
# di ciascuna superficie. Qui si legge solo l'input grezzo del giocatore.

# Comandi effettivi (-1..1), letti dalle superfici: utili per HUD o altri script
var pitch_command := 0.0
var roll_command := 0.0
var yaw_command := 0.0


func _physics_process(delta: float) -> void:
	if not aircraft_physics : return

	var speed = aircraft_physics.linear_velocity.length()
	var speed_damping = clamp(60.0 / speed, 0.1, 1.0) if speed > 60.0 else 1.0
	var current_deflection = max_deflection * speed_damping

	_send_input(pitch_surfaces, Input.get_axis("pitch_up", "pitch_down"), current_deflection)
	_send_input(roll_surfaces, Input.get_axis("roll_left", "roll_right"), current_deflection)
	_send_input(yaw_surfaces, Input.get_axis("yaw_left", "yaw_right"), current_deflection)

	pitch_command = _average_command(pitch_surfaces)
	roll_command = _average_command(roll_surfaces)
	yaw_command = _average_command(yaw_surfaces)

	# Anche la coppia di beccheggio e lo sterzo a terra seguono il comando progressivo
	aircraft_physics.current_pitch_input = pitch_command
	aircraft_physics.current_yaw_input = yaw_command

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


func _send_input(surfaces: Array[AeroSurface], input: float, max_angle_deg: float) -> void:
	for surface in surfaces:
		surface.set_control_input(input, max_angle_deg)


func _average_command(surfaces: Array[AeroSurface]) -> float:
	if surfaces.is_empty():
		return 0.0
	var total := 0.0
	for surface in surfaces:
		total += surface.command
	return total / surfaces.size()
