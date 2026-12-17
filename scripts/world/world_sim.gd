class_name WorldSim
extends RefCounted
## Simulazione del mondo a celle: isole statiche + ostacoli dinamici funzione del tempo.
## Non dipende dalla grafica: la usa il prototipo 2D e potra' alimentare il gioco 3D
## (wind -> AircraftPhysics.environment_wind, density_ratio -> air_density).

const START_HOUR := 6.0
const HORIZON_MIN := 3.0 * 1440.0 ## ostacoli generati per 3 giorni

var grid_size := Vector2i(12, 8)
var cell_size := 15.0 ## km
var time := 0.0 ## minuti di gioco dall'inizio (t = 0 -> giorno 1, 06:00)
var islands: Array[IslandDef] = []
var hazards: Array[HazardDef] = []
## Errore di posizione delle previsioni: km per ora di anticipo.
var forecast_error_kmh := 5.0
## Errore sulla direzione del vento previsto: radianti per ora di anticipo.
var forecast_wind_error := 0.08

var _rng := RandomNumberGenerator.new()
var _phase := Vector3.ZERO
var _wind_bias := 1.0


func _init(seed_value: int = 1) -> void:
	_rng.seed = seed_value
	_phase = Vector3(_rng.randf() * TAU, _rng.randf() * TAU, _rng.randf() * TAU)
	_wind_bias = _rng.randf_range(-1.0, 1.0)
	_build_islands()
	_generate_hazards()


# --- Griglia e tempo ---------------------------------------------------------

func world_size() -> Vector2:
	return Vector2(grid_size) * cell_size


func cell_of(pos: Vector2) -> Vector2i:
	return Vector2i((pos / cell_size).floor())


func cell_center(cell: Vector2i) -> Vector2:
	return (Vector2(cell) + Vector2(0.5, 0.5)) * cell_size


func hour_of_day(t: float) -> float:
	return fposmod(START_HOUR + t / 60.0, 24.0)


func clock_string(t: float) -> String:
	var total := START_HOUR * 60.0 + t
	var day := int(floor(total / 1440.0)) + 1
	var m := int(fposmod(total, 1440.0))
	return "G%d %02d:%02d" % [day, m / 60, m % 60]


func island_near(pos: Vector2, margin: float) -> IslandDef:
	var best: IslandDef = null
	var best_d := INF
	for isl in islands:
		var d := pos.distance_to(isl.position)
		if d <= isl.radius + margin and d < best_d:
			best = isl
			best_d = d
	return best


# --- Condizioni --------------------------------------------------------------

## Maestrale dominante (da NO) che ruota e cambia intensita' lentamente.
func prevailing_wind(t: float) -> Vector2:
	var h := t / 60.0
	var ang := deg_to_rad(45.0) + 0.5 * sin(h * 0.35 + _phase.x) + 0.25 * sin(h * 0.9 + _phase.y)
	var spd := 18.0 + 12.0 * sin(h * 0.25 + _phase.z) + 5.0 * sin(h * 1.3)
	return Vector2.from_angle(ang) * maxf(spd, 2.0)


func base_temperature(t: float) -> float:
	return 22.0 + 7.0 * cos((hour_of_day(t) - 15.0) / 24.0 * TAU)


## Condizioni nel punto `pos` al tempo `t`. Con `forecast` = true restituisce cio' che
## dice il bollettino emesso adesso (`time`): solo ostacoli gia' annunciati, con errore.
func sample(pos: Vector2, t: float, forecast: bool = false) -> WorldConditions:
	var c := WorldConditions.new()
	var lead_h := maxf(t - time, 0.0) / 60.0 if forecast else 0.0
	var base_wind := prevailing_wind(t).rotated(_wind_bias * forecast_wind_error * lead_h)
	var extra_wind := Vector2.ZERO
	var temp := base_temperature(t)
	for h in hazards:
		if forecast and not h.is_known_at(time):
			continue
		var k := h.influence(pos, t, h.forecast_bias * forecast_error_kmh * lead_h)
		if k <= 0.0:
			continue
		if h.kind == HazardDef.Kind.SCIROCCO:
			base_wind = base_wind.lerp(h.wind, k)
		else:
			extra_wind += h.wind * k
		c.turbulence = maxf(c.turbulence, h.turbulence * k)
		c.visibility = minf(c.visibility, lerpf(1.0, h.visibility, k))
		c.damage_rate += h.damage_per_hour * k
		temp += h.temp_delta * k
		if h.no_fly and k > 0.3:
			c.no_fly = true
		c.hazards.append(h)
	c.wind = base_wind + extra_wind
	c.temperature_c = temp
	c.density_ratio = clampf(1.0 - (temp - 15.0) * 0.006, 0.75, 1.1)
	return c


# --- Contenuto ---------------------------------------------------------------

func _build_islands() -> void:
	_add_island("Porto Ventoso", "PVT", Vector2(30, 30), 4.0, 1200, 1.8, true)
	_add_island("Isola Bianca", "BNC", Vector2(78, 16), 2.5, 600, 2.4, false, true)
	_add_island("Scoglio Nero", "SCN", Vector2(158, 22), 1.5, 350, 0.0)
	_add_island("Calacorta", "CLC", Vector2(108, 62), 3.0, 800, 2.1, true)
	_add_island("Lampara", "LMP", Vector2(14, 70), 1.5, 320, 0.0, false, true)
	_add_island("Santa Brezza", "SBZ", Vector2(48, 100), 2.5, 550, 2.6, false, true)
	_add_island("Monte Fumo", "MFM", Vector2(92, 104), 3.0, 450, 0.0, false, false, true)
	_add_island("Faro Grande", "FRG", Vector2(162, 96), 3.5, 1000, 1.9, true)


