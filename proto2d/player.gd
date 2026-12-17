extends Node2D
## Movimento 2D di una navicella in stile "Asteroids":
## sinistra/destra ruotano, su spinge in avanti, giù frena/retromarcia.
## La nave mantiene l'inerzia ed è rallentata da un leggero attrito.

@export_group("Rotazione")
@export var turn_speed := 4.0          ## rad/s alla massima velocità angolare
@export var turn_accel := 20.0         ## quanto in fretta raggiunge turn_speed

@export_group("Spinta")
@export var thrust := 600.0            ## px/s² in avanti
@export var reverse_thrust := 300.0    ## px/s² all'indietro (tasto giù)
@export var max_speed := 700.0         ## px/s
@export var drag := 0.6                ## smorzamento per secondo (0 = spazio vuoto)


var velocity := Vector2.ZERO
var angular_velocity := 0.0


func _ready() -> void:
	add_to_group("player")


func _physics_process(delta: float) -> void:
	# --- rotazione ---
	var turn := Input.get_axis("ui_left", "ui_right")
	angular_velocity = move_toward(angular_velocity, turn * turn_speed, turn_accel * delta)
	rotation += angular_velocity * delta
	


	# --- spinta --- (la sprite punta verso l'alto, quindi "avanti" è UP)
	var forward := Vector2.UP.rotated(rotation)
	if Input.is_action_pressed("ui_up"):
		velocity += forward * thrust * delta
	if Input.is_action_pressed("ui_down"):
		velocity -= forward * reverse_thrust * delta

	# --- attrito e limite di velocità ---
	velocity *= 1.0 / (1.0 + drag * delta)
	velocity = velocity.limit_length(max_speed)

	position += velocity * delta
