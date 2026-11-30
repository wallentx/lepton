all: install

SRCS := Cargo.toml Cargo.lock src/main.rs

NATIVE_PATH=target/release/binderctl
$(NATIVE_PATH): $(SRCS)
	RUSTFLAGS="-C target-feature=+crt-static -C link-arg=-static" @cargo build --release

TARGET_PATH=target/aarch64-unknown-linux-gnu/release/binderctl
$(TARGET_PATH): $(SRCS)
	@CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=aarch64-linux-gnu-gcc \
	RUSTFLAGS="-C target-feature=+crt-static -C link-arg=-static" cargo build --target=aarch64-unknown-linux-gnu --profile=release

bin:
	mkdir -p $@
bin/binderctl: $(TARGET_PATH) | bin
	@install -Dm755 -v $< $@
install: bin/binderctl

clean:
	cargo clean
