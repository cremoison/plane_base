extends Node2D
## Prototipo 2D dell'arcipelago: rotte, risorse, ordini e ostacoli dinamici.
## La logica del mondo sta in scripts/world/ (riusabile nel 3D); qui c'e' solo gameplay + disegno.
##
## Il tempo scorre solo in volo: a terra si pianifica gratis (W per aspettare 30 minuti).

enum State { LANDED, FLYING, CRASHED }

const PANEL_WIDTH := 430.0
const MARGIN := 16.0
const FONT_SIZE := 13
const LINE_H := 16.0
const HOLD_RADIUS := 3.0 ## km, raggio del circuito d'attesa
const SNAP_DIST := 4.0 ## km, un clic vicino a un'isola diventa l'isola
const MAX_OFFERS := 5
const MAX_MESSAGES := 7
const CARGO_NAMES := ["Olio d'oliva", "Medicinali", "Posta", "Ricambi", "Pesce fresco", "Vino",
		"Ceramiche", "Reti da pesca", "Limoni", "Farina", "Giornali", "Capperi"]

@export var world_seed: int = 7
@export var spec: PlaneSpec
@export var starting_money: int = 300
@export var minutes_per_second: float = 1.0 ## minuti di gioco per secondo reale a x1

var time_scales: Array[float] = [1.0, 2.0, 4.0, 8.0, 16.0, 32.0]
var sim: WorldSim
var state: State = State.LANDED
var pos := Vector2.ZERO
var heading := Vector2.RIGHT
var fuel := 0.0
var airframe := 1.0
var money := 0
var landed_at: IslandDef = null
var hold_island: IslandDef = null ## isola su cui si gira in attesa di poter atterrare
var hold_center := Vector2.ZERO
var route: Array[Dictionary] = [] ## { pos: Vector2, island: IslandDef | null }
var cargo: Array[Dictionary] = []
var offers: Dictionary = {} ## codice isola -> Array di ordini
var time_scale_idx := 2
var paused := false
var preview := 0.0 ## minuti di anticipo mostrati sulla mappa (previsione)
var messages: Array[String] = []
var estimate: Array[Dictionary] = []

var _fined: Dictionary = {}
var _order_rng := RandomNumberGenerator.new()
var _next_order_id := 1
var _estimate_timer := 0.0
var _landing_retry := 0.0
var _ppk := 1.0 ## pixel per km
var _origin := Vector2.ZERO
var _font: Font


func _ready() -> void:
	_font = ThemeDB.fallback_font
	if spec == null:
		spec = PlaneSpec.new()
	var win := get_window()
	if win.size.x < 1500 and not Engine.is_embedded_in_editor():
		win.size = Vector2i(1600, 900)
		win.move_to_center()
	new_game()


func new_game() -> void:
	sim = WorldSim.new(world_seed)
	_order_rng.seed = world_seed * 31 + 5
	state = State.LANDED
	landed_at = sim.islands[0]
	pos = landed_at.position
	heading = Vector2.RIGHT
	fuel = spec.fuel_capacity * 0.5
	airframe = 1.0
	money = starting_money
	route.clear()
	cargo.clear()
	offers.clear()
	messages.clear()
	_fined.clear()
	hold_island = null
	preview = 0.0
	paused = false
	_refresh_offers(landed_at)
	_log("Nuova partita (seed %d). Sei a %s." % [world_seed, landed_at.display_name])
	_recompute_estimate()


# --- Risorse -----------------------------------------------------------------

func cargo_mass() -> float:
	var m := 0.0
	for o in cargo:
		m += float(o["mass"])
	return m


func dry_mass() -> float:
	return spec.empty_mass + cargo_mass()


func total_mass() -> float:
	return dry_mass() + fuel * spec.fuel_density


# --- Simulazione del volo ----------------------------------------------------

func _process(delta: float) -> void:
	if state == State.FLYING and not paused:
		var game_dt: float = delta * minutes_per_second * time_scales[time_scale_idx]
		while game_dt > 0.0 and state == State.FLYING:
			var dt := minf(game_dt, 0.5)
			_fly_step(dt)
			game_dt -= dt
		_estimate_timer -= delta
		if _estimate_timer <= 0.0:
			_estimate_timer = 0.5
			_recompute_estimate()
	queue_redraw()


