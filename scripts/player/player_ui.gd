extends Control

@export var aircraft: AircraftPhysics # Riferimento al nuovo script dell'aereo

signal ui_shown
signal ui_hidden

# Valori di riferimento usati per i calcoli della UI
@export var stall_speed_ms: float = 25.0 # Circa 48 nodi. Velocità sotto la quale scatta l'allarme
@export var show_weight_panel: bool = true # Pannello peso/bilanciamento in basso a sinistra

# Label con "nome unico" nella scena (%): funzionano ovunque si trovino dentro HUD
@onready var label_debug: Label = %label_debug
@onready var label_warning: Label = %label_warning
@onready var label_stall: Label = %label_stall

# Colonna sinistra (HUD/left): velocita'
@onready var label_tas: Label = %label_tas
@onready var label_ground_speed: Label = %label_ground_speed
@onready var label_vspeed: Label = %label_vspeed

# Colonna destra (HUD/right): motore e quota
@onready var label_throttle: Label = %label_throttle
@onready var label_alt: Label = %label_alt

func _ready() -> void:
	label_warning.hide()
	label_warning.modulate.a = 0.0

	if aircraft:
		aircraft.warning_triggered.connect(show_warning)
		if show_weight_panel:
			_setup_weight_panel()

func _setup_weight_panel() -> void:
	# Se il pannello e' gia' stato messo a mano nella scena, usa quello
	for child in get_children():
		if child is WeightBalancePanel:
			if not child.aircraft:
				child.aircraft = aircraft
			return

	var panel := WeightBalancePanel.new()
	panel.name = "weight_panel"
	panel.aircraft = aircraft
	add_child(panel)
	panel.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT, Control.PRESET_MODE_KEEP_SIZE, 16)

func show_ui() -> void:
	if visible:
		return

	show()
	ui_shown.emit()

func hide_ui() -> void:
	if not visible:
		return

	hide()
	ui_hidden.emit()

func toggle_ui() -> void:
	if visible:
		hide_ui()
	else:
		show_ui()

func _process(_delta: float) -> void:
	if not aircraft:
		return

	# Cache delle variabili fisiche attuali
	var vel := aircraft.linear_velocity
	var pos := aircraft.global_position
	var current_throttle := aircraft.thrust / aircraft.max_thrust
	var air_velocity := vel - aircraft.environment_wind
	var ground_velocity := Vector3(vel.x, 0.0, vel.z)

	# Debug
	label_debug.text = "fps: %d\nposition: %s\nvelocity: %sm/s\nthrottle: %d%%\nthrust: %dN\n" % [
		Engine.get_frames_per_second(),
		pos,
		vel,
		int(current_throttle * 100.0),
		aircraft.thrust,
	]

	# Velocita' rispetto all'aria e velocita' orizzontale rispetto al terreno
	label_tas.text = "TAS: %3d m/s" % [roundi(air_velocity.length())]
	label_ground_speed.text = "GS: %3d m/s" % [roundi(ground_velocity.length())]

	label_vspeed.text = "Vertical Speed: %3d m/s" % [vel.y]
	label_throttle.text = "Throttle: %d%%" % [int(current_throttle * 100.0)]
	label_alt.text = "Altitude: %5d m" % [pos.y]

	# Mostra lo stallo solo se si è lenti E si è staccati da terra (es. > 10 metri)
	label_stall.visible = vel.length() < stall_speed_ms and pos.y > 10.0

func show_warning(message: String, duration: float = 3.0) -> void:
	label_warning.text = message
	label_warning.show()

	var tween := create_tween()
	tween.tween_property(label_warning, "modulate:a", 1.0, 0.1)
	tween.tween_property(label_warning, "modulate:a", 0.0, 0.5).set_delay(duration)
	tween.tween_callback(label_warning.hide)
