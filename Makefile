# debian-preseed-validator. The ISO build runs in its own work directory, out/amd64;
# the build script reads the files from the repo tree (see README.md).

VERSION := $(shell cat VERSION)
OUT     := $(CURDIR)/out
# container engine for the privileged build: docker (user in the docker group) or "sudo podman"
ENGINE  ?= $(shell command -v docker >/dev/null 2>&1 && echo docker || echo sudo podman)

.PHONY: help check iso-amd64 clean builder

help:
	@echo "make check      syntax of every script, generator tests"
	@echo "make iso-amd64  build out/amd64/debian-preseed-$(VERSION)-amd64.iso (privileged debian:trixie; ENGINE=$(ENGINE))"
	@echo "make builder    Preseed Validator web app on http://localhost:8765 (profile -> ISO)"
	@echo "make clean      remove out/"

check:
	./tools/check.sh
	python3 -m unittest discover -s validator

builder:
	python3 validator/server.py

iso-amd64:
	mkdir -p $(OUT)/amd64
	$(ENGINE) run --rm --privileged --network=host \
	  -v "$(OUT)/amd64:/build:Z" -v "$(CURDIR):/src:ro" -w /build debian:trixie bash -c \
	  'set -o pipefail; apt-get update && apt-get install -y live-build && (lb clean || true) && \
	   bash /src/build/amd64/build-iso.sh 2>&1 | tee build.log; rc=$$?; \
	   chown -R $(shell id -u):$(shell id -g) /build/*.iso /build/build.log 2>/dev/null; exit $$rc'

clean:
	sudo rm -rf $(OUT)