func _fly_step(dt: float) -> void:
	var c := sim.sample(pos, sim.time)
	var has_wp := not route.is_empty()
	var target: Vector2
	if has_wp:
		target = route[0]["pos"]
	else:
		var rel := pos - hold_center
		if rel.length() < 0.1:
			rel = heading.orthogonal()
		target = hold_center + rel.normalized().rotated(0.6) * HOLD_RADIUS

	var s := FlightModel.step(spec, pos, target, c, total_mass(), dt)
	heading = s["heading"]
	var gv: Vector2 = s["ground_velocity"]
	var move := gv * dt / 60.0
	var arrived := false
	if has_wp and move.length() >= pos.distance_to(target):
		pos = target
		arrived = true
	else:
		pos += move

	var burn: float = s["burn"]
	var dmg: float = s["damage"]
	sim.time += dt
	fuel -= burn
	airframe -= dmg
	_shake_cargo(c, dt)
	_apply_fines(c)

	if fuel <= 0.0:
		fuel = 0.0
		_crash("Carburante esaurito: ammaraggio in mare.")
		return
	if airframe <= 0.0:
		airframe = 0.0
		_crash("Cellula distrutta.")
		return

	if arrived:
		var wp: Dictionary = route.pop_front()
		var island: IslandDef = wp["island"]
		if route.is_empty():
			hold_center = pos
			if island != null:
				_try_land(island)
	elif hold_island != null and not has_wp:
		_landing_retry -= dt
		if _landing_retry <= 0.0:
			_landing_retry = 5.0
			_try_land(hold_island)


func _shake_cargo(c: WorldConditions, dt: float) -> void:
	if c.turbulence <= 0.05:
		return
	for o in cargo:
		if o["fragile"]:
			o["condition"] = maxf(0.0, float(o["condition"]) - c.turbulence * c.turbulence * 1.5 * dt / 60.0)


func _apply_fines(c: WorldConditions) -> void:
	for h in c.hazards:
		if not h.no_fly or _fined.has(h) or h.influence(pos, sim.time) <= 0.3:
			continue
		_fined[h] = true
		if h.fine > 0:
			money -= h.fine
			_log("Violato spazio aereo (%s): multa %d." % [h.label, h.fine])
		else:
			_log("Sei dentro: %s!" % h.label)


func _crash(reason: String) -> void:
	state = State.CRASHED
	route.clear()
	estimate.clear()
	_log("%s PARTITA FINITA (N per ricominciare)." % reason)


func _landing_problems(island: IslandDef, c: WorldConditions, mass: float) -> PackedStringArray:
	var p := PackedStringArray()
	if c.visibility < spec.min_landing_visibility:
		p.append("visibilita' %d%%" % roundi(c.visibility * 100.0))
	if c.turbulence > spec.max_runway_turbulence:
		p.append("turbolenza %d%%" % roundi(c.turbulence * 100.0))
	var need := spec.landing_required(mass, c.density_ratio)
	if need > island.runway_length:
		p.append("pista corta (%d/%d m)" % [roundi(need), roundi(island.runway_length)])
	return p


func _takeoff_problems(island: IslandDef, c: WorldConditions, mass: float) -> PackedStringArray:
	var p := PackedStringArray()
	if mass > spec.max_takeoff_mass:
		p.append("sovraccarico (%d/%d kg)" % [roundi(mass), roundi(spec.max_takeoff_mass)])
	if c.visibility < spec.min_takeoff_visibility:
		p.append("visibilita' %d%%" % roundi(c.visibility * 100.0))
	if c.turbulence > spec.max_runway_turbulence:
		p.append("turbolenza %d%%" % roundi(c.turbulence * 100.0))
	var need := spec.takeoff_required(mass, c.density_ratio)
	if need > island.runway_length:
		p.append("pista corta (%d/%d m)" % [roundi(need), roundi(island.runway_length)])
	if fuel < 0.5:
		p.append("serbatoio vuoto")
	return p


