extends Node3D
## Grúa articulada del Recolector. Va en un Node3D aparte, hermano del modelo.
## Controla giro de torre, alcance y altura (el script calcula hombro y codo),
## la pose de transporte y el ciclo de agarre.

signal agarrado(cuerpo: Node3D)
signal soltado(cuerpo: Node3D)
signal plegada_cambiada(plegada: bool)

enum Ciclo { LIBRE, BAJANDO, CERRANDO, SUBIENDO, CARGADO, SOLTANDO }

const MARGEN := 0.005  # para no estirar el brazo del todo (evita el punto singular)

@export_group("Articulaciones")
@export var torre: Node3D
@export var hombro: Node3D
@export var codo: Node3D
@export var muneca: Node3D
@export var cable: Node3D
@export var cabezal: Node3D
@export var pinzas_x: Array[Node3D] = []   # Pinza 1 y 3
@export var pinzas_z: Array[Node3D] = []   # Pinza 2 y 4

@export_group("Ejes de giro (locales)")
@export var eje_vertical := Vector3.UP
@export var eje_brazo := Vector3(0, 0, -1)  # hombro, codo, muñeca y pinzas

@export_group("Sensores")
@export var sensores: Array[ShapeCast3D] = []  # tramos del brazo y puesto: frenan el movimiento
@export var sensor_pinzas: ShapeCast3D         # lo que hay bajo las pinzas

@export_group("Límites")
@export var alcance_min := 1.2
@export var altura_min := -2.5   # respecto al hombro
@export var altura_max := 3.5
@export var cable_reposo := 1.0
@export var cable_max := 6.0

@export_group("Velocidades")
@export var vel_giro := 1.0      # rad/s
@export var vel_alcance := 2.0   # m/s
@export var vel_altura := 2.0    # m/s
@export var vel_cable := 3.0     # m/s
@export var vel_pinzas := 2.5    # rad/s

@export_group("Pinzas")
@export var angulo_abierto := -0.92
@export var angulo_cerrado := 0.15
# Ángulo de cierre = ordenada - pendiente * ancho del objeto (calibrado con tu demo)
@export var cierre_ordenada := 0.54
@export var cierre_pendiente := 0.625

@export_group("Pose de transporte")
@export var transporte_yaw := 0.0       # 0 = brazo hacia atrás
@export var transporte_altura := 0.0    # 0 = brazo horizontal, a la altura del hombro

var largo_1: float
var largo_2: float
var alcance_max: float

# Estado que se sincronizará más adelante
var yaw := 0.0
var alcance := 3.0
var altura := 0.0
var longitud_cable := 1.0
var apertura_x := -0.92
var apertura_z := -0.92

var ciclo := Ciclo.LIBRE
var transporte := false
var plegada := false
var objetivo_x := 0.0
var objetivo_z := 0.0
var cuerpo_objetivo: Node3D
var cuerpo_agarrado: Node3D


func _ready() -> void:
	for nodo in [torre, hombro, codo, muneca, cable, cabezal]:
		if nodo == null:
			push_error("grua.gd: faltan articulaciones por asignar en el Inspector")
			set_physics_process(false)
			return
	largo_1 = codo.position.length()
	largo_2 = muneca.position.length()
	alcance_max = largo_1 + largo_2 - MARGEN
	alcance = clampf(alcance, alcance_min, alcance_max)
	longitud_cable = cable_reposo
	apertura_x = angulo_abierto
	apertura_z = angulo_abierto
	_aplicar_pose()


func _physics_process(delta: float) -> void:
	if not _controlo():
		_aplicar_pose()  # cliente remoto: solo refleja el estado recibido
		return

	if Input.is_action_just_pressed("grua_transporte") and ciclo == Ciclo.LIBRE:
		transporte = not transporte
		if not transporte and plegada:
			plegada = false
			plegada_cambiada.emit(false)

	var antes := Vector3(yaw, alcance, altura)
	var habia_choque := _hay_choque()

	if transporte:
		_mover_a_transporte(delta)
	else:
		_leer_entrada(delta)
		_avanzar_ciclo(delta)
	_aplicar_pose()

	# Si el movimiento mete el brazo en algo, se deshace
	if not habia_choque and _hay_choque():
		yaw = antes.x
		alcance = antes.y
		altura = antes.z
		_aplicar_pose()


# Fase de red: sustituir por GDSync.is_gdsync_owner(self) o equivalente.
func _controlo() -> bool:
	return true


func _hay_choque() -> bool:
	for sensor in sensores:
		sensor.force_shapecast_update()
		if sensor.is_colliding():
			return true
	return false


func _leer_entrada(delta: float) -> void:
	yaw += Input.get_axis("grua_girar_derecha", "grua_girar_izquierda") * vel_giro * delta
	yaw = wrapf(yaw, -PI, PI)
	alcance += Input.get_axis("grua_alcance_menos", "grua_alcance_mas") * vel_alcance * delta
	alcance = clampf(alcance, alcance_min, alcance_max)
	altura += Input.get_axis("grua_bajar", "grua_subir") * vel_altura * delta
	altura = clampf(altura, altura_min, altura_max)


func _mover_a_transporte(delta: float) -> void:
	var dif := angle_difference(yaw, transporte_yaw)
	yaw += clampf(dif, -vel_giro * delta, vel_giro * delta)
	alcance = move_toward(alcance, alcance_max, vel_alcance * delta)
	altura = move_toward(altura, transporte_altura, vel_altura * delta)
	longitud_cable = move_toward(longitud_cable, cable_reposo, vel_cable * delta)
	_mover_pinzas(angulo_abierto, angulo_abierto, delta)

	var lista := absf(dif) < 0.01 \
		and is_equal_approx(alcance, alcance_max) \
		and is_equal_approx(altura, transporte_altura) \
		and is_equal_approx(longitud_cable, cable_reposo)
	if lista != plegada:
		plegada = lista
		plegada_cambiada.emit(plegada)


