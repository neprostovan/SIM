extends Node
## Игра по сети (локальная сеть или прямой IP), до 30 игроков. Узел "Net" в группе "net", создаёт main.gd.
##
## Схема: физику считает только хост. Клиенты получают список предметов (тем же словарём, что и
## сохранение, save_load.gd), держат их «замороженными» и 15 раз в секунду получают положения.
## Свои действия (создать, взять, бросить, толкнуть, удалить, инструмент, выстрел, очистить…)
## клиент отправляет хосту, тот выполняет их у себя. У каждого игрока виден аватар остальных.
##
## Запуск: ПК — клавиша M (панель «Сеть»), телефон — «Ещё» → «Сеть»; из командной строки:
##   -- --host            создать игру (порт PORT, UDP)
##   -- --join=192.168.1.5  подключиться (можно с портом: адрес:порт)
##   --headless -- --server выделенный сервер без игрока и окна (main.gd); параметры:
##       --port=24565  --max-players=30  --name=Мой_сервер
##
## Список серверов в панели: найденные в локальной сети (хост раз в 1,5 с шлёт широковещательный
## UDP-пакет на DISCOVERY_PORT), постоянные из OFFICIAL и недавние адреса (user://net.cfg).
## Ник игрока задаётся в панели, виден над аватаром; при подключении рассылается всем (_hello).
##
## Что по сети НЕ передаётся (первая версия): обломки и осколки, босс, ткань (у каждого своя),
## состояние электроприборов и радио, сиденье, режим шлема (XR-игрок в сети не участвует).

const SaveLoad := preload("res://scripts/save_load.gd")
const History := preload("res://scripts/history.gd")
const Tools := preload("res://scripts/tools.gd")
const Weapons := preload("res://scripts/weapons.gd")
const Grab := preload("res://scripts/grab.gd")

const PORT := 24565
const DISCOVERY_PORT := 24566
const MAX_PLAYERS := 30
const CFG_PATH := "user://net.cfg"
## Постоянные серверы для списка в панели: [{"name": "…", "address": "host[:порт]"}]
const OFFICIAL: Array[Dictionary] = [
	{"name": "★ OFFICIAL — Physics Sandbox XR (ivica-studio.ru)", "address": "ivica-studio.ru"},
]
const CHUNK := 40 ## тел в одном пакете положений (8 чисел на тело — пакет меньше MTU)
const REFRESH := 30 ## спящее тело пересылается раз в REFRESH отправок (страховка от потерь)

var main: Node3D
var _next_id := 1
var _known := {} ## хост: instance_id -> true (узел уже рассмотрен)
var _groups := {} ## хост: первый сетевой id -> {"ids": PackedInt32Array, "main": Node}
var _nodes := {} ## сетевой id -> Node3D (у всех)
var _rev := {} ## instance_id -> сетевой id (у всех)
var _target := {} ## клиент: сетевой id -> [Vector3, Quaternion]
var _peers := {} ## хост: peer id -> PeerState
var _avatars := {} ## peer id -> Avatar
var _acc := 0.0
var _phase := 0
var _fxw: Weapons ## чужие выстрелы: звук, вспышка, трассер
var _panel: CanvasLayer
var _panel_status: Label
var _ip_edit: LineEdit
var _name_edit: LineEdit
var _server_box: VBoxContainer
var port := PORT
var max_players := MAX_PLAYERS
var player_name := ""
var server_name := ""
var dedicated := false ## выделенный сервер: своего игрока нет
var _names := {} ## peer id -> ник
var _recent: Array = [] ## недавние адреса
var _lan := {} ## ip -> {"n", "p", "m", "port", "t"} — серверы, найденные в локальной сети
var _beacon: PacketPeerUDP
var _beacon_t := 0.0
var _listener: PacketPeerUDP
var _list_t := 0.0


class PeerState:
	var tools := Tools.new()
	var weapons: Weapons
	var held := 0
	var target := Transform3D()


func _ready() -> void:
	add_to_group("net")
	main = get_parent() as Node3D
	_fxw = Weapons.new()
	_fxw.name = "RemoteShots"
	add_child(_fxw)
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected)
	multiplayer.connection_failed.connect(func() -> void: _reset("Не удалось подключиться"))
	multiplayer.server_disconnected.connect(func() -> void: _reset("Хост отключился"))
	_load_cfg()
	for a in OS.get_cmdline_user_args():
		if a == "--host":
			host.call_deferred()
		elif a.begins_with("--join="):
			join.call_deferred(a.trim_prefix("--join="))
		elif a.begins_with("--port="):
			port = clampi(int(a.trim_prefix("--port=")), 1024, 65535)
		elif a.begins_with("--max-players="):
			max_players = clampi(int(a.trim_prefix("--max-players=")), 2, MAX_PLAYERS)
		elif a.begins_with("--name="):
			server_name = a.trim_prefix("--name=").replace("_", " ").left(32)


