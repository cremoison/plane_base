extends CanvasLayer
class_name AircraftTuner
## Pannello in-game per:
##  - modificare in tempo reale i parametri dell'aereo (tutte le variabili @export di
##    AircraftPhysics, delle AeroSurface e degli altri nodi che aggiungi in "extra_nodes")
##  - aggiungere carichi (massa + posizione) e vederne gli effetti
##  - salvare / caricare configurazioni (file JSON in user://aircraft_presets)
##
## Uso: aggiungi un nodo CanvasLayer alla scena, attacca questo script e assegna "aircraft".
## Tasto F1 = apri / chiudi il pannello.

const PRESET_DIR := "user://aircraft_presets"
const DEFAULT_PRESET := "_default"

@export var aircraft: AircraftPhysics
@export var extra_nodes: Array[Node] = [] # altri nodi da regolare (es. AircraftController)
@export var toggle_key: Key = KEY_F1
@export var pause_while_open: bool = true
@export var auto_load_default: bool = true # carica "_default" all'avvio, se esiste

var _panel: PanelContainer
var _tabs: TabContainer
var _telemetry: Label
var _status: Label
var _editors: Array[Dictionary] = [] # {node, prop, type, ctrls}
var _baseline: Dictionary = {} # valori all'avvio (per il reset e le differenze)
var _refresh_timer: float = 0.0
var _prev_mouse_mode: Input.MouseMode = Input.MOUSE_MODE_VISIBLE
var _controller: AircraftController # trovato in automatico tra i figli dell'aereo

# Carico
var _cargo_items: Array[Dictionary] = [] # {name, mass, pos}
var _cargo_name: LineEdit
var _cargo_mass: SpinBox
var _cargo_pos: Array[SpinBox] = []
var _cargo_list: ItemList
var _cargo_info: Label
var _pilot_cb: CheckBox
var _show_markers: bool = true
var _com_marker: MeshInstance3D
var _cargo_markers: Array[MeshInstance3D] = []

# Configurazioni
var _preset_name: LineEdit
var _preset_list: ItemList


func _ready() -> void:
	layer = 100
	process_mode = Node.PROCESS_MODE_ALWAYS # il pannello funziona anche con il gioco in pausa
	if aircraft == null:
		push_warning("AircraftTuner: assegna la proprieta' 'aircraft'")
		set_process(false)
		set_process_input(false)
		return
	# aspetta che l'aereo abbia finito il suo _ready (superfici trovate, base_mass impostata)
	_late_init.call_deferred()


func _late_init() -> void:
	DirAccess.make_dir_recursive_absolute(PRESET_DIR)
	_controller = _find_controller(aircraft)
	_baseline = _snapshot()
	_build_ui()
	_panel.visible = false

	_com_marker = _make_marker(Color(1.0, 0.5, 0.0, 0.85), 0.25)
	aircraft.add_child(_com_marker)
	_com_marker.visible = false

	_refresh_preset_list()
	_refresh_cargo_list()
	if auto_load_default and FileAccess.file_exists(_preset_path(DEFAULT_PRESET)):
		if _load_preset(DEFAULT_PRESET):
			_set_status("Caricata la configurazione predefinita.")


func _input(event: InputEvent) -> void:
	if _panel == null:
		return
	var key := event as InputEventKey
	if key and key.pressed and not key.echo and key.keycode == toggle_key:
		_set_open(not _panel.visible)
		get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	if _panel == null:
		return
	if _com_marker:
		_com_marker.position = aircraft.center_of_mass
	if _panel.visible:
		_update_telemetry()
		_refresh_timer += delta
		if _refresh_timer > 0.3:
			_refresh_timer = 0.0
			_refresh_editors(true)


func _set_open(open: bool) -> void:
	_panel.visible = open
	if open:
		_prev_mouse_mode = Input.mouse_mode
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		_refresh_editors(false)
		_refresh_preset_list()
	else:
		Input.mouse_mode = _prev_mouse_mode
		get_viewport().gui_release_focus()
	_apply_pause()
	_update_marker_visibility()


func _apply_pause() -> void:
	get_tree().paused = _panel.visible and pause_while_open


# ---------------------------------------------------------------------------
# PROPRIETA' MODIFICABILI
# ---------------------------------------------------------------------------

