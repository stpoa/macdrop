PREFIX ?= $(HOME)/bin
SWIFTC ?= swiftc
SWIFT_FLAGS ?= -O

.PHONY: all build install uninstall clean

all: build

build:
	@mkdir -p bin
	$(SWIFTC) $(SWIFT_FLAGS) macdrop.swift \
		-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist \
		-o bin/macdrop
	codesign --force --sign - bin/macdrop

install: build
	@mkdir -p "$(PREFIX)"
	install -m 755 bin/macdrop "$(PREFIX)/macdrop"
	ln -sf macdrop "$(PREFIX)/macdrop-rx"
	ln -sf macdrop "$(PREFIX)/macdrop-tx"
	@echo "Installed macdrop (and macdrop-rx / macdrop-tx symlinks) to $(PREFIX)"

uninstall:
	rm -f "$(PREFIX)/macdrop" "$(PREFIX)/macdrop-rx" "$(PREFIX)/macdrop-tx"

clean:
	rm -rf bin
