extends Node
## Мем-звуки на события (файлы пользователя в res://music, они же играют на радио):
##   «есть пробитие» — разбилось стекло / ломкий ящик; Samsung — сохранение сцены;
##   сигма-кот — страйк в боулинге и «десятка» в мишени; музыка полёта — игрок выше 100 м;
##   остальные — см. комментарии в SOUNDS (босс, гибель, очистка, гравитация, замедление, оружие).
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
	"meat": "res://music/come-on-meat.mp3", # «Давай, мясо!» — появился босс
	"serious": "res://music/a-serious-moment-has-come-or-slept.mp3", # вторая фаза босса
	"tututu": "res://music/tutututu-meme-demotivator.mp3", # игрок погиб
	"powers": "res://music/here-our-powers-are-all.mp3", # «Очистить всё»
	"magic": "res://music/magic.mp3", # гравитация выключена
	"not_now": "res://music/everything-will-be-but-not-immediately.mp3", # замедление времени
	"wont": "res://music/but-of-course-i-wont-do-that.mp3", # нечего отменять
	"dump": "res://music/when-an-unexpected-thing-happened-and-you-need-to-dump.mp3", # упал за край
	"fuss": "res://music/want-to-make-a-fuss.mp3", # достал оружие
	"adjara": "res://music/adjara-guju.mp3", # выстрел из базуки
	"train": "res://music/gudok-poezda.mp3", # гудок поезда — появилась машинка
	"rip": "res://music/onionioni-rip-oliver-tree.mp3", # удалён манекен
	"burp": "res://music/imbo-otryzhka.mp3", # появилась бутылка
	"tsar": "res://music/vy-pozvonili-tsariu-batiushke.mp3", # «Вы позвонили царю-батюшке» — подключение в сетевой игре
	"regret": "res://music/okh-zria-ia-tuda-polez.mp3", # «Ох, зря я туда полез» — здоровья осталось мало
	"camper": "res://music/chity-ban-kemperstvo-ban.mp3", # «Читы — бан, кемперство — бан» — взята снайперка
	"scream": "res://music/aaaa-e-lutador.mp3", # крик — игрок упал за край и летит в бездну
}
## Свой кулдаун (с) для звуков, которые иначе звучали бы слишком часто
const LONG_COOLDOWN := {"adjara": 12.0, "fuss": 20.0, "magic": 6.0, "not_now": 6.0, "powers": 6.0,
	"train": 8.0, "burp": 8.0, "tsar": 5.0, "regret": 15.0, "camper": 20.0, "scream": 4.0, "rip": 6.0}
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
	if now - float(_last.get(name, -100.0)) < float(LONG_COOLDOWN.get(name, COOLDOWN)):
		return false
	_last[name] = now
	return true


func _stream(name: String) -> AudioStream:
	var path: String = SOUNDS.get(name, "")
	if path == "" or not ResourceLoader.exists(path):
		return null
	return load(path) as AudioStream
