extends Control
class_name WeightBalancePanel
## Pannello "peso e bilanciamento" in stile PS1, generato interamente via codice.
## Tutto viene disegnato in una SubViewport a bassa risoluzione e ingrandito senza
## filtro: linee, testo e frecce risultano pixelati e "scattosi".
##
## TOP  : pianta dell'aereo vista dall'alto. Il colore di ogni superficie indica la
##        portanza che sta generando (magenta = spinge su, arancio = spinge giu').
##        Croce gialla = baricentro (CG), quadratino = CG a vuoto, rombo = centro di portanza.
## SIDE : profilo con l'assetto reale (ruota col beccheggio). Frecce = forza di ogni
##        superficie, freccia gialla = peso, strisce = vento relativo (angolo d'attacco),
##        arco attorno al CG = verso cui l'aria fa ruotare il muso.
## Barre: spostamento del CG dovuto al carico, momento di beccheggio, fattore di carico (G).

@export var aircraft: AircraftPhysics
@export var low_res := Vector2i(176, 124) ## risoluzione interna in pixel
@export_range(1, 6) var pixel_scale: int = 2 ## quanto viene ingrandito ogni pixel
@export var smoothing: float = 10.0 ## piu' alto = valori piu' reattivi, meno morbidi
@export var cg_range_m: float = 0.5 ## spostamento del CG (m) che riempie la barra
@export var max_load_g: float = 3.0

const FONT_SIZE := 8
const ARROW_REF := 22.0 # lunghezza in pixel di una forza pari al peso dell'aereo scarico
const ARROW_MAX := 30.0

const C_BG := Color(0.03, 0.04, 0.10, 0.82)
const C_BOX := Color(0.10, 0.16, 0.30)
const C_LINE := Color(0.35, 0.85, 0.95)
const C_DIM := Color(0.25, 0.40, 0.55)
const C_TEXT := Color(0.85, 0.92, 0.95)
const C_CG := Color(1.0, 0.85, 0.15)
const C_LIFT := Color(1.0, 0.25, 0.85)
const C_NEG := Color(1.0, 0.45, 0.10)
const C_OK := Color(0.35, 1.0, 0.45)
const C_WARN := Color(1.0, 0.6, 0.1)
const C_BAD := Color(1.0, 0.2, 0.2)
const C_SCANLINE := Color(0.0, 0.0, 0.0, 0.18)

const TOP_RECT := Rect2(3, 14, 84, 68)
const SIDE_RECT := Rect2(89, 14, 84, 68)
const BAR_X := 30.0
const BAR_W := 78.0

var _canvas: Control # sfondo, intestazione, barre
var _top_view: Control
var _side_view: Control
var _overlay: Control # scanline e bordo
var _font: SystemFont

# Geometria nello spazio locale dell'aereo, costruita al primo frame utile
var _surfaces: Array[AeroSurface] = []
var _outlines: Array[PackedVector3Array] = []
var _surf_pos := PackedVector3Array()
var _top_center := Vector2.ZERO
var _top_scale := 1.0
var _side_scale := 1.0

# Valori smussati
var _forces := PackedVector3Array() # forza di ogni superficie, spazio locale
var _pitch := 0.0
var _moment := 0.0
var _load := 1.0
var _flow := Vector3.ZERO
var _col := Vector3.ZERO
var _col_valid := false
var _time := 0.0
var _shake := Vector2.ZERO


func _ready() -> void:
	mouse_filter = MOUSE_FILTER_IGNORE
	custom_minimum_size = Vector2(low_res * pixel_scale)
	size = custom_minimum_size

	_font = SystemFont.new()
	_font.font_names = PackedStringArray(["Consolas", "Lucida Console", "Courier New", "monospace"])
	_font.antialiasing = TextServer.FONT_ANTIALIASING_NONE
	_font.hinting = TextServer.HINTING_NORMAL
	_font.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_DISABLED

	var container := SubViewportContainer.new()
	container.stretch = true
	container.stretch_shrink = pixel_scale
	container.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	container.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(container)
	container.set_anchors_and_offsets_preset(PRESET_FULL_RECT)

	var viewport := SubViewport.new()
	viewport.transparent_bg = true
	viewport.disable_3d = true
	viewport.gui_disable_input = true
	viewport.snap_2d_vertices_to_pixel = true
	viewport.snap_2d_transforms_to_pixel = true
	viewport.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	container.add_child(viewport)

	_canvas = _make_layer(viewport, Rect2(Vector2.ZERO, Vector2(low_res)), _draw_base)
	_top_view = _make_layer(viewport, TOP_RECT, _draw_top)
	_side_view = _make_layer(viewport, SIDE_RECT, _draw_side)
	_overlay = _make_layer(viewport, Rect2(Vector2.ZERO, Vector2(low_res)), _draw_overlay)