func _try_land(island: IslandDef) -> bool:
	var c := sim.sample(island.position, sim.time)
	var problems := _landing_problems(island, c, total_mass())
	if problems.is_empty():
		state = State.LANDED
		landed_at = island
		hold_island = null
		pos = island.position
		route.clear()
		_log("Atterrato a %s (%s)." % [island.display_name, sim.clock_string(sim.time)])
		_deliver_cargo(island)
		_refresh_offers(island)
		_recompute_estimate()
		return true
	if hold_island != island:
		_log("Niente atterraggio a %s: %s. In attesa." % [island.code, ", ".join(problems)])
		hold_island = island
		hold_center = island.position
		_landing_retry = 5.0
	return false


# --- Ordini ------------------------------------------------------------------

func _make_order(from: IslandDef) -> Dictionary:
	var others: Array = sim.islands.filter(func(i): return i != from)
	var to: IslandDef = others[_order_rng.randi_range(0, others.size() - 1)]
	var dist := from.position.distance_to(to.position)
	var mass := snappedf(_order_rng.randf_range(20.0, 220.0), 5.0)
	var fragile := _order_rng.randf() < 0.25
	var urgent := _order_rng.randf() < 0.3
	var reward := 30.0 + dist * 1.2 + mass * 0.35
	if fragile:
		reward *= 1.4
	if urgent:
		reward *= 1.5
	var slack := _order_rng.randf_range(20.0, 60.0) if urgent else _order_rng.randf_range(90.0, 300.0)
	var order := {
		"id": _next_order_id,
		"name": CARGO_NAMES[_order_rng.randi_range(0, CARGO_NAMES.size() - 1)],
		"from": from,
		"to": to,
		"mass": mass,
		"fragile": fragile,
		"urgent": urgent,
		"reward": roundi(reward),
		"deadline": sim.time + dist / spec.cruise_speed * 60.0 * 1.3 + slack,
		"condition": 1.0,
	}
	_next_order_id += 1
	return order


func _refresh_offers(island: IslandDef) -> void:
	var list: Array = offers.get(island.code, [])
	list = list.filter(func(o): return float(o["deadline"]) > sim.time + 20.0)
	while list.size() < MAX_OFFERS:
		list.append(_make_order(island))
	offers[island.code] = list


func _load_offer(i: int) -> void:
	if state != State.LANDED:
		return
	var list: Array = offers.get(landed_at.code, [])
	if i < 0 or i >= list.size():
		return
	var o: Dictionary = list[i]
	list.remove_at(i)
	cargo.append(o)
	_log("Caricato: %s (%d kg) per %s." % [o["name"], roundi(float(o["mass"])), (o["to"] as IslandDef).code])
	_recompute_estimate()


func _unload_here() -> void:
	if state != State.LANDED:
		return
	var list: Array = offers.get(landed_at.code, [])
	var kept: Array[Dictionary] = []
	var n := 0
	for o in cargo:
		if o["from"] == landed_at:
			list.append(o)
			n += 1
		else:
			kept.append(o)
	cargo = kept
	if n > 0:
		_log("Scaricati %d ordini." % n)
	_recompute_estimate()


func _deliver_cargo(island: IslandDef) -> void:
	var kept: Array[Dictionary] = []
	for o in cargo:
		if o["to"] != island:
			kept.append(o)
			continue
		var late := sim.time - float(o["deadline"])
		var late_factor := 1.0 if late <= 0.0 else clampf(1.0 - late / 120.0, 0.25, 1.0)
		var cond := float(o["condition"])
		var pay := roundi(float(o["reward"]) * late_factor * cond)
		money += pay
		var note := ""
		if late > 0.0:
			note += ", ritardo %d'" % roundi(late)
		if cond < 0.999:
			note += ", integro %d%%" % roundi(cond * 100.0)
		_log("Consegnato %s: +%d%s." % [o["name"], pay, note])
	cargo = kept


# --- Azioni a terra ----------------------------------------------------------

func _refuel(liters: float) -> void:
	if state != State.LANDED:
		return
	if landed_at.fuel_price <= 0.0:
		_log("Niente carburante a %s." % landed_at.display_name)
		return
	var amount := minf(liters, spec.fuel_capacity - fuel)
	amount = minf(amount, floorf(maxf(money, 0) / landed_at.fuel_price))
	if amount <= 0.0:
		return
	var cost := roundi(amount * landed_at.fuel_price)
	fuel += amount
	money -= cost
	_log("Rifornimento %.0f L: -%d." % [amount, cost])
	_recompute_estimate()


