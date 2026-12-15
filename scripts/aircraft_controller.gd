extends Node
class_name AircraftController

@export var aircraft_physics: AircraftPhysics

## Stato del motore: e' quello di AircraftPhysics (si imposta li', anche dalla scena).
var is_engine_on: bool:
	get:
		return aircraft_physics.is_engine_on if aircraft_physics else false
	set(v):
		if aircraft_physics:
			aircraft_physics.is_engine_on = v
@export var pitch_surfaces: Array[AeroSurface]  # coda
@export var roll_surfaces: Array[AeroSurface]   # ali
@export var yaw_surfaces: Array[AeroSurface]    # timone

@export_group("Throttle")
## true = stile Ace Combat: tieni premuto per accelerare/frenare, al rilascio la spinta
## torna a base_thrust. false = manetta statica (stile MSFS): resta dove la lasci.
## Si puo' cambiare in gioco con l'azione "toggle_throttle_mode".
@export var arcade_throttle: bool = true
## N/s: velocita' di variazione della spinta in modalita' arcade (e spool del motore in statica)
@export var throttle_step : float = 50000
## Frazione di manetta al secondo (0..1) quando tieni premuto in modalita' statica
@export var lever_rate : float = 0.4
@export_group("")

## Posizione della manetta statica (0..1). In modalita' arcade segue la spinta attuale,
## cosi' il passaggio tra le due modalita' non provoca salti.
var throttle_lever := 0.0

@export var max_deflection: float = 40.0 # maximum flap rotation degrees

@export_group("Sensitivity")
## Moltiplicatore della risposta di ogni asse: 1 = normale, <1 = piu' morbido, >1 = piu' reattivo.
## Scala la deflessione delle superfici (e la coppia di beccheggio / sterzo a terra).
@export_range(0.1, 3.0, 0.05) var pitch_sensitivity : float = 1.0
@export_range(0.1, 3.0, 0.05) var roll_sensitivity : float = 1.0
@export_range(0.1, 3.0, 0.05) var yaw_sensitivity : float = 1.0
@export_group("")

@export_group("Autotilt")
## Mantenimento dell'assetto: inclinazione laterale (alettoni) e salita/discesa (elevatore).
## Si attiva/disattiva con "toggle_autotilt". Agisce SOLO tramite le superfici di controllo,
## con autorita' limitata: se il carico sbilancia l'aereo piu' di quanto le superfici possano
## compensare, l'assetto non viene mantenuto (e compare un avviso). In stallo si disinserisce.
@export var autotilt_enabled : bool = false:
	set(v):
		if v != autotilt_enabled:
			autotilt_enabled = v
			_on_autotilt_changed()
## Se attivo, all'accensione (e dopo ogni tua correzione) mantiene l'assetto che hai in quel
## momento invece dei valori target qui sotto.
@export var autotilt_capture : bool = false
## Velocita' dei servo (comando/s).
@export var autotilt_servo_rate : float = 1.5
## Sotto questa velocita' (m/s, es. a terra) l'autotilt non comanda nulla.
@export var autotilt_min_speed : float = 15.0
## Come l'autopilota di un aereo di linea: se pilotando a mano porti l'inclinazione oltre
## questi gradi dal valore mantenuto, l'autotilt si disinserisce da solo. 0 = mai.
@export var autotilt_disengage_bank_deg : float = 15.0
## Come sopra, per l'angolo di salita/discesa (gradi).
@export var autotilt_disengage_climb_deg : float = 8.0

@export_subgroup("Rollio (inclinazione)")
@export var autotilt_hold_bank : bool = true
## Inclinazione da mantenere in gradi (0 = ali livellate, + = ala destra giu').
@export_range(-60.0, 60.0, 1.0) var autotilt_bank_target_deg : float = 0.0
## Frazione massima della corsa degli alettoni che l'autotilt puo' usare.
@export_range(0.0, 1.0, 0.05) var autotilt_bank_authority : float = 0.6
@export var autotilt_bank_kp : float = 0.03 # comando per grado di errore
@export var autotilt_bank_ki : float = 0.01 # trim: comando per grado*secondo di errore
@export var autotilt_bank_kd : float = 0.012 # smorzamento: comando per grado/s di rollio

