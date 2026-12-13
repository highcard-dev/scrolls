FROM --platform=$BUILDPLATFORM rust:1.91.1-bookworm AS build
WORKDIR /src
RUN rustup target add wasm32-wasip2
COPY . .
ARG GAME
RUN cargo build --locked --release --target wasm32-wasip2 --bin "$GAME" && \
    cp "target/wasm32-wasip2/release/$GAME.wasm" /coldstart.wasm

FROM scratch
COPY --from=build --chmod=0555 /coldstart.wasm /coldstart.wasm
ENTRYPOINT ["/coldstart.wasm"]