func _load_cfg() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(CFG_PATH) == OK:
		player_name = str(cfg.get_value("net", "name", ""))
		_recent = cfg.get_value("net", "recent", [])
	if player_name == "":
		player_name = "Игрок %d" % (randi() % 900 + 100)


func _save_cfg() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("net", "name", player_name)
	cfg.set_value("net", "recent", _recent)
	cfg.save(CFG_PATH)


func _my_name() -> String:
	if dedicated:
		return server_name if server_name != "" else "Сервер"
	return player_name


## Сколько раз в секунду хост рассылает положения: при большом числе игроков — реже (экономим канал).
func _send_hz() -> float:
	var n := multiplayer.get_peers().size()
	return 15.0 if n <= 8 else (12.0 if n <= 16 else 10.0)


# --- Состояние ---

func is_active() -> bool:
	return multiplayer.has_multiplayer_peer() and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer) \
			and multiplayer.multiplayer_peer.get_connection_status() != MultiplayerPeer.CONNECTION_DISCONNECTED


func is_host() -> bool:
	return is_active() and multiplayer.is_server()


func is_client() -> bool:
	return is_active() and not multiplayer.is_server()


func host() -> String:
	if is_active():
		return _say("Сеть уже запущена")
	var peer := ENetMultiplayerPeer.new()
	# у выделенного сервера все места — игрокам; у обычного хоста одно занято им самим
	var err := peer.create_server(port, max_players if dedicated else max_players - 1)
	if err != OK:
		return _say("Не удалось создать игру (порт %d занят?)" % port)
	multiplayer.multiplayer_peer = peer
	_known.clear()
	_stop_listen()
	_beacon = PacketPeerUDP.new()
	_beacon.set_broadcast_enabled(true)
	_beacon.set_dest_address("255.255.255.255", DISCOVERY_PORT)
	_beacon_t = 0.0
	if server_name == "":
		server_name = "Сервер %s" % player_name
	return _say("Игра создана (до %d игроков). Адрес для друзей: %s" % [max_players, ", ".join(local_addresses())])


func join(address: String) -> String:
	if is_active():
		return _say("Сеть уже запущена")
	address = address.strip_edges()
	if address == "":
		return _say("Введите адрес хоста")
	var host_part := address
	var join_port := PORT
	if address.count(":") == 1: # адрес:порт
		host_part = address.get_slice(":", 0)
		join_port = clampi(int(address.get_slice(":", 1)), 1, 65535)
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_client(host_part, join_port)
	if err != OK:
		return _say("Неверный адрес: %s" % address)
	multiplayer.multiplayer_peer = peer
	_stop_listen()
	_recent.erase(address)
	_recent.push_front(address)
	if _recent.size() > 6:
		_recent.resize(6)
	_save_cfg()
	return _say("Подключение к %s…" % address)


func leave() -> void:
	if is_active():
		multiplayer.multiplayer_peer.close()
	_reset("Сеть отключена")


static func local_addresses() -> PackedStringArray:
	var out := PackedStringArray()
	for a in IP.get_local_addresses():
		if a.count(".") == 3 and not a.begins_with("127.") and not a.begins_with("169.254."):
			out.append(a)
	if out.is_empty():
		out.append("127.0.0.1")
	return out


func _say(text: String) -> String:
	if main:
		main.status_changed.emit(text)
	if _panel_status:
		_panel_status.text = text
	print("[Net] ", text)
	return text


## Возврат к одиночной игре: предметы остаются и снова считаются локально.
func _reset(text: String) -> void:
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	if _beacon:
		_beacon.close()
		_beacon = null
	_names.clear()
	for id in _avatars:
		if is_instance_valid(_avatars[id]):
			_avatars[id].queue_free()
	_avatars.clear()
	for id in _peers:
		var st: PeerState = _peers[id]
		if is_instance_valid(st.weapons):
			st.weapons.queue_free()
	_peers.clear()
	for id in _nodes:
		var b := _nodes[id] as RigidBody3D
		if is_instance_valid(b) and b.has_meta("net_frozen"):
			b.freeze = bool(b.get_meta("net_frozen"))
			b.remove_meta("net_frozen")
			b.set_physics_process(true)
	_nodes.clear()
	_rev.clear()
	_groups.clear()
	_known.clear()
	_target.clear()
	Engine.time_scale = 0.25 if main.slowmo else 1.0
	_say(text)


