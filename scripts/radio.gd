extends RigidBody3D
## Радио: играет mp3/ogg из папки res://music (песни пользователя лежат в C:\AR-VR\music).
## ПКМ / толчок — следующий трек, после последнего — выключено. Звук объёмный: слышно рядом с радио.
## Если к радио подключён провод (power.gd) — играет только под током.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const SIZE := Vector3(0.36, 0.22, 0.14)
const MUSIC_DIR := "res://music"
## Названия для тоста (файлы переименованы латиницей, чтобы не было проблем с экспортом)
const TITLES := {
	"baza_415_otvette.mp3": "415 база, ответьте",
	"dimon.mp3": "ДИМОН!",
	"ack.mp3": "Э-э-э-э…",
	"ivan_crazy_3.mp3": "Ivan — Crazy 3",
	"matrix_hello_im_verity.mp3": "Я очень страшный Верити",
	"flight_100m.mp3": "Музыка полёта на 100 м",
	"est_probitie.wav": "Есть пробитие!",
	"samsung_notification.mp3": "САМСУНГ",
	"sigma_cat_laugh.mp3": "Сигма-кот",
	"credits_song_bossfight_remix.mp3": "Credits Song for My Death (Bossfight Remix)",
	"mortsup.mp3": "MortSup",
	"lucky-lucky.mp3": "Повезло-повезло",
	"we-were-attacked.mp3": "На нас напали!",
	"from-screw-bass-bossted.mp3": "От винта (bass boosted)",
	"wrong-try-again.mp3": "Неверно, попробуй ещё раз",
	"amogus.mp3": "Амогус",
	"flashbang.mp3": "Флешка (CS)",
	"director-cyborg-killer.mp3": "Директор, киборг-убийца",
	"but-it-is-not-exactly.mp3": "Но это не точно",
	"chin-chan-chon-chi-chicha-chochi.mp3": "Чин-чан-чон-чи-чича-чочи",
	"its-better-to-have-a-friend.mp3": "Лучше иметь друга",
	"what-is-kindness-bass.mp3": "Что такое доброта (bass)",
	"give-back-the-fat.mp3": "Верни жир",
	"live-and-have-enough.mp3": "Живи и хватит",
}

var powered := false # ставит power.gd, если радио подключено проводом
var _track := -1 # -1 — выключено
var _player: AudioStreamPlayer3D
var _led_mat: StandardMaterial3D

static var _tracks: Array[String] = []
static var _scanned := false
static var _box_mesh: ArrayMesh


func _init() -> void:
	add_to_group("props")
	set_meta("kind", "radio")
	Materials.setup_body(self, Materials.WOOD, SIZE.x * SIZE.y * SIZE.z, 0.5)
	if _box_mesh == null:
		_box_mesh = Meshes.rounded_box(SIZE)

	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	mi.mesh = _box_mesh
	mi.layers = Materials.PROP_LAYERS
	mi.material_override = Materials.material(Materials.WOOD, Color(0.45, 0.28, 0.16))
	Materials.lod(mi, Materials.RANGE_MEDIUM)
	add_child(mi)

	# решётка динамика и огонёк «играет»
	var grille := MeshInstance3D.new()
	grille.mesh = Meshes.cylinder(0.07, 0.07, 0.01, 16, 1)
	grille.rotation_degrees.x = 90.0
	grille.position = Vector3(-0.07, 0, -SIZE.z * 0.5 - 0.004)
	grille.layers = Materials.PROP_LAYERS
	grille.material_override = Materials.shared_material(Materials.METAL, Color(0.15, 0.15, 0.16))
	Materials.lod(grille, Materials.RANGE_SMALL, false)
	add_child(grille)

	var led := MeshInstance3D.new()
	led.mesh = Meshes.sphere(0.012, 8, 4)
	led.position = Vector3(0.11, 0.05, -SIZE.z * 0.5 - 0.004)
	led.layers = Materials.PROP_LAYERS
	_led_mat = StandardMaterial3D.new()
	_led_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_led_mat.albedo_color = Color(0.2, 0.05, 0.05)
	led.material_override = _led_mat
	Materials.lod(led, Materials.RANGE_SMALL, false)
	add_child(led)

	var col := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = SIZE
	col.shape = bs
	add_child(col)

	_player = AudioStreamPlayer3D.new()
	_player.unit_size = 4.0
	_player.max_distance = 45.0
	_player.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
	_player.finished.connect(_on_finished)
	add_child(_player)


## ПКМ: следующий трек (после последнего — выкл). Возвращает текст для тоста.
func toggle(_hit_pos: Variant = null) -> String:
	_scan()
	if _tracks.is_empty():
		return "Радио: нет песен — положите mp3/ogg в C:\\AR-VR\\music"
	_track += 1
	if _track >= _tracks.size():
		_track = -1
		_apply()
		return "Радио: выкл"
	_apply()
	var file := _tracks[_track].get_file()
	return "Радио: %s" % TITLES.get(file, file.get_basename())


## power.gd: радио с проводом играет только под током.
func set_powered(on: bool) -> void:
	powered = on
	_apply()


func _apply() -> void:
	var wired := _has_wire()
	var can_play := _track >= 0 and (powered or not wired)
	# без окна (тесты) аудио-драйвер-заглушка не освобождает потоки — не играем, как sfx.gd
	if can_play and DisplayServer.get_name() != "headless":
		var s := load(_tracks[_track]) as AudioStream
		if _player.stream != s:
			_player.stream = s
		if not _player.playing:
			_player.play()
	else:
		_player.stop()
	_led_mat.albedo_color = Color(0.2, 1.0, 0.3) if can_play else Color(0.2, 0.05, 0.05)


func _on_finished() -> void:
	if _track >= 0: # трек закончился — следующий по кругу
		_track = (_track + 1) % _tracks.size()
		_apply()


func _has_wire() -> bool:
	var pw = get_tree().get_first_node_in_group("power") if is_inside_tree() else null
	return pw != null and pw.has_method("has_wires") and pw.has_wires(self)


## Песни из res://music. В экспортированной игре mp3 лежат как *.import — убираем суффикс.
static func _scan() -> void:
	if _scanned:
		return
	_scanned = true
	var d := DirAccess.open(MUSIC_DIR)
	if d == null:
		return
	for f in d.get_files():
		var name := f.trim_suffix(".import").trim_suffix(".remap")
		var ext := name.get_extension().to_lower()
		if ext in ["mp3", "ogg", "wav"]:
			var path := MUSIC_DIR + "/" + name
			if not _tracks.has(path):
				_tracks.append(path)
	_tracks.sort()