func _make_layer(parent: Node, rect: Rect2, draw_func: Callable) -> Control:
	var layer := Control.new()
	layer.mouse_filter = MOUSE_FILTER_IGNORE
	layer.clip_contents = true
	parent.add_child(layer)
	layer.position = rect.position
	layer.size = rect.size
	layer.draw.connect(draw_func)
	return layer


func _process(delta: float) -> void:
	if not aircraft:
		return
	if _surfaces.is_empty():
		if aircraft.aero_surfaces.is_empty():
			return # l'aereo non ha ancora raccolto le sue superfici
		_build_geometry()

	_time += delta
	var t := 1.0 - exp(-smoothing * delta)

	var xf := aircraft.global_transform
	var to_local := xf.basis.orthonormalized().transposed()
	var com_world := xf.basis * aircraft.center_of_mass
	var lin := aircraft.linear_velocity
	var ang := aircraft.angular_velocity
	# Lo stallo taglia la portanza dopo il calcolo delle superfici: lo riproduciamo qui
	var lift_scale := 1.0 - aircraft.stall_lift_loss * aircraft.stall_amount

	var total := Vector3.ZERO
	var moment := 0.0
	var col_sum := Vector3.ZERO
	var lift_sum := 0.0

	# Stesso calcolo che fa AircraftPhysics, ma superficie per superficie
	for i in _surfaces.size():
		var surface := _surfaces[i]
		var r := surface.global_position - xf.origin - com_world
		var point_vel := lin + ang.cross(r) - aircraft.environment_wind
		var f_world: Vector3 = surface.calculate_forces(point_vel, aircraft.air_density).force
		var f := to_local * f_world
		f.y *= lift_scale

		_forces[i] = _forces[i].lerp(f, t)
		total += f
		moment += (to_local * r).cross(f).x # +X = muso su
		col_sum += _surf_pos[i] * f.y
		lift_sum += f.y

	var weight := aircraft.mass * _gravity()
	_load = lerpf(_load, total.y / weight if weight > 0.0 else 0.0, t)
	_moment = lerpf(_moment, moment, t)

	var forward := -xf.basis.z.normalized()
	_pitch = lerp_angle(_pitch, asin(clampf(forward.y, -1.0, 1.0)), t)
	_flow = _flow.lerp(to_local * (lin - aircraft.environment_wind), t)

	_col_valid = lift_sum > 0.2 * _base_weight()
	if _col_valid:
		_col = _col.lerp(col_sum / lift_sum, t)

	_shake = Vector2.ZERO
	if aircraft.buffet_level > 0.2:
		_shake = Vector2(randi_range(-1, 1), randi_range(-1, 1))

	for layer in [_canvas, _top_view, _side_view, _overlay]:
		layer.queue_redraw()


func _build_geometry() -> void:
	_surfaces = aircraft.aero_surfaces.duplicate()
	var inv := aircraft.global_transform.affine_inverse()
	var pivot := aircraft.base_com
	var bounds := Rect2(Vector2(pivot.x, pivot.z), Vector2.ZERO)
	var side_radius := 0.5

	for surface in _surfaces:
		var lt := inv * surface.global_transform
		var pts := PackedVector3Array()
		if surface.config:
			var hs := surface.config.span * 0.5
			var hc := surface.config.chord * 0.5
			for corner: Vector3 in [Vector3(-hs, 0, -hc), Vector3(hs, 0, -hc), Vector3(hs, 0, hc), Vector3(-hs, 0, hc)]:
				pts.append(lt * corner)
		else:
			pts.append(lt.origin)

		_outlines.append(pts)
		_surf_pos.append(lt.origin)
		_forces.append(Vector3.ZERO)

		for p in pts:
			bounds = bounds.expand(Vector2(p.x, p.z))
			side_radius = maxf(side_radius, Vector2(p.z - pivot.z, p.y - pivot.y).length())

	_top_center = bounds.get_center()
	_top_scale = minf(TOP_RECT.size.x / maxf(bounds.size.x, 0.1), TOP_RECT.size.y / maxf(bounds.size.y, 0.1)) * 0.88
	_side_scale = minf(SIDE_RECT.size.x, SIDE_RECT.size.y) * 0.5 / side_radius * 0.9