func _targets() -> Array[Node]:
	var list: Array[Node] = [aircraft]
	for s in aircraft.aero_surfaces:
		list.append(s)
	if _controller:
		list.append(_controller)
	for n in extra_nodes:
		if n != null and not list.has(n):
			list.append(n)
	return list


# Primo AircraftController tra i discendenti dell'aereo (se c'e')
func _find_controller(node: Node) -> AircraftController:
	for child in node.get_children():
		if child is AircraftController:
			return child
		var found := _find_controller(child)
		if found:
			return found
	return null


func _node_key(node: Node) -> String:
	return str(aircraft.get_path_to(node))


# Variabili @export di tipo float / int / bool / Vector3 (con il nome del gruppo)
func _tunable_props(node: Object) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var group := ""
	var main_group := ""
	for p in node.get_property_list():
		var usage: int = p["usage"]
		if (usage & PROPERTY_USAGE_GROUP) != 0:
			main_group = p["name"]
			group = main_group
			continue
		if (usage & PROPERTY_USAGE_SUBGROUP) != 0:
			group = main_group + " / " + str(p["name"]) if p["name"] != "" else main_group
			continue
		if (usage & PROPERTY_USAGE_CATEGORY) != 0:
			continue
		if (usage & PROPERTY_USAGE_EDITOR) == 0 or (usage & PROPERTY_USAGE_SCRIPT_VARIABLE) == 0:
			continue
		if p["hint"] == PROPERTY_HINT_ENUM or p["hint"] == PROPERTY_HINT_FLAGS:
			continue
		match p["type"]:
			TYPE_FLOAT, TYPE_INT, TYPE_BOOL, TYPE_VECTOR3:
				result.append({
					"name": p["name"],
					"type": p["type"],
					"hint": p["hint"],
					"hint_string": p["hint_string"],
					"group": group,
				})
	return result


func _snapshot() -> Dictionary:
	var data := {}
	for node in _targets():
		var props := {}
		for p in _tunable_props(node):
			props[p["name"]] = node.get(p["name"])
		data[_node_key(node)] = props
	return data


func _set_prop(node: Object, prop: String, value) -> void:
	node.set(prop, value)
	# massa e pilota vengono letti da AircraftPhysics solo in _ready: vanno propagati a mano
	if node == aircraft and prop in ["_mass", "pilot_mass", "pilot_position", "pilot_aboard"]:
		aircraft.update_mass_balance()
		_apply_cargo()


func _apply_values(values: Dictionary) -> int:
	var applied := 0
	for key in values:
		var node := aircraft.get_node_or_null(NodePath(str(key)))
		if node == null:
			continue
		var props: Dictionary = values[key]
		for p in _tunable_props(node):
			var pname: String = p["name"]
			if not props.has(pname):
				continue
			var v = _from_json_value(props[pname], p["type"])
			if v != null:
				_set_prop(node, pname, v)
				applied += 1
	return applied


func _to_json_value(v):
	if v is Vector3:
		return [v.x, v.y, v.z]
	return v


func _from_json_value(v, type: int):
	match type:
		TYPE_BOOL:
			return bool(v)
		TYPE_INT:
			return int(v)
		TYPE_FLOAT:
			return float(v)
		TYPE_VECTOR3:
			if v is Vector3:
				return v
			if v is Array and v.size() >= 3:
				return Vector3(v[0], v[1], v[2])
	return null


# ---------------------------------------------------------------------------
# COSTRUZIONE DELL'INTERFACCIA
# ---------------------------------------------------------------------------