func _repair() -> void:
	if state != State.LANDED or airframe >= 0.999:
		return
	if not landed_at.has_workshop:
		_log("Nessuna officina a %s." % landed_at.display_name)
		return
	var cost := roundi((1.0 - airframe) * 500.0)
	if cost > money:
		_log("Riparazione: servono %d." % cost)
		return
	money -= cost
	airframe = 1.0
	_log("Riparato: -%d." % cost)


func _wait(minutes: float) -> void:
	if state != State.LANDED:
		return
	sim.time += minutes
	preview = maxf(preview - minutes, 0.0)
	_refresh_offers(landed_at)
	_log("Attesa a terra fino a %s." % sim.clock_string(sim.time))
	_recompute_estimate()


func _take_off() -> void:
	if state != State.LANDED:
		return
	if route.is_empty():
		_log("Traccia prima una rotta (clic sulla mappa).")
		return
	var problems := _takeoff_problems(landed_at, sim.sample(pos, sim.time), total_mass())
	if not problems.is_empty():
		_log("Decollo impossibile: %s." % ", ".join(problems))
		return
	_log("Decollo da %s." % landed_at.code)
	state = State.FLYING
	landed_at = null
	hold_island = null
	preview = 0.0
	_recompute_estimate()


# --- Rotta -------------------------------------------------------------------

func _add_waypoint(world: Vector2) -> void:
	if state == State.CRASHED:
		return
	var ws := sim.world_size()
	if world.x < 0.0 or world.y < 0.0 or world.x > ws.x or world.y > ws.y:
		return
	var island := sim.island_near(world, SNAP_DIST)
	var p := island.position if island != null else world
	route.append({"pos": p, "island": island})
	hold_island = null
	_recompute_estimate()


func _remove_last_waypoint() -> void:
	if route.is_empty():
		return
	route.pop_back()
	if route.is_empty():
		hold_center = pos
	_recompute_estimate()


func _clear_route() -> void:
	route.clear()
	hold_center = pos
	_recompute_estimate()


func _recompute_estimate() -> void:
	estimate.clear()
	if state == State.CRASHED or route.is_empty():
		return
	var wps: Array[Vector2] = []
	for wp in route:
		wps.append(wp["pos"])
	estimate = FlightModel.simulate_route(sim, spec, pos, wps, sim.time, fuel, dry_mass(), true)


func _set_preview(minutes: float) -> void:
	preview = clampf(minutes, 0.0, 12.0 * 60.0)


# --- Input -------------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		var mb := event as InputEventMouseButton
		match mb.button_index:
			MOUSE_BUTTON_LEFT:
				_add_waypoint(_to_world(mb.position))
			MOUSE_BUTTON_RIGHT:
				_remove_last_waypoint()
			MOUSE_BUTTON_WHEEL_UP:
				_set_preview(preview + 15.0)
			MOUSE_BUTTON_WHEEL_DOWN:
				_set_preview(preview - 15.0)
	elif event is InputEventKey and event.pressed and not event.echo:
		var k := (event as InputEventKey).keycode
		match k:
			KEY_SPACE:
				_take_off()
			KEY_1, KEY_2, KEY_3, KEY_4, KEY_5:
				_load_offer(k - KEY_1)
			KEY_U:
				_unload_here()
			KEY_F:
				_refuel(5.0)
			KEY_G:
				_refuel(spec.fuel_capacity)
			KEY_V:
				if state == State.LANDED:
					fuel = maxf(0.0, fuel - 5.0)
					_recompute_estimate()
			KEY_K:
				_repair()
			KEY_W:
				_wait(30.0)
			KEY_C:
				_clear_route()
			KEY_BACKSPACE:
				_remove_last_waypoint()
			KEY_Q:
				_set_preview(preview - 30.0)
			KEY_E:
				_set_preview(preview + 30.0)
			KEY_R:
				_set_preview(0.0)
			KEY_P:
				paused = not paused
			KEY_EQUAL, KEY_PLUS, KEY_KP_ADD:
				time_scale_idx = mini(time_scale_idx + 1, time_scales.size() - 1)
			KEY_MINUS, KEY_KP_SUBTRACT:
				time_scale_idx = maxi(time_scale_idx - 1, 0)
			KEY_N:
				new_game()