# --- Подключения ---

func _on_peer_connected(id: int) -> void:
	_add_avatar(id)
	_hello.rpc_id(id, _my_name()) # представляемся новому игроку
	var mm := get_tree().get_first_node_in_group("memes")
	if mm:
		mm.play("tsar") # «Вы позвонили царю-батюшке»
	if not multiplayer.is_server():
		return
	var st := PeerState.new()
	st.weapons = Weapons.new()
	st.weapons.name = "Weapons%d" % id
	add_child(st.weapons)
	_peers[id] = st
	# новому игроку — все предметы и состояние мира (связи и провода считает хост, клиент их не видит)
	for gid in _groups:
		var g: Dictionary = _groups[gid]
		if is_instance_valid(g["main"]):
			var item := SaveLoad.item_to_dict(g["main"])
			if not item.is_empty():
				_spawn.rpc_id(id, g["ids"], item)
	_world.rpc_id(id, main.gravity_on, main.slowmo)
	_say("Новый игрок подключается (игроков: %d из %d)" % [multiplayer.get_peers().size() + (0 if dedicated else 1), max_players])


func _on_peer_disconnected(id: int) -> void:
	if _avatars.has(id):
		if is_instance_valid(_avatars[id]):
			_avatars[id].queue_free()
		_avatars.erase(id)
	if _peers.has(id):
		var st: PeerState = _peers[id]
		if is_instance_valid(st.weapons):
			st.weapons.queue_free()
		_peers.erase(id)
		_say("%s вышел" % _names.get(id, "Игрок"))
	_names.erase(id)


## Клиент подключился: свои предметы убираем — мир придёт от хоста.
func _on_connected() -> void:
	for p in get_tree().get_nodes_in_group("props"):
		p.remove_from_group("props")
		p.queue_free()
	if main.history:
		main.history.clear()
	_say("Подключено. Ваш ник: %s" % player_name)


func _add_avatar(id: int) -> void:
	if _avatars.has(id):
		return
	var a := Avatar.new()
	a.peer_id = id
	a.net = self
	a.name = "Avatar%d" % id
	add_child(a)
	_avatars[id] = a


# --- Кадр ---

func _physics_process(delta: float) -> void:
	if not is_active():
		return
	if multiplayer.is_server():
		_host_scan()
		for id in _peers:
			var st: PeerState = _peers[id]
			if st.held != 0:
				var b := _nodes.get(st.held) as RigidBody3D
				if is_instance_valid(b) and not b.is_queued_for_deletion():
					Grab.drive(b, st.target, delta)
				else:
					st.held = 0
	var real := delta / maxf(Engine.time_scale, 0.01)
	if multiplayer.is_server() and _beacon:
		_beacon_t -= real
		if _beacon_t <= 0.0:
			_beacon_t = 1.5
			_beacon.put_packet(JSON.stringify({"g": "psxr", "n": server_name, "port": port, "m": max_players,
					"p": multiplayer.get_peers().size() + (0 if dedicated else 1)}).to_utf8_buffer())
	_acc += real
	if _acc < 1.0 / _send_hz():
		return
	_acc = 0.0
	_phase = (_phase + 1) % REFRESH
	if multiplayer.get_peers().is_empty():
		return
	var p := get_tree().get_first_node_in_group("player") as Node3D
	if p and "camera" in p and is_instance_valid(p.camera):
		var cam: Camera3D = p.camera
		_pose.rpc(p.global_position, cam.global_rotation.y, cam.global_rotation.x)
	if multiplayer.is_server():
		_send_snapshot()


func _process(delta: float) -> void:
	var real_dt := delta / maxf(Engine.time_scale, 0.01)
	if _listener:
		_poll_listen(real_dt)
	elif panel_open():
		_list_t -= real_dt
		if _list_t <= 0.0:
			_list_t = 1.0
			_panel_status.text = _state_text()
	if _target.is_empty():
		return
	var k := 1.0 - exp(-real_dt * 18.0)
	var done: Array = []
	for id in _target:
		var n := _nodes.get(id) as Node3D
		if not is_instance_valid(n):
			done.append(id)
			continue
		var t: Array = _target[id]
		var pos: Vector3 = n.global_position.lerp(t[0], k)
		var q: Quaternion = n.global_basis.get_rotation_quaternion().slerp(t[1], k)
		n.global_transform = Transform3D(Basis(q), pos)
		if pos.distance_squared_to(t[0]) < 0.000001:
			done.append(id)
	for id in done:
		_target.erase(id)


