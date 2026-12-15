@tool
extends RigidBody3D
class_name AircraftPhysics

@export var thrust : float = 30000.0 # N
@export var base_thrust : float = 30000.0 # N, spinta a cui il throttle torna a riposo (usata da AircraftController)
@export var max_thrust : float = 50000.0 # N
@export var air_density : float = 1.225 # kg/m^3
@export var pitch_torque : float = 20000.0
var current_pitch_input : float = 0.0
## Unica fonte di verita' sullo stato del motore (AircraftController legge e scrive questa).
## A motore spento non c'e' alcuna spinta. Se l'aereo PARTE a motore spento e' anche fermo:
## la linear_velocity iniziale della scena (partenza in volo) vale solo a motore acceso.
@export var is_engine_on : bool = true:
	set(v):
		is_engine_on = v
		if not v:
			thrust = 0.0
@export var _mass : float = 1000.0 # kg

@export_group("Pilot")
## Il pilota e' un carico a parte: si somma a quello di load_cargo() e non viene tolto
## quando il carico si svuota. Per toglierlo (es. eiezione) usa eject_pilot() o pilot_aboard.
@export var pilot_aboard : bool = true:
	set(v):
		pilot_aboard = v
		if is_node_ready() and not Engine.is_editor_hint():
			update_mass_balance()
@export var pilot_mass : float = 85.0 # kg
## Posizione del pilota rispetto al baricentro dell'aereo vuoto (assi dell'aereo, -Z = muso).
@export var pilot_position : Vector3 = Vector3(0.0, 0.0, -5.0)
@export_group("")

@export_group("Aerodynamics & Stall")
@export var reference_speed : float = 40.0 # Velocita' (m/s) a cui il pitch_torque e' al 100%
@export var stall_speed : float = 18.0 # Velocita' di stallo (m/s) a 1 g con aereo scarico. Cresce con il carico (massa)
@export var stall_nose_drop_torque : float = 12000.0 # Coppia massima che butta giu' il muso in stallo
@export var slip_alignment_factor : float = 1.5 # k_aderenza (si riduce a zero durante lo stallo)
## Se attivo, le forze aerodinamiche sono la media tra quelle allo stato attuale
## e quelle calcolate sullo stato predetto a fine step (substep di predizione).
@export var use_substep_prediction : bool = true

@export_group("Stall model")
@export var critical_aoa_deg : float = 16.0 # angolo d'attacco critico: oltre, l'ala stalla
@export var stall_aoa_width_deg : float = 4.0 # ampiezza della transizione (da "ancora ok" a "stallo pieno")
@export var stall_hysteresis_deg : float = 4.0 # per uscire dallo stallo l'AoA deve scendere sotto critico - isteresi
@export var stall_warning_margin_deg : float = 3.0 # il buffeting inizia questi gradi prima dello stallo
@export_range(0.0, 1.0) var stall_lift_loss : float = 0.6 # frazione di portanza persa a stallo pieno
@export var stall_drag_k : float = 2.0 # N / (m/s)^2, resistenza extra a stallo pieno
@export var stall_onset_rate : float = 4.0 # 1/s, quanto in fretta si sviluppa lo stallo
@export var stall_recovery_rate : float = 1.5 # 1/s, quanto in fretta si esce dallo stallo
@export var wing_drop_torque : float = 6000.0 # N*m, caduta d'ala (asimmetria dello stallo)
@export var buffet_torque : float = 1500.0 # N*m, vibrazioni prima e durante lo stallo

@export_group("Ground & Brakes")
@export var airbrake_strength: float = 2.0
var is_airbrake_deployed = false
@export var ground_steering_torque: float = 4000.0
var current_yaw_input: float = 0.0