# ---------------------------------------------------------------------------
# PROIEZIONI
# ---------------------------------------------------------------------------

# Vista dall'alto: muso in alto (-Z), ala destra a destra
func _top(p: Vector3) -> Vector2:
	return TOP_RECT.size * 0.5 + (Vector2(p.x, p.z) - _top_center) * _top_scale + _shake

# Vista laterale: muso a destra, ruotata con l'assetto reale
func _side(p: Vector3) -> Vector2:
	return SIDE_RECT.size * 0.5 + _side_dir(p - aircraft.base_com) * _side_scale + _shake

func _side_dir(d: Vector3) -> Vector2:
	return Vector2(-d.z, -d.y).rotated(-_pitch)


# ---------------------------------------------------------------------------
# DISEGNO
# ---------------------------------------------------------------------------

func _draw_base() -> void:
	if not _ready_to_draw():
		return
	var c := _canvas
	c.draw_rect(Rect2(Vector2.ZERO, Vector2(low_res)), C_BG)
	c.draw_rect(TOP_RECT, C_BOX, false)
	c.draw_rect(SIDE_RECT, C_BOX, false)

	# Intestazione: massa totale e carico (o avviso di stallo)
	_text(c, Vector2(4, 10), "W&B %dKG" % roundi(aircraft.mass), C_TEXT)
	var blink := fmod(_time, 0.4) < 0.2
	var cargo := aircraft.current_cargo
	if aircraft.is_stalled:
		if blink:
			_text_right(c, Vector2(low_res.x - 4, 10), "!STALL!", C_BAD)
	elif aircraft.buffet_level > 0.3:
		_text_right(c, Vector2(low_res.x - 4, 10), "BUFFET", C_WARN)
	elif cargo:
		_text_right(c, Vector2(low_res.x - 4, 10), "+%d %s" % [roundi(cargo.added_mass), cargo.cargo_name.to_upper().left(10)], C_CG)
	else:
		_text_right(c, Vector2(low_res.x - 4, 10), "EMPTY", C_DIM)

	# Barra 1: spostamento del baricentro rispetto all'aereo scarico con il pilota a bordo
	# (senza pilota, es. dopo l'eiezione, l'aereo risulta pesante di coda)
	var shift: Vector3 = aircraft.center_of_mass - aircraft.reference_com
	var cg_status := "BALANCED"
	var cg_color := C_OK
	if absf(shift.x) > 0.08 and absf(shift.x) > absf(shift.z):
		cg_status = "R WING HVY" if shift.x > 0.0 else "L WING HVY"
		cg_color = C_WARN
	elif shift.z > 0.08:
		cg_status = "TAIL HVY"
		cg_color = C_WARN
	elif shift.z < -0.08:
		cg_status = "NOSE HVY"
		cg_color = C_WARN
	# Muso a destra come nella vista laterale: CG in avanti = barra verso destra
	_bar(c, 86, "CG", clampf(-shift.z / cg_range_m, -1.0, 1.0), true, C_CG, cg_status, cg_color)

	# Barra 2: momento di beccheggio generato dall'aria
	var m := clampf(_moment / maxf(aircraft.pitch_torque, 1.0), -1.0, 1.0)
	var p_status := "TRIM"
	if m > 0.08:
		p_status = "NOSE UP"
	elif m < -0.08:
		p_status = "NOSE DN"
	_bar(c, 98, "PITCH", m, true, C_LIFT, p_status, _severity_color(absf(m), 0.3, 0.7))

	# Barra 3: fattore di carico
	var load_color := C_OK
	if _load < 0.5:
		load_color = C_WARN
	if _load < 0.0 or _load > max_load_g * 0.8:
		load_color = C_BAD
	_bar(c, 110, "LOAD", clampf(_load / max_load_g, 0.0, 1.0), false, load_color, "%.1fG" % _load, load_color, 1.0 / max_load_g)