## Хост: новые и пропавшие предметы группы "props".
func _host_scan() -> void:
	for n in get_tree().get_nodes_in_group("props"):
		var iid: int = n.get_instance_id()
		if _known.has(iid) or n.is_queued_for_deletion() or n.has_meta("contraption_part"):
			continue
		_known[iid] = true
		var item := SaveLoad.item_to_dict(n)
		if item.is_empty():
			continue # обломок, босс, снаряд — не передаётся
		var ids := PackedInt32Array()
		for m: Node in _members(n):
			var id := _next_id
			_next_id += 1
			ids.append(id)
			_nodes[id] = m
			_rev[m.get_instance_id()] = id
			_known[m.get_instance_id()] = true
		_groups[ids[0]] = {"ids": ids, "main": n}
		if not multiplayer.get_peers().is_empty():
			_spawn.rpc(ids, item)
	var gone: Array = []
	for gid in _groups:
		var m: Variant = _groups[gid]["main"]
		if not is_instance_valid(m) or (m as Node).is_queued_for_deletion() or not (m as Node).is_in_group("props"):
			gone.append(gid)
	for gid in gone:
		var ids: PackedInt32Array = _groups[gid]["ids"]
		_groups.erase(gid)
		for id in ids:
			_nodes.erase(id)
		if not multiplayer.get_peers().is_empty():
			_despawn.rpc(ids)


## Тела одного предмета в одинаковом у всех порядке (порядок создания = порядок в дереве).
func _members(n: Node) -> Array:
	if not n.has_meta("contraption"):
		return [n]
	var out: Array = []
	for m in History._construction_of(n as Node3D, History._joint_graph(get_tree())):
		if (m as Node).has_meta("contraption") or (m as Node).has_meta("contraption_part"):
			out.append(m)
	out.sort_custom(func(a: Node, b: Node) -> bool: return a.get_index() < b.get_index())
	return out


func _send_snapshot() -> void:
	var data := PackedFloat32Array()
	for id in _nodes:
		var b := _nodes[id] as RigidBody3D
		if not is_instance_valid(b) or not b.is_inside_tree():
			continue
		if (b.sleeping or b.freeze) and (int(id) % REFRESH) != _phase:
			continue
		var p := b.global_position
		var q := b.global_basis.get_rotation_quaternion()
		data.append_array([float(id), p.x, p.y, p.z, q.x, q.y, q.z, q.w])
		if data.size() >= CHUNK * 8:
			_snap.rpc(data)
			data = PackedFloat32Array()
	if not data.is_empty():
		_snap.rpc(data)


# --- Хост -> клиенты ---

@rpc("authority", "call_remote", "reliable")
func _spawn(ids: PackedInt32Array, item: Dictionary) -> void:
	var made := SaveLoad.item_from_dict(main.props_root, item)
	if made.is_empty():
		return
	var head: Node = made[0]
	for m in made:
		if is_instance_valid(m) and (m as Node).has_meta("contraption"):
			head = m
	var members := _members(head)
	for i in mini(members.size(), ids.size()):
		var m: Node = members[i]
		_nodes[ids[i]] = m
		_rev[m.get_instance_id()] = ids[i]
		var b := m as RigidBody3D
		if b:
			# у клиента тело только показывает положение с хоста: без своей физики и своих таймеров
			b.set_meta("net_frozen", b.freeze)
			b.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
			b.freeze = true
			b.set_physics_process(false)


@rpc("authority", "call_remote", "reliable")
func _despawn(ids: PackedInt32Array) -> void:
	for id in ids:
		var n := _nodes.get(id) as Node
		if is_instance_valid(n):
			n.remove_from_group("props")
			n.queue_free()
		_nodes.erase(id)
		_target.erase(id)


@rpc("authority", "call_remote", "unreliable")
func _snap(data: PackedFloat32Array) -> void:
	for i in range(0, data.size() - 7, 8):
		_target[int(data[i])] = [Vector3(data[i + 1], data[i + 2], data[i + 3]),
				Quaternion(data[i + 4], data[i + 5], data[i + 6], data[i + 7]).normalized()]


@rpc("authority", "call_remote", "reliable")
func _world(gravity_on: bool, slowmo: bool) -> void:
	main.gravity_on = gravity_on
	main.slowmo = slowmo
	Engine.time_scale = 0.25 if slowmo else 1.0
	main._emit_status()