func _build_ui() -> void:
	_panel = PanelContainer.new()
	_panel.anchor_left = 0.0
	_panel.anchor_top = 0.0
	_panel.anchor_right = 0.0
	_panel.anchor_bottom = 1.0
	_panel.offset_left = 16.0
	_panel.offset_top = 16.0
	_panel.offset_right = 576.0
	_panel.offset_bottom = -16.0
	add_child(_panel)

	var root := VBoxContainer.new()
	_panel.add_child(root)

	var title := Label.new()
	title.text = "Aircraft Tuner   [%s] apri/chiudi" % OS.get_keycode_string(toggle_key)
	root.add_child(title)

	_telemetry = Label.new()
	root.add_child(_telemetry)

	var pause_cb := CheckBox.new()
	pause_cb.text = "Pausa il gioco mentre il pannello e' aperto"
	pause_cb.button_pressed = pause_while_open
	pause_cb.toggled.connect(_on_pause_toggled)
	root.add_child(pause_cb)

	_tabs = TabContainer.new()
	_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(_tabs)
	_tabs.add_child(_build_props_tab())
	if _controller:
		_tabs.add_child(_build_controls_tab())
	_tabs.add_child(_build_surfaces_tab())
	_tabs.add_child(_build_cargo_tab())
	_tabs.add_child(_build_presets_tab())

	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root.add_child(_status)


func _make_scroll(tab_name: String) -> ScrollContainer:
	var scroll := ScrollContainer.new()
	scroll.name = tab_name
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(box)
	return scroll


func _make_section(parent: Control, title: String, expanded: bool) -> VBoxContainer:
	var btn := Button.new()
	btn.toggle_mode = true
	btn.button_pressed = expanded
	btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn.text = ("v " if expanded else "> ") + title
	parent.add_child(btn)
	var body := VBoxContainer.new()
	body.visible = expanded
	parent.add_child(body)
	btn.toggled.connect(_on_section_toggled.bind(btn, body, title))
	return body


func _on_section_toggled(on: bool, btn: Button, body: Control, title: String) -> void:
	body.visible = on
	btn.text = ("v " if on else "> ") + title


func _build_props_tab() -> Control:
	var scroll := _make_scroll("Aereo")
	var box := scroll.get_child(0) as VBoxContainer
	var body := _make_section(box, "AircraftPhysics (" + str(aircraft.name) + ")", true)
	_add_prop_rows(body, aircraft)
	for n in extra_nodes:
		if n == null or n == _controller: # il controller ha la sua scheda "Comandi"
			continue
		var b := _make_section(box, str(n.name), false)
		_add_prop_rows(b, n)
	return scroll


# Sensibilita' degli assi, manetta e altri parametri dell'AircraftController
func _build_controls_tab() -> Control:
	var scroll := _make_scroll("Comandi")
	var box := scroll.get_child(0) as VBoxContainer

	var hint := Label.new()
	hint.text = "Sensibilita': 1 = normale, < 1 = piu' morbido, > 1 = piu' reattivo."
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(hint)

	_add_prop_rows(box, _controller)

	var reset_btn := Button.new()
	reset_btn.text = "Sensibilita' a 1"
	reset_btn.pressed.connect(_on_reset_sensitivity_pressed)
	box.add_child(reset_btn)
	return scroll


func _on_reset_sensitivity_pressed() -> void:
	for prop in ["pitch_sensitivity", "roll_sensitivity", "yaw_sensitivity"]:
		_set_prop(_controller, prop, 1.0)
	_refresh_editors(false)
	_set_status("Sensibilita' degli assi riportate a 1.")


func _build_surfaces_tab() -> Control:
	var scroll := _make_scroll("Superfici")
	var box := scroll.get_child(0) as VBoxContainer
	if aircraft.aero_surfaces.is_empty():
		var none := Label.new()
		none.text = "Nessuna AeroSurface trovata."
		box.add_child(none)
	for s in aircraft.aero_surfaces:
		var b := _make_section(box, str(s.name), false)
		_add_prop_rows(b, s)
	return scroll


func _add_prop_rows(parent: Control, node: Object) -> void:
	var last_group := ""
	for p in _tunable_props(node):
		var group: String = p["group"]
		if group != "" and group != last_group:
			var header := Label.new()
			header.text = group
			header.add_theme_color_override("font_color", Color(0.65, 0.8, 1.0))
			parent.add_child(header)
		last_group = group
		parent.add_child(_make_prop_row(node, p))