@export_subgroup("Beccheggio (salita/discesa)")
@export var autotilt_hold_climb : bool = true
## Angolo della traiettoria da mantenere in gradi (0 = quota costante, + = salita).
@export_range(-30.0, 30.0, 0.5) var autotilt_climb_target_deg : float = 0.0
## Frazione massima della corsa dell'elevatore che l'autotilt puo' usare.
@export_range(0.0, 1.0, 0.05) var autotilt_climb_authority : float = 0.5
@export var autotilt_climb_kp : float = 0.04
@export var autotilt_climb_ki : float = 0.02
@export var autotilt_climb_kd : float = 0.03 # per grado/s di beccheggio
## Oltre questo beccheggio (gradi) l'inclinazione non e' definita bene: il rollio si sospende.
@export var autotilt_max_pitch_deg : float = 60.0
@export_group("")

## Stato di un asse dell'autotilt (rollio o beccheggio)
class AxisHold:
	var label := ""
	var integral := 0.0 # trim accumulato (in unita' di comando)
	var rate := 0.0 # velocita' angolare filtrata (gradi/s)
	var prev := 0.0
	var saturation_time := 0.0
	var saturated := false # superfici a fondo corsa e errore che resta grande
	var overriding := false # il pilota sta muovendo questo asse
	func _init(l: String) -> void:
		label = l
	func reset() -> void:
		integral = 0.0
		saturation_time = 0.0
		saturated = false
		overriding = false

var bank_deg := 0.0 # inclinazione attuale (+ = ala destra giu'), leggibile da HUD
var pitch_deg := 0.0 # assetto del muso (+ = muso su)
var climb_deg := 0.0 # angolo della traiettoria (+ = in salita)
var _bank_axis := AxisHold.new("ROLLIO")
var _pitch_axis := AxisHold.new("BECCHEGGIO")
var _disengage_reason := "" # se valorizzato, sostituisce "AUTOTILT OFF" nell'avviso

# La risposta progressiva (tocco breve = correzione minima, tasto tenuto = deflessione
# crescente) e' gestita da ogni AeroSurface: si regola nel gruppo "Control response"
# di ciascuna superficie. Qui si legge solo l'input grezzo del giocatore.

# Comandi effettivi (-1..1), letti dalle superfici: utili per HUD o altri script
var pitch_command := 0.0
var roll_command := 0.0
var yaw_command := 0.0


func _ready() -> void:
	if aircraft_physics:
		throttle_lever = _current_throttle_fraction()


func _physics_process(delta: float) -> void:
	if not aircraft_physics : return

	var speed = aircraft_physics.linear_velocity.length()
	var speed_damping = clamp(60.0 / speed, 0.1, 1.0) if speed > 60.0 else 1.0
	var current_deflection = max_deflection * speed_damping

	if Input.is_action_just_pressed("toggle_autotilt"):
		autotilt_enabled = not autotilt_enabled

	var pitch_input := Input.get_axis("pitch_up", "pitch_down")
	var roll_input := Input.get_axis("roll_left", "roll_right")
	_update_attitude(delta)
	var autotilt_ok := _autotilt_can_run()

	if not (autotilt_ok and autotilt_hold_climb and _update_pitch_hold(pitch_input, current_deflection * pitch_sensitivity, delta)):
		_send_input(pitch_surfaces, pitch_input, current_deflection * pitch_sensitivity)
	# autotilt_enabled ricontrollato: il beccheggio manuale potrebbe averlo appena disinserito
	if not (autotilt_ok and autotilt_enabled and autotilt_hold_bank and _update_bank_hold(roll_input, current_deflection * roll_sensitivity, delta)):
		_send_input(roll_surfaces, roll_input, current_deflection * roll_sensitivity)
	_send_input(yaw_surfaces, Input.get_axis("yaw_left", "yaw_right"), current_deflection * yaw_sensitivity)

	pitch_command = _average_command(pitch_surfaces)
	roll_command = _average_command(roll_surfaces)
	yaw_command = _average_command(yaw_surfaces)

	# Anche la coppia di beccheggio e lo sterzo a terra seguono il comando progressivo
	aircraft_physics.current_pitch_input = pitch_command * pitch_sensitivity
	aircraft_physics.current_yaw_input = yaw_command * yaw_sensitivity

	if Input.is_action_just_pressed("toggle_throttle_mode"):
		set_arcade_throttle(not arcade_throttle)

	if arcade_throttle:
		_update_arcade_throttle(delta)
	else:
		_update_static_throttle(delta)

	if Input.is_action_pressed("airbrake"):
		aircraft_physics.is_airbrake_deployed = true
	else:
		aircraft_physics.is_airbrake_deployed = false


