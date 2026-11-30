# Выделенный сервер Physics Sandbox XR: Godot без окна + данные игры (sandbox.pck).
# Сборка: положите sandbox.pck (из Windows-сборки игры той же версии) в эту папку и выполните
#   docker compose up -d --build
FROM debian:bookworm-slim
ARG GODOT_VERSION=4.7.2
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl unzip libfontconfig1 \
 && curl -sL -o /tmp/godot.zip https://github.com/godotengine/godot/releases/download/${GODOT_VERSION}-stable/Godot_v${GODOT_VERSION}-stable_linux.x86_64.zip \
 && unzip -q /tmp/godot.zip -d /opt && mv /opt/Godot_v${GODOT_VERSION}-stable_linux.x86_64 /opt/godot && rm /tmp/godot.zip \
 && apt-get purge -y curl unzip && apt-get autoremove -y && rm -rf /var/lib/apt/lists/* \
 && useradd -m game
USER game
WORKDIR /home/game
COPY --chown=game:game sandbox.pck /home/game/sandbox.pck
ENV SERVER_NAME="Physics_Sandbox_XR" MAX_PLAYERS=30 PORT=24565
EXPOSE 24565/udp
CMD ["sh", "-c", "exec /opt/godot --headless --main-pack /home/game/sandbox.pck -- --server --port=${PORT} --max-players=${MAX_PLAYERS} --name=${SERVER_NAME}"]