@rpc("authority", "call_remote", "reliable")
func _status(text: String) -> void:
	main.status_changed.emit(text)


@rpc("authority", "call_remote", "reliable")
func _boom(pos: Vector3, radius: float) -> void:
	var sfx := get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.play("explosion", pos)
	var fx := get_tree().get_first_node_in_group("fx")
	if fx:
		fx.burst("explosion", pos)
		var none: Array[RID] = []
		fx.blast(pos, radius, none)


@rpc("authority", "call_remote", "unreliable")
func _shot(tool: int, origin: Vector3, dir: Vector3) -> void:
	_fxw.show_remote(tool, origin, dir)


@rpc("authority", "call_remote", "reliable")
func _hurt(amount: float, knock: Vector3) -> void:
	var p := get_tree().get_first_node_in_group("player")
	if p and p.has_method("take_damage"):
		p.take_damage(amount, knock)


## Ник игрока (или имя сервера): шлёт каждый каждому при знакомстве.
@rpc("any_peer", "call_remote", "reliable")
func _hello(nick: String) -> void:
	var id := multiplayer.get_remote_sender_id()
	nick = nick.strip_edges().left(20)
	if nick == "":
		nick = "Игрок"
	var is_new := not _names.has(id)
	_names[id] = nick
	var a := _avatars.get(id) as Avatar
	if is_instance_valid(a):
		a.set_nick(nick)
	if is_new and id != 1:
		_say("%s в игре" % nick)


## Положение игрока (шлёт каждый, получают все остальные).
@rpc("any_peer", "call_remote", "unreliable")
func _pose(pos: Vector3, yaw: float, pitch: float) -> void:
	var a := _avatars.get(multiplayer.get_remote_sender_id()) as Avatar
	if is_instance_valid(a):
		a.set_pose(pos, yaw, pitch)


## Хост: взрыв (bomb.gd) — показать клиентам.
func broadcast_boom(pos: Vector3, radius: float) -> void:
	if is_host() and not multiplayer.get_peers().is_empty():
		_boom.rpc(pos, radius)


## Хост: выстрел (свой или клиента skip) — звук и трассер остальным.
func broadcast_shot(tool: int, origin: Vector3, dir: Vector3, skip := 0) -> void:
	if not is_host():
		return
	for id in multiplayer.get_peers():
		if id != skip:
			_shot.rpc_id(id, tool, origin, dir)


func send_world() -> void:
	if is_host() and not multiplayer.get_peers().is_empty():
		_world.rpc(main.gravity_on, main.slowmo)


## Хост: урон игроку peer (пуля или взрыв попали в его аватар).
func damage_peer(peer: int, amount: float, knock: Vector3) -> void:
	if is_host() and _peers.has(peer):
		_hurt.rpc_id(peer, amount, knock)


# --- Клиент -> хост: запросы ---

func id_of(node: Variant) -> int:
	if not is_instance_valid(node):
		return 0
	return int(_rev.get((node as Object).get_instance_id(), 0))


func req_spawn(kind: String, pos: Vector3, rot: Basis, frozen := false) -> void:
	_r_spawn.rpc_id(1, kind, pos, rot, frozen)


func req_simple(what: String, a := Vector3.ZERO, b := Vector3.ZERO) -> void:
	_r_simple.rpc_id(1, what, a, b)


func req_body(what: String, node: Variant, a := Vector3.ZERO, b := Vector3.ZERO) -> void:
	var id := id_of(node)
	if id != 0:
		_r_body.rpc_id(1, what, id, a, b)


func send_hold(target: Transform3D) -> void:
	_r_hold.rpc_id(1, target)


## hit — результат луча клиента (пустой — промах).
func req_tool(tool: int, hit: Dictionary, origin: Vector3) -> void:
	if hit.is_empty():
		_r_tool.rpc_id(1, tool, -1, Vector3.ZERO, Vector3.UP, origin)
	else:
		_r_tool.rpc_id(1, tool, id_of(hit.get("collider")), hit["position"], hit["normal"], origin)


func request_fire(tool: int, origin: Vector3, dir: Vector3) -> void:
	_r_fire.rpc_id(1, tool, origin, dir)


func _sender() -> PeerState:
	if not multiplayer.is_server():
		return null
	return _peers.get(multiplayer.get_remote_sender_id()) as PeerState


func _reply(text: String) -> void:
	if text != "":
		_status.rpc_id(multiplayer.get_remote_sender_id(), text)


