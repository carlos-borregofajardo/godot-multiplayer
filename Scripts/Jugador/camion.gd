extends CharacterBody3D

@export var velocidad_max: float = 15.0   # unidades/s hacia delante
@export var velocidad_max_atras: float = 6.0
@export var aceleracion: float = 8.0
@export var frenado: float = 14.0         # al invertir el sentido
@export var rozamiento: float = 4.0       # al soltar el acelerador
@export var giro_max: float = 1.5         # rad/s a velocidad máxima

# Cada forma (hija directa del camión) copia la posición de su referencia
# (un Marker3D dentro de la grúa), así el brazo girado bloquea al camión.
@export var formas_brazo: Array[CollisionShape3D] = []
@export var referencias_brazo: Array[Node3D] = []

var velocidad: float = 0.0
var gravedad: float = ProjectSettings.get_setting("physics/3d/default_gravity")


func _physics_process(delta: float) -> void:
	if not _controlo():
		return
	_seguir_brazo()
	_acelerar(delta)
	_girar(delta)
	_mover(delta)


# Fase de red: sustituir por GDSync.is_gdsync_owner(self) o equivalente.
func _controlo() -> bool:
	return true


func _seguir_brazo() -> void:
	for i in mini(formas_brazo.size(), referencias_brazo.size()):
		formas_brazo[i].global_transform = referencias_brazo[i].global_transform


func _acelerar(delta: float) -> void:
	var entrada := Input.get_axis("camion_frenar", "camion_acelerar")
	if entrada == 0.0:
		velocidad = move_toward(velocidad, 0.0, rozamiento * delta)
		return

	var objetivo := entrada * (velocidad_max if entrada > 0.0 else velocidad_max_atras)
	var tasa := aceleracion
	if signf(entrada) != signf(velocidad) and velocidad != 0.0:
		tasa = frenado
	velocidad = move_toward(velocidad, objetivo, tasa * delta)


func _girar(delta: float) -> void:
	# El camión solo gira si se mueve; en marcha atrás el giro se invierte solo
	var entrada := Input.get_axis("camion_derecha", "camion_izquierda")
	var factor := clampf(velocidad / velocidad_max, -1.0, 1.0)
	rotate_y(entrada * giro_max * factor * delta)


func _mover(delta: float) -> void:
	var adelante := -global_transform.basis.z
	velocity.x = adelante.x * velocidad
	velocity.z = adelante.z * velocidad

	if is_on_floor():
		velocity.y = 0.0
	else:
		velocity.y -= gravedad * delta

	move_and_slide()

	# Si chocas con algo, la velocidad real baja y la escalar se ajusta a ella
	var real := get_real_velocity()
	velocidad = Vector3(real.x, 0.0, real.z).dot(adelante)
