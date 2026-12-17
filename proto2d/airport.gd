extends Sprite2D
## Aeroporto del prototipo 2D.
## Quando il giocatore è vicino mostra un ordine disponibile (per ora solo il primo)
## e lo accetta con Invio. Se l'ordine attivo è destinato a questo aeroporto,
## compare un cerchio giallo sulla mappa e Invio consegna il carico.

@export var airport: AirportConfig
@export var player: Node2D
@export var interaction_radius := 150.0
@export var destination_ring_radius := 90.0

var _label: Label


func _ready() -> void:
	if airport == null:
		push_error("airport.gd: manca la risorsa AirportConfig su %s" % name)
	if player == null:
		player = get_tree().get_first_node_in_group("player") as Node2D

	add_to_group("airports")

	_label = Label.new()
	_label.position = Vector2(-120.0, -140.0)
	_label.visible = false
	add_child(_label)

	MissionManager.order_started.connect(func(_o): queue_redraw())
	MissionManager.order_completed.connect(func(_o): queue_redraw())


func _process(_delta: float) -> void:
	if airport == null or player == null:
		return

	var near := global_position.distance_to(player.global_position) <= interaction_radius
	_label.visible = near
	if near:
		_label.text = _prompt_text()
	queue_redraw()


func _prompt_text() -> String:
	if MissionManager.has_active_order():
		var active := MissionManager.current_order
		if MissionManager.can_complete_order_at(airport):
			return "INVIO: consegna \"%s\"" % active.title
		return "Ordine attivo: \"%s\" -> consegna a %s" % [active.title, active.destination]

	if airport.available_orders.is_empty():
		return "Nessun ordine disponibile"

	var order := airport.available_orders[0]
	return "INVIO: accetta \"%s\" -> %s" % [order.title, order.destination]


func _unhandled_input(event: InputEvent) -> void:
	if not event.is_action_pressed("ui_accept") or not _label.visible:
		return

	if MissionManager.has_active_order():
		MissionManager.complete_order_at(airport)
	elif not airport.available_orders.is_empty():
		MissionManager.accept_order(airport.available_orders[0])
	get_viewport().set_input_as_handled()


func _draw() -> void:
	if airport == null or not MissionManager.has_active_order():
		return
	if MissionManager.current_order.destination != airport.code:
		return
	draw_arc(Vector2.ZERO, destination_ring_radius, 0.0, TAU, 48, Color(1.0, 0.8, 0.2), 4.0)