func _make_prop_row(node: Object, p: Dictionary) -> Control:
	var pname: String = p["name"]
	var ptype: int = p["type"]
	var row := HBoxContainer.new()

	var label := Label.new()
	label.text = pname.capitalize()
	label.tooltip_text = pname
	label.clip_text = true
	label.custom_minimum_size = Vector2(190, 0)
	row.add_child(label)

	var value = node.get(pname)
	var ctrls: Array = []
	match ptype:
		TYPE_BOOL:
			var cb := CheckBox.new()
			cb.button_pressed = value
			cb.toggled.connect(_on_bool_toggled.bind(node, pname))
			row.add_child(cb)
			ctrls.append(cb)
		TYPE_FLOAT, TYPE_INT:
			var sb := _make_spin(p, float(value), 140.0)
			sb.value_changed.connect(_on_spin_changed.bind(node, pname, ptype))
			ctrls.append(sb)
			# Con un @export_range aggiunge uno slider (ctrls[1]) legato allo SpinBox
			var slider := _make_range_slider(p, float(value))
			if slider:
				slider.value_changed.connect(sb.set_value)
				sb.value_changed.connect(slider.set_value_no_signal)
				row.add_child(slider)
				ctrls.append(slider)
			row.add_child(sb)
		TYPE_VECTOR3:
			var vec: Vector3 = value
			for i in 3:
				var sbv := _make_spin(p, vec[i], 100.0)
				sbv.value_changed.connect(_on_vec_changed.bind(node, pname, i))
				row.add_child(sbv)
				ctrls.append(sbv)

	_editors.append({"node": node, "prop": pname, "type": ptype, "ctrls": ctrls})
	return row


func _make_spin(p: Dictionary, value: float, width: float) -> SpinBox:
	var sb := SpinBox.new()
	sb.min_value = -1.0e9
	sb.max_value = 1.0e9
	sb.allow_greater = true
	sb.allow_lesser = true
	var step := 1.0 if p["type"] == TYPE_INT else _auto_step(value)
	if p["hint"] == PROPERTY_HINT_RANGE:
		var parts := String(p["hint_string"]).split(",")
		if parts.size() >= 3 and parts[2].is_valid_float():
			step = float(parts[2])
	sb.step = step
	sb.custom_arrow_step = maxf(absf(value) * 0.05, step) # le frecce cambiano il valore del 5%
	sb.select_all_on_focus = true
	sb.custom_minimum_size = Vector2(width, 0)
	sb.set_value_no_signal(value)
	return sb


func _make_range_slider(p: Dictionary, value: float) -> HSlider:
	if p["hint"] != PROPERTY_HINT_RANGE:
		return null
	var parts := String(p["hint_string"]).split(",")
	if parts.size() < 2 or not parts[0].is_valid_float() or not parts[1].is_valid_float():
		return null
	var slider := HSlider.new()
	slider.min_value = float(parts[0])
	slider.max_value = float(parts[1])
	slider.step = float(parts[2]) if parts.size() >= 3 and parts[2].is_valid_float() else 0.0
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.custom_minimum_size = Vector2(120, 0)
	slider.set_value_no_signal(value)
	return slider


func _auto_step(v: float) -> float:
	if v == 0.0:
		return 0.001
	var mag := floorf(log(absf(v)) / log(10.0))
	return clampf(pow(10.0, mag - 3.0), 0.00001, 1.0)


func _on_bool_toggled(on: bool, node: Object, pname: String) -> void:
	_set_prop(node, pname, on)


func _on_spin_changed(v: float, node: Object, pname: String, ptype: int) -> void:
	if ptype == TYPE_INT:
		_set_prop(node, pname, int(v))
	else:
		_set_prop(node, pname, v)


func _on_vec_changed(v: float, node: Object, pname: String, index: int) -> void:
	var vec: Vector3 = node.get(pname)
	vec[index] = v
	_set_prop(node, pname, vec)


# Riporta nei controlli i valori attuali (cambiati da codice, da un preset o dal reset)
func _refresh_editors(skip_focused: bool) -> void:
	for e in _editors:
		var node: Object = e["node"]
		if not is_instance_valid(node):
			continue
		var v = node.get(e["prop"])
		var ctrls: Array = e["ctrls"]
		match e["type"]:
			TYPE_BOOL:
				(ctrls[0] as CheckBox).set_pressed_no_signal(v)
			TYPE_FLOAT, TYPE_INT:
				var sb := ctrls[0] as SpinBox
				if skip_focused and sb.get_line_edit().has_focus():
					continue
				sb.set_value_no_signal(float(v))
				if ctrls.size() > 1:
					(ctrls[1] as HSlider).set_value_no_signal(float(v))
			TYPE_VECTOR3:
				var vec: Vector3 = v
				for i in 3:
					var sbv := ctrls[i] as SpinBox
					if skip_focused and sbv.get_line_edit().has_focus():
						continue
					sbv.set_value_no_signal(vec[i])