# --- Disegno -----------------------------------------------------------------

func _update_layout() -> void:
	var vs := get_viewport_rect().size
	var ws := sim.world_size()
	var avail := Vector2(vs.x - PANEL_WIDTH - MARGIN * 2.0, vs.y - MARGIN * 2.0)
	_ppk = maxf(0.5, minf(avail.x / ws.x, avail.y / ws.y))
	_origin = Vector2(MARGIN, MARGIN)


func _to_screen(p: Vector2) -> Vector2:
	return _origin + p * _ppk


func _to_world(s: Vector2) -> Vector2:
	return (s - _origin) / _ppk


func _draw() -> void:
	if sim == null:
		return
	_update_layout()
	var map_rect := Rect2(_origin, sim.world_size() * _ppk)
	var view_t := sim.time + preview
	var fc := preview > 0.0

	draw_rect(map_rect, Color(0.10, 0.30, 0.42))
	_draw_hazards(view_t, fc, map_rect)
	_draw_grid(map_rect)
	_draw_wind(view_t, fc)
	_draw_islands(view_t, fc)
	_draw_route()
	_draw_plane()
	draw_rect(map_rect, Color(1, 1, 1, 0.4), false, 1.0)
	if fc:
		var txt := "PREVISIONE  %s  (+%s)" % [sim.clock_string(view_t), _fmt_duration(preview)]
		draw_string(_font, _origin + Vector2(10, 22), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 18, Color(1, 0.9, 0.4))
	_draw_panel(Vector2(map_rect.end.x + 24.0, MARGIN + 12.0))


func _hazard_color(kind: HazardDef.Kind) -> Color:
	match kind:
		HazardDef.Kind.STORM:
			return Color(0.45, 0.2, 0.65, 0.45)
		HazardDef.Kind.FOG:
			return Color(0.85, 0.87, 0.9, 0.5)
		HazardDef.Kind.MILITARY:
			return Color(0.95, 0.2, 0.2, 0.28)
		HazardDef.Kind.ASH:
			return Color(0.2, 0.18, 0.16, 0.6)
		HazardDef.Kind.SCIROCCO:
			return Color(0.95, 0.6, 0.2, 0.15)
	return Color(1, 1, 1, 0.3)


func _draw_hazards(view_t: float, fc: bool, map_rect: Rect2) -> void:
	var lead_h := preview / 60.0 if fc else 0.0
	for h in sim.hazards:
		if fc and not h.is_known_at(sim.time):
			continue
		var i := h.intensity_at(view_t)
		if i <= 0.0:
			continue
		var col := _hazard_color(h.kind)
		if h.kind == HazardDef.Kind.SCIROCCO:
			draw_rect(map_rect, Color(col, col.a * i))
			draw_string(_font, Vector2(map_rect.end.x - 90, map_rect.position.y + 20), "SCIROCCO",
					HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color(1, 0.75, 0.4, i))
			continue
		var c := _to_screen(h.center_at(view_t) + h.forecast_bias * sim.forecast_error_kmh * lead_h)
		var r := h.radius * _ppk
		draw_circle(c, r, Color(col, col.a * i))
		draw_arc(c, r, 0.0, TAU, 48, Color(col, 0.9 * i), 1.5, true)
		if fc and h.forecast_bias != Vector2.ZERO:
			draw_arc(c, r + sim.forecast_error_kmh * lead_h * _ppk, 0.0, TAU, 48, Color(col, 0.35), 1.0, true)
		draw_string(_font, c + Vector2(-32, 4), h.label, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(1, 1, 1, 0.85 * i))


func _draw_grid(map_rect: Rect2) -> void:
	var col := Color(1, 1, 1, 0.07)
	var step := sim.cell_size * _ppk
	for x in sim.grid_size.x + 1:
		var px := map_rect.position.x + x * step
		draw_line(Vector2(px, map_rect.position.y), Vector2(px, map_rect.end.y), col)
	for y in sim.grid_size.y + 1:
		var py := map_rect.position.y + y * step
		draw_line(Vector2(map_rect.position.x, py), Vector2(map_rect.end.x, py), col)