@rpc("any_peer", "call_remote", "reliable")
func _r_spawn(kind: String, pos: Vector3, rot: Basis, frozen: bool) -> void:
	if _sender() == null or not pos.is_finite() or not main.Props.KINDS.has(kind) and kind != "domino":
		return
	var b: RigidBody3D = main.spawn(kind, pos, rot.orthonormalized())
	if frozen and is_instance_valid(b):
		b.freeze = true


@rpc("any_peer", "call_remote", "reliable")
func _r_simple(what: String, a: Vector3, b: Vector3) -> void:
	var st := _sender()
	if st == null:
		return
	match what:
		"wall":
			main.build_wall(a, b)
		"dominoes":
			main.build_dominoes(a, b)
		"clear":
			st.held = 0
			main.clear_all()
		"undo":
			main.undo()
		"gravity":
			main.toggle_gravity()
		"slowmo":
			main.toggle_slowmo()
		"pins":
			main.challenges.reset_pins()
		"release":
			st.held = 0
		"throw":
			var hb := _nodes.get(st.held) as RigidBody3D
			st.held = 0
			if is_instance_valid(hb):
				hb.linear_velocity = a.limit_length(40.0)


@rpc("any_peer", "call_remote", "reliable")
func _r_body(what: String, id: int, a: Vector3, b: Vector3) -> void:
	var st := _sender()
	var n := _nodes.get(id) as Node3D
	if st == null or not is_instance_valid(n) or n.is_queued_for_deletion():
		return
	var body := n as RigidBody3D
	match what:
		"grab":
			if body and not body.is_in_group("boss"):
				body.freeze = false
				st.held = id
				st.target = body.global_transform
		"delete":
			main.history.record_removed(History.snapshot_of([n]))
			n.remove_from_group("props")
			n.queue_free()
		"freeze":
			if body:
				if st.held == id:
					st.held = 0
				body.freeze = not body.freeze
		"push": # a — импульс, b — точка попадания
			if body == null:
				return
			if body.has_method("toggle"):
				_reply(body.toggle_at(b) if body.has_method("toggle_at") else body.toggle())
			else:
				body.sleeping = false
				body.apply_impulse(a.limit_length(20.0), b - body.global_position)
		"unjoin":
			if body:
				var cut := st.tools.unjoin(body)
				_reply("Связей снято: %d" % cut if cut > 0 else "У предмета нет связей")


@rpc("any_peer", "call_remote", "unreliable")
func _r_hold(target: Transform3D) -> void:
	var st := _sender()
	if st and target.origin.is_finite():
		st.target = target


@rpc("any_peer", "call_remote", "reliable")
func _r_tool(tool: int, id: int, pos: Vector3, normal: Vector3, origin: Vector3) -> void:
	var st := _sender()
	if st == null or tool <= Tools.GRAB or tool >= Tools.FIRST_WEAPON:
		return
	if st.tools.tool != tool:
		st.tools.cancel()
		st.tools.tool = tool
	var hit := {}
	if id >= 0:
		var col: Node = _nodes.get(id) as Node
		# попадание не в предмет — «мир»: любой узел в дереве вне группы "props"
		hit = {"collider": col if is_instance_valid(col) else main, "position": pos, "normal": normal}
	_reply(st.tools.click(hit, origin))


@rpc("any_peer", "call_remote", "unreliable")
func _r_fire(tool: int, origin: Vector3, dir: Vector3) -> void:
	var st := _sender()
	if st == null or not Weapons.DEFS.has(tool) or not origin.is_finite() or dir.length_squared() < 0.5:
		return
	var peer := multiplayer.get_remote_sender_id()
	var ex: Array[RID] = []
	var av := _avatars.get(peer) as Avatar
	if is_instance_valid(av):
		ex.append(av.get_rid())
	st.weapons.fire(tool, origin, dir.normalized(), ex, origin + dir.normalized() * 0.4)
	broadcast_shot(tool, origin, dir, peer)


# --- Поиск серверов в локальной сети ---

func _start_listen() -> void:
	if _listener != null or is_active():
		return
	_listener = PacketPeerUDP.new()
	if _listener.bind(DISCOVERY_PORT) != OK:
		_listener = null # порт занят (вторая копия игры на этой же машине) — просто без поиска


func _stop_listen() -> void:
	if _listener:
		_listener.close()
		_listener = null
	_lan.clear()