# ---------------------------------------------------------------------------
# AUTOTILT (mantenimento di inclinazione e salita/discesa)
# ---------------------------------------------------------------------------

# Legge l'assetto e ne stima le velocita' angolari (derivate filtrate)
func _update_attitude(delta: float) -> void:
	var basis := aircraft_physics.global_transform.basis
	var forward := -basis.z
	bank_deg = rad_to_deg(atan2(-basis.x.y, basis.y.y)) # + = ala destra giu' (come roll_right)
	pitch_deg = rad_to_deg(asin(clampf(forward.y, -1.0, 1.0)))
	var vel := aircraft_physics.linear_velocity
	climb_deg = rad_to_deg(asin(clampf(vel.y / vel.length(), -1.0, 1.0))) if vel.length() > 1.0 else 0.0
	_update_rate(_bank_axis, bank_deg, delta)
	_update_rate(_pitch_axis, pitch_deg, delta)


func _update_rate(axis: AxisHold, value: float, delta: float) -> void:
	var raw := wrapf(value - axis.prev, -180.0, 180.0) / maxf(delta, 0.0001)
	# leggero filtro: il buffeting farebbe impazzire la derivata
	axis.rate = lerpf(axis.rate, raw, clampf(delta * 20.0, 0.0, 1.0))
	axis.prev = value


func _autotilt_can_run() -> bool:
	if not autotilt_enabled:
		return false
	# Come un vero autopilota: in stallo si disinserisce
	if aircraft_physics.is_stalled:
		_disengage("STALLO")
		return false
	if aircraft_physics.linear_velocity.length() < autotilt_min_speed:
		_bank_axis.integral = 0.0
		_pitch_axis.integral = 0.0
		return false
	return true


func _on_autotilt_changed() -> void:
	_bank_axis.reset()
	_pitch_axis.reset()
	if not aircraft_physics or not is_inside_tree():
		return
	if autotilt_enabled and autotilt_capture:
		_capture_bank()
		_capture_climb()
	var msg := "AUTOTILT OFF"
	if _disengage_reason != "":
		msg = "AUTOTILT DISINSERITO: " + _disengage_reason
		_disengage_reason = ""
	elif autotilt_enabled:
		msg = "AUTOTILT ON (bank %+d, salita %+d)" % [roundi(autotilt_bank_target_deg), roundi(autotilt_climb_target_deg)]
	aircraft_physics.warning_triggered.emit(msg)


func _disengage(reason: String) -> void:
	if not autotilt_enabled:
		return
	_disengage_reason = reason
	autotilt_enabled = false


func _capture_bank() -> void:
	autotilt_bank_target_deg = clampf(roundf(bank_deg), -60.0, 60.0)


func _capture_climb() -> void:
	autotilt_climb_target_deg = clampf(roundf(climb_deg * 2.0) * 0.5, -30.0, 30.0)


# Rollio: tiene l'inclinazione con gli alettoni. true = alettoni comandati dall'autotilt.
func _update_bank_hold(roll_input: float, max_angle_deg: float, delta: float) -> bool:
	if _pilot_override(_bank_axis, roll_input):
		var dev := absf(wrapf(bank_deg - autotilt_bank_target_deg, -180.0, 180.0))
		if autotilt_disengage_bank_deg > 0.0 and dev > autotilt_disengage_bank_deg:
			_disengage("ROLLIO MANUALE")
		return false
	if _bank_axis.overriding:
		_bank_axis.overriding = false
		if autotilt_capture:
			_capture_bank()

	# In salita/discesa quasi verticale l'inclinazione perde significato: alettoni al centro
	if absf(pitch_deg) > autotilt_max_pitch_deg:
		_bank_axis.integral = 0.0
		_send_servo(roll_surfaces, 0.0, max_angle_deg)
		return true

	var error := wrapf(autotilt_bank_target_deg - bank_deg, -180.0, 180.0)
	var cmd := _pid(_bank_axis, error, autotilt_bank_kp, autotilt_bank_ki, autotilt_bank_kd,
		autotilt_bank_authority, 10.0, delta)
	_send_servo(roll_surfaces, cmd, max_angle_deg)
	return true


