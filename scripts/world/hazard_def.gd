class_name HazardDef
extends Resource
## Ostacolo dinamico: un'area circolare che si sposta nel tempo e altera le condizioni di volo.
## Tutto e' funzione del tempo di gioco: le previsioni sono "lo stato futuro + un errore"
## che cresce con l'anticipo, quindi pianificare ha senso ma non e' mai certo.

enum Kind { STORM, FOG, MILITARY, ASH, SCIROCCO }

@export var kind: Kind = Kind.STORM
@export var label: String = ""

@export_group("Moto")
@export var center: Vector2 = Vector2.ZERO ## km, posizione a start_time
@export var velocity: Vector2 = Vector2.ZERO ## km/h
@export var radius: float = 10.0 ## km

@export_group("Tempo (minuti di gioco)")
@export var start_time: float = 0.0
@export var end_time: float = 600.0
@export var fade_time: float = 60.0 ## minuti per crescere / dissolversi
@export var announce_lead: float = 180.0 ## quanto prima dell'inizio compare nelle previsioni

@export_group("Effetti a piena intensita'")
@export var wind: Vector2 = Vector2.ZERO ## km/h (lo scirocco sostituisce il vento dominante, gli altri si sommano)
@export_range(0.0, 1.0) var turbulence: float = 0.0
@export_range(0.0, 1.0) var visibility: float = 1.0
@export var temp_delta: float = 0.0 ## gradi C
@export var damage_per_hour: float = 0.0 ## frazione di cellula persa per ora
@export var no_fly: bool = false
@export var fine: int = 0 ## multa se ci si entra

## Direzione (e ampiezza 0..1) dell'errore di previsione sulla posizione.
var forecast_bias: Vector2 = Vector2.ZERO


func intensity_at(t: float) -> float:
	if t <= start_time or t >= end_time:
		return 0.0
	var f := maxf(fade_time, 0.001)
	return minf(clampf((t - start_time) / f, 0.0, 1.0), clampf((end_time - t) / f, 0.0, 1.0))


func center_at(t: float) -> Vector2:
	return center + velocity * ((t - start_time) / 60.0)


## Il bollettino meteo emesso all'istante `now` contiene gia' questo ostacolo?
func is_known_at(now: float) -> bool:
	return now >= start_time - announce_lead


## 0..1: quanto l'ostacolo agisce nel punto `pos` al tempo `t`.
func influence(pos: Vector2, t: float, offset: Vector2 = Vector2.ZERO) -> float:
	var i := intensity_at(t)
	if i <= 0.0:
		return 0.0
	var d := pos.distance_to(center_at(t) + offset)
	if d >= radius:
		return 0.0
	return i * (1.0 - smoothstep(radius * 0.65, radius, d))