@export_group("Brake turn")
## Virata in frenata: con l'aerofreno in volo l'aereo gira piu' stretto, come quando
## si rallenta per chiudere una virata. Moltiplica l'autorita' del beccheggio (1 = nessun aiuto).
@export var brake_turn_authority : float = 1.8
## Autorita' minima garantita in frenata: rallentando i comandi non diventano "molli".
## (Fuori dalla frenata l'autorita' scala con velocita'^2.)
@export_range(0.0, 1.2) var brake_turn_min_authority : float = 0.6
## Moltiplicatore della velocita' con cui la traiettoria segue il muso in frenata.
@export var brake_turn_alignment : float = 1.6
## Quanto in fretta l'effetto entra ed esce (1/s): 3 = circa un terzo di secondo.
@export var brake_turn_blend_rate : float = 3.0
var brake_turn_amount : float = 0.0 # 0..1, quanto e' attiva la virata in frenata (leggibile da HUD)

signal warning_triggered(message: String)
signal stall_state_changed(stalled: bool)

var environment_wind: Vector3 = Vector3.ZERO

var base_mass: float # aereo vuoto (senza pilota ne' carico)
var base_com: Vector3 # baricentro dell'aereo vuoto (quello impostato nella scena)
## Baricentro "di progetto": aereo vuoto + pilota, senza carico. E' il riferimento del
## bilanciamento (il pilota serve proprio a bilanciare l'aereo), anche dopo l'eiezione.
var reference_com: Vector3
var current_cargo: CargoConfig

var aero_surfaces : Array[AeroSurface] = []

# Stato dello stallo (leggibile da HUD / camera)
var stall_amount : float = 0.0 # 0 = volo normale, 1 = stallo completo
var buffet_level : float = 0.0 # 0..1, per far tremare la camera / far suonare l'allarme
var is_stalled : bool = false
var aoa_deg : float = 0.0 # angolo d'attacco
var sideslip_deg : float = 0.0 # angolo di derapata
var _wing_drop_dir : float = 1.0 # +1 = cade l'ala destra, -1 = la sinistra

# Variabile per il gizmo
var _com_gizmo: MeshInstance3D

func _ready() -> void:
	base_mass = _mass
	base_com = center_of_mass

	if Engine.is_editor_hint():
		# in editor non tocca mass/center_of_mass, altrimenti finirebbero salvati nella scena
		reference_com = base_com
		_setup_com_gizmo()
	else:
		update_mass_balance()
		if not is_engine_on:
			# motore spento all'avvio: niente spinta ne' velocita' di lancio, l'aereo e' fermo
			thrust = 0.0
			linear_velocity = Vector3.ZERO
			angular_velocity = Vector3.ZERO
		if _com_gizmo:
			_com_gizmo.queue_free() 
		find_aero_surfaces(self)

		# Mission manager
		MissionManager.order_started.connect(_on_order_started)
		MissionManager.order_completed.connect(_on_order_ended)
		MissionManager.order_abandoned.connect(_on_order_ended)

## Il carico (cargo.com_shift) e' relativo all'aereo vuoto, come prima.
## Il pilota si aggiunge sopra e non viene toccato da load_cargo(null).
func load_cargo(cargo: CargoConfig) -> void:
	current_cargo = cargo
	update_mass_balance()


## Ricalcola massa e baricentro: aereo vuoto + carico + pilota (se a bordo).
## Da chiamare se cambiano _mass, pilot_mass o pilot_position a runtime.
func update_mass_balance() -> void:
	base_mass = _mass

	# aereo vuoto + carico (com_shift e' gia' normalizzato su base_mass + added_mass)
	var m := base_mass
	var com := base_com
	if current_cargo:
		m += current_cargo.added_mass
		com += current_cargo.com_shift

	# pilota: media pesata con il resto
	var pilot_point := base_com + pilot_position
	if pilot_aboard and pilot_mass > 0.0:
		com = (com * m + pilot_point * pilot_mass) / (m + pilot_mass)
		m += pilot_mass

	var ref_mass := base_mass + pilot_mass
	reference_com = (base_com * base_mass + pilot_point * pilot_mass) / ref_mass if ref_mass > 0.0 else base_com

	mass = maxf(m, 0.001)
	center_of_mass = com


## Il pilota abbandona l'aereo (emergenza): la sua massa sparisce dal bilanciamento.
func eject_pilot() -> void:
	if not pilot_aboard:
		return
	pilot_aboard = false
	warning_triggered.emit("PILOTA EIETTATO")

