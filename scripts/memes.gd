extends Node
## Мем-звуки на события (файлы пользователя в res://music, они же играют на радио):
##   «есть пробитие» — разбилось стекло / ломкий ящик; Samsung — сохранение сцены;
##   сигма-кот — страйк в боулинге и «десятка» в мишени; музыка полёта — игрок выше 100 м.
## Узел в группе "memes", создаёт main.gd. Кулдауны, чтобы цепочка взрывов не превращалась в кашу.

const SOUNDS := {
	"probitie": "res://music/est_probitie.wav",
	"samsung": "res://music/samsung_notification.mp3",
	"sigma": "res://music/sigma_cat_laugh.mp3",
	"flight": "res://music/flight_100m.mp3",
	"lucky": "res://music/lucky-lucky.mp3",
	"attacked": "res://music/we-were-attacked.mp3",
	"vint": "res://music/from-screw-bass-bossted.mp3",
	"wrong": "res://music/wrong-try-again.mp3",
	"amogus": "res://music/amogus.mp3",
	"flashbang": "res://music/flashbang.mp3",
}
const COOLDOWN := 2.5 # с между одинаковыми мемами
const FLIGHT_ON := 100.0 # м — включить музыку полёта
const FLIGHT_OFF := 80.0 # м — выключить (гистерезис)

var _ui: AudioStreamPlayer # «в ушах»: Samsung, сигма-кот, музыка полёта
var _world: Array[AudioStreamPlayer3D] = [] # в мире: пробитие, взрыв, двигатель — по кругу, не обрывают друг друга
var _next := 0
var _flight: AudioStreamPlayer
var _last := {}
var _silent := DisplayServer.get_name() == "headless" # тесты: аудио-заглушка не освобождает потоки


func _ready() -> void:
	add_to_group("memes")
	_ui = AudioStreamPlayer.new()
	add_child(_ui)
	for i in 4:
		var w := AudioStreamPlayer3D.new()
		w.unit_size = 6.0
		w.max_distance = 60.0
		add_child(w)
		_world.append(w)
	_flight = AudioStreamPlayer.new()
	_flight.volume_db = -4.0
	add_child(_flight)


## Звук «в ушах» (UI): samsung, sigma, lucky, wrong.
func play(name: String) -> void:
	var s := _stream(name)
	if s == null or not _ready_again(name):
		return
	_ui.stream = s
	_ui.play()


## Звук в точке мира: probitie, attacked, vint, amogus.
func play_at(name: String, pos: Vector3) -> void:
	var s := _stream(name)
	if s == null or not _ready_again(name):
		return
	var w := _world[_next]
	_next = (_next + 1) % _world.size()
	w.stream = s
	w.global_position = pos
	w.play()


func _physics_process(_delta: float) -> void:
	if _silent:
		return
	var p = get_tree().get_first_node_in_group("player")
	if p == null:
		return
	var y: float = p.global_position.y
	if not _flight.playing and y > FLIGHT_ON:
		var s := _stream("flight")
		if s:
			_flight.stream = s
			_flight.play()
	elif _flight.playing and y < FLIGHT_OFF:
		_flight.stop()


func _ready_again(name: String) -> bool:
	if _silent:
		return false
	var now := Time.get_ticks_msec() / 1000.0
	if now - float(_last.get(name, -100.0)) < COOLDOWN:
		return false
	_last[name] = now
	return true


func _stream(name: String) -> AudioStream:
	var path: String = SOUNDS.get(name, "")
	if path == "" or not ResourceLoader.exists(path):
		return null
	return load(path) as AudioStream
