extends RefCounted
## Тесты играют в той же папке user://, что и настоящая игра (сохранения игрока).
## backup() — перед тестом убирает файлы игрока в *.testbak, restore() — возвращает их как было.

const FILES := ["vehicle_blueprint.json", "missions.cfg", "race.cfg", "challenges.cfg", "settings.cfg"]


static func backup() -> void:
	for f in FILES:
		var p := ProjectSettings.globalize_path("user://" + f)
		if FileAccess.file_exists(p) and not FileAccess.file_exists(p + ".testbak"):
			DirAccess.rename_absolute(p, p + ".testbak")
		elif FileAccess.file_exists(p):
			DirAccess.remove_absolute(p) # бэкап уже есть (прошлый тест упал) — это файл теста


static func restore() -> void:
	for f in FILES:
		var p := ProjectSettings.globalize_path("user://" + f)
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)
		if FileAccess.file_exists(p + ".testbak"):
			DirAccess.rename_absolute(p + ".testbak", p)