func _poll_listen(real: float) -> void:
	if _listener == null:
		return
	var now := Time.get_ticks_msec() / 1000.0
	while _listener.get_available_packet_count() > 0:
		var pkt := _listener.get_packet()
		var ip := _listener.get_packet_ip()
		var d: Variant = JSON.parse_string(pkt.get_string_from_utf8())
		if typeof(d) == TYPE_DICTIONARY and d.get("g") == "psxr" and ip != "":
			_lan[ip] = {"n": str(d.get("n", "Сервер")).left(32), "p": int(d.get("p", 0)), "m": int(d.get("m", 0)),
					"port": int(d.get("port", PORT)), "t": now}
	for ip in _lan.keys():
		if now - float(_lan[ip]["t"]) > 5.0:
			_lan.erase(ip)
	_list_t -= real
	if _list_t <= 0.0:
		_list_t = 1.0
		_refresh_servers()


## Серверы для списка: [{"title", "address"}] — локальная сеть, постоянные, недавние (без повторов).
func server_list() -> Array:
	var out: Array = []
	var seen := {}
	for ip in _lan:
		var e: Dictionary = _lan[ip]
		var addr: String = ip if e["port"] == PORT else "%s:%d" % [ip, e["port"]]
		seen[addr] = true
		out.append({"title": "%s — %d/%d (локальная сеть)" % [e["n"], e["p"], e["m"]], "address": addr})
	for o in OFFICIAL:
		var addr := str(o.get("address", ""))
		if addr != "" and not seen.has(addr):
			seen[addr] = true
			out.append({"title": str(o.get("name", addr)), "address": addr})
	for r in _recent:
		if not seen.has(r):
			seen[r] = true
			out.append({"title": "%s (недавний)" % r, "address": str(r)})
	return out


func _refresh_servers() -> void:
	if _server_box == null or not panel_open():
		return
	for c in _server_box.get_children():
		c.queue_free()
	var list := server_list()
	if list.is_empty():
		var l := Label.new()
		l.text = "Серверов не найдено. Создайте игру или введите адрес ниже."
		l.modulate.a = 0.7
		_server_box.add_child(l)
	for e: Dictionary in list:
		_button(_server_box, str(e["title"]), join.bind(str(e["address"])))


# --- Панель «Сеть» ---

func panel_open() -> bool:
	return _panel != null and _panel.visible


func toggle_panel() -> void:
	if _panel == null:
		_build_panel()
	_panel.visible = not _panel.visible
	if _panel.visible:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		_panel_status.text = _state_text()
		_start_listen()
		_list_t = 0.0
	else:
		_stop_listen()


func _state_text() -> String:
	if is_host():
		return "Вы — хост «%s». Адрес: %s. Игроков: %d из %d%s" % [server_name, ", ".join(local_addresses()),
				multiplayer.get_peers().size() + 1, max_players, _names_text()]
	if is_client():
		return "Вы подключены к «%s». Игроков: %d%s" % [_names.get(1, "серверу"), multiplayer.get_peers().size() + 1, _names_text()]
	return "Одиночная игра. Ваш адрес: %s" % ", ".join(local_addresses())


func _names_text() -> String:
	var list: Array = []
	for id in _names:
		if id != 1 or not _names[id].begins_with("Сервер"):
			list.append(_names[id])
	return "" if list.is_empty() else "\nВ игре: " + ", ".join(list)


func _set_name(text: String) -> void:
	text = text.strip_edges().left(20)
	if text == "":
		return
	player_name = text
	_save_cfg()
	if is_active():
		_hello.rpc(player_name)


