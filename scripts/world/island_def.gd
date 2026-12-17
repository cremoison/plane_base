class_name IslandDef
extends Resource
## Isola statica dell'arcipelago con la sua pista e i suoi servizi.

@export var display_name: String = "Isola"
@export var code: String = "ISL"
@export var position: Vector2 = Vector2.ZERO ## km nel mondo
@export var radius: float = 3.0 ## km, solo visivo
@export var runway_length: float = 800.0 ## m
@export var fuel_price: float = 2.0 ## per litro; <= 0 = niente carburante
@export var has_workshop: bool = false
@export var fog_prone: bool = false
@export var is_volcano: bool = false
