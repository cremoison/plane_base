class_name PlaneSpec
extends Resource
## Prestazioni "da pianificazione" dell'aereo. Valori compressi rispetto a un Cessna reale
## per rendere carburante e peso dei vincoli interessanti su un arcipelago piccolo.

@export var empty_mass: float = 840.0 ## kg, pilota incluso
@export var max_takeoff_mass: float = 1150.0 ## kg
@export var fuel_capacity: float = 45.0 ## L
@export var fuel_density: float = 0.72 ## kg/L
@export var cruise_speed: float = 200.0 ## km/h all'aria
@export var fuel_burn: float = 36.0 ## L/h in crociera a pieno carico
@export var takeoff_distance: float = 480.0 ## m a MTOW, aria standard
@export var landing_distance: float = 360.0 ## m a MTOW, aria standard
@export_range(0.0, 1.0) var min_landing_visibility: float = 0.4
@export_range(0.0, 1.0) var min_takeoff_visibility: float = 0.25
@export_range(0.0, 1.0) var max_runway_turbulence: float = 0.6


func airspeed(mass: float) -> float:
	return cruise_speed * (1.04 - 0.08 * mass / max_takeoff_mass)


func burn_rate(mass: float, turbulence: float) -> float:
	return fuel_burn * (0.75 + 0.25 * mass / max_takeoff_mass) * (1.0 + 0.4 * turbulence)


func takeoff_required(mass: float, density_ratio: float) -> float:
	return takeoff_distance * pow(mass / max_takeoff_mass, 2.0) / density_ratio


func landing_required(mass: float, density_ratio: float) -> float:
	return landing_distance * (mass / max_takeoff_mass) / density_ratio