func _draw_top() -> void:
	if not _ready_to_draw():
		return
	var c := _top_view
	_text(c, Vector2(2, 8), "TOP", C_DIM)
	var half_weight := _base_weight() * 0.5

	for i in _surfaces.size():
		var poly := PackedVector2Array()
		for p in _outlines[i]:
			poly.append(_top(p))
		if poly.size() < 3:
			c.draw_rect(Rect2(poly[0], Vector2.ONE), C_DIM)
			continue

		var k := clampf(_forces[i].y / half_weight, -1.0, 1.0)
		var outline := poly.duplicate()
		outline.append(poly[0])
		if _poly_area(poly) > 2.0:
			c.draw_colored_polygon(poly, C_BOX.lerp(C_LIFT if k >= 0.0 else C_NEG, absf(k)))
			c.draw_polyline(outline, C_LINE)
		else:
			# Superficie verticale (deriva, fusoliera): dall'alto e' solo una linea
			c.draw_polyline(outline, C_DIM)

	var base := _top(aircraft.base_com)
	var cg := _top(aircraft.center_of_mass)
	c.draw_rect(Rect2(base - Vector2(2, 2), Vector2(4, 4)), C_DIM, false)

	if _col_valid:
		var col := _top(_col)
		c.draw_line(cg, col, C_LIFT.darkened(0.5)) # braccio di leva tra peso e portanza
		_diamond(c, col, 3.0, C_LIFT)

	if base.distance_to(cg) >= 1.0:
		c.draw_line(base, cg, C_CG.darkened(0.3))
	_cross(c, cg, 3.0, C_CG)


func _draw_side() -> void:
	if not _ready_to_draw():
		return
	var c := _side_view
	var center := SIDE_RECT.size * 0.5
	_text(c, Vector2(2, 8), "SIDE", C_DIM)

	# Orizzonte tratteggiato
	for x in range(0, int(SIDE_RECT.size.x), 4):
		c.draw_line(Vector2(x, center.y), Vector2(x + 2, center.y), C_BOX)

	# Vento relativo: strisce che scorrono nella direzione dell'aria rispetto all'aereo
	if _flow.length() > 2.0:
		var d := _side_dir(-_flow).normalized()
		var n := Vector2(-d.y, d.x)
		var ofs := fmod(_time * 40.0, 8.0)
		for k in [-1, 0, 1]:
			var start: Vector2 = center - d * 30.0 + n * (k * 9.0)
			c.draw_line(start + d * ofs, start + d * (ofs + 5.0), C_DIM)

	# Sagoma
	for pts in _outlines:
		var outline := PackedVector2Array()
		for p in pts:
			outline.append(_side(p))
		if outline.size() == 1:
			continue
		outline.append(outline[0])
		c.draw_polyline(outline, C_LINE)

	# Forza aerodinamica di ogni superficie
	var wb := _base_weight()
	for i in _surfaces.size():
		var from := _side(_surf_pos[i])
		var v := (_side_dir(_forces[i]) / wb * ARROW_REF).limit_length(ARROW_MAX)
		_arrow(c, from, from + v, C_LIFT if _forces[i].y >= 0.0 else C_NEG)

	# Peso: sempre verso il basso dello schermo, piu' lungo se c'e' carico
	var cg := _side(aircraft.center_of_mass)
	var w_len := minf(ARROW_REF * aircraft.mass / _base_mass(), ARROW_MAX)
	_arrow(c, cg, cg + Vector2(0, w_len), C_CG)
	c.draw_rect(Rect2(_side(aircraft.base_com) - Vector2(2, 2), Vector2(4, 4)), C_DIM, false)
	_cross(c, cg, 2.0, C_CG)

	# Arco: verso cui l'aria fa ruotare il muso attorno al CG
	var m := _moment / maxf(aircraft.pitch_torque, 1.0)
	if absf(m) > 0.03:
		var sweep := clampf(absf(m), 0.15, 1.0) * PI * 0.9
		var dir := -signf(m) # muso su = antiorario sullo schermo (muso a destra)
		var a0 := -PI * 0.5 - dir * sweep * 0.5
		var arc := PackedVector2Array()
		for s in 9:
			arc.append(cg + Vector2.from_angle(a0 + dir * sweep * s / 8.0) * 10.0)
		var col := _severity_color(absf(m), 0.3, 0.7)
		c.draw_polyline(arc, col)
		var tip := arc[arc.size() - 1]
		var tangent := (tip - arc[arc.size() - 2]).normalized()
		c.draw_line(tip, tip - tangent.rotated(0.6) * 3.0, col)
		c.draw_line(tip, tip - tangent.rotated(-0.6) * 3.0, col)