func _process(_delta: float) -> void:
	# Aggiorna la posizione della pallina nell'editor in tempo reale
	if Engine.is_editor_hint():
		if center_of_mass_mode == RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM:
			if not _com_gizmo:
				_setup_com_gizmo()
			_com_gizmo.position = center_of_mass
			_com_gizmo.visible = true
		else:
			if _com_gizmo:
				_com_gizmo.visible = false

func _setup_com_gizmo() -> void:
	if not _com_gizmo:
		_com_gizmo = MeshInstance3D.new()
		
		var sphere = SphereMesh.new()
		sphere.radius = 0.1
		sphere.height = 0.2
		
		var mat = StandardMaterial3D.new()
		mat.albedo_color = Color(1.0, 0.5, 0.0, 0.8) # Arancione traslucido
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.no_depth_test = true

		sphere.surface_set_material(0, mat)
		
		_com_gizmo.mesh = sphere
		add_child(_com_gizmo)
		_com_gizmo.owner = null

func find_aero_surfaces(node: Node) -> void:
	for child in node.get_children():
		if child is AeroSurface:
			aero_surfaces.append(child)
		find_aero_surfaces(child)

func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if Engine.is_editor_hint():
		return

	var forward_dir := -global_transform.basis.z
	var thrust_force : Vector3 = forward_dir * thrust if is_engine_on and thrust > 0.0 else Vector3.ZERO

	# Forze aerodinamiche allo stato attuale
	var aero_now := _calculate_aero(state, state.linear_velocity, state.angular_velocity)
	var aero_force : Vector3 = aero_now.force
	var aero_torque : Vector3 = aero_now.torque

	if use_substep_prediction:
		var dt := state.step
		var predicted_lin_vel : Vector3 = state.linear_velocity \
			+ (aero_force + thrust_force) * state.inverse_mass * dt \
			+ state.total_gravity * dt
		var predicted_ang_vel : Vector3 = state.angular_velocity \
			+ state.inverse_inertia_tensor * aero_torque * dt

		var aero_pred := _calculate_aero(state, predicted_lin_vel, predicted_ang_vel)
		aero_force = (aero_now.force + aero_pred.force) * 0.5
		aero_torque = (aero_now.torque + aero_pred.torque) * 0.5

	# --- STALLO: aggiorna lo stato e applicalo alle forze aerodinamiche ---
	var air_velocity := state.linear_velocity - environment_wind
	var forward_air_speed := maxf(0.0, air_velocity.dot(forward_dir))

	_update_stall(state, air_velocity, forward_air_speed)
	aero_force = _apply_stall_to_forces(aero_force, air_velocity)

	state.apply_central_force(thrust_force + aero_force)
	state.apply_torque(aero_torque)

	# --- COMANDO DI PITCH ---
	# L'autorita' dei comandi dipende dal flusso d'aria sulle superfici
	var speed_ratio := forward_air_speed / reference_speed
	# (nessun minimo: senza aria sulle superfici, es. fermi a terra, il comando non fa nulla)
	var control_authority := clampf(speed_ratio * speed_ratio, 0.0, 1.2)

	# Virata in frenata: entra in modo graduale e solo in volo (a terra l'aerofreno frena e basta)
	var brake_target := 1.0 if is_airbrake_deployed and state.get_contact_count() == 0 else 0.0
	brake_turn_amount = move_toward(brake_turn_amount, brake_target, brake_turn_blend_rate * state.step)
	var braking_authority := maxf(control_authority, brake_turn_min_authority) * brake_turn_authority
	control_authority = lerpf(control_authority, braking_authority, brake_turn_amount)

	state.apply_torque(global_transform.basis.x * -current_pitch_input * pitch_torque * control_authority)

	# --- COPPIE DI STALLO (muso che cade, caduta d'ala, buffeting) ---
	_apply_stall_torques(state, forward_dir, air_velocity.length())

	# --- ALLINEAMENTO DELLA VELOCITA' AL MUSO ---
	# In stallo l'ala non genera piu' la forza che "piega" la traiettoria: l'aereo
	# continua per inerzia e il muso non trascina piu' la velocita'.
	var current_velocity := state.linear_velocity
	var speed := current_velocity.length()

	if speed > 2.0:
		var target_velocity := forward_dir * speed
		var brake_align := lerpf(1.0, brake_turn_alignment, brake_turn_amount)
		var alignment := slip_alignment_factor * brake_align * (1.0 - stall_amount)
		state.linear_velocity = current_velocity.lerp(target_velocity, alignment * state.step)

	if state.get_contact_count() > 0 and current_yaw_input != 0.0:
		# il ruotino sterza solo se l'aereo rotola: da fermo non gira su se stesso
		var rolling := clampf(speed / 3.0, 0.0, 1.0)
		var steering_damping := clampf(15.0 / (speed + 1.0), 0.1, 1.0) * rolling
		var up_direction := global_transform.basis.y
		state.apply_torque(up_direction * -current_yaw_input * ground_steering_torque * steering_damping)

	if is_airbrake_deployed:
		state.linear_velocity = state.linear_velocity.lerp(Vector3.ZERO, airbrake_strength * state.step)

