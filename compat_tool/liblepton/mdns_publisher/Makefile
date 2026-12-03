all: install

# mdns-sd from crates.io with our patches applied, see Cargo.toml.
MDNS_SD_VERSION := 0.22.1
MDNS_SD_SHA256 := ce8fbcff05ecc0559801370d5813fb22a1ea673631c8198b6d9eee45216303d1
MDNS_SD := target/mdns-sd
$(MDNS_SD)/Cargo.toml: $(wildcard patches/*.patch)
	@rm -rf $(MDNS_SD) && mkdir -p $(MDNS_SD)
	@curl -sSfL -o $(MDNS_SD).crate https://static.crates.io/crates/mdns-sd/mdns-sd-$(MDNS_SD_VERSION).crate
	@echo "$(MDNS_SD_SHA256)  $(MDNS_SD).crate" | sha256sum -c --quiet
	@tar xzf $(MDNS_SD).crate -C $(MDNS_SD) --strip-components=1
	@for p in $^; do patch -s -d $(MDNS_SD) -p1 < $$p; done

SRCS := Cargo.toml Cargo.lock src/main.rs $(MDNS_SD)/Cargo.toml

NATIVE_PATH=target/release/lepton-mdns-publish
$(NATIVE_PATH): $(SRCS)
	@cargo build --release

TARGET_PATH=target/aarch64-unknown-linux-gnu/release/lepton-mdns-publish
$(TARGET_PATH): $(SRCS)
	@CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=aarch64-linux-gnu-gcc \
	cargo build --target=aarch64-unknown-linux-gnu --profile=release

bin:
	mkdir -p $@
bin/lepton-mdns-publish: $(TARGET_PATH) | bin
	@install -Dm755 -v $< $@
install: bin/lepton-mdns-publish

clean:
	cargo clean