func _on_pause_toggled(on: bool) -> void:
	pause_while_open = on
	_apply_pause()


# ---------------------------------------------------------------------------
# TELEMETRIA
# ---------------------------------------------------------------------------

func _update_telemetry() -> void:
	var v := aircraft.linear_velocity.length()
	var aoa = aircraft.get("aoa_deg")
	var stall = aircraft.get("stall_amount")
	var aoa_text := "-"
	if aoa != null:
		aoa_text = "%.1f deg" % aoa
	var stall_text := "-"
	if stall != null:
		stall_text = "%.0f%%" % (float(stall) * 100.0)
	var vs_text := "-"
	if "stall_speed" in aircraft and aircraft.base_mass > 0.0:
		vs_text = "%.1f m/s" % (aircraft.stall_speed * sqrt(aircraft.mass / aircraft.base_mass))

	_telemetry.text = "Vel %.1f m/s (%.0f kn)   Quota %.0f m   Spinta %.0f N\nMassa %.0f kg (base %.0f)   V stallo stimata %s\nAoA %s   Stallo %s" % [
		v, v * 1.94384, aircraft.global_position.y, aircraft.thrust,
		aircraft.mass, aircraft.base_mass, vs_text,
		aoa_text, stall_text,
	]


# ---------------------------------------------------------------------------
# CARICO
# ---------------------------------------------------------------------------

func _build_cargo_tab() -> Control:
	var scroll := _make_scroll("Carico")
	var box := scroll.get_child(0) as VBoxContainer

	var hint := Label.new()
	hint.text = "Posizione del carico rispetto al baricentro dell'aereo (metri, assi dell'aereo):\n+X = destra, +Y = su, +Z = verso la coda (-Z = muso)."
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(hint)

	_cargo_name = LineEdit.new()
	_cargo_name.placeholder_text = "Nome carico (opzionale)"
	box.add_child(_cargo_name)

	var mass_row := HBoxContainer.new()
	var ml := Label.new()
	ml.text = "Massa (kg)"
	ml.custom_minimum_size = Vector2(190, 0)
	mass_row.add_child(ml)
	_cargo_mass = SpinBox.new()
	_cargo_mass.min_value = 0.0
	_cargo_mass.max_value = 100000.0
	_cargo_mass.allow_greater = true
	_cargo_mass.step = 1.0
	_cargo_mass.value = 100.0
	_cargo_mass.custom_minimum_size = Vector2(140, 0)
	mass_row.add_child(_cargo_mass)
	box.add_child(mass_row)

	var pos_row := HBoxContainer.new()
	var pl := Label.new()
	pl.text = "Posizione X / Y / Z (m)"
	pl.custom_minimum_size = Vector2(190, 0)
	pos_row.add_child(pl)
	for i in 3:
		var sb := SpinBox.new()
		sb.min_value = -50.0
		sb.max_value = 50.0
		sb.step = 0.05
		sb.value = 0.0
		sb.custom_minimum_size = Vector2(100, 0)
		pos_row.add_child(sb)
		_cargo_pos.append(sb)
	box.add_child(pos_row)

	var add_btn := Button.new()
	add_btn.text = "Aggiungi carico"
	add_btn.pressed.connect(_on_add_cargo)
	box.add_child(add_btn)

	_cargo_list = ItemList.new()
	_cargo_list.custom_minimum_size = Vector2(0, 130)
	box.add_child(_cargo_list)

	var btn_row := HBoxContainer.new()
	var rem_btn := Button.new()
	rem_btn.text = "Rimuovi selezionato"
	rem_btn.pressed.connect(_on_remove_cargo)
	btn_row.add_child(rem_btn)
	var clr_btn := Button.new()
	clr_btn.text = "Svuota"
	clr_btn.pressed.connect(_on_clear_cargo)
	btn_row.add_child(clr_btn)
	box.add_child(btn_row)

	_pilot_cb = CheckBox.new()
	_pilot_cb.text = "Pilota a bordo (massa e posizione nella scheda Aereo, gruppo Pilot)"
	_pilot_cb.button_pressed = aircraft.pilot_aboard
	_pilot_cb.toggled.connect(_on_pilot_toggled)
	box.add_child(_pilot_cb)

	_cargo_info = Label.new()
	_cargo_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_cargo_info)

	var show_cb := CheckBox.new()
	show_cb.text = "Mostra baricentro (arancione) e carichi (blu) sull'aereo"
	show_cb.button_pressed = _show_markers
	show_cb.toggled.connect(_on_show_markers_toggled)
	box.add_child(show_cb)

	return scroll