func _add_island(n: String, code: String, p: Vector2, r: float, runway: float, fuel_price: float,
		workshop := false, fog := false, volcano := false) -> void:
	var i := IslandDef.new()
	i.display_name = n
	i.code = code
	i.position = p
	i.radius = r
	i.runway_length = runway
	i.fuel_price = fuel_price
	i.has_workshop = workshop
	i.fog_prone = fog
	i.is_volcano = volcano
	islands.append(i)


func _new_hazard(kind: HazardDef.Kind, label: String, c: Vector2, r: float, start: float, duration: float) -> HazardDef:
	var h := HazardDef.new()
	h.kind = kind
	h.label = label
	h.center = c
	h.radius = r
	h.start_time = start
	h.end_time = start + duration
	h.forecast_bias = Vector2.from_angle(_rng.randf() * TAU) * _rng.randf_range(0.3, 1.0)
	hazards.append(h)
	return h


func _generate_hazards() -> void:
	var ws := world_size()

	# Temporali: nascono sopravento e attraversano la mappa spinti dal vento dominante.
	var t := _rng.randf_range(30.0, 180.0)
	while t < HORIZON_MIN:
		var dir := prevailing_wind(t).normalized()
		var speed := _rng.randf_range(15.0, 35.0)
		var duration := _rng.randf_range(240.0, 480.0)
		var mid := Vector2(_rng.randf_range(0.15, 0.85) * ws.x, _rng.randf_range(0.15, 0.85) * ws.y)
		var h := _new_hazard(HazardDef.Kind.STORM, "Temporale", mid - dir * speed * duration / 120.0,
				_rng.randf_range(10.0, 20.0), t, duration)
		h.velocity = dir * speed
		h.announce_lead = _rng.randf_range(60.0, 240.0)
		h.wind = dir.rotated(_rng.randf_range(-1.2, 1.2)) * _rng.randf_range(20.0, 45.0)
		h.turbulence = _rng.randf_range(0.6, 1.0)
		h.visibility = 0.3
		h.damage_per_hour = 0.6
		t += _rng.randf_range(120.0, 360.0)

	# Nebbia mattutina sulle isole predisposte.
	for isl in islands:
		if not isl.fog_prone:
			continue
		for d in 3:
			if _rng.randf() > 0.65:
				continue
			var start := d * 1440.0 + _rng.randf_range(-120.0, -30.0)
			var end := d * 1440.0 + _rng.randf_range(120.0, 270.0)
			var h := _new_hazard(HazardDef.Kind.FOG, "Nebbia", isl.position, _rng.randf_range(7.0, 11.0), start, end - start)
			h.fade_time = 40.0
			h.announce_lead = 720.0
			h.visibility = 0.12
			h.forecast_bias *= 0.3

	# Esercitazioni militari: annunciate con un giorno di anticipo (NOTAM), confini netti.
	var zones: Array[Vector2] = [Vector2(128, 40), Vector2(62, 62)]
	for z in zones:
		for d in 3:
			for _w in _rng.randi_range(1, 2):
				var start := d * 1440.0 + _rng.randf_range(60.0, 660.0)
				var h := _new_hazard(HazardDef.Kind.MILITARY, "Zona militare", z, _rng.randf_range(11.0, 15.0),
						start, _rng.randf_range(120.0, 300.0))
				h.fade_time = 3.0
				h.announce_lead = 1440.0
				h.no_fly = true
				h.fine = 250
				h.forecast_bias = Vector2.ZERO

	# Cenere vulcanica: eruzioni quasi improvvise, la nube deriva col vento.
	for isl in islands:
		if not isl.is_volcano:
			continue
		var te := _rng.randf_range(240.0, 900.0)
		while te < HORIZON_MIN:
			var dur := _rng.randf_range(300.0, 540.0)
			var h := _new_hazard(HazardDef.Kind.ASH, "Cenere vulcanica", isl.position, _rng.randf_range(10.0, 16.0), te, dur)
			h.velocity = prevailing_wind(te) * 0.7
			h.fade_time = 30.0
			h.announce_lead = 20.0
			h.no_fly = true
			h.visibility = 0.5
			h.turbulence = 0.2
			h.damage_per_hour = 1.5
			te += dur + _rng.randf_range(600.0, 1400.0)

	# Scirocco: giornate calde da SE su tutto l'arcipelago (aria meno densa, foschia).
	for d in [1, 2]:
		if d == 2 and _rng.randf() < 0.5:
			continue
		var start: float = d * 1440.0 + _rng.randf_range(-360.0, 240.0)
		var h := _new_hazard(HazardDef.Kind.SCIROCCO, "Scirocco", ws * 0.5, 1000.0, start, _rng.randf_range(480.0, 780.0))
		h.fade_time = 120.0
		h.announce_lead = 720.0
		h.wind = Vector2(-1, -1).normalized() * _rng.randf_range(35.0, 55.0)
		h.temp_delta = 9.0
		h.visibility = 0.6
		h.turbulence = 0.15
		h.forecast_bias = Vector2.ZERO