# Beccheggio: tiene l'angolo della traiettoria (0 = quota costante) con l'elevatore.
# Il comando di beccheggio e' positivo a muso giu' (azione "pitch_down"), da qui il segno meno.
func _update_pitch_hold(pitch_input: float, max_angle_deg: float, delta: float) -> bool:
	if _pilot_override(_pitch_axis, pitch_input):
		var dev := absf(climb_deg - autotilt_climb_target_deg)
		if autotilt_disengage_climb_deg > 0.0 and dev > autotilt_disengage_climb_deg:
			_disengage("BECCHEGGIO MANUALE")
		return false
	if _pitch_axis.overriding:
		_pitch_axis.overriding = false
		if autotilt_capture:
			_capture_climb()

	var error := autotilt_climb_target_deg - climb_deg # + = serve muso su
	var nose_up := _pid(_pitch_axis, error, autotilt_climb_kp, autotilt_climb_ki, autotilt_climb_kd,
		autotilt_climb_authority, 5.0, delta)
	_send_servo(pitch_surfaces, -nose_up, max_angle_deg)
	return true


# Il pilota ha sempre la precedenza: mentre muove l'asse l'autotilt cede i comandi
func _pilot_override(axis: AxisHold, input: float) -> bool:
	if absf(input) > 0.05:
		axis.overriding = true
		axis.saturation_time = 0.0
		return true
	return false


# PID con limite di autorita' e anti-windup. Ritorna il comando (-authority..authority).
# Se resta a fondo corsa con errore grande l'aereo non ce la fa (carico sbilanciato, troppo
# lento...): non si forza nulla, si avvisa il pilota.
func _pid(axis: AxisHold, error: float, kp: float, ki: float, kd: float,
		authority: float, warn_error: float, delta: float) -> float:
	var unclamped := error * kp + axis.integral - axis.rate * kd
	# anti-windup: il trim cresce solo se non si e' gia' a fondo corsa nello stesso verso
	if absf(unclamped) < authority or signf(error) != signf(unclamped):
		axis.integral = clampf(axis.integral + error * ki * delta, -authority, authority)
	var cmd := clampf(unclamped, -authority, authority)

	if absf(unclamped) >= authority and absf(error) > warn_error:
		axis.saturation_time += delta
	else:
		axis.saturation_time = maxf(axis.saturation_time - delta * 2.0, 0.0)
	var was_saturated := axis.saturated
	axis.saturated = axis.saturation_time > 2.5
	if axis.saturated and not was_saturated:
		aircraft_physics.warning_triggered.emit("AUTOTILT %s: AUTORITA' INSUFFICIENTE" % axis.label)
	return cmd


func _send_servo(surfaces: Array[AeroSurface], target: float, max_angle_deg: float) -> void:
	for surface in surfaces:
		surface.set_servo_input(target, max_angle_deg, autotilt_servo_rate)


func set_arcade_throttle(enabled: bool) -> void:
	if enabled == arcade_throttle:
		return
	arcade_throttle = enabled
	if aircraft_physics:
		# la manetta statica parte dalla spinta attuale: nessun salto al cambio modalita'
		throttle_lever = _current_throttle_fraction()
		aircraft_physics.warning_triggered.emit(
			"Throttle: ARCADE" if arcade_throttle else "Throttle: MANUALE")


func _current_throttle_fraction() -> float:
	var phys := aircraft_physics
	if not is_engine_on or phys.max_thrust <= 0.0:
		return 0.0
	return clampf(phys.thrust / phys.max_thrust, 0.0, 1.0)


# Stile Ace Combat: la spinta cambia solo finche' tieni premuto,
# al rilascio torna verso base_thrust. Scendendo a 0 il motore si spegne.
func _update_arcade_throttle(delta: float) -> void:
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

	throttle_lever = _current_throttle_fraction()


# Stile MSFS: i tasti muovono la manetta, che resta dove la lasci.
# La spinta insegue la posizione della manetta con lo spool del motore (throttle_step).
func _update_static_throttle(delta: float) -> void:
	var phys := aircraft_physics

	var lever_input := Input.get_axis("throttle_down", "throttle_up")
	throttle_lever = clampf(throttle_lever + lever_input * lever_rate * delta, 0.0, 1.0)

	if throttle_lever > 0.0:
		is_engine_on = true
	elif phys.thrust <= 0.0:
		is_engine_on = false

	var target := throttle_lever * phys.max_thrust
	phys.thrust = move_toward(phys.thrust, target, throttle_step * delta)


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