# ---------------------------------------------------------------------------
# MODELLO DI STALLO
# Lo stallo scatta se vale UNO di questi due criteri:
#   1) angolo d'attacco oltre il critico (anche ad alta velocita': stallo accelerato)
#   2) velocita' sotto la stallo-speed, che sale con il peso (carico)
# stall_amount sale in fretta e scende piano (con isteresi sull'AoA): si esce dallo
# stallo solo abbassando il muso e riprendendo velocita'.
# ---------------------------------------------------------------------------
func _update_stall(state: PhysicsDirectBodyState3D, air_velocity: Vector3, forward_air_speed: float) -> void:
	var target := 0.0
	var pre_stall := 0.0 # 0..1, avvicinamento allo stallo (per il buffeting)

	# A terra non si stalla
	if state.get_contact_count() == 0:
		# Angoli del flusso nel sistema del velivolo (il muso e' -Z, l'alto e' +Y)
		if air_velocity.length_squared() > 1.0:
			var v_local := global_transform.basis.orthonormalized().transposed() * air_velocity
			aoa_deg = rad_to_deg(atan2(-v_local.y, -v_local.z))
			sideslip_deg = rad_to_deg(atan2(v_local.x, -v_local.z))
		else:
			aoa_deg = 0.0
			sideslip_deg = 0.0

		# Criterio 1: angolo d'attacco (con isteresi: dentro lo stallo la soglia e' piu' bassa)
		var crit := critical_aoa_deg
		if stall_amount > 0.5:
			crit -= stall_hysteresis_deg
		var abs_aoa := absf(aoa_deg)
		var aoa_target := smoothstep(crit, crit + stall_aoa_width_deg, abs_aoa)
		var aoa_warning := smoothstep(crit - stall_warning_margin_deg, crit, abs_aoa)

		# Criterio 2: velocita' (la velocita' di stallo sale con la radice del peso)
		var mass_ratio := 1.0
		if base_mass > 0.0:
			mass_ratio = mass / base_mass
		var vs := stall_speed * sqrt(maxf(mass_ratio, 0.1))
		var speed_target := 1.0 - smoothstep(vs * 0.8, vs, forward_air_speed)
		var speed_warning := 1.0 - smoothstep(vs, vs * 1.15, forward_air_speed)

		target = maxf(aoa_target, speed_target)
		pre_stall = maxf(aoa_warning, speed_warning)
	else:
		aoa_deg = 0.0
		sideslip_deg = 0.0

	# Prima dello stallo scegli da che parte cadra' l'ala: dipende dalla derapata
	# (muso a sinistra -> cade la sinistra) e dal piede dato sul timone
	if stall_amount < 0.05:
		var bias := -sideslip_deg + current_yaw_input * 5.0
		if absf(bias) > 0.5:
			_wing_drop_dir = signf(bias)
		else:
			_wing_drop_dir = 1.0 if randf() < 0.5 else -1.0

	var rate := stall_onset_rate if target > stall_amount else stall_recovery_rate
	stall_amount = move_toward(stall_amount, target, rate * state.step)
	buffet_level = clampf(maxf(pre_stall * 0.5, stall_amount), 0.0, 1.0)

	if not is_stalled and stall_amount > 0.5:
		is_stalled = true
		stall_state_changed.emit(true)
		trigger_warning("STALL")
	elif is_stalled and stall_amount < 0.2:
		is_stalled = false
		stall_state_changed.emit(false)

