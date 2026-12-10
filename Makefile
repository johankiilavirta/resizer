.PHONY: build dmg test icons sign-identity clean

build:
	./scripts/build.sh

dmg: build
	./scripts/package.sh

test:
	./scripts/test.sh

icons:
	swift scripts/make-icons.swift resources

sign-identity:
	./scripts/create-signing-identity.sh

clean:
	rm -rf build WindowResizer.app