func _on_add_cargo() -> void:
	var m := _cargo_mass.value
	if m <= 0.0:
		_set_status("La massa del carico deve essere maggiore di zero.")
		return
	var cname := _cargo_name.text.strip_edges()
	if cname == "":
		cname = "Carico %d" % (_cargo_items.size() + 1)
	_cargo_items.append({
		"name": cname,
		"mass": m,
		"pos": Vector3(_cargo_pos[0].value, _cargo_pos[1].value, _cargo_pos[2].value),
	})
	_apply_cargo()


func _on_remove_cargo() -> void:
	var sel := _cargo_list.get_selected_items()
	if sel.is_empty() or sel[0] >= _cargo_items.size(): # la riga del pilota non si rimuove
		return
	_cargo_items.remove_at(sel[0])
	_apply_cargo()


func _on_pilot_toggled(on: bool) -> void:
	_set_prop(aircraft, "pilot_aboard", on)
	_refresh_editors(false)


func _on_clear_cargo() -> void:
	_cargo_items.clear()
	_apply_cargo()


func _on_show_markers_toggled(on: bool) -> void:
	_show_markers = on
	_update_marker_visibility()


# Unisce tutti i carichi in un unico CargoConfig e lo carica sull'aereo.
# La posizione di ogni carico e' relativa al baricentro base: il nuovo baricentro e'
# la media pesata  shift = somma(m_i * pos_i) / (massa_base + somma(m_i)).
func _apply_cargo() -> void:
	var total_mass := 0.0
	var moment := Vector3.ZERO
	for it in _cargo_items:
		total_mass += float(it["mass"])
		moment += float(it["mass"]) * (it["pos"] as Vector3)

	if total_mass <= 0.0:
		aircraft.load_cargo(null)
	else:
		var cfg := CargoConfig.new()
		cfg.added_mass = total_mass
		cfg.com_shift = moment / (aircraft.base_mass + total_mass)
		aircraft.load_cargo(cfg)
		if aircraft.center_of_mass_mode != RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM and cfg.com_shift.length() > 0.001:
			_set_status("Attenzione: imposta 'Center Of Mass Mode' = Custom sull'aereo, altrimenti il baricentro non si sposta.")

	_refresh_cargo_list()
	_update_cargo_markers()


func _refresh_cargo_list() -> void:
	if _cargo_list == null:
		return
	_cargo_list.clear()
	for it in _cargo_items:
		var pos: Vector3 = it["pos"]
		_cargo_list.add_item("%s: %.0f kg a (%.2f, %.2f, %.2f) m" % [it["name"], it["mass"], pos.x, pos.y, pos.z])
	# Il pilota e' un carico fisso: sempre in fondo, non selezionabile (Svuota/Rimuovi non lo toccano)
	var pp := aircraft.pilot_position
	var idx := _cargo_list.add_item("Pilota (fisso%s): %.0f kg a (%.2f, %.2f, %.2f) m" % [
		"" if aircraft.pilot_aboard else ", NON a bordo", aircraft.pilot_mass, pp.x, pp.y, pp.z])
	_cargo_list.set_item_selectable(idx, false)
	_cargo_list.set_item_custom_fg_color(idx, Color(1.0, 0.8, 0.4) if aircraft.pilot_aboard else Color(0.5, 0.5, 0.5))
	if _pilot_cb:
		_pilot_cb.set_pressed_no_signal(aircraft.pilot_aboard)

	var shift := aircraft.center_of_mass - aircraft.base_com
	var mass_ratio := 1.0
	if aircraft.base_mass > 0.0:
		mass_ratio = aircraft.mass / aircraft.base_mass
	_cargo_info.text = "Massa totale: %.0f kg (base %.0f, carico %.0f)\nSpostamento baricentro: (%.3f, %.3f, %.3f) m\nVelocita' di stallo stimata: %.1f m/s" % [
		aircraft.mass, aircraft.base_mass, aircraft.mass - aircraft.base_mass,
		shift.x, shift.y, shift.z,
		aircraft.stall_speed * sqrt(mass_ratio),
	]


