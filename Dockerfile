# Chathams release image for a CPU-only host.
#
# Build context is the chathams repo root. Blank is a path dependency
# (`../blank` in mix.exs), so supply it as a named build context:
#
#   docker buildx build --build-context blank=../blank -t chathams .
#
# The workflow in .github/workflows/publish-image.yml does the same after
# checking blank out at ./blank.
FROM hexpm/elixir:1.20.3-erlang-28.5.0.5-debian-bookworm-20260824-slim AS build

ENV LANG=C.UTF-8 \
    MIX_ENV=prod \
    # CPU-only XLA. EXLA_CPU_ONLY stops the NIF looking for nvcc; XLA_TARGET
    # picks the precompiled CPU build of the XLA extension.
    XLA_TARGET=cpu \
    EXLA_CPU_ONLY=1

RUN apt-get update \
  && apt-get install -y --no-install-recommends \
    build-essential \
    ca-certificates \
    git \
  && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# The path dependency resolves from /app to /blank.
COPY --from=blank . /blank

COPY mix.exs mix.lock ./
RUN mix deps.get --only prod

COPY . .

RUN mix deps.compile

# EXLA's priv entries are symlinks into deps/exla/cache when the build is not
# embedded. A release would keep the links and point outside the image, so
# copy the real files in before assembling.
RUN cp -RL _build/prod/lib/exla/priv _build/prod/lib/exla/priv.embedded \
  && rm -rf _build/prod/lib/exla/priv \
  && mv _build/prod/lib/exla/priv.embedded _build/prod/lib/exla/priv

RUN mix compile && mix assets.deploy && mix release

FROM debian:bookworm-20260824-slim AS runtime

RUN apt-get update \
  && apt-get install -y --no-install-recommends \
    ca-certificates \
    libgomp1 \
    libncurses6 \
    libssl3 \
    libstdc++6 \
  && rm -rf /var/lib/apt/lists/* \
  && groupadd --system --gid 1000 chathams \
  && useradd --system --uid 1000 --gid chathams --create-home --home-dir /app chathams \
  && mkdir -p /app /data/storage \
  && chown -R chathams:chathams /app /data

WORKDIR /app

COPY --from=build --chown=chathams:chathams /app/_build/prod/rel/chathams ./

ENV HOME=/app \
    PHX_SERVER=true \
    PORT=4000 \
    STORAGE_BACKEND=local \
    STORAGE_PATH=/data/storage

USER chathams

EXPOSE 4000

ENTRYPOINT ["/app/bin/chathams"]
CMD ["start"]