func _draw_wind(view_t: float, fc: bool) -> void:
	var arrow_k := sim.cell_size * _ppk * 0.4 / 50.0 # 50 km/h = 40% della cella
	for x in sim.grid_size.x:
		for y in sim.grid_size.y:
			var cc := sim.cell_center(Vector2i(x, y))
			var w := sim.sample(cc, view_t, fc).wind
			var v := w * arrow_k
			var s := _to_screen(cc)
			var col := Color(1, 0.7, 0.35, 0.6) if w.length() > 45.0 else Color(1, 1, 1, 0.3)
			_draw_arrow(s - v * 0.5, s + v * 0.5, col)


func _draw_arrow(a: Vector2, b: Vector2, col: Color) -> void:
	draw_line(a, b, col, 1.5, true)
	var d := b - a
	if d.length() < 3.0:
		return
	var n := d.normalized() * 5.0
	draw_line(b, b - n.rotated(0.5), col, 1.5, true)
	draw_line(b, b - n.rotated(-0.5), col, 1.5, true)


func _draw_islands(view_t: float, fc: bool) -> void:
	var targets := {}
	for o in cargo:
		targets[o["to"]] = true
	for isl in sim.islands:
		var s := _to_screen(isl.position)
		var r := maxf(isl.radius * _ppk, 5.0)
		draw_circle(s, r, Color(0.86, 0.78, 0.55))
		if isl.is_volcano:
			draw_colored_polygon(PackedVector2Array([s + Vector2(0, -r * 0.8), s + Vector2(r * 0.6, r * 0.4),
					s + Vector2(-r * 0.6, r * 0.4)]), Color(0.6, 0.25, 0.15))
		# Anello verde/rosso: si potrebbe atterrare qui (all'ora mostrata, con la massa attuale)?
		var c := sim.sample(isl.position, view_t, fc)
		var ok := _landing_problems(isl, c, total_mass()).is_empty()
		draw_arc(s, r + 3.0, 0.0, TAU, 32, Color(0.3, 0.9, 0.4, 0.8) if ok else Color(1, 0.3, 0.3, 0.9), 2.0, true)
		if targets.has(isl):
			draw_arc(s, r + 8.0, 0.0, TAU, 32, Color(1, 0.85, 0.2), 2.0, true)
		draw_string(_font, s + Vector2(r + 6, -3), "%s %s" % [isl.code, isl.display_name],
				HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color.WHITE)
		var info := "%dm" % roundi(isl.runway_length)
		info += ("  carb %.2f" % isl.fuel_price) if isl.fuel_price > 0.0 else "  no carb"
		if isl.has_workshop:
			info += "  officina"
		draw_string(_font, s + Vector2(r + 6, 11), info, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.8, 0.88, 1, 0.85))


func _draw_route() -> void:
	var prev := pos
	for i in route.size():
		var p: Vector2 = route[i]["pos"]
		var bad := false
		var label := ""
		if i < estimate.size():
			var leg := estimate[i]
			bad = leg["blocked"] or leg["out_of_fuel"] or leg["no_fly"]
			label = "%s  %.1fL" % [sim.clock_string(leg["eta"]), leg["fuel_end"]]
		else:
			bad = true
			label = "irraggiungibile"
		var col := Color(1, 0.35, 0.3) if bad else Color(1, 0.9, 0.35)
		draw_dashed_line(_to_screen(prev), _to_screen(p), col, 2.0, 8.0)
		draw_circle(_to_screen(p), 4.0, col)
		draw_string(_font, _to_screen(p) + Vector2(7, -7), "%d. %s" % [i + 1, label],
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11, col)
		prev = p


func _draw_plane() -> void:
	var s := _to_screen(pos)
	var f := heading.normalized() * 10.0
	var side := f.orthogonal() * 0.55
	var col := Color.RED if state == State.CRASHED else Color.WHITE
	draw_colored_polygon(PackedVector2Array([s + f, s - f * 0.6 + side, s - f * 0.6 - side]), col)
	if state == State.FLYING and route.is_empty():
		draw_arc(_to_screen(hold_center), HOLD_RADIUS * _ppk, 0.0, TAU, 32, Color(1, 1, 1, 0.25), 1.0, true)