func _update_cargo_markers() -> void:
	for m in _cargo_markers:
		m.queue_free()
	_cargo_markers.clear()
	for it in _cargo_items:
		var marker := _make_marker(Color(0.2, 0.55, 1.0, 0.85), 0.15)
		aircraft.add_child(marker)
		marker.position = aircraft.base_com + (it["pos"] as Vector3)
		_cargo_markers.append(marker)
	if aircraft.pilot_aboard and aircraft.pilot_mass > 0.0:
		var pm := _make_marker(Color(1.0, 0.8, 0.4, 0.85), 0.15)
		aircraft.add_child(pm)
		pm.position = aircraft.base_com + aircraft.pilot_position
		_cargo_markers.append(pm)
	_update_marker_visibility()


func _update_marker_visibility() -> void:
	var vis := _panel != null and _panel.visible and _show_markers
	if _com_marker:
		_com_marker.visible = vis
	for m in _cargo_markers:
		m.visible = vis


func _make_marker(color: Color, radius: float) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var sphere := SphereMesh.new()
	sphere.radius = radius
	sphere.height = radius * 2.0
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.no_depth_test = true
	sphere.material = mat
	mi.mesh = sphere
	return mi


# ---------------------------------------------------------------------------
# CONFIGURAZIONI (salvataggio / caricamento)
# ---------------------------------------------------------------------------

func _build_presets_tab() -> Control:
	var scroll := _make_scroll("Config")
	var box := scroll.get_child(0) as VBoxContainer

	_preset_name = LineEdit.new()
	_preset_name.placeholder_text = "Nome configurazione"
	box.add_child(_preset_name)

	var save_row := HBoxContainer.new()
	var save_btn := Button.new()
	save_btn.text = "Salva"
	save_btn.pressed.connect(_on_save_pressed)
	save_row.add_child(save_btn)
	var def_btn := Button.new()
	def_btn.text = "Salva come predefinita (auto-load)"
	def_btn.pressed.connect(_on_save_default_pressed)
	save_row.add_child(def_btn)
	box.add_child(save_row)

	var list_label := Label.new()
	list_label.text = "Configurazioni salvate:"
	box.add_child(list_label)

	_preset_list = ItemList.new()
	_preset_list.custom_minimum_size = Vector2(0, 170)
	_preset_list.item_selected.connect(_on_preset_selected)
	box.add_child(_preset_list)

	var load_row := HBoxContainer.new()
	var load_btn := Button.new()
	load_btn.text = "Carica"
	load_btn.pressed.connect(_on_load_pressed)
	load_row.add_child(load_btn)
	var del_btn := Button.new()
	del_btn.text = "Elimina"
	del_btn.pressed.connect(_on_delete_pressed)
	load_row.add_child(del_btn)
	box.add_child(load_row)

	box.add_child(HSeparator.new())

	var reset_btn := Button.new()
	reset_btn.text = "Reset ai valori originali della scena (e rimuovi carichi)"
	reset_btn.pressed.connect(_on_reset_pressed)
	box.add_child(reset_btn)

	var diff_btn := Button.new()
	diff_btn.text = "Copia le differenze rispetto alla scena negli appunti"
	diff_btn.pressed.connect(_on_copy_diff_pressed)
	box.add_child(diff_btn)

	var open_btn := Button.new()
	open_btn.text = "Apri la cartella delle configurazioni"
	open_btn.pressed.connect(_on_open_folder_pressed)
	box.add_child(open_btn)

	return scroll


func _preset_path(pname: String) -> String:
	return PRESET_DIR + "/" + pname + ".json"


func _refresh_preset_list() -> void:
	if _preset_list == null:
		return
	_preset_list.clear()
	var files := DirAccess.get_files_at(PRESET_DIR)
	files.sort()
	for f in files:
		if f.ends_with(".json"):
			_preset_list.add_item(f.get_basename())


