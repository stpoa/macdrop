PREFIX ?= $(HOME)/bin
SWIFTC ?= swiftc
SWIFT_FLAGS ?= -O

.PHONY: all build install uninstall clean

all: build

build:
	@mkdir -p bin
	$(SWIFTC) $(SWIFT_FLAGS) macdrop-rx.swift -o bin/macdrop-rx
	$(SWIFTC) $(SWIFT_FLAGS) macdrop-tx.swift -o bin/macdrop-tx

install: build
	@mkdir -p "$(PREFIX)"
	install -m 755 bin/macdrop-rx "$(PREFIX)/macdrop-rx"
	install -m 755 bin/macdrop-tx "$(PREFIX)/macdrop-tx"
	@echo "Installed macdrop-rx and macdrop-tx to $(PREFIX)"

uninstall:
	rm -f "$(PREFIX)/macdrop-rx" "$(PREFIX)/macdrop-tx"

clean:
	rm -rf bin