func _draw_panel(at: Vector2) -> void:
	var vs := get_viewport_rect().size
	draw_rect(Rect2(at - Vector2(12, 26), Vector2(PANEL_WIDTH - 12, vs.y - MARGIN)), Color(0, 0, 0, 0.35))
	var y := at.y
	for line in _panel_lines():
		var text: String = line[0]
		var col: Color = line[1]
		if text != "":
			draw_string(_font, Vector2(at.x, y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE, col)
		y += LINE_H


func _panel_lines() -> Array:
	var H := Color(1, 0.85, 0.45)
	var N := Color(0.92, 0.92, 0.92)
	var D := Color(0.62, 0.68, 0.74)
	var W := Color(1, 0.45, 0.4)
	var G := Color(0.5, 0.95, 0.55)
	var L: Array = []

	var head := "%s   x%d" % [sim.clock_string(sim.time), int(time_scales[time_scale_idx])]
	if paused:
		head += "   PAUSA"
	L.append([head, H])
	L.append(["Denaro: %d" % money, G if money >= 0 else W])
	match state:
		State.LANDED:
			L.append(["A terra: %s (%s)" % [landed_at.display_name, landed_at.code], N])
		State.FLYING:
			if hold_island != null:
				L.append(["In attesa sopra %s" % hold_island.code, W])
			elif route.is_empty():
				L.append(["In volo - circuito d'attesa", W])
			else:
				L.append(["In volo", N])
		State.CRASHED:
			L.append(["PARTITA FINITA - N per ricominciare", W])

	var mass := total_mass()
	L.append(["Carburante %.1f / %.0f L (%.0f kg)" % [fuel, spec.fuel_capacity, fuel * spec.fuel_density],
			W if fuel < spec.fuel_capacity * 0.15 else N])
	L.append(["Massa %.0f / %.0f kg  (carico %.0f kg)" % [mass, spec.max_takeoff_mass, cargo_mass()],
			W if mass > spec.max_takeoff_mass else N])
	L.append(["Cellula %d%%" % roundi(airframe * 100.0), W if airframe < 0.5 else N])

	var c := sim.sample(pos, sim.time)
	L.append(["", N])
	L.append(["CONDIZIONI QUI", H])
	L.append(["Vento %d km/h da %s   %d°C   densita' %.2f" % [roundi(c.wind.length()), _compass_from(c.wind),
			roundi(c.temperature_c), c.density_ratio], N])
	L.append(["Visibilita' %d%%   Turbolenza %d%%" % [roundi(c.visibility * 100.0), roundi(c.turbulence * 100.0)], N])
	if not c.hazards.is_empty():
		var names := PackedStringArray()
		for h in c.hazards:
			if not names.has(h.label):
				names.append(h.label)
		L.append(["Ostacoli: " + ", ".join(names), W])

	if state == State.LANDED:
		L.append(["", N])
		L.append(["ISOLA", H])
		var need := spec.takeoff_required(mass, c.density_ratio)
		L.append(["Pista %d m, decollo ora richiede %d m" % [roundi(landed_at.runway_length), roundi(need)],
				W if need > landed_at.runway_length else N])
		var serv := ("Carburante %.2f/L" % landed_at.fuel_price) if landed_at.fuel_price > 0.0 else "Niente carburante"
		if landed_at.has_workshop:
			serv += "   Officina (ripara %d)" % roundi((1.0 - airframe) * 500.0)
		L.append([serv, N])
		var tp := _takeoff_problems(landed_at, c, mass)
		if tp.is_empty():
			L.append(["Pronto al decollo (SPAZIO)", G])
		else:
			L.append(["Decollo bloccato: " + ", ".join(tp), W])

	L.append(["", N])
	L.append(["CARICO", H])
	if cargo.is_empty():
		L.append(["- vuoto -", D])
	for o in cargo:
		L.append([_order_line(o, true), W if float(o["deadline"]) < sim.time else N])

	if state == State.LANDED:
		L.append(["", N])
		L.append(["ORDINI (1-5 carica, U scarica quelli di qui)", H])
		var list: Array = offers.get(landed_at.code, [])
		for i in list.size():
			L.append(["[%d] %s" % [i + 1, _order_line(list[i], false)], N])

	L.append(["", N])
	L.append(["ROTTA - stima dal bollettino delle %s" % sim.clock_string(sim.time).substr(3), H])
	if route.is_empty():
		L.append(["Clic sulla mappa (o su un'isola) per i waypoint", D])
	for i in route.size():
		var isl: IslandDef = route[i]["island"]
		var nm := isl.code if isl != null else "punto"
		if i >= estimate.size():
			L.append(["%d. %s  non raggiungibile" % [i + 1, nm], W])
			continue
		var leg := estimate[i]
		L.append(["%d. %s  arrivo %s (%s)  carb %.1f L" % [i + 1, nm, sim.clock_string(leg["eta"]),
				_fmt_duration(float(leg["eta"]) - float(leg["start_time"])), leg["fuel_end"]], N])
		var warns := PackedStringArray()
		if leg["blocked"]:
			warns.append("vento troppo forte / troppo lunga")
		if leg["out_of_fuel"]:
			warns.append("CARBURANTE ESAURITO")
		if leg["no_fly"]:
			warns.append("attraversa zona interdetta")
		if float(leg["max_turb"]) > 0.35:
			warns.append("turbolenza fino a %d%%" % roundi(float(leg["max_turb"]) * 100.0))
		if float(leg["damage"]) > 0.01:
			warns.append("danni ~%d%%" % roundi(float(leg["damage"]) * 100.0))
		if not warns.is_empty():
			L.append(["    ! " + ", ".join(warns), W])
	if not route.is_empty() and estimate.size() == route.size():
		var last := estimate[estimate.size() - 1]
		var final_isl: IslandDef = route[route.size() - 1]["island"]
		if final_isl == null:
			L.append(["Fine rotta in mare aperto: circuito d'attesa", D])
		else:
			var ca := sim.sample(final_isl.position, last["eta"], true)
			var lp := _landing_problems(final_isl, ca, last["mass_end"])
			if lp.is_empty():
				L.append(["Atterraggio a %s previsto OK" % final_isl.code, G])
			else:
				L.append(["Atterraggio a %s a rischio: %s" % [final_isl.code, ", ".join(lp)], W])
		if float(last["fuel_end"]) < spec.fuel_capacity * 0.15:
			L.append(["Riserva carburante sotto il 15%", W])

	L.append(["", N])
	L.append(["REGISTRO", H])
	for m in messages:
		L.append([m, D])

	L.append(["", N])
	L.append(["Clic waypoint   Tasto dx/Backspace annulla   C cancella   SPAZIO decolla", D])
	L.append(["Q/E o rotella: previsione   R: adesso   +/-: velocita'   P: pausa", D])
	L.append(["F +5L   G pieno   V scarica 5L   K ripara   W attendi 30'   N nuova", D])
	return L


func _order_line(o: Dictionary, loaded: bool) -> String:
	var to: IslandDef = o["to"]
	var s := "%s %dkg -> %s  %d  entro %s" % [o["name"], roundi(float(o["mass"])), to.code, o["reward"],
			sim.clock_string(o["deadline"])]
	if o["urgent"]:
		s += "  URG"
	if o["fragile"]:
		s += "  FRAG"
		if loaded:
			s += " %d%%" % roundi(float(o["condition"]) * 100.0)
	return s


func _compass_from(wind: Vector2) -> String:
	if wind.length() < 1.0:
		return "-"
	var v := -wind
	var bearing := fposmod(rad_to_deg(atan2(v.x, -v.y)), 360.0)
	var names := ["N", "NE", "E", "SE", "S", "SO", "O", "NO"]
	return names[roundi(bearing / 45.0) % 8]


func _fmt_duration(minutes: float) -> String:
	var m := roundi(minutes)
	return "%dh%02d" % [m / 60, m % 60]


func _log(msg: String) -> void:
	messages.append(msg)
	while messages.size() > MAX_MESSAGES:
		messages.pop_front()
