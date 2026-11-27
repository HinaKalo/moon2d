# A container for a moon2d game server. Build the static Linux server first:
#   zig build server -Dtarget=x86_64-linux-musl -Doptimize=ReleaseSafe -p deploy/out
# then, from the repository root (GAME = your game folder):
#   docker build -f deploy/Dockerfile --build-arg GAME=examples/mygame -t mygame-server .
#   docker run -d -p 7777:7777 -v mygame-data:/data mygame-server
# The database (server.db), admin_token.txt and other save files live in the /data volume.

FROM alpine:3.20
ARG GAME
COPY deploy/out/bin/moon2d-server /usr/local/bin/moon2d-server
COPY ${GAME} /game
WORKDIR /srv
VOLUME /data
EXPOSE 7777
CMD ["moon2d-server", "serve", "/game", "--save-dir", "/data"]