func _draw_overlay() -> void:
	if not _ready_to_draw():
		return
	var c := _overlay
	for y in range(1, low_res.y, 2):
		c.draw_line(Vector2(0, y + 0.5), Vector2(low_res.x, y + 0.5), C_SCANLINE)

	var border := C_LINE.lerp(C_BAD, aircraft.stall_amount)
	c.draw_rect(Rect2(0.5, 0.5, low_res.x - 1, low_res.y - 1), border, false)


# ---------------------------------------------------------------------------
# PRIMITIVE
# ---------------------------------------------------------------------------

func _bar(c: Control, y: float, label: String, value: float, centered: bool, fill: Color,
		status: String, status_color: Color, tick := -1.0) -> void:
	var r := Rect2(BAR_X, y, BAR_W, 6)
	_text(c, Vector2(4, y + 6), label, C_TEXT)
	c.draw_rect(r, C_BOX)

	var x0 := r.position.x + (r.size.x * 0.5 if centered else 0.0)
	var x1 := r.position.x + (value * 0.5 + 0.5 if centered else value) * r.size.x
	c.draw_rect(Rect2(minf(x0, x1), y + 1, absf(x1 - x0), r.size.y - 2), fill)
	c.draw_rect(r, C_DIM, false)

	var tick_x := x0 if centered else r.position.x + tick * r.size.x
	if centered or tick >= 0.0:
		c.draw_line(Vector2(tick_x, y + r.size.y), Vector2(tick_x, y + r.size.y + 2), C_DIM)
	c.draw_line(Vector2(x1, y - 1), Vector2(x1, y + r.size.y + 1), C_TEXT)

	_text_right(c, Vector2(low_res.x - 4, y + 6), status, status_color)


func _arrow(c: Control, from: Vector2, to: Vector2, col: Color) -> void:
	var d := to - from
	if d.length() < 1.5:
		return
	c.draw_line(from, to, col)
	var n := d.normalized()
	var head := minf(3.0, d.length() * 0.5)
	c.draw_line(to, to - n.rotated(0.6) * head, col)
	c.draw_line(to, to - n.rotated(-0.6) * head, col)


func _cross(c: Control, p: Vector2, s: float, col: Color) -> void:
	c.draw_line(p - Vector2(s, 0), p + Vector2(s, 0), col)
	c.draw_line(p - Vector2(0, s), p + Vector2(0, s), col)


func _diamond(c: Control, p: Vector2, s: float, col: Color) -> void:
	c.draw_polyline(PackedVector2Array([p + Vector2(0, -s), p + Vector2(s, 0), p + Vector2(0, s), p + Vector2(-s, 0), p + Vector2(0, -s)]), col)


func _text(c: Control, pos: Vector2, text: String, col: Color) -> void:
	c.draw_string(_font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE, col)


func _text_right(c: Control, pos: Vector2, text: String, col: Color) -> void:
	var w := _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE).x
	_text(c, Vector2(pos.x - w, pos.y), text, col)


# ---------------------------------------------------------------------------
# UTILITA'
# ---------------------------------------------------------------------------

func _ready_to_draw() -> bool:
	return aircraft != null and not _surfaces.is_empty()


func _severity_color(v: float, warn: float, bad: float) -> Color:
	if v >= bad:
		return C_BAD
	if v >= warn:
		return C_WARN
	return C_OK


func _poly_area(poly: PackedVector2Array) -> float:
	var a := 0.0
	for i in poly.size():
		a += poly[i].cross(poly[(i + 1) % poly.size()])
	return absf(a) * 0.5


func _gravity() -> float:
	return float(ProjectSettings.get_setting("physics/3d/default_gravity", 9.8)) * aircraft.gravity_scale


func _base_mass() -> float:
	return aircraft.base_mass if aircraft.base_mass > 0.0 else aircraft.mass


func _base_weight() -> float:
	return maxf(_base_mass() * _gravity(), 1.0)