# ---------- Ciclo de agarre ----------

func _avanzar_ciclo(delta: float) -> void:
	if Input.is_action_just_pressed("grua_agarrar"):
		match ciclo:
			Ciclo.LIBRE:
				ciclo = Ciclo.BAJANDO
			Ciclo.CARGADO:
				ciclo = Ciclo.SOLTANDO

	match ciclo:
		Ciclo.BAJANDO:
			_bajar(delta)
		Ciclo.CERRANDO:
			_cerrar(delta)
		Ciclo.SUBIENDO:
			_subir(delta)
		Ciclo.SOLTANDO:
			_soltar(delta)


func _bajar(delta: float) -> void:
	longitud_cable = move_toward(longitud_cable, cable_max, vel_cable * delta)
	_mover_pinzas(angulo_abierto, angulo_abierto, delta)

	var cuerpo: Node3D = null
	var tocado := false
	if sensor_pinzas != null:
		sensor_pinzas.force_shapecast_update()
		tocado = sensor_pinzas.is_colliding()
		if tocado:
			cuerpo = sensor_pinzas.get_collider(0) as Node3D

	if tocado or is_equal_approx(longitud_cable, cable_max):
		_elegir_objetivo(cuerpo)
		ciclo = Ciclo.CERRANDO


func _elegir_objetivo(cuerpo: Node3D) -> void:
	cuerpo_objetivo = null
	objetivo_x = angulo_cerrado
	objetivo_z = angulo_cerrado
	if cuerpo != null and cuerpo.is_in_group("agarrable"):
		cuerpo_objetivo = cuerpo
		var ancho := _medir(cuerpo)
		objetivo_x = _angulo_para(ancho.x)
		objetivo_z = _angulo_para(ancho.y)


func _cerrar(delta: float) -> void:
	if _mover_pinzas(objetivo_x, objetivo_z, delta):
		if cuerpo_objetivo != null:
			cuerpo_agarrado = cuerpo_objetivo
			agarrado.emit(cuerpo_agarrado)
		ciclo = Ciclo.SUBIENDO


func _subir(delta: float) -> void:
	longitud_cable = move_toward(longitud_cable, cable_reposo, vel_cable * delta)
	if is_equal_approx(longitud_cable, cable_reposo):
		# Si cerró al vacío, vuelve a abrir y queda libre
		ciclo = Ciclo.CARGADO if cuerpo_agarrado != null else Ciclo.SOLTANDO


func _soltar(delta: float) -> void:
	if _mover_pinzas(angulo_abierto, angulo_abierto, delta):
		if cuerpo_agarrado != null:
			soltado.emit(cuerpo_agarrado)
			cuerpo_agarrado = null
		ciclo = Ciclo.LIBRE


func _mover_pinzas(destino_x: float, destino_z: float, delta: float) -> bool:
	apertura_x = move_toward(apertura_x, destino_x, vel_pinzas * delta)
	apertura_z = move_toward(apertura_z, destino_z, vel_pinzas * delta)
	return is_equal_approx(apertura_x, destino_x) and is_equal_approx(apertura_z, destino_z)


func _angulo_para(ancho: float) -> float:
	return clampf(cierre_ordenada - cierre_pendiente * ancho, angulo_abierto, angulo_cerrado)


# Ancho del objeto medido en los ejes horizontales del cabezal (x, z)
func _medir(cuerpo: Node3D) -> Vector2:
	var minimo := Vector3(INF, INF, INF)
	var maximo := Vector3(-INF, -INF, -INF)
	var a_cabezal := cabezal.global_transform.affine_inverse()
	for nodo in cuerpo.find_children("*", "CollisionShape3D", true, false):
		var forma := nodo as CollisionShape3D
		if forma.shape == null:
			continue
		var caja := forma.shape.get_debug_mesh().get_aabb()
		for i in 8:
			var p := a_cabezal * forma.global_transform * caja.get_endpoint(i)
			minimo = minimo.min(p)
			maximo = maximo.max(p)
	if minimo.x == INF:
		return Vector2.ONE
	return Vector2(maximo.x - minimo.x, maximo.z - minimo.z)


# ---------- Pose ----------

func _aplicar_pose() -> void:
	# Cinemática inversa plana de dos tramos, codo hacia arriba
	var d := alcance
	var h := altura
	var dist := maxf(sqrt(d * d + h * h), 0.001)
	var escala := clampf(dist, absf(largo_1 - largo_2) + MARGEN, largo_1 + largo_2 - MARGEN) / dist
	d *= escala
	h *= escala
	dist *= escala

	var a1 := atan2(h, d) + acos(clampf(
		(largo_1 * largo_1 + dist * dist - largo_2 * largo_2) / (2.0 * largo_1 * dist), -1.0, 1.0))
	var a2 := atan2(h - largo_1 * sin(a1), d - largo_1 * cos(a1))

	torre.basis = Basis(eje_vertical, yaw)
	hombro.basis = Basis(eje_brazo, a1)
	codo.basis = Basis(eje_brazo, a2 - a1)
	muneca.basis = Basis(eje_brazo, -a2)          # mantiene el cabezal vertical
	cabezal.basis = Basis(eje_vertical, -yaw)     # y sin girar con la torre
	cable.scale = Vector3(1.0, longitud_cable, 1.0)
	cabezal.position = Vector3(0.0, -longitud_cable, 0.0)

	for pinza in pinzas_x:
		pinza.basis = Basis(eje_brazo, apertura_x)
	for pinza in pinzas_z:
		pinza.basis = Basis(eje_brazo, apertura_z)