func _build_panel() -> void:
	_panel = CanvasLayer.new()
	_panel.layer = 20
	_panel.visible = false
	add_child(_panel)
	var box := PanelContainer.new()
	box.add_to_group("settings_panel") # пока открыта — игрок не ходит и не стреляет (как при настройках)
	box.set_anchors_preset(Control.PRESET_CENTER)
	box.custom_minimum_size = Vector2(520, 0)
	box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	box.grow_vertical = Control.GROW_DIRECTION_BOTH
	_panel.add_child(box)
	var m := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		m.add_theme_constant_override("margin_" + side, 18)
	box.add_child(m)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	m.add_child(v)
	var title := Label.new()
	title.text = "Игра по сети"
	title.add_theme_font_size_override("font_size", 26)
	v.add_child(title)
	_panel_status = Label.new()
	_panel_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(_panel_status)
	_name_edit = LineEdit.new()
	_name_edit.placeholder_text = "Ваш ник"
	_name_edit.text = player_name
	_name_edit.max_length = 20
	_name_edit.custom_minimum_size.y = 44
	_name_edit.text_changed.connect(_set_name)
	v.add_child(_name_edit)
	var sl := Label.new()
	sl.text = "Серверы"
	sl.add_theme_font_size_override("font_size", 18)
	v.add_child(sl)
	_server_box = VBoxContainer.new()
	_server_box.add_theme_constant_override("separation", 6)
	v.add_child(_server_box)
	_button(v, "Создать игру (я — хост, до %d игроков)" % max_players, func() -> void: host())
	_ip_edit = LineEdit.new()
	_ip_edit.placeholder_text = "Адрес хоста, например 192.168.1.5"
	_ip_edit.custom_minimum_size.y = 44
	v.add_child(_ip_edit)
	_button(v, "Подключиться", func() -> void: join(_ip_edit.text))
	_button(v, "Отключиться", leave)
	_button(v, "Закрыть", toggle_panel)
	var hint := Label.new()
	hint.text = "Серверы в вашей сети (Wi-Fi) появляются в списке сами. Для игры через интернет нужен выделенный сервер или проброс порта %d/UDP у хоста." % PORT
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 13)
	hint.modulate.a = 0.7
	v.add_child(hint)


func _button(parent: Control, text: String, action: Callable) -> void:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size.y = 44
	b.pressed.connect(action)
	parent.add_child(b)


## Чужой игрок: капсула с «головой» и подписью. У хоста в него попадают пули и взрывы.
class Avatar extends AnimatableBody3D:
	var peer_id := 0
	var net: Node
	var _head: Node3D
	var _pos := Vector3(0, -100, 0)
	var _yaw := 0.0
	var _pitch := 0.0
	var _placed := false
	var _nick := ""

	func _ready() -> void:
		add_to_group("avatars")
		sync_to_physics = false
		var color := Color.from_hsv(fmod(peer_id * 0.381, 1.0), 0.7, 0.95)
		var cs := CollisionShape3D.new()
		var cap := CapsuleShape3D.new()
		cap.radius = 0.3
		cap.height = 1.7
		cs.shape = cap
		cs.position.y = 0.85
		add_child(cs)
		var mat := StandardMaterial3D.new()
		mat.albedo_color = color
		var body := MeshInstance3D.new()
		var cm := CapsuleMesh.new()
		cm.radius = 0.25
		cm.height = 1.3
		body.mesh = cm
		body.material_override = mat
		body.position.y = 0.65
		add_child(body)
		_head = Node3D.new()
		_head.position.y = 1.55
		add_child(_head)
		var hm := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(0.3, 0.3, 0.3)
		hm.mesh = bm
		hm.material_override = mat
		_head.add_child(hm)
		var visor := MeshInstance3D.new()
		var vm := BoxMesh.new()
		vm.size = Vector3(0.24, 0.08, 0.02)
		visor.mesh = vm
		var dark := StandardMaterial3D.new()
		dark.albedo_color = Color(0.05, 0.05, 0.08)
		visor.material_override = dark
		visor.position = Vector3(0, 0.03, -0.16)
		_head.add_child(visor)
		var label := Label3D.new()
		label.name = "Nick"
		label.text = _nick if _nick != "" else ("Хост" if peer_id == 1 else "Игрок")
		label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		label.position.y = 2.0
		label.font_size = 48
		label.pixel_size = 0.004
		label.outline_size = 12
		add_child(label)
		position = _pos
		visible = false # до первого положения (у выделенного сервера своего игрока нет — его аватар так и не появится)
		cs.disabled = true

	func set_nick(nick: String) -> void:
		_nick = nick
		var l := get_node_or_null("Nick") as Label3D
		if l:
			l.text = nick

	func set_pose(pos: Vector3, yaw: float, pitch: float) -> void:
		_pos = pos
		_yaw = yaw
		_pitch = pitch
		if not _placed:
			_placed = true
			global_position = pos
			visible = true
			for c in get_children():
				if c is CollisionShape3D:
					(c as CollisionShape3D).disabled = false

	func _process(delta: float) -> void:
		if not _placed:
			return
		var k := 1.0 - exp(-delta / maxf(Engine.time_scale, 0.01) * 14.0)
		global_position = global_position.lerp(_pos, k)
		rotation.y = lerp_angle(rotation.y, _yaw, k)
		_head.rotation.x = lerp_angle(_head.rotation.x, _pitch, k)

	func take_damage(amount: float, knock := Vector3.ZERO) -> void:
		if is_instance_valid(net):
			net.damage_peer(peer_id, amount, knock)
