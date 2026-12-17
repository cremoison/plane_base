extends Node3D

## Velocità di rotazione in gradi al secondo (negativa = verso opposto)
@export var rotation_speed_deg: float = 10.0
## Asse locale attorno a cui ruotare (Y = giro orizzontale)
@export var axis: Vector3 = Vector3.UP

func _process(delta: float) -> void:
	rotate_object_local(axis.normalized(), deg_to_rad(rotation_speed_deg) * delta)