func _on_preset_selected(index: int) -> void:
	_preset_name.text = _preset_list.get_item_text(index)


func _on_save_pressed() -> void:
	_save_preset(_preset_name.text)


func _on_save_default_pressed() -> void:
	_save_preset(DEFAULT_PRESET)


func _on_load_pressed() -> void:
	var pname := _preset_name.text.strip_edges()
	var sel := _preset_list.get_selected_items()
	if not sel.is_empty():
		pname = _preset_list.get_item_text(sel[0])
	if pname == "":
		_set_status("Seleziona una configurazione o scrivi il nome.")
		return
	if _load_preset(pname):
		_set_status("Configurazione '%s' caricata." % pname)
	else:
		_set_status("Impossibile caricare '%s'." % pname)


func _on_delete_pressed() -> void:
	var sel := _preset_list.get_selected_items()
	if sel.is_empty():
		return
	var pname := _preset_list.get_item_text(sel[0])
	DirAccess.remove_absolute(_preset_path(pname))
	_refresh_preset_list()
	_set_status("Configurazione '%s' eliminata." % pname)


func _on_reset_pressed() -> void:
	_apply_values(_baseline)
	_cargo_items.clear()
	_apply_cargo()
	_refresh_editors(false)
	_set_status("Ripristinati i valori originali della scena.")


func _on_copy_diff_pressed() -> void:
	var text := _diff_text()
	if text == "":
		text = "(nessuna differenza)"
	DisplayServer.clipboard_set(text)
	_set_status("Differenze copiate negli appunti.")


func _on_open_folder_pressed() -> void:
	OS.shell_open(ProjectSettings.globalize_path(PRESET_DIR))


func _save_preset(pname: String) -> void:
	pname = pname.strip_edges().validate_filename()
	if pname == "":
		_set_status("Dai un nome alla configurazione.")
		return

	var props := {}
	var snap := _snapshot()
	for key in snap:
		var inner: Dictionary = snap[key]
		var out := {}
		for k in inner:
			out[k] = _to_json_value(inner[k])
		props[key] = out

	var cargo: Array = []
	for it in _cargo_items:
		cargo.append({"name": it["name"], "mass": it["mass"], "pos": _to_json_value(it["pos"])})

	var data := {"version": 1, "properties": props, "cargo": cargo}
	var f := FileAccess.open(_preset_path(pname), FileAccess.WRITE)
	if f == null:
		_set_status("Errore nel salvataggio di '%s'." % pname)
		return
	f.store_string(JSON.stringify(data, "\t"))
	f.close()
	_refresh_preset_list()
	_set_status("Configurazione '%s' salvata." % pname)


func _load_preset(pname: String) -> bool:
	var path := _preset_path(pname)
	if not FileAccess.file_exists(path):
		return false
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(parsed) != TYPE_DICTIONARY:
		return false
	var data: Dictionary = parsed

	var values: Dictionary = data.get("properties", {})
	_apply_values(values)

	_cargo_items.clear()
	for c in data.get("cargo", []):
		var arr: Array = c.get("pos", [0.0, 0.0, 0.0])
		if arr.size() < 3:
			arr = [0.0, 0.0, 0.0]
		_cargo_items.append({
			"name": str(c.get("name", "Carico")),
			"mass": float(c.get("mass", 0.0)),
			"pos": Vector3(arr[0], arr[1], arr[2]),
		})
	_apply_cargo()
	_refresh_editors(false)
	return true


func _diff_text() -> String:
	var lines: Array[String] = []
	var snap := _snapshot()
	for key in snap:
		var now: Dictionary = snap[key]
		var base: Dictionary = _baseline.get(key, {})
		var node_label := str(aircraft.name) if str(key) == "." else str(key)
		for k in now:
			if base.has(k) and base[k] != now[k]:
				lines.append("%s / %s: %s -> %s" % [node_label, k, str(base[k]), str(now[k])])
	for it in _cargo_items:
		lines.append("carico %s: %.0f kg a %s" % [it["name"], it["mass"], str(it["pos"])])
	return "\n".join(lines)


func _set_status(text: String) -> void:
	if _status:
		_status.text = text
