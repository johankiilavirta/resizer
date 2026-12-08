.PHONY: build test sign-identity clean

build:
	./scripts/build.sh

test:
	./scripts/test.sh

sign-identity:
	./scripts/create-signing-identity.sh

clean:
	rm -rf build WindowResizer.app