# Stallo = l'ala perde portanza e fa molta piu' resistenza.
# La forza aerodinamica totale viene divisa in resistenza (lungo il flusso)
# e portanza (il resto); la portanza viene ridotta.
func _apply_stall_to_forces(aero_force: Vector3, air_velocity: Vector3) -> Vector3:
	var air_speed := air_velocity.length()
	if stall_amount < 0.001 or air_speed < 1.0:
		return aero_force

	var drag_dir := -air_velocity / air_speed
	var drag_part := drag_dir * aero_force.dot(drag_dir)
	var lift_part := aero_force - drag_part

	lift_part *= 1.0 - stall_lift_loss * stall_amount
	var extra_drag := drag_dir * (stall_drag_k * air_speed * air_speed * stall_amount)

	return drag_part + lift_part + extra_drag

# Coppie dello stallo: il muso cade, un'ala cade prima dell'altra, l'aereo vibra.
func _apply_stall_torques(state: PhysicsDirectBodyState3D, forward_dir: Vector3, air_speed: float) -> void:
	# Buffeting: vibrazioni casuali, leggere prima dello stallo e piu' forti durante
	if buffet_level > 0.001:
		var jitter := Vector3(randf_range(-1.0, 1.0), randf_range(-0.5, 0.5), randf_range(-1.0, 1.0))
		state.apply_torque(global_transform.basis * jitter * buffet_torque * buffet_level)

	if stall_amount < 0.001:
		return

	# Le coppie crescono con la pressione dinamica (velocita'^2), con limiti
	var r := air_speed / reference_speed
	var q_scale := clampf(r * r, 0.25, 1.5)

	# 1) Il muso cade. Ruotare attorno a -basis.x abbassa il muso.
	#    Solo con AoA fortemente negativa (volo rovescio) il muso sale.
	var pitch_dir := 1.0 if aoa_deg <= -critical_aoa_deg else -1.0
	# Se il muso punta gia' nella direzione in cui lo spingeremmo, la coppia si spegne
	var push_dir := Vector3.UP * pitch_dir
	var already_aligned := maxf(0.0, forward_dir.dot(push_dir))
	var dampening := 1.0 - already_aligned
	state.apply_torque(global_transform.basis.x * pitch_dir * stall_nose_drop_torque * stall_amount * q_scale * dampening)

	# 2) Caduta d'ala: una coppia attorno all'asse longitudinale (+ = ala destra giu')
	state.apply_torque(forward_dir * _wing_drop_dir * wing_drop_torque * stall_amount * q_scale)

# Somma forza e momento (rispetto al centro di massa) di tutte le superfici,
# per una data velocita' lineare (del COM) e angolare.
func _calculate_aero(state: PhysicsDirectBodyState3D, lin_vel: Vector3, ang_vel: Vector3) -> Dictionary:
	var total_force := Vector3.ZERO
	var total_torque := Vector3.ZERO
	var com_offset := state.center_of_mass

	for surface in aero_surfaces:
		var r := (surface.global_position - global_position) - com_offset
		var point_velocity := lin_vel + ang_vel.cross(r) - environment_wind

		var aero_data = surface.calculate_forces(point_velocity, air_density)
		var f : Vector3 = aero_data.force

		if f.length_squared() > 0.01:
			total_force += f
			total_torque += r.cross(f)

	return {"force": total_force, "torque": total_torque}

func trigger_warning(message: String) -> void:
	warning_triggered.emit(message)

func _on_order_started(order) -> void:
	if order and order.cargo:
		load_cargo(order.cargo)
		print("[!] Order loaded! New mass: ", mass)

func _on_order_ended(_order = null) -> void:
	load_cargo(null)
	print("[!] Order unloaded! New mass: ", mass)
