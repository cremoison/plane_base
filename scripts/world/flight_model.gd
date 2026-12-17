class_name FlightModel
extends RefCounted
## Modello di volo "da pianificazione": punto materiale a velocita' all'aria costante,
## correzione della deriva per il vento, consumo dipendente da massa e turbolenza.
## Lo stesso codice fa volare l'aereo del prototipo e stima le rotte: la stima differisce
## dal volo reale solo perche' usa le previsioni invece delle condizioni vere.

const MAX_ROUTE_MINUTES := 720.0
const STEP_MIN := 1.0


## Prua (unitaria) che mantiene la traccia `track_dir` al suolo nonostante il vento.
static func wind_correction(track_dir: Vector2, wind: Vector2, airspeed: float) -> Vector2:
	var cross_wind := wind - track_dir * track_dir.dot(wind)
	var cw := cross_wind.length()
	if cw >= airspeed:
		return (-cross_wind).normalized()
	var along := sqrt(airspeed * airspeed - cw * cw)
	return (track_dir * along - cross_wind).normalized()


static func step(spec: PlaneSpec, pos: Vector2, target: Vector2, c: WorldConditions, mass: float, dt_min: float) -> Dictionary:
	var to_target := target - pos
	var dir := to_target.normalized() if to_target.length() > 0.0001 else Vector2.RIGHT
	var airspeed := spec.airspeed(mass)
	var heading := wind_correction(dir, c.wind, airspeed)
	return {
		"heading": heading,
		"ground_velocity": heading * airspeed + c.wind,
		"burn": spec.burn_rate(mass, c.turbulence) * dt_min / 60.0,
		"damage": c.damage_rate * dt_min / 60.0,
	}


## Simula la rotta tratta per tratta. Ogni tratta: start_time, eta, fuel_end, mass_end,
## max_turb, damage, no_fly, blocked, out_of_fuel. Si ferma alla prima tratta fallita.
static func simulate_route(sim: WorldSim, spec: PlaneSpec, start: Vector2, waypoints: Array[Vector2],
		t0: float, fuel: float, dry_mass: float, forecast: bool) -> Array[Dictionary]:
	var legs: Array[Dictionary] = []
	var pos := start
	var t := t0
	var f := fuel
	for wp in waypoints:
		var leg_start := t
		var max_turb := 0.0
		var damage := 0.0
		var no_fly := false
		var blocked := false
		var out_of_fuel := false
		var stalled := 0
		while pos.distance_to(wp) > 0.01:
			if t - t0 > MAX_ROUTE_MINUTES:
				blocked = true
				break
			var c := sim.sample(pos, t, forecast)
			max_turb = maxf(max_turb, c.turbulence)
			no_fly = no_fly or c.no_fly
			var mass := dry_mass + f * spec.fuel_density
			var s := step(spec, pos, wp, c, mass, STEP_MIN)
			var gv: Vector2 = s["ground_velocity"]
			var dist := pos.distance_to(wp)
			if gv.dot((wp - pos) / dist) < 5.0:
				stalled += 1
				if stalled > 30:
					blocked = true
					break
			var move := gv * STEP_MIN / 60.0
			var frac := 1.0
			if move.length() >= dist:
				frac = dist / move.length()
				pos = wp
			else:
				pos += move
			var burn: float = s["burn"]
			var dmg: float = s["damage"]
			t += STEP_MIN * frac
			f -= burn * frac
			damage += dmg * frac
			if f <= 0.0:
				f = 0.0
				out_of_fuel = true
				break
		legs.append({
			"start_time": leg_start,
			"eta": t,
			"fuel_end": f,
			"mass_end": dry_mass + f * spec.fuel_density,
			"max_turb": max_turb,
			"damage": damage,
			"no_fly": no_fly,
			"blocked": blocked,
			"out_of_fuel": out_of_fuel,
		})
		if blocked or out_of_fuel:
			break
	return legs
